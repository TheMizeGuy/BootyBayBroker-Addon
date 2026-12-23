-- UI/Auctioning.lua — the auctioning section: the player's own listings (pane 1,
-- AHCancel.lua's owned read) and every auctionable item in their bags (pane 2,
-- AHPost.lua's local source, with plan post tasks merged in), posted one confirmation
-- at a time. Every figure names its source and age; the posted price is always the
-- live one. The state is a ladder over the lanes' published readers, never a second
-- opinion; every value region is CLEARED, not merely hidden; no timer presses anything;
-- only the visible mount arms; and no Blizzard-owned frame is touched. An edit is a
-- change of terms handed to the lane on commit, never a click.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped UI file already uses.
local label = BBB.LocaleLabel

local SECTION_ID = "auctioning"

-- ── Named quantities ────────────────────────────────────────────────────────

-- Pane 1's list at its tallest: the header and six rows of the regular density. The
-- pane gives rows back as the section gets shorter (see `myRows`), because pane 2 is
-- the list the player works and keeps the room.
UI.AUCTIONING_MY_HEIGHT = 142

-- Pane 2's list at its floor where the section's height is not known yet: the header
-- and four rows. With a height it takes whatever the stack leaves it.
UI.AUCTIONING_QUEUE_HEIGHT = 102

-- The foot of the stack under pane 2: the focused row's editor and detail line, the
-- action bar's two rows and the small gap above each (4 + 48 + 4 + 48).
UI.AUCTIONING_CONFIRM_HEIGHT = 104

-- The detail line's own height: one row of the focused row's attributed figures.
UI.AUCTIONING_DETAIL_HEIGHT = 20

-- Where the detail line's text starts under the top of its band, so its first line
-- sits centred in the band's first 20 units, level with the deposit beside it.
UI.AUCTIONING_DETAIL_NOTE_INSET = 3

-- One line of the focused bag row's editor (a press's own height and a hair).
UI.AUCTIONING_EDITOR_LINE = 24

-- The dock's companion content width (spec 2026-09-22 section 2.8): what
-- `contentWidth` answers for a compact mount where the dock has not published its
-- own `UI.DOCK_COMPACT_CONTENT_WIDTH`.
UI.AUCTIONING_COMPACT_WIDTH = 356

-- Every section state pane 2 can be in. CLOSED, because an unenumerated `reason`
-- string is how invariant 9's fail-visible rule becomes a blank panel.
UI.AUCTIONING_STATES = {
    "ah_closed", "bags_empty", "wrong_scope", "adapter_disabled", "adapter_unsupported",
    "in_combat", "sweep_in_flight", "waiting_coordinator", "budget_spent",
    "throttled", "building", "choose", "ready", "armed_stale", "diff", "blocked",
}

-- The two states with NO ROWS to render, whose sentence stands in pane 2's own empty
-- view. Every other state renders the list — away from the auction house too, where
-- it is a preview of the bags with nothing armed — and says its sentence on the bar.
local ROWLESS_STATES = { bags_empty = true, wrong_scope = true }

-- The states in which the bar arms nothing at all, whatever row is focused: the
-- house is shut, posting is off or out of reach, or the player is in combat.
local DISARMED_STATES = {
    ah_closed = true, adapter_disabled = true, adapter_unsupported = true,
    in_combat = true,
}

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

-- The task surfaces' shared scaffold (UI/Surface.lua).
local Surface = UI.Surface
local call, ask = Surface.call, Surface.ask
local themeRow, themeSpace = Surface.themeRow, Surface.themeSpace

-- A frame's own width, or 0 where it has none to give.
local function widthOf(region)
    if type(region) ~= "table" or type(region.GetWidth) ~= "function" then return 0 end
    local ok, w = pcall(region.GetWidth, region)
    return (ok and type(w) == "number") and w or 0
end

-- The frame clock, `GetTime` FIRST: Confirm.lua's freshness belt reads `GetTime`, so a
-- stamp from `GetTimePreciseSec` would compare two epochs (UI/Shopping.lua's
-- `frameNow` keeps the same rule). The precise clock is only the fallback.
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

-- ── The sentences, one home each ────────────────────────────────────────────
--
-- Each is a one-line function so the literal key sits beside its literal fallback at
-- a resolver call, which is the only shape `test_locales.lua`'s scanner reads — and
-- so nothing is resolved at load, where the locale table does not exist yet.

local TEXT = {}

-- The section's own name, the nav row's word: the title the window's mount opens on
-- (buildView). The dock's tab already says it, so a dock mount draws none.
function TEXT.section()
    return label("UI_NAV_AUCTIONING", "Auctioning")
end

-- The title over pane 2 with nothing to list: the shell's own title for this section
-- when it is empty (UI/Window.lua's SECTION_EMPTY_TITLE), read by its key rather than
-- through UI.StateModel, whose answer for a section the dock holds is the hand-off
-- ("Auctioning" over "this list is open beside the auction house"), which is not what
-- the dock's own empty list should say.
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
-- words is at or over what the vendor pays, which only the cut puts under it.
function TEXT.vendorMore(figure, vendor)
    figure, vendor = tonumber(figure), tonumber(vendor)
    if figure ~= nil and vendor ~= nil and figure >= vendor then
        return label("AUC_SOURCE_VENDOR_MORE_CUT", "vendor pays more after cut")
    end
    return label("AUC_SOURCE_VENDOR_MORE", "vendor pays more")
end

-- A figure the min price held up where the listing less the undercut fell under it.
function TEXT.floorHeld() return label("AUC_SOURCE_FLOOR_HELD", "held to your min price") end

-- A figure held to a max price the vendor floor raised over the player's (AHPost.lua
-- steps.vendorRaised): the vendor's price, where `held` is "cut" the least price that brings
-- it after the house's cut (steps.vendorHeld); in the row's cell with an age, and on its line.
-- `silver` is that price lifted to a whole silver (steps.vendorSetMin).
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

-- A figure held up to a min price the vendor's price set (AHPost.lua steps.vendorSetMin), on
-- its line.
function TEXT.vendorRaised(held)
    if held == "silver" then
        return label("AUC_SOURCE_VENDOR_RAISED_SILVER",
            "raised to vendor price plus AH cut, in whole silver")
    end
    return label("AUC_SOURCE_VENDOR_RAISED", "raised to vendor price plus cut")
end

-- A row under a min price that is the vendor's price in whole silver (AHPost.lua
-- steps.vendorSilver), which the player never set.
function TEXT.belowVendorSilver()
    return label("AUC_SOURCE_BELOW_VENDOR_SILVER", "under the vendor price in whole silver")
end

-- Pane 1's fold press: it unfolds the player's own listings over a bag row being
-- edited in the dock's column, and folds them again (relayout).
function TEXT.myShow() return label("AUC_MY_SHOW", "Show") end
function TEXT.myHide() return label("AUC_MY_HIDE", "Hide") end

-- The hover of a bag row's Hide press (surface.hideRow).
function TEXT.hideTip()
    return label("AUC_EDIT_HIDE_TIP", "Hides it from this list. Show it again in Settings.")
end

-- The bar's title away from the auction house, where the list is a preview.
function TEXT.closedTitle()
    return label("AUC_TITLE_CLOSED", "Auction house closed")
end

-- Under the legacy house's guided bar until the game has answered the post press once:
-- what "Enable Post" changes and what a refusal costs, said where it can be read
-- rather than only on the press's hover (surface.paintTryNote).
function TEXT.tryPostNote()
    return label("AUC_TRY_POST_NOTE", "The addon lists each stack only when you press. If"
        .. " the game blocks it, nothing is posted and you can post in the Auctions tab.")
end

-- The deposit a legacy house has not priced yet: it reads the deposit for the item
-- IN ITS SELL SLOT, so before a post stages the stack there is no figure to show —
-- and the press stages, reads, posts and empties the slot in one click, so no paint
-- ever sees one. Said in the player's words (not "staging"); the figure itself is
-- said on the listing's outcome line (postOutcomeSentence).
function TEXT.depositAtStaging()
    return label("AUC_DEPOSIT_AT_STAGING", "deposit charged when it lists; returned if it sells")
end

-- What the last confirmed post listed, said on the bar while its press already stands
-- on the next post: the item, how many and for what, so the hand-on never swallows
-- the outcome (CancelScan's `doneText` is the same rule for a cancel).
function TEXT.listedNamed(name, count, coins)
    return BBB.FormatLabel("AUC_LISTED_NAMED", "listed %s ×%d for %s", name, count, coins)
end

-- An item the client has not named yet, in the sentence above.
function TEXT.itemFallback(itemId)
    return BBB.FormatLabel("AUC_POSTED_ITEM_FALLBACK", "Item %d", itemId)
end

-- Beside a price box whose text no money reading accepts: no figure in it, since a
-- digit here would describe nothing the player owns or the market holds.
function TEXT.priceUnreadable()
    return label("AUC_EDIT_PRICE_UNREADABLE", "Can't read this")
end

-- The coin marks this client writes money with (its own GOLD_AMOUNT_SYMBOL and kin,
-- read off the formatter the box itself is painted with), for the sentence below.
function TEXT.coinMarks()
    local ok, text = pcall(BBB.FormatMoney, BBB, 10101)
    local g, s, c
    if ok and type(text) == "string" then g, s, c = text:match("^%d+(%S+) %d+(%S+) %d+(%S+)$") end
    return g or label("MONEY_GOLD_SYMBOL", "g"), s or label("MONEY_SILVER_SYMBOL", "s"),
        c or label("MONEY_COPPER_SYMBOL", "c")
end

-- The detail line under an unreadable price box: how a price is written.
function TEXT.priceHow()
    local g, s, c = TEXT.coinMarks()
    return BBB.FormatLabel("AUC_EDIT_PRICE_HOW",
        "Type the price as whole numbers, each followed by %s, %s or %s.", g, s, c)
end

-- THE BAR AFTER A PRESS THAT POSTED NOTHING and re-armed: what stopped it, until the
-- player presses or picks again.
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
    -- The click set a stack, stack count or duration the player typed, not a price.
    changed = function()
        return label("AUC_NOT_POSTED_CHANGED",
            "Your change is set now. Press Post to post with it.")
    end,
    -- The task list changed the task under the row the click was over (AHPost.lua
    -- `steps.checkChoke`): the row is drawn again from the new task first.
    plan = function()
        return label("AUC_NOT_POSTED_PLAN",
            "Your task list changed this task. Check what it shows now, then press Post.")
    end,
    -- The click met the game's message gate shut (AHPost.lua BBB:AHPostGateOpen).
    busy = function()
        return label("AUC_NOT_POSTED_BUSY",
            "The auction house was answering another request. Press Post to post now.")
    end,
    -- A typed figure the lane would not take; the stop carries the lane's own sentence,
    -- and this one stands in only where it has none.
    refused = function()
        return label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end,
}

-- Over a press armed on a price the player typed or picked under their own rules (the detail
-- line names the figures).
function TEXT.typedLowTitle()
    return label("AUC_TITLE_TYPED_LOW", "Low price")
end

function TEXT.typedLow()
    return label("AUC_TYPED_LOW_BAR",
        "Your price is under what your posting rules allow.")
end

-- The same where only what a vendor pays stands over it (Retail and WoW Forever): the bar
-- gives the reason its detail line names, not the rules in general.
function TEXT.typedLowVendor()
    return label("AUC_TYPED_LOW_VENDOR_BAR",
        "A vendor pays more than your price nets after the cut. Post lists it as typed.")
end

-- While the focused row's price box holds a figure the player typed and has not set.
function TEXT.priceDraft()
    return label("AUC_PRICE_DRAFT", "press Enter to use the price you typed.")
end

-- Over a post the game never confirmed, on Retail and WoW Forever: where a listing it made
-- shows (surface.releaseUnknowns lets the item go then), and the way to post the item again
-- (surface.releaseVisit).
function TEXT.unknownWayOut()
    return label("AUC_UNKNOWN_WAY_OUT",
        "if the post is not in My auctions, reopen the auction house to post again")
end

-- A stop over bags that hold less than the row has left to post: the press lists what
-- it always did, and the row ends short.
function TEXT.shortfallTitle()
    return label("AUC_TITLE_SHORTFALL", "Fewer in your bags")
end

-- The difference's own press, in what its click lists: the count a short bag allows, or
-- the moved price (the confirmation catalog's own "Post at new price").
function TEXT.acceptCount(count)
    return BBB.FormatLabel("AUC_ACCEPT_POST_COUNT", "Post %d", count)
end

-- The stop's own press over a task list's price under the vendor's or the market value.
function TEXT.acceptLow()
    return label("AUC_ACCEPT_LOW", "Post anyway")
end

-- The diff panel's press on this surface: it searches the item again.
function TEXT.searchAgain()
    return label("AUC_DIFF_SEARCH_AGAIN", "Search again")
end

-- The combat line, naming the press that comes back.
function TEXT.combat()
    return label("AUC_COMBAT_BECAUSE", "Post works again when the fight ends.")
end

-- The section states, one sentence each. `ready` has none: a queue that is ready
-- says so by rendering its rows and arming its button.
local STATE_TEXT = {
    ah_closed = function()
        return label("AUC_STATE_AH_CLOSED", "open the auction house to work this list.")
    end,
    bags_empty = function()
        return label("AUC_STATE_BAGS_EMPTY",
            "Nothing in your bags can be auctioned.")
    end,
    -- Said only by `/bbb auctioning` where no window opens (Core.lua): the bar says nothing
    -- over a list with no row focused.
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
        -- A whole-market scan of ours holds the game's gate (Retail and WoW Forever; every other
        -- client words the wait as it did).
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
    -- The bar's line over a focused row nothing prices. Not a section state (the
    -- section is `choose` around it), so AuctioningStateLabel never answers it.
    needs_price = function()
        return label("AUC_STATE_NEEDS_PRICE", "type a price or pick one.")
    end,
    -- The same line over a row whose reading stands over its max price (the detail line
    -- names both figures).
    asks = function()
        return label("AUC_STATE_ASKS", "type a price or pick one.")
    end,
    -- The same, where nothing was read to offer.
    needs_price_typed = function()
        return label("AUC_STATE_NEEDS_PRICE_TYPED", "type a price above.")
    end,
    -- The bar's line over a focused bag row skipped under the player's lowest price:
    -- a typed price is the way past, since no rule moves it.
    below_floor = function()
        return label("AUC_STATE_BELOW_FLOOR",
            "use your min price or type a price to post anyway.")
    end,
    -- The same on Retail and WoW Forever, naming the press where the min price is set.
    below_floor_rules = function()
        return label("AUC_STATE_BELOW_FLOOR_RULES",
            "use your min price from Posting rules, or type a price to post anyway.")
    end,
    -- The same row where the min price is the vendor's: the row says a vendor pays more
    -- and no price is offered against that, so the bar says only the way past it.
    vendor_more = function()
        return label("AUC_STATE_VENDOR_MORE", "type a price to post anyway.")
    end,
    -- The same row where the house's whole silver put the min price over the max price,
    -- so nothing the rules allow can post.
    over_max = function()
        return label("AUC_STATE_OVER_MAX", "use your min price or type a price.")
    end,
    -- Either row where the min price is the vendor's price after the cut in whole silver
    -- (AHPost.lua steps.vendorSilver), which "Use min price" takes as the player's price.
    vendor_min = function()
        return label("UI_GUIDED_AUC_VENDOR_MIN",
            "use the min price, set by the vendor price, or type a price.")
    end,
}

--- The sentence a section state renders, or nil for a token outside the closed set.
--- nil rather than the token: a panel reading `budget_spent` is a panel nobody
--- proof-read.
function UI.AuctioningStateLabel(token)
    local entry = type(token) == "string" and STATE_TEXT[token] or nil
    if not entry then return nil end
    return entry()
end

-- Pane 1's own two sentences.
local MY_STATE_TEXT = {
    ah_closed = function()
        return label("AUC_MY_AH_CLOSED",
            "Open the auction house to see your own listings.")
    end,
    reading = function()
        return label("AUC_STATE_READING", "Reading your auctions.")
    end,
}

-- Pane 1's status words, each { tone, word } and drawn as a BADGE: the state's glyph
-- beside the word, the word in the row's own text colour and only the glyph in the
-- state's hue (spec 2026-09-22 rule L2).
local OWN_STATUS_BADGE = {
    undercut = { "warn", function() return label("AUC_OWNED_UNDERCUT", "Undercut") end },
    lowest = { "ok", function() return label("AUC_OWNED_LOWEST", "Lowest") end },
    expiring = { "warn", function() return label("AUC_OWNED_EXPIRING", "Expiring") end },
    -- The cancel scan's own word and tone for the same reading (UI/CancelScan.lua).
    near = { "muted", function() return label("AUC_VERDICT_CLOSE", "Near lowest") end },
    unknown = { "muted", function() return label("AUC_OWNED_UNKNOWN", "Unchecked") end },
    -- Nothing the addon holds prices exactly this item or version.
    unpriced = { "muted", function() return label("AUC_OWNED_NO_PRICE", "No price") end },
    -- Only a price under what a vendor pays stands under it (AHCancel.lua pastVendor).
    left = { "muted", function() return label("AUC_CANCEL_SKIPPED", "Left alone") end },
    -- Undercut, with a bid on it (surface.leftOut).
    bid = { "muted", function() return label("AUC_VERDICT_HAS_BID", "Has a bid") end },
    sold = { "ok", function() return label("AUC_OWNED_SOLD", "Sold") end },
}

-- The post queue's row words: the ROW's own state as one short word under its glyph
-- (the detail line carries the whole sentence once the row is focused). Words the kit's
-- status vocabulary (UI.STATUS_IDS) also names wear its one tone ("blocked" the amber
-- warn '!', never the refusal's red 'x'); the suite pins each tone.
local ROW_BADGE = {
    ready = { "ok", function() return label("AUC_ROW_READY", "Ready") end, "ready" },
    armed_stale = { "info", function() return label("AUC_ROW_REPRICE", "Re-checking") end },
    deferred = { "muted", function() return label("AUC_ROW_QUEUED", "Queued") end, "queued" },
    -- A task-list row skipped under its task's min price waits on the market and on
    -- nothing the player can type: the vocabulary's quiet "skipped". A BAG row skipped
    -- the same way needs the player (their min price, or a price of their own), and
    -- says so in the word that means it (rowBadgeKey): "needs price", in warn.
    skipped = { "muted", function() return label("AUC_ROW_SKIPPED", "Skipped") end, "skipped" },
    blocked = { "warn", function() return label("AUC_ROW_BLOCKED", "Blocked") end, "blocked" },
    -- Posting switched off for this addon release: nothing about the row is wrong, as
    -- Shopping's rows say it (SHOP_STATUS_PAUSED).
    paused = { "muted", function() return label("AUC_ROW_PAUSED", "Paused") end },
    -- Two words a waiting row says more precisely than "queued": its search is out,
    -- or nothing prices it and it waits for the player's own figure.
    checking = { "info", function() return label("AUC_ROW_CHECKING", "Checking") end },
    -- A row nothing prices, not searched this visit and no run of searches to search it:
    -- "queued" would say the addon will get to it, and nothing will until the player prices
    -- it. Shopping's tone for the same state (SHOP_STATUS_WAITING); a word no wider than
    -- "Re-checking", so the State column takes no width from the item names.
    unpriced = { "info", function() return label("AUC_ROW_NOT_SEARCHED", "Unsearched") end },
    -- Away from the house, a row a held figure prices (rowBadgeKey): the counterpart of
    -- Unsearched, under the done mark in the quiet tone: the queued row's dash read as "no
    -- price" beside a word that says it has one.
    priced = { "muted", function() return label("AUC_ROW_PRICED", "Priced") end, "done" },
    -- At the house, a row a held figure prices that no run of searches will reach: its search
    -- goes out when the player picks it or prices them all.
    pick = { "info", function() return label("AUC_ROW_PRICE_IT", "Price it") end },
    needs_price = { "warn", function() return label("AUC_ROW_NEEDS_PRICE", "Needs price") end },
    -- A bag row whose undercut would post under what a vendor pays: the lane passes it
    -- over and nothing is asked of the player here, so the quiet "skipped" mark.
    vendor = { "muted", function() return label("AUC_ROW_VENDOR", "Vendor it") end, "skipped" },
    -- A task-list row that has listed all its task asked for: the word a settled post
    -- says, since that is what every one of its posts did.
    done = { "ok", function() return label("AH_POST_OUTCOME_CONFIRMED", "Listed") end },
}

--- The word a queue row's state renders as, or nil for a state outside the set.
function UI.AuctioningRowWord(state)
    local entry = type(state) == "string" and ROW_BADGE[state] or nil
    if not entry then return nil end
    return entry[2]()
end

-- The badge a row wears: its own state, or one of the two waiting words where the
-- row says more than "queued". A bag row skipped under the player's min price wears
-- "needs price": its way past is the player's own figure (the editor offers the min
-- price beside a typed one), which the warn tone asks for and "skipped" does not say.
-- Where that min price is the vendor's (AHPost.lua steps.vendorOver) the row says where
-- it is worth more instead: "vendor it", or the quiet "skipped" where it is better worn or
-- disenchanted (`betterKept`). `away`: the list is a preview away from the house.
-- `spent`: the visit's search budget reads 0 left, which it never does where none binds.
-- `resting`: the word a row wears but for a read of its own that is out.
local function rowBadgeKey(model, postingOff, running, away, spent, resting)
    -- A bag row whose post the game never confirmed is held, its Post greyed, until its
    -- listing turns up or the house closes (surface.releaseUnknowns): it cannot post.
    if model.source == "local" and type(UI.IsUnknownLatched) == "function"
        and UI.IsUnknownLatched(model.taskUid) and ask("AHPostRetailOrForever") == true then
        return "blocked"
    end
    -- A Ready row the page picked itself (queueRows) keeps that word while its own read is out:
    -- nothing the player did turned it, and no column widens for it.
    if model.pricing and not resting and not (model.state == "ready" and model.ownPick) then
        return "checking"
    end
    -- A task list's row shown away from the house waits for the visit, as a bag row does,
    -- and says so in the bag row's word.
    if model.state == "blocked" and model.reason == "house_closed" then return "unpriced" end
    -- A waiting row the held min buyout prices under the player's min price asks for
    -- their own figure, as its search would (AHPost.lua steps.heldUnderMin).
    if model.state == "deferred" and type(model.held) == "table" then
        if postingOff then return postingOff == "paused" and "paused" or "blocked" end
        return tonumber(model.held.vendorCopper) ~= nil and (model.betterKept and "skipped" or "vendor")
            or "needs_price"
    end
    -- `postingOff` is "paused" where the switch is the website's for this release.
    local off = postingOff == "paused" and "paused" or "blocked"
    -- A row not searched yet is "queued" only while a run of searches is under way. A row
    -- that draws a figure (queueProvider:figures) is not "unsearched", which is for a row
    -- nothing prices: away from the house it is "priced", and at the house, where no run
    -- will reach it, it says what does, or that it cannot post. Where the visit's searches
    -- are spent, or its own search was refused for them, nothing searches it until the
    -- house is reopened, and it stays "unsearched" (a visit budget binds on the Classic
    -- clients alone).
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
        -- With posting switched off a price of the player's own posts nothing either:
        -- the row says it cannot post, never asks for a price.
        if postingOff then return off end
        return "needs_price"
    end
    if model.state == "skipped" and model.source == "local" then
        if postingOff then return off end
        local skip = type(model.skip) == "table" and model.skip or nil
        return (skip ~= nil and tonumber(skip.vendorCopper) ~= nil)
            and (model.betterKept and "skipped" or "vendor") or "needs_price"
    end
    if model.state == "blocked" and model.reason == "adapter_disabled" then return off end
    if ROW_BADGE[model.state] then return model.state end
    return "deferred"
end

-- The two column heads this surface mints. Every other head reads out of the SHARED
-- catalog (`UI.ColumnLabel`), because one Qty column reads "Qty" in every section in
-- every language, and minting ids there for one table would put this file's
-- vocabulary in every other section's header.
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

--- The header a column of either pane carries, or nil for a token this build does
--- not ship.
function UI.AuctioningColumnLabel(token)
    local entry = type(token) == "string" and COLUMN_TEXT[token] or nil
    if not entry then return nil end
    return entry()
end

-- The detail line's deposit caption, hoisted so the paint hands the region a STABLE
-- resolver: a closure per paint would be one allocation on the path that repaints on
-- every owned-list update.
local function depositLabelText()
    return UI.AuctioningColumnLabel("deposit") or ""
end

-- Where this client's Long band ends (`OwnedAuctions.lua` AuctionLongBandEdgeHours):
-- 8 h on Classic Era, 12 h everywhere else. Looked up at call time.
local function longBandEdgeHours()
    local edgeHours = BBB.AuctionLongBandEdgeHours
    if type(edgeHours) ~= "function" then return 12 end
    local ok, hours = pcall(edgeHours)
    return (ok and tonumber(hours)) or 12
end

-- The client's own time-left enum, rendered as a WORD. A bare 1..4 on a money
-- screen is a number the player has to decode, and rendering the enum would also put
-- a digit on the tree that classifies as nothing. The Long and Very Long words name
-- this client's own edge rather than Retail's.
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

-- The captions this surface's own buttons carry. Both spellings are needed and
-- neither is redundant: the widget's `Refresh` resolves the (key, fallback) pair at
-- call time, and the resolver here is the shape `test_locales.lua`'s scanner reads.
local CAPTION = {
    -- The press prices EVERY row (BBB:AuctioningBuild re-reads the whole queue): its
    -- name says so, where "Check live prices" read as a check of the one item focused.
    BUILD = function() return label("AUC_CHECK_PRICES", "Price all items") end,
    CONFIRM_ITEM = function()
        return label("AUC_CONFIRM_CLIENT", "Confirm the post")
    end,
    ACCEPT_DIFF = function()
        return label("AUC_ACCEPT_DIFF", "Post the difference")
    end,
    RESET = function() return label("AUC_EDIT_RESET", "Use suggested") end,
    ACCEPT = function() return label("AUC_EDIT_ACCEPT", "Use this price") end,
    -- The same press over a row skipped under the player's min price: what it takes.
    ACCEPT_FLOOR = function() return label("AUC_EDIT_ACCEPT_FLOOR", "Use min price") end,
}

-- The counters. ICU-style format keys, never concatenated: a translator needs the
-- whole sentence to reorder it.
-- An undercut count is only ever a count of listings a check or the held prices have
-- read: with none read the head says how many are unchecked instead, and beside it while
-- some still are. The listings that are the min buyout are counted where there are any,
-- and those with no price at all in their rows' own word, after the rest. Every count
-- after the posted one stands only where it is more than none. The listings nothing compared
-- are counted in the word the rows under the head say (`long`: "Not checked yet", where the
-- status column holds it, surface.holdsNotChecked), else in the released "unchecked".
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

-- The head's counts after ready, unsearched and blocked: each the badge key (rowBadgeKey)
-- whose rows it counts, and its phrase.
TEXT.QUEUE_COUNTS = {
    { "needs_price", function(n)
        if n == 1 then
            return BBB.FormatLabel("AUC_STATUS_NEEDS_PRICE_ONE", "%d needs price", n)
        end
        return BBB.FormatLabel("AUC_STATUS_NEEDS_PRICE", "%d need price", n)
    end },
    { "vendor", function(n) return BBB.FormatLabel("AUC_STATUS_TO_VENDOR", "%d to vendor", n) end },
    { "pick", function(n) return BBB.FormatLabel("AUC_STATUS_TO_PRICE", "%d to price", n) end },
    { "deferred", function(n) return BBB.FormatLabel("AUC_STATUS_QUEUED", "%d queued", n) end },
    { "checking", function(n) return BBB.FormatLabel("AUC_STATUS_CHECKING", "%d checking", n) end },
    { "skipped", function(n) return BBB.FormatLabel("AUC_STATUS_SKIPPED", "%d skipped", n) end },
    { "done", function(n) return BBB.FormatLabel("AUC_STATUS_LISTED", "%d listed", n) end },
    { "paused", function(n) return BBB.FormatLabel("AUC_STATUS_PAUSED", "%d paused", n) end },
}

-- Every row the head lists is counted once, under the word its badge says (`tally`, by
-- badge key), so the counts sum to the rows. Ready leads, and rows not searched yet are
-- counted where any are, so a list of them never reads as "0 ready" with every row
-- accounted for nowhere; every other count of none is left out.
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

-- A count of one takes its noun's one form ("1 search left", never "1 searches
-- left"): its own key, so a translator words it for their language, and a literal
-- key at each call so the locale scan sees both.
local function budgetText(remaining)
    if remaining == 1 then
        return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT_ONE", "%d search left", remaining)
    end
    return BBB.FormatLabel("AUC_STATUS_BUDGET_LEFT", "%d searches left", remaining)
end

-- The search budget's hover, on the counter and on "Price all items": the count is the
-- visit's one budget, which every auction-house section draws on.
function TEXT.budgetTip()
    return label("AUC_BUDGET_TIP",
        "How many more items the addon may look up on this visit to the auction house,"
        .. " counted across Shopping, Auctioning and Cancel scan. Reopening the auction"
        .. " house starts a new count.")
end

function TEXT.buildTip()
    -- With the visit's searches spent, by a build or by Shopping or Cancel scan, the press
    -- still re-reads the bags and the owned list (the one release of an unknown post's
    -- latch), and the hover says that is all.
    local spent, _, remaining = ask("WorkflowSearchBudget")
    if BBB:AuctioningState() == "budget_spent" or remaining == 0 then
        return label("AUC_CHECK_PRICES_TIP_SPENT",
            "No searches are left on this visit, so this only reads your bags and your"
            .. " auctions again. Close and reopen the auction house to price the list.")
    end
    -- Where no visit budget binds there is no search of the visit's to spend.
    if type(spent) == "number" and remaining == nil then
        return BBB.FormatLabel("AUC_CHECK_PRICES_TIP_PLAIN",
            "Checks up to %d of the items not checked in the last few minutes.",
            math.max(0, math.floor(tonumber(BBB.AH_QUEUE_BUILD_MAX_ITEMS) or 40)))
    end
    return label("AUC_CHECK_PRICES_TIP",
        "Looks up every item in this list once, each using one of this visit's searches.")
end

-- The dock's column shows the budget only once it runs low: under this many left.
UI.AUCTIONING_BUDGET_LOW = 15

-- What an away-from-the-house preview lists.
local function itemsText(items)
    if items == 1 then return BBB.FormatLabel("AUC_STATUS_ITEMS_ONE", "%d item", items) end
    return BBB.FormatLabel("AUC_STATUS_ITEMS", "%d items", items)
end

-- Two counters on one meta line, joined by the separator every meta line here uses.
-- The halves are whole sentences a translator reorders on their own; the join is
-- punctuation.
local function metaText(first, second)
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", first, second)
end

local function durationText(hours)
    return BBB.FormatLabel("AUC_DURATION_HOURS", "%d h", hours)
end

-- The seconds until an age of `seconds` reads differently, a second past the turn so
-- the repaint lands on the new words: "just now" turns at the minute; the one-unit form
-- (BBB.AgeAgoText) at the next whole minute under an hour, hour under a day, day past
-- it; the two-unit still form (`two`, "3 h 12 m") at the next minute under a day and
-- the next hour past it.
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

-- ONE SPELLING OF AN AGE on this surface, `BBB.AgeAgoText` ("just now", "3 m ago").
-- A price source's age sentence (`BBB:PriceAgeText`) in its STILL form (a list cell is
-- painted, not counted up), or the stated unknown: silence would read as "current". The
-- second answer is the seconds until the words move (ageStep), so a shown list repaints
-- them then (armAgeTick), nil where they do not move. With `wide` (surface.wideAges) each
-- age producer here answers its words at the widest age it can say instead, for a layout
-- decision, and no tick. `bare`: the sentence without its verb ("59 m ago"), for a line that
-- names its source before it.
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

-- A live reading's age, and the seconds until its words move (ageStep). A reading is
-- kept for the visit (AHPost.lua), so "just now" has to be able to become "1 m ago"
-- rather than freeze, on the second it should.
local function ageWords(seconds, wide)
    local n = math.floor(tonumber(seconds) or 0)
    if n < 0 then n = 0 end
    local text = BBB.AgeAgoText(n)
    if type(text) ~= "string" then return label("AUC_SOURCE_AGE_UNKNOWN", "age unknown"), nil end
    if wide ~= nil then return wide.ago, nil end
    return text, ageStep(n, false)
end

-- An instant on the server clock, as the same words: the last post the player made.
-- The stated unknown where the instant cannot be read.
local function sinceWords(at, wide)
    local now = ask("ServerNow")
    at = tonumber(at)
    if type(now) ~= "number" or at == nil or at ~= at or at <= 0 or at > now then
        return label("AUC_SOURCE_AGE_UNKNOWN", "age unknown"), nil
    end
    return ageWords(now - at, wide)
end

-- The focused row's provenance as one line: the legend entry's source in the player's
-- words and its reading's age (`BBB:SourceAttributionText`). A custom source passes as
-- typed, through sanitizing setters. Nothing where the map does not answer: a raw
-- token is never shown.
local function sourceLine(name, asOf, wide)
    local ok, text = pcall(BBB.SourceAttributionText, BBB, name, asOf)
    if ok and type(text) == "string" and text ~= "" then
        if wide ~= nil then return wide.source(name, asOf, text) end
        return text
    end
    return nil
end

-- A bags row under its min price that the player can still price (it wears Needs price):
-- the figure that fell under the min price, what it is ("buyout", the min buyout a delivery
-- holds before any search; "live", the lowest listing a search read) and the quote or the
-- reading it came from. Nil for any other row, a row a vendor pays more for or whose min
-- price stands over its max, and on the Classic clients, which keep their dashes.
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

-- The figure a row shows and the line naming its source and age: LIVE first, then the
-- ESTIMATE (re-read through the quote at every call), then nothing; a plan's own figure
-- names its legend entry. The second answer is the seconds until the words move
-- (ageStep), or nil; the third the line's SHORTER form (the source with a bare age on
-- Retail and WoW Forever, the estimate's own age sentence elsewhere) for a cell too narrow
-- for the line (queueProvider:bind); the fifth, where a row has one, a shorter form still.
-- `wide`: every age at its widest (quoteAge).
local function figureSource(model, wide)
    if type(model) ~= "table" then return nil end
    -- A row under the player's min price never shows the estimate it carries (a price no
    -- press posts), so its line says why. Its focused line names the reading's lowest
    -- listing and that reading's age where the lane says it (rowStateText), so the age
    -- moves as a live one does.
    local under, silver, step = false, false, nil
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        local skip = type(model.skip) == "table" and model.skip or nil
        if skip ~= nil and tonumber(skip.ageSeconds) ~= nil then
            step = select(2, ageWords(skip.ageSeconds))
        end
        -- The lane names a max price only where the house's grain put the min price
        -- over it.
        if skip ~= nil and tonumber(skip.maxCopper) ~= nil then
            return label("AUC_SOURCE_OVER_MAX", "min price over your max"), step
        end
        if skip ~= nil and tonumber(skip.vendorCopper) ~= nil then
            return TEXT.vendorMore(skip.lowestCopper, skip.vendorCopper), step
        end
        under, silver = true, skip ~= nil and skip.vendorSilver and true or false
    elseif model.state == "deferred" and type(model.held) == "table" then
        step = select(2, quoteAge(model.held.quote))
        if tonumber(model.held.vendorCopper) ~= nil then
            return TEXT.vendorMore(model.held.lowestCopper, model.held.vendorCopper), step
        end
        under, silver = true, model.held.vendorSilver and true or false
    end
    if under then
        local why = silver and TEXT.belowVendorSilver()
            or label("AUC_SOURCE_BELOW_FLOOR", "under your min price")
        -- Where the row shows the figure that fell under (underFloorFigure), the line names
        -- that figure's source and age before why, and its shorter form keeps the source.
        local figure, kind, from = underFloorFigure(model)
        if figure == nil then return why, step end
        local short = why
        if not silver then
            short = kind == "buyout"
                and label("AUC_SOURCE_BUYOUT_UNDER_MIN", "min buyout under your min price")
                or label("AUC_SOURCE_LIVE_UNDER_MIN", "lowest listing under your min price")
        end
        -- The fifth answer, why alone, is the form a cell narrower than that falls to.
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
        -- A live reading's age rides fourth: only a task-list row's cell says it alone.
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
                    -- The player's own listing, which readies nothing (AHPost.lua
                    -- steps.ownEstimate): named as theirs, so a row Queued over it says why.
                    if estimate.own then
                        return BBB.FormatLabel("AUC_SOURCE_LIVE_OWN", "your listing · %s", when)
                    end
                    -- The min buyout LESS the undercut, which is what the figure is.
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
            -- The shorter form a narrow cell falls to keeps the source and drops the verb
            -- ("min buyout · 59 m ago"): the age alone named no source. The age alone stays
            -- the last resort, and a task list's mark still rides beside it (Retail and WoW
            -- Forever; the Classic lists keep the age alone).
            if ask("AHPostRetailOrForever") == true then
                return said(age), tick, said((quoteAge(estimate.quote, figure, wide, true))),
                    age, age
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
                -- An unreadable instant still says its line; it is re-read each minute.
                return line, select(2, sinceWords(asOf)) or 60
            end
        end
        return nil
    end
    if model.state == "deferred" and model.reason == "needs_price" then
        -- A row asking over its max price says why; its focused line names the figures.
        if type(model.asks) == "table" and model.fixedCopper == nil then
            return label("AUC_SOURCE_ASKS", "over your max price"), nil
        end
        return label("AUC_EDIT_PRICE_HINT", "type a price"), nil
    end
    -- A row with no figure yet says so in the lane's own words, so an empty cell is
    -- never the player's only clue that the row has not been priced.
    if model.state == "deferred" and model.reason == "not_priced" then
        return ask("AHPostDeferText", "not_priced"), nil
    end
    return nil
end

-- The line naming a row's figure source and age, recomputed from the row rather than
-- read off a painted cell.
BBB._seams.AuctioningSourceText = function(model)
    return (figureSource(model))
end

-- ── The blank resolver ──────────────────────────────────────────────────────
--
-- Hoisted once. A closure per cleared region would be an allocation on the path a
-- state change runs over every region on the surface.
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

-- Whether the player is typing in a stepper's box: a paint then leaves its figure
-- alone, and the box commits what was typed when it lets go (UI.Stepper).
local function stepperFocused(stepper)
    local box = type(stepper) == "table" and stepper.box or nil
    if type(box) ~= "table" then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused and true or false
end

-- ── Module state ────────────────────────────────────────────────────────────
--
-- One selection for the whole session, shared by both mounts (rule 6). Nothing here
-- is written to SavedVariables: a queue is a reading of one visit.
local selected = nil
local views = {}

-- The surface's later additions — module state and the helpers that read it — as
-- fields of one table rather than main-chunk locals (the chunk sits near Lua's
-- 200-local limit). `lastPosted` is the record a confirmed post leaves on the bar
-- (`lastPostedText`), `lastContext` the item the bar last described.
local surface = { lastPosted = nil, lastContext = nil, sweepWatch = {}, holdRecords = {} }

-- ONE SPELLING OF MONEY IN A SENTENCE: the bar's own (coin icons, the lower coins
-- padded), so a figure on the detail line reads as the one beside the press. Only the
-- price box and its echo keep what the player typed. nil for an amount with no spelling.
function surface.coins(copper)
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if not ok or type(text) ~= "string" then return nil end
    if type(UI.CompactMoney) == "function" then
        -- The coins at the small face's own size: a sentence line, never a number cell.
        local theme = UI.Theme
        local fine, face = pcall(function() return theme.font("small") end)
        local size = fine and type(face) == "table" and tonumber(face.size) or nil
        text = UI.CompactMoney(text, size, nil, surface.tightMoney) or text
    end
    return text
end

-- The min price of a bags row the list says is under it (figureSource), for the row's hover;
-- nil for any other row, one whose words name the vendor's price, and on the Classic clients.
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

-- The money form pane 2 draws in: its queue list and the bar under it take the compact
-- form where either needs it, each held to that form (UI.PaneMoneyTight); the bar's own
-- where the kit cannot hold them; nil where neither can say.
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

-- ONE PANE SPELLS MONEY ONE WAY: the sentences (surface.coins) and the figures this file
-- draws outside a list take the form the pane's list and bar draw (surface.paneTight),
-- and the spaced form where neither says otherwise, as a list or a bar spaces whatever
-- still fits. Per paint.
function surface.fitMoney(view)
    local tight = surface.paneTight(view) == true
    local spelled = surface.tightMoney
    surface.tightMoney = tight
    -- A sentence the bar already says was spelled in the form that stood when it was
    -- written (a press writes one inside its click): it is spelled again in this one.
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

-- ONE PRESS HEIGHT PER MOUNT: the window's own presses and fields stand at the action
-- bar's (the theme's large control), a dock's at the medium one its tabs wear.
function surface.pressHeight(kind)
    if kind == "window" then return themeRow("bar", 24) end
    return themeRow("header", 22)
end

-- One line of the focused row's editor: a field and the gap under it. The window's own
-- shape takes its taller field; a mount told a dock's shape keeps the dock's line.
function surface.editorLine(view)
    if type(view) == "table" and view.kind == "window" and view.mode == nil then
        return themeRow("bar", 24) + themeSpace("sm", 4)
    end
    return UI.AUCTIONING_EDITOR_LINE
end

-- A deposit as the game's own sell frame shows it: rounded up to whole silver on a
-- house that takes no copper (AuctionHouseSellFrameMixin:UpdateDeposit). Display only;
-- the funds check and the ledger keep the client's own figure.
function surface.shownDeposit(copper)
    copper = tonumber(copper)
    if copper == nil then return nil end
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 then copper = math.ceil(copper / grain) * grain end
    return copper
end

-- THE OUTCOMES, per task. A press that ended — listed, refused, unknown — keeps
-- saying so on the bar until the player moves the focus, and the row it ended on is
-- not re-armed under it: the lane spends the row's arm on the post it made
-- (`needs_focus`), so a press re-armed there would be a press that can only stand
-- down. A fresh focus is the player asking for the row again.
local spent = {}
local lastSettle = nil

-- The lane's own sentence for an edit it refused (`{ taskUid, sentence }`), said on
-- the focused row's detail line until the player edits again or moves the focus.
local editNote = nil

-- True while a paint is writing the editor's controls, so the values it sets are
-- never read back as the player's edits.
local painting = false

-- Defined with the editor, below; the selection's movers call it first.
local releaseEditorFocus

-- Whether the posting rules have taken the list's place (AuctioningToggleRules).
local rulesOpen = false

-- Whether the player unfolded pane 1 over a bag row's editor in the dock's column
-- (relayout folds it there by default). Theirs for the session.
local myExpanded = false

-- The one post attempt a press is waiting on the game for, the unknown the press's
-- own deadline settled before the lane's window closed, and the lane's warning a
-- refused post came back with, by task.
local postWatch = nil
local reconcile = nil
local warnings = {}

-- What the bar is SHOWING for a post the client holds for its second press —
-- `{ taskUid, quantity, unitCopper }`, written by the paint that shows it — so the
-- press hands back the figures the player was looking at, and the lane confirms
-- those and no others.
local shownHeld = nil

-- THE VISIT, LATCHED HERE: neither published predicate is right on every client
-- (`BBB:AHVisitOpen()` falls through to a Blizzard frame that can report shown before
-- any visit; `BBB:IsAuctionHouseOpen()` answers nil all session wherever the scanner is
-- not wired). So this file takes BOTH edges on its own frame, as UI/Shopping.lua takes
-- its close edge, and both panes read the one latch.
local visitOpen = false

-- The latch, for a watch that outlives the paint that armed it (UI.SweepHold.watch).
function surface.visitOpen() return visitOpen end

-- The item ids the two lists are showing right now, so an item-info event for an
-- item nobody here displays costs nothing. Refilled in place, never rebuilt.
local displayedItems = {}

-- Registers the data events while a visit is open and a mount exists, and drops them
-- otherwise (defined with the listener, at the foot of the file).
local syncDataEvents = nil

-- The ages' own repaint (defined with the queue's provider, whose rows it reads).
local armAgeTick

-- ── The plan's post tasks, memoized per PLAN rather than per call ───────────
--
-- The scope filter is the one the choke asks before AHPost builds a row, so the pane
-- shows exactly the rows the queue builds.
local postTasks, notePlanSequence = Surface.planTasks("post")

-- ── The two lane reads ──────────────────────────────────────────────────────

-- The queue's row models, as the lane hands them out, the page's own pick marked as that. A
-- fresh list per call, so a caller that sorts what it is given cannot reorder the surface.
local function queueRows()
    local rows = ask("AHPostQueue")
    if type(rows) ~= "table" then return {} end
    for _, model in ipairs(rows) do
        if model.taskUid == surface.ownPick then model.ownPick = true end
    end
    return rows
end

-- The queue's counts off the lane's own tally (`BBB:AHPostQueueState()`), never the row
-- models (each re-reads its estimate through the quote). A failed read answers an empty
-- tally with `unread` set, so "nothing here" means the lane said so.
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

-- The verdicts the CURRENT cancel-scan run reached, keyed by the owned-list index the
-- sweep resolved; empty with no run behind them, so pane 1's status column stays
-- attributed. Each carries the listing read at that index; the verdicts are also keyed
-- by that listing's four figures joined with ":" (`false` where two alike listings
-- reached different verdicts), for a listing the owned list has moved since.
local function scanVerdicts()
    local out = {}
    local queue = ask("AHCancelQueue")
    if type(queue) ~= "table" then return out end
    -- An undercut verdict reached under another bait setting is not this setting's: the
    -- listing reads as one no check has read (AHCancel.lua readingStale stops its press).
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
    -- What the check found and its own list holds back until it ends: the tab's number counts by
    -- that record (Undercuts.lua), and so does this list.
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

-- The classes whose Retail rows blend every version of an item, so no figure describes
-- the one listed: ScanStore.lua ownScanPriceable's rule (with the Pet Cage), which
-- ScanSeal.lua closes to this file; the suite holds the two equal.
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

-- A WoW Forever listing's item key suffix where its link names no version: the bonus id
-- the key's suffix maps to for that item, or false for a suffix no shipped entry maps.
function surface.keyVariant(row)
    local suffix = tonumber(row.itemSuffix)
    if suffix == nil or suffix <= 0 then return nil end
    return ask("ItemSuffixBonus", row.itemId, suffix) or false
end

-- Whether the client calls an item a commodity, remembered once it has said either way.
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

-- The price key a listing is judged under, as `key, itemId, variant`, or nil where no
-- held figure describes exactly the item listed: a plain link reads the item's row, a
-- WoW Forever version only its own exact row, named by the link or else by the item key's
-- suffix, and a commodity's listing, which the house gives no link, the item's row.
-- `variant` false is a version no held row can describe.
function surface.heldKey(row, version)
    local containers, link, itemId = BBB.Containers, row.link, row.itemId
    if type(link) ~= "string" then
        -- The modern house gives a commodity's listing no link: its id is all it is.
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
    -- A WoW Forever item that rolls versions, linked with none: no row describes it.
    if forever and ask("ItemVersionKind", itemId) == "versions" then return nil end
    return itemId, itemId, nil
end

-- The source and age of a held quote's peer-free min buyout, in the still form (`bare` leaves
-- the word "updated" out), or nil.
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

-- The post lane's own whole reading of the house for one item or version where it is the
-- newest evidence a listing's word can rest on: no older than the held figure (`heldAt`,
-- whether or not a word still stands on that figure: one a later post stood down is still
-- newer evidence than a reading before it), and inside the held word's own age bound.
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

-- How far past the client's clock a reading's instant may stand before it reads as no
-- reading: the two are both ServerNow's, a second or two apart at most.
surface.READING_LEAD = 60

-- A listing's word against a reading that leaves the player's own listings out:
-- PriceQuoteHeldVerdict's three, by its own comparisons. No competing listing is Lowest.
function surface.liveWord(unitCopper, lowestCopper, margin)
    local unit, lowest = tonumber(unitCopper), tonumber(lowestCopper)
    if unit == nil or unit <= 0 then return nil end
    if lowest == nil then return "lowest" end
    if lowest + (tonumber(margin) or 0) < unit then return "undercut" end
    if lowest < unit then return "near" end
    return "lowest"
end

-- Whether the bait rule in force could pass `quote`'s held figure under a listing at `unit`
-- (BaitListing.lua): asked of a unit at the figure under ten times as many at the lower of
-- the listing's own price and the item's market value, where the depth stands. One figure
-- cannot tell such a bait from a fall; the cancel scan reads the ladder and may pass it.
function surface.heldMayBeBait(figure, unit, quote)
    figure, unit = tonumber(figure), tonumber(unit)
    local market = type(quote) == "table" and tonumber(quote.market) or nil
    local wall = (market ~= nil and unit ~= nil and market < unit) and market or unit
    if figure == nil or wall == nil or figure >= wall then return false end
    local ratio = tonumber(BBB.BAIT_WALL_RATIO) or 10
    -- A version's own row counts pieces of gear, one to a listing: fewer than a run and ten
    -- times it over is no bait.
    local listed = type(quote) == "table" and quote.variantExact == true
        and tonumber(quote.auctions) or nil
    if listed ~= nil and listed < ratio + 1 then return false end
    return type(ask("BaitOfLevels", { { unit = figure, units = 1 },
        { unit = wall, units = ratio } })) == "table"
end

-- Whether `figure` brings less than a vendor pays for `row`'s item: our own Post never follows
-- it, and the check judges such a listing by the next seller (AHCancel.lua pastVendor), which one
-- held figure cannot name.
function surface.underVendor(figure, row)
    local pays = ask("VendorSellValue", row.itemId, row.link)
    local floor = pays ~= nil and tonumber(ask("AHPostVendorFloor", pays)) or nil
    return floor ~= nil and tonumber(figure) ~= nil and figure < floor
end

-- What the held prices say of each listing of this owned read, keyed by the read's own row:
-- `{ verdict, lowestCopper, quote, at }`, the verdict `undercut` (any cheaper figure, as
-- the local cancel scan reads one here: AHCancel.lua localThreshold, unless the bait rule
-- could pass it under that listing: surface.heldMayBeBait, or it is under what a vendor pays:
-- surface.underVendor) or `lowest`; `stale`
-- (a figure too old to judge by); `own` (a listing dearer than the player's own cheapest,
-- which the figure may be); or `none` (nothing priced for exactly that item or version). A
-- version is judged against the player's cheapest listing of that version, sold ones
-- included, since the delivered min buyout counts their own listings too; and not by that
-- figure where this character posted or cancelled that version since it was read. Where the
-- post lane read the house whole for the item no earlier than the figure
-- (surface.liveReading), each listing is judged by that reading instead, `{ verdict,
-- lowestCopper, at, live }`: its lowest leaves the player's own listings out, so each stands
-- against it alone. Nothing is judged where PriceQuoteHeldVerdict judges nothing, a WoW
-- Forever goblin house.
function surface.heldVerdicts(rows)
    local out = {}
    local version = ask("GetGameVersion")
    if version ~= "retail" and version ~= "forever" then return out end
    if version == "forever" and type(BBB.IsNeutralAuctionHouse) == "function" then
        local okHouse, neutral = pcall(BBB.IsNeutralAuctionHouse, BBB)
        if not okHouse or neutral == true then return out end
    end
    local groups, lowest = {}, {}
    for _, row in ipairs(rows) do
        local unit = tonumber(row.unitCopper)
        if unit and unit > 0 and row.itemId ~= nil then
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
        -- AHPostLastPostedAt and the figure's stamp are both ServerNow's seconds.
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

-- An undercut listing Cancel next leaves out (Undercuts.lua UndercutCounts) is called what
-- Undercuts calls it, one the player left alone or one with a bid, so this list's count is its
-- tab's. nil for one it takes, and off Retail and WoW Forever.
function surface.leftOut(row)
    if type(BBB.UndercutCounts) ~= "function" then return nil end
    if BBB:UndercutCounts({ auctionId = row.auctionId, bid = (tonumber(row.bidCopper) or 0) > 0,
        verdict = "propose" }) then
        return nil
    end
    return ask("UndercutSkipped", row.auctionId) == true and "left" or "bid"
end

--- The held prices' verdicts of `rows` (surface.heldVerdicts), and the words for the source and
--- age of the quote behind one ("25 m ago"), for Undercuts.lua and MyAuctionsView.lua.
function BBB:HeldAuctionVerdicts(rows)
    return surface.heldVerdicts(rows), function(quote) return surface.heldAge(quote, true) end
end

--- The status word one of the player's own listings carries, and whether a check this
--- visit compared it with the market (the head's unchecked count). `undercut`, `lowest`
--- and `near` come from the current cancel-scan run's `undercut` rule alone, the one rule
--- that reads the market; `expiring` from the `expiring` rule's proposal or the
--- listing's own time-left band; `unknown` for one nothing compared. A listing only
--- `all`, `below_min` or `expiring` read keeps its own time-left word and is unchecked:
--- those rules never look at the market, so they say nothing about an undercut. Then when the
--- market was read, and whether that rule judged the listing at all, one it could not read
--- included.
local function ownStatus(row, verdicts)
    -- A sale the client has not mailed yet: money on its way, never a listing to
    -- check, undercut or let expire.
    if tonumber(row.saleStatus) == 1 then return "sold", true end
    local scanned
    if row.auctionId ~= nil and verdicts.byAuction ~= nil then
        -- The modern house names each auction: a verdict is its own listing's, never a
        -- sibling's alike in every figure (two versions of an item at one price).
        scanned = verdicts.byAuction[row.auctionId]
    else
        scanned = verdicts[row.index]
        -- The verdict is joined by what the listing IS: the one at this index while it is
        -- still that listing, else the one reached for a listing alike in all four figures
        -- (an expired listing moves every later one up a place).
        if scanned == nil or scanned.itemId ~= row.itemId or scanned.count ~= row.count
            or scanned.unitCopper ~= row.unitCopper
            or scanned.timeLeftBand ~= row.timeLeftBand then
            scanned = verdicts[table.concat({ tostring(row.itemId), tostring(row.count),
                tostring(row.unitCopper), tostring(row.timeLeftBand) }, ":")] or nil
        end
    end
    local verdict = scanned and scanned.verdict or nil
    -- `top_listed` and `within_threshold` are the `undercut` rule's alone.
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

-- ONE ORDER OF THE LISTINGS FOR THE VISIT (Retail and WoW Forever; decision 70, G2). The house
-- lists sales first, which pushed live listings out of view. The visit's first read puts what
-- is still up before what sold, each in the house's order; after that a listing keeps its
-- place, one that sells included, and one posted later joins the end of those first read as
-- up. A listing with no auction id leaves the house's order.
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

-- The player's own listings, as a table of fresh row models over the live owned
-- read, in the visit's one order (surface.orderMine).
function BBB:MyAuctionRowModels()
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or type(snapshot.rows) ~= "table" then return {} end
    local verdicts = scanVerdicts()
    local out, held = {}, nil
    for index, row in ipairs(snapshot.rows) do
        local status, checked, checkedAt, judged = ownStatus(row, verdicts)
        -- A listing no check has read is judged by what the held prices show; the check's
        -- verdict always stands in its place, that it could not be read included, and an
        -- expiring listing keeps its word but for one Cancel next would take.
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
            -- The house's own name for the listing, which the visit's order keeps it by.
            auctionId = row.auctionId,
            itemId = row.itemId,
            -- The listing's own link, which names its version, and its item key's suffix,
            -- which names it where the link does not.
            link = type(row.link) == "string" and row.link or nil,
            itemSuffix = row.itemSuffix,
            count = row.count,
            timeLeftBand = row.timeLeftBand,
            endsAt = row.endsAt,
            -- The player's own per-unit price. Their own money, which CONTEXT §2
            -- item 4 carves out by name — and the one money figure pane 1 renders.
            ownUnitCopper = row.unitCopper,
            status = status,
            -- Whether a check this visit compared the listing with the market (the
            -- head's unchecked count).
            checked = checked == true,
            -- When the check's market reading was taken, in ServerNow's seconds: its age
            -- stands beside a checked Lowest as a held one's does (Retail and WoW Forever).
            checkedAt = checked == true and surface.filterOffered() and checkedAt or nil,
            -- What the held prices said of it with no check (surface.heldVerdicts): display
            -- only, read by no press.
            held = heldFor,
        }
    end
    return surface.orderMine(snapshot, out)
end

--- Pane 1's own state: the auction house being open and this visit's read having
--- answered, and nothing else. Rows of this visit's read are shown while a fresher one
--- is coming; an empty read says "nothing posted" only once it is whole and nothing
--- newer is on its way (AHCancel.lua AHOwnedSnapshot's `current`, `pending` and `soldUnread`).
function BBB:MyAuctionsState()
    if not visitOpen then return "ah_closed" end
    local snapshot = ask("AHOwnedSnapshot")
    if type(snapshot) ~= "table" or snapshot.current == false then return "reading" end
    if type(snapshot.rows) == "table" and #snapshot.rows > 0 then return "ready" end
    if snapshot.truncated or snapshot.incomplete or snapshot.pending or snapshot.soldUnread then
        return "reading"
    end
    return "ready"
end

-- ── The section state ladder (rule 3) ───────────────────────────────────────

--- Which of the closed set pane 2 is in right now.
function BBB:AuctioningState()
    local state = queueState()
    local rows = tonumber(state.rows) or 0
    -- NOTHING TO SHOW is said first, whatever else holds: a plan whose tasks all
    -- belong elsewhere and bags with nothing to sell are the two rowless states.
    local noRows = rows == 0 and not state.unread
    if noRows then
        local all, scoped = postTasks()
        if #all > 0 and #scoped == 0 then return "wrong_scope" end
        if not visitOpen then return "bags_empty" end
    end
    -- Away from the house the list is a PREVIEW of the bags: every row renders, with
    -- its estimate, and nothing arms.
    if not visitOpen then return "ah_closed" end
    -- THE PACER ONLY SPEAKS FOR A SECTION WITH WORK: the client's query gate shuts for
    -- every query's round trip (this tab's own owned read included), so a section with
    -- no search waiting asks the readiness ladder WITHOUT the pacer and neither reports
    -- the gate nor waits on it. Every other refusal still outranks it.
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
    -- The lane's tally counts a row Ready off the price quote as the waiting row it is:
    -- it posts only after its own live search.
    if (tonumber(state.ready) or 0) > 0 then return "ready" end
    if (tonumber(state.deferred) or 0) > 0 then
        if state.reason == "budget_spent" then return "budget_spent" end
        if state.reason == "scan_running" then return "sweep_in_flight" end
        -- Rows waiting for a reading nobody has asked for yet: the list is the
        -- player's to pick from, which is a sentence about what to do rather than one
        -- about a search in progress.
        if (tonumber(state.pricing) or 0) > 0 then return "building" end
        return "choose"
    end
    -- Rows, and not one armable: they still RENDER with their own reasons.
    return "blocked"
end

-- ── The refresh economy (spec 2026-09-22 D11) ───────────────────────────────
--
-- An event asks for ONE repaint on the next frame however many arrive; a hidden mount
-- is marked dirty rather than painted; an item's data repaints only for an item on
-- screen. A press, a selection and the harness repaint at once
-- (`BBB:AuctioningRefresh()`).
local scheduleRefresh, refreshNow = Surface.refreshScheduler(function()
    return BBB:AuctioningRefresh()
end)

-- The price window's end (UI.ArmPriceRetraction): the lane re-derives every bag row
-- over the sources as they stand now (AHPost.lua `settleRow`) and the list repaints.
local function retractNow()
    ask("AHPostMarkDirty")
    return refreshNow()
end

-- ── The presses that change state ───────────────────────────────────────────

-- The presses a new focus stands down: an ended press stops describing a row the
-- player has left, and a press armed for the old row stops holding its task. Never
-- one in flight — its observation window is what turns the attempt into an outcome.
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

-- Focus a row. `fromList`: the list announced it, so the highlight is already there;
-- any other caller has its focus drawn and scrolled into view. This is the move alone:
-- `focusRow` repaints after it, and advanceAfterPost runs it inside a repaint. `reread`
-- searches the row again whatever its reading's age (the advance after a post); `picked`
-- marks the player's own pick (AHPost.lua `steps.readSkipped`).
local function moveFocus(taskUid, fromList, reread, picked)
    if taskUid ~= selected then
        -- What the player typed goes to the row they typed it for, before the
        -- selection moves (commitTerms).
        releaseEditorFocus()
        standDownPresses()
    end
    selected = taskUid
    if taskUid ~= nil then
        -- A fresh focus is the player asking for this row again: whatever ended on it
        -- is history, and the lane's own focus re-prices it and gives its arm back.
        spent[taskUid] = nil
        warnings[taskUid] = nil
        editNote = nil
        if lastSettle ~= nil and lastSettle.taskUid == taskUid then lastSettle = nil end
        -- Away from the house there is nothing to search: the row is selected, and its
        -- editor opens over the estimate.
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

-- `handedOn` marks the one focus that is not the player's pick: the bar's own "Search
-- again", which keeps the hand-on its click left (surface.noteHandOn).
local function focusRow(taskUid, fromList, handedOn)
    if taskUid ~= nil and type(taskUid) ~= "string" then return false end
    -- The player's own pick: the last post's record has been read. The advance after
    -- a post moves the focus without it (advanceAfterPost), and the record stays.
    surface.lastPosted, surface.notPosted = nil, nil
    -- The player's own pick is a press they chose to see armed: whatever a click on
    -- the bar handed on before it no longer waits for a dwell, and the page picks none.
    if not handedOn then
        -- Over the row the page picked, its press is armed afresh as theirs; picked over it,
        -- another row says the page's, where it still stands in the list, is not the one they want.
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
    -- What this pick's own repaint arms is the press the player chose to see armed.
    surface.picked = not handedOn and taskUid or nil
    BBB:AuctioningRefresh()
    surface.picked = nil
    -- On Retail and WoW Forever a pick whose own repaint arms no press (its row searched
    -- first or waiting to be priced, or the game's message gate shut) arms later, under
    -- wherever the pointer is then, so that press waits out the dwell too. A row that
    -- waits for the player's own price arms on what they type in front of them.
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

-- THE NEXT POST, FOCUSED FOR THE PLAYER: after a confirmed post the focus moves to the
-- SAME row while it has a stack left, else the next row down: on Retail and WoW Forever one
-- that can be posted or that asks for the player's price (surface.nextInRun), elsewhere the
-- next one priced or being priced (never one needing the player's price, blocked or skipped),
-- wrapping. UI
-- GUIDANCE only: the move searches and re-arms the Post press over the new row, and the
-- player's next click posts. It runs on the repaint the post's settle asked for, never a
-- timer, and a row the player picked meanwhile keeps their pick.
local advanceFrom = nil

-- THE ROW THE PAGE ITSELF PICKED (Retail and WoW Forever: surface.pickFirst, the advance after
-- a post, the row after a Hide), by its uid; the player's own pick, a term they set and a press
-- of theirs take it away. `ownFirst`: it was the visit's or a price check's first pick, made
-- before anything was posted from it. `openPick`: the visit's first pick is still owed.
surface.ownPick, surface.ownFirst, surface.openPick = nil, nil, nil

-- The page picks `uid` by itself (nil for none), as its first pick or not. Hide over another
-- row acts only once it has stood there (surface.hideRow): the click may be for the row before.
function surface.setOwnPick(uid, first)
    local now = frameNow()
    if uid ~= selected then
        surface.hideHeld = (uid ~= nil and now ~= nil) and { uid = uid, at = now } or nil
    end
    surface.ownPick, surface.ownFirst = uid, first
end

-- Whether a press's context (or a row) is over the page's first pick, which the player has not
-- touched yet.
function surface.unasked(of)
    return surface.ownFirst == true and surface.ownPick ~= nil and surface.ownPick == of.taskUid
end

-- The player's own press over the row the page picked makes it theirs.
function surface.takeOver(uid)
    if surface.ownPick == uid then surface.ownPick = nil end
end

-- What the page never stops on by itself, by the word the row's badge says (rowBadgeKey):
-- nothing here posts it as it stands. A row that asks for the player's price is no such row.
surface.RUN_PASSES = { vendor = true, blocked = true, done = true, skipped = true, paused = true }

function surface.runPasses(model)
    return surface.RUN_PASSES[rowBadgeKey(model, surface.postingOff, surface.queueRunning,
        surface.away, surface.searchesSpent)] == true
end

-- What the page never picks by itself, though a click does: a row it passes, one of its own picks
-- the player left for another (`leftPicks`, this visit's), an item the player keeps (Bag space's
-- Keep), a tool the bag ring leaves out, and an item whose name the game has not loaded, which no
-- search could read (AHPost.lua rowGates).
surface.leftPicks = {}

function surface.neverPicks(model)
    return surface.runPasses(model) or surface.leftPicks[model.taskUid] == true
        or ask("VendorSellKeptKnown", model.itemId) == true
        or ask("BagHighlightIsTool", model.itemId) == true
        or ask("AHSearchItemName", model.itemId) == nil
end

-- The next row the page picks by itself, from the place `from` down, then up from above it:
-- none the filter hides, none it never picks (surface.neverPicks), and never `uid`. Answers its
-- uid and its place, or nil.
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

-- What the visit's posts came to since the bar last summed them up (surface.runText): how many
-- rows listed, and the sums of what they listed, their totals and their deposits, each nil once
-- one post's figure was never read. `runOver`: the page let go of the list with nothing left to
-- post, which the last post's own answer may still follow; the next pick, theirs or the page's,
-- starts afresh.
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

-- Whether another row's reading is past the press's window, so the advance onto it reads
-- it again (Retail and WoW Forever, the one place the flag is read): a reading inside the
-- window stands.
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

-- Where the focused row stood when its post was pressed (mirrorSelection): its place in the
-- lane's order and what the bags held of it. Retail and WoW Forever advance from it.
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
        -- The post's watch has closed: the bags are read again, so a row whose units all
        -- went while it was watched leaves the list now.
        ask("AHPostMarkDirty")
        rows = queueRows()
        at = nil
        for index, model in ipairs(rows) do
            if model.taskUid == uid then at = index break end
        end
    end
    local current = at and rows[at] or nil
    -- Whether the row will leave the list once the bags catch up with the post.
    local leaving = false
    -- The same row, where what is left of it still makes its next press: a bag row's
    -- free count, or a plan row's own share of the bags, against what that press lists
    -- (a task's last stack is the part it still owes).
    if current ~= nil and postable(current) then
        local left = tonumber(current.bagShare) or 0
        local press = tonumber(current.pressQty)
        if press == nil or press < 1 then press = tonumber(current.stackSize) or math.huge end
        -- Bags the game has not updated yet still count what was just listed.
        if seat ~= nil and tonumber(seat.have) ~= nil and left >= seat.have then
            local posted = surface.lastPosted
            local listed = type(posted) == "table" and posted.taskUid == uid
                and tonumber(posted.quantity) or press
            left = left - listed
            leaving = left <= 0
        end
        if left >= press then
            -- Read again: the house now holds the listing just posted.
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
            -- Never onto a row the player's filter hides: a press there is a press unseen.
            if model.taskUid ~= uid and postable(model) and surface.filterPasses(model) then
                moveFocus(model.taskUid, false, surface.readingAged(model))
                return true
            end
        end
        return false
    end
    -- The next row down from the posted one's place (the row now standing in it once the
    -- posted row has left), else the nearest above it: the list keeps its place, and the row
    -- that takes the posted one's place is already where the player is looking.
    local from = at ~= nil and at + 1 or math.min(seat.index, count)
    local inPlace = at == nil and from or (leaving and from or nil)
    local nextUid, index = surface.nextInRun(rows, from, uid)
    -- With nothing left to post the page lets go, and the bar says what the run came to; a row
    -- that still holds a smaller lot than its last press keeps the focus.
    if nextUid ~= nil or at == nil or leaving or surface.runPasses(current) then
        surface.runOver = nextUid == nil or nil
        surface.setOwnPick(nextUid)
        moveFocus(nextUid, nextUid == nil or index == inPlace,
            nextUid ~= nil and surface.readingAged(rows[index]))
        return nextUid ~= nil
    end
    return false
end

-- The focused row, where the lane confirmed its post and the bags have taken the row away
-- before the press has told the bar (Retail and WoW Forever): the repaint advances at once,
-- so the selection never names a row the list no longer holds.
function surface.postLeft()
    if selected == nil or not visitOpen or rulesOpen then return nil end
    if ask("AHPostRetailOrForever") ~= true or type(ask("AHPostRow", selected)) == "table" then
        return nil
    end
    -- Only while that post's press still waits on the game: its ending, when it lands,
    -- holds the press the advance arms to the dwell (surface.noteHandOn).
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

--- Focus a queue row. Focus is UI GUIDANCE, which the assisted-execution boundary
--- permits; what it never does is arm a button, and the lane's own `AHPostFocus`
--- releases the hold state so a held key cannot walk the queue.
function BBB:AuctioningSelect(taskUid)
    if taskUid and rulesOpen and self:AuctioningToggleRules(false) then return false end
    surface.noteActive()
    return focusRow(taskUid, false)
end

-- The player's "build the queue" press: one bounded build over the plan's post tasks,
-- its searches paced by the coordinator. Answers whether it started, or the lane's
-- refusal word. A BUILD IS THE RE-READ AN UNKNOWN WAITS FOR (it re-derives what is
-- postable from the bags and the owned list), so the unknown latch is released here.
function BBB:AuctioningBuild()
    local _, scoped = postTasks()
    if type(UI.ClearUnknownLatch) == "function" then
        for _, task in ipairs(scoped) do pcall(UI.ClearUnknownLatch, task.taskUid) end
        -- The bags' rows too: a build re-reads the bags, which is the observation a
        -- bag row's unknown outcome was waiting for. Not on Retail and WoW Forever, where
        -- only a read showing the listing or a new visit lets one go (surface.releaseUnknowns).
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
--- showing none for this row hands back none, and the lane confirms nothing.
function BBB:AuctioningConfirmClient()
    if selected == nil then return false, "validation_failed" end
    surface.noteActive()
    local shown = nil
    if shownHeld ~= nil and shownHeld.taskUid == selected then
        shown = { quantity = shownHeld.quantity, unitCopper = shownHeld.unitCopper }
    end
    local ok, reason = ask("AHPostConfirmPostItem", selected, shown)
    if reason == "refused_by_client" then
        -- The game refused the confirm for this addon: the guided row takes every mount.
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
-- THE BAR SHOWS THE POST THE NEXT PRESS LISTS, never the row's whole shape: one stack
-- on the item paths, a commodity's single quantity, the post the client holds for its
-- second press, or the reduced post a latched shortfall offers, each with the lane's
-- own total (the detail line says which stack: stackOfText). The deposit is read for
-- the same post. Answers the quantity, the unit, the total and any held post.
local function pressPost(row)
    local live = type(row.live) == "table" and row.live or nil
    local unit = live and live.unitCopper or nil
    local total = live and live.totalCopper or nil
    -- A row Ready off the price quote: the post at the quote's figure, which the press
    -- checks live before anything is listed.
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
        -- No press is left on a task listed in full: the bar names what it listed.
        quantity = tonumber(row.posted) or 0
    end
    -- A stop over a task list's low price names the price its own press posts at.
    if held == nil and diff ~= nil and diff.kind == "low_price" and tonumber(diff.now) ~= nil then
        unit = diff.now
        total = unit * (tonumber(quantity) or 0)
    end
    return quantity, unit, total, held
end

-- ── The deposit, for the focused row alone ──────────────────────────────────

-- The three wire duration codes, in the order the ladder ranks them. Named here
-- because the row model carries HOURS and the client's deposit call takes an INDEX,
-- and `BBB:AHPostDuration` is the one place that maps between them.
local DURATION_CODES = { "short", "medium", "long" }

-- Where the focused row's own price came from (the legend entry's name and when it was
-- read), or a refusal word, through `BBB:WorkflowActionTask`, the one door to a
-- validated action block. Plan data with source and asOf, which section 4.2 permits on
-- the current validated task whatever the price window is doing.
function BBB:AuctioningSource(taskUid)
    local action, reason = ask("WorkflowActionTask", taskUid)
    if type(action) ~= "table" then
        return nil, nil, (type(reason) == "string" and reason) or "validation_failed"
    end
    -- The NORMAL price is what the legend attributes; the undercut arithmetic
    -- derives from it, so its own source is the one the confirm bar names.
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
-- per-row it would be a client call per row per paint.
function BBB:AuctioningDeposit(taskUid)
    local row = taskUid ~= nil and ask("AHPostRow", taskUid) or nil
    -- A task listed in full has no press left to charge a deposit for.
    if type(row) ~= "table" or row.state == "done" then return nil end
    local hours = tonumber(row.durationHours)
    if hours == nil then return nil end
    local index = nil
    for _, code in ipairs(DURATION_CODES) do
        local at, resolved = ask("AHPostDuration", code)
        if at ~= nil and resolved == hours then
            index = at
            break
        end
    end
    if index == nil then return nil end
    -- On Retail and WoW Forever a bag row's version is read as the lane reads it, off the
    -- house's own key (AHPost.lua steps.byHouse), so the slot asked about is its own.
    local bagRow = row.source == "local" and ask("AHPostRetailOrForever") == true or nil
    local commodity = nil
    if row.itemId ~= nil then
        local verdict = ask("AHPostCommodityStatus", { itemID = row.itemId,
            variant = bagRow and row.variant or nil, bagRow = bagRow })
        commodity = verdict == "commodity"
    end
    -- The deposit of the post the bar shows (pressPost), in the context the lane's own
    -- commit reads it: the modern house prices that quantity, the legacy one ONE stack
    -- (its size, and its total as both prices, as Blizzard's sell frame hands
    -- `GetAuctionDeposit`).
    local quantity, unit = pressPost(row)
    quantity = math.floor(tonumber(quantity) or 0)
    if quantity < 1 then quantity = 1 end
    local stackTotal = tonumber(unit) and math.floor(tonumber(unit) * quantity) or nil
    -- A random-suffix row's slot is found by its variant, as the commit stages it.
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

-- A left-aligned text column after a right-aligned figure takes the list's lead
-- (`lead = true`, UI.LIST_FIGURE_LEAD), or the two read as one run.
local MY_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 120,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 40, sortable = false,
      justify = "RIGHT" },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 86, priority = 2,
      sortable = false, lead = true },
    { key = "status", cell = "badge", titleId = "STATUS", width = 96, sortable = false },
}

-- PANE 1 IN THE DOCK'S 356-UNIT COLUMN: the compact set gives the name a narrower floor
-- (an icon and about 84 px, "Light Leather" whole) and the count a narrower cell, so the
-- time left stays beside it; a longer translation drops the time left first rather than
-- cut every name.
local MY_COMPACT_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 104,
      sortable = false },
    { key = "qty", cell = "num", titleId = "QTY", width = 32, sortable = false,
      justify = "RIGHT" },
    { key = "timeLeft", cell = "text", titleId = "TIME_LEFT", width = 86, priority = 2,
      sortable = false, lead = true },
    { key = "status", cell = "badge", titleId = "STATUS", width = 96, sortable = false },
}

-- The time-left column is as wide as its widest word, measured in the cell's font when a
-- mount is built (the declared width is the floor). The measuring labels and the floor
-- share one table (the chunk sits near Lua's 200-local limit).
local probes = { timeLeftFloor = 86, timeLeft = nil, badge = nil }

-- One hidden label in the body font the cells and the column heads draw in, made once:
-- what the columns sized from their own words are measured with.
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

-- The words that column is measured over: on Retail and WoW Forever the longest real times left,
-- elsewhere the client's bands.
function surface.timeWords()
    if BBB.FIRST_OPEN ~= true or type(BBB.AuctionTimeLeftText) ~= "function" then
        return TIME_LEFT_TEXT
    end
    return { function() return BBB.AuctionTimeLeftText(23 * 3600 + 59 * 60, 0) end,
        function() return BBB.AuctionTimeLeftText(47 * 3600, 0) end }
end

--
-- In the dock's column it is its words' width and no more (its own head's where wider),
-- with one hair after them, since the gap to the next column follows: the floor's slack
-- is room an item name needs, and the column drops where the name's floor runs out.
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
    local cells = row.cells
    local model = self.rows[index]
    if type(cells) ~= "table" or model == nil then return end
    surface.bindItem(cells.item, model)
    if cells.qty ~= nil and type(cells.qty.SetNumber) == "function" then
        cells.qty:SetNumber(model.count)
    end
    -- THROUGH THE WIDGET'S OWN UNTRUSTED SETTER, never a raw `SetText`: `addon/UI/`
    -- carries exactly ONE text sink (`applyText`, inside UI/Widgets.lua) and
    -- test_ui_widgets.lua counts it, so every string this directory renders reaches
    -- a FontString through a widget setter. Written even while the column is
    -- dropped, so the word is current the moment the width brings it back.
    if cells.timeLeft ~= nil and type(cells.timeLeft.SetUntrusted) == "function" then
        cells.timeLeft:SetUntrusted(self.cache:Get(index, "timeLeft") or "")
    end
    -- The badge latches on (state, key), so re-binding the same row costs nothing.
    if cells.status ~= nil and type(cells.status.SetState) == "function" then
        local badge = OWN_STATUS_BADGE[model.status] or OWN_STATUS_BADGE.unknown
        local tone, word = badge[1], badge[2]
        -- A held Lowest is the prices' word, not a check's: the quiet tone. Either kind
        -- carries the age of its evidence where the column holds both, and says what that
        -- age is of where it holds that too.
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
        -- "Not checked yet" where the cell holds it whole, else the released word.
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
-- WoW Forever an Undercut one says last what a click does.
function myProvider:hoverLines(_, index, write)
    local model = self.rows[index]
    if type(model) ~= "table" then return end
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

-- Lowest with an age of `seconds`, in the surface's one spelling of an age ("Lowest · 18 m
-- ago"): a bare "18 m" one column from the time left read as a second time left. `updated`:
-- the form that says what the age is of ("Lowest · updated 18 m ago"). nil under a minute.
function surface.lowestAgedText(seconds, updated)
    if BBB.AgeSpanText(seconds) == nil then return nil end
    local ago = BBB.AgeAgoText(seconds)
    if ago == nil then return nil end
    if updated then
        return BBB.FormatLabel("AUC_OWNED_LOWEST_UPDATED", "Lowest · updated %s", ago)
    end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", OWN_STATUS_BADGE.lowest[2](), ago)
end

-- A Lowest's word with the age of the evidence it rests on (a held figure, the lane's
-- reading, or a check's own), the seconds until that age reads otherwise, and the form that
-- says "updated"; nil for any other row and under a minute (the hover says a held one's).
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

-- Owner decision 2's word for a listing nothing checked yet, on Retail and WoW Forever: nil
-- elsewhere, where the released word stands alone.
function surface.notCheckedWord() return label("AUC_OWNED_NOT_CHECKED_YET", "Not checked yet") end

function surface.notCheckedFn()
    if BBB.FIRST_OPEN ~= true then return nil end
    return surface.notCheckedWord
end

-- The status words the window's and the pane's lists are sized for: "Not checked yet" beside
-- the released ones, which those lists hold beside every column. The dock's column is sized for
-- the released words and widens only where the longer one costs it no column and no name
-- (myCompactFor).
function surface.ownWide()
    local long = surface.notCheckedFn()
    if long == nil then return OWN_STATUS_BADGE end
    local wide = { notChecked = { "muted", long } }
    for key, badge in pairs(OWN_STATUS_BADGE) do wide[key] = badge end
    return wide
end

-- Whether `form` stands whole in a badge cell's `room` (the cell less its glyph), drawn in the
-- cell's own face.
function surface.badgeHolds(cell, tone, form, room)
    if form == nil then return false end
    cell:SetState(tone, form)
    return cell.text ~= nil and UI.TextWidth(cell.text, 0) <= room + 0.5
end

-- Whether "Not checked yet" stands whole in a status cell `width` wide: a listing nothing
-- checked says it there, else the released word, and the head over the list counts those
-- listings in the same word. Measured in `cell`, or in the probe of the list's body face.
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

-- A listing or bag row's own name where its link, or else a WoW Forever listing's item
-- key, names a WoW Forever version: the version's full name, the part after the item's
-- name kept whole, memoized on the model (false for none). nil off WoW Forever and for the
-- plain item.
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

-- The item cell of a row: a version by its own name and link (so the hover is the item
-- the player holds), anything else by its id.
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

-- Refill from the owned read. Every display string is memoized HERE, on the path
-- the data changes on, rather than in `bind`, which runs per row per scroll tick.
local function refillMy()
    if myProvider.cache == nil and type(UI.RowCache) == "function" then
        myProvider.cache = UI.RowCache(MY_COLUMNS)
    end
    if myProvider.cache == nil then return myProvider end
    -- RULE 4 APPLIED TO THE LIST ITSELF. A pane that is not showing its rows carries
    -- NONE: the list blanks a row it has no model for, and a provider that kept the
    -- last visit's rows would leave their cells on the tree behind a hidden state
    -- view — which the fences here read exactly as they read a visible one.
    local rows = {}
    if BBB:MyAuctionsState() == "ready" then rows = BBB:MyAuctionRowModels() end
    myProvider.rows = rows
    local ticking = nil
    local clock = BBB.FIRST_OPEN == true and ask("ServerNow") or nil
    for index, model in ipairs(rows) do
        -- The real time left on Retail and WoW Forever, worded again as its minute turns.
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
            -- A sold listing has no time left: the dash an empty cell draws (Retail and WoW
            -- Forever).
            if said == "" and ask("AHPostRetailOrForever") == true then
                said = UI.MONEY_MISSING or ""
            end
            myProvider.cache:Set(index, "timeLeft", said)
        end
        -- A held Lowest's word with its figure's age ("Lowest · 18 m ago", and "Lowest · updated
        -- 18 m ago" for a column with the room), one resolver per text so the badge latches; the
        -- list repaints when the age next reads otherwise.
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

-- The dock's column's pane 1: the same rows, cache and bind over the compact column
-- set (MY_COMPACT_COLUMNS). A list keeps the provider it is handed, so each mount is
-- handed the one for its shape (paintMyPane).
local myCompactProvider = setmetatable({ columns = MY_COMPACT_COLUMNS },
    { __index = myProvider })

-- The same columns with a WoW Forever version among the listings: the item's floor is the
-- widest version row's start of its item, the ellipsis and its version's words whole, so
-- the time left gives way before those words are cut (the vendor dock's rule).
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

-- Let the listing name use the icon slot and unused count space before cutting it.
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

-- The dock's pane 1 over the rows it holds now: a version's words floor the item, and a
-- held Lowest's age widens the Status column where the item keeps that floor beside it
-- and the time left keeps its place.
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

-- The columns and their drop order (spec 2026-09-22 section 3.4): the item takes what
-- the others leave; as width runs out the duration goes, then the total, then the stack
-- shape, then the bag count, and only then the unit and the source, so a figure never
-- stands without the column naming its source. The item and the state never drop; the
-- detail line and the bar carry every figure. Money columns take the one measured
-- money width.
--
-- THE SOURCE COLUMN IS AS WIDE AS WHAT IT SAYS AND NEVER CUTS AN AGE. Its FLOOR is the
-- widest line every row can fall back to (a live reading and its age, or an estimate's
-- own age sentence), so some whole form of every line fits; its CEILING the widest whole
-- line, so it stops at its words. A row wider than its cell says the shorter form
-- (queueProvider:bind). The item keeps room for an ordinary name (an icon and about 100
-- units); past that the duration, total and stack shape give way, never the name.
function surface.sourceLines()
    -- At the widest age a row can name: "just now" is longer than "59 m ago" in
    -- German ("gerade eben"), and a day or an hour count in others.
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

-- The widest of `lines` as the cells draw them (the columns' own probe, in the body
-- face) and its width — never by length: "·" is two bytes and a narrow letter one.
-- With no probe yet, the longest and no width.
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

-- THE WIDEST AGE A LINE CAN SAY, for the pane's column decisions (surface.paneQueueFor): a
-- fixed set of ages covering every form the age words take ("just now"; one and two digits
-- of minutes, of hours beside minutes and of days beside hours), each producer's words at
-- the widest of them in the cells' face, so a turning age moves no column. Built once a
-- refill: `ago` for BBB.AgeAgoText, `quote` for a price quote's sentence by its shape, and
-- `source` for a task list's legend entry.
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
    -- A quote's sentence at each sample age: its source and its stamps' readability kept, so
    -- it says the form the quote says.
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
    -- `maxWidth` is the measured ceiling (sizeCountColumns writes it when a mount is
    -- built); the sample is the floor, and the list measures it again on a scale
    -- broadcast. The widest line is the same one at every scale, so it is found once.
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

-- The list's own horizontal rhythm over a column set at its widest: every column
-- shown, the flex column at its floor, the measured money width, the gutters and the
-- scrollbar. What the section asks for where nothing has told it to be compact.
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
            -- The list's own lead after a figure, as its layout counts it.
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

-- Pane 1's compact provider for the rows it holds now (surface.myFitProvider).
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
        -- Asked of the list's own layout (UI.ListShownFor): a wider word stands only where
        -- every column shown beside the released words still shows, and the item keeps the
        -- room its names need, or all it had beside the released words where that was less.
        -- The form that says "updated" where that holds, else the age alone; and "Not checked
        -- yet" where that holds, else the released word.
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

-- THE COMPACT MOUNT'S COLUMNS (the dock's 356-unit companion column, the only host on
-- the modern house): the figure keeps a column, and its source and age, the stack
-- shape, the duration and the bag count move to each row's SUBLINE (UI.List
-- `SetSubline`), so a figure never stands without its source.
local QUEUE_COMPACT_COLUMNS = {
    { key = "item", cell = "item", titleId = "ITEM", flex = true, min = 96,
      sortable = false },
    { key = "unit", cell = "money", titleKey = "AUC_COL_UNIT", titleFallback = "Unit",
      priority = 5, sortable = false },
    { key = "state", cell = "badge", titleId = "STATE", width = 96, sortable = false,
      lead = true },
}

-- The short columns are as wide as their own heads (a translated "In bags" or "Qty" is
-- longer than a fixed width), measured once per mount in the head's font, the declared
-- width the floor. The state columns are as wide as their widest word: in the dock's
-- column they take their words' width and no more (the declared 96 the ceiling); in the
-- window and the legacy well the declared width is the floor.
--
-- `drawn` asks for the width the badge itself draws (its glyph's slot, a hair and the
-- word: UI.Badge's own measure), for a column at the list's right edge.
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
        -- "Left alone" and "Has a bid" are Retail's and WoW Forever's: no other client's column
        -- holds them.
        if (key ~= "left" and key ~= "bid") or BBB.FIRST_OPEN == true then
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

-- The two counts of the bags list hold words ("24 of 40", "20 (×2)") and so are text cells; on
-- Retail and WoW Forever they wear the digits the money beside them does, and are measured so.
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
    -- The In bags cell holds a task row's share of the bags too ("24 of 40").
    for _, column in ipairs(QUEUE_COLUMNS) do
        if column.key == "have" then
            local counts = surface.countProbe()
            counts:SetUntrusted(BBB.FormatLabel("AUC_HAVE_SHARE", "%d of %d", 99, 999))
            local need = math.ceil(UI.TextWidth(counts, 0) + 2 * themeSpace("sm", 4))
            if need > column.width then column.width = need end
        end
    end
    local rowWords, ownWords = badgeWidth(ROW_BADGE), badgeWidth(surface.ownWide())
    -- Pane 1's status in the dock's column is its last column and holds what the badge
    -- draws, so the listing's name keeps the room; the window's queue ends on its State
    -- the same way.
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
                -- The ceiling stops the padding and the head, never the word the badge
                -- draws: a translated state in the row's body face is cut by no ceiling.
                column.width = spec[4] and math.max(spec[5] or 0, math.min(column._floor, need))
                    or math.max(column._floor, need)
            end
        end
    end
    -- The legacy list's Price from column stops at the widest whole line a row
    -- carries (QUEUE_COLUMNS): what is left over is the item's.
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

-- The row cache holds every column's string and the subline's: the declared keys
-- are the cache's typo net, so the line is declared beside the columns.
local QUEUE_CACHE_KEYS = {}
for _, column in ipairs(QUEUE_COLUMNS) do QUEUE_CACHE_KEYS[#QUEUE_CACHE_KEYS + 1] = column end
-- The subline and its shorter forms, least needed fragment dropped first
-- (sublineParts), the source line alone, the source cell's shorter forms, and the source
-- cell's forms at the widest age (surface.wideAges).
for _, key in ipairs({ "sub", "sub2", "sub3", "sub4", "sub5", "subSource", "sourceTag",
    "source2", "source3", "source4", "sourceWide", "sourceTagWide", "source2Wide", "source3Wide",
    "source4Wide", "sold", "subNoSold" }) do
    QUEUE_CACHE_KEYS[#QUEUE_CACHE_KEYS + 1] = { key = key }
end

-- The shorter forms a compact row's subline falls back to, in order, where the whole
-- line does not fit its width (queueProvider:bind). The last is a row's own short
-- reason where it has one (surface.shortLead): a task-list row refused at a neutral
-- house led with its whole sentence, which the dock's column cut mid-word ("the task
-- is for yo…"); the focused row's detail line and the bar still say it whole.
local SUB_SHORTER = { "subNoSold", "sub2", "sub3", "sub4", "sub5" }

-- The shortest lead a row has, where its reason has a short form: the task-list mark
-- and "neutral auction house" for a row the choke refused at a neutral house, "posting
-- paused" for one posting is switched off for, "no searches left" for a row the visit's
-- spent budget holds. nil for every other row, whose lead alone is its shortest form.
function surface.shortLead(model, tag)
    if type(model) ~= "table" then return nil end
    local short = nil
    if model.state == "blocked" and model.neutralHouse == true then
        short = label("AUC_SUB_NEUTRAL_HOUSE", "neutral auction house")
    elseif model.state == "blocked" and model.reason == "adapter_disabled" then
        short = label("AUC_SUB_POSTING_PAUSED", "posting paused")
    elseif model.state == "deferred" and model.reason == "budget_spent" then
        short = label("AUC_SUB_NO_SEARCHES", "no searches left")
    elseif underFloorFigure(model) ~= nil then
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
-- its source (SOURCE_KEEP_WIDE, surface.paneSet).
surface.SOURCE_SHORTER = { "sourceTag", "source2", "source3", "source4" }
surface.SOURCE_SHORTER_WIDE = { "sourceTagWide", "source2Wide", "source3Wide", "source4Wide" }
surface.SOURCE_KEEP_WIDE = { "sourceTagWide", "source2Wide", "source3Wide" }

local function newQueueCache()
    if type(UI.RowCache) ~= "function" then return nil end
    return UI.RowCache(QUEUE_CACHE_KEYS)
end

-- The quantity line, and the only place this surface formats one. `n` for one
-- stack, `n (×k)` for k stacks — the shape the wireframe's Qty column fixes, with the
-- sign the bar's count wears.
local function quantityText(stackSize, numStacks)
    local size = math.floor(tonumber(stackSize) or 0)
    -- ONE stack renders the bare count and NO locale key: a lone integer is not a
    -- sentence a translator can improve, and minting a "%d" entry would put a
    -- format string with nothing around it in the catalog.
    if (tonumber(numStacks) or 1) <= 1 then return tostring(size) end
    return BBB.FormatLabel("AUC_QTY_STACKS", "%d (×%d)", size, numStacks)
end

-- The text cells a row's refill memoizes and its bind copies across, named once so
-- the bind walks a constant rather than building a list per row per scroll tick. The
-- source cell is the bind's own, below: it may say a shorter form of its line.
local QUEUE_TEXT_CELLS = { "have", "qty", "duration", "sold" }

local queueProvider = {
    columns = QUEUE_COLUMNS,
    cache = newQueueCache(),
    rows = {},
    memo = {},
    memoCount = 0,
    -- The focused row's deposit, read once per refill rather than once per bind:
    -- the deposit is a client call and `bind` runs per row per scroll tick.
    deposit = nil,
    depositWhy = nil,
}

function queueProvider:count() return #self.rows end

function queueProvider:idFor(index)
    local row = self.rows[index]
    return row and row.taskUid or nil
end

-- The badge a queue row wears (rowBadgeKey's word in ROW_BADGE).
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
    -- THE PRICE FROM CELL NEVER CUTS ITS AGE: it says the whole line where it fits and
    -- the next shorter whole form where it does not (surface.SOURCE_SHORTER); the
    -- column's floor fits the last form. Latched on the line and the cell's width.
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
        -- The third entry names the kit status whose mark the word wears.
        cells.state:SetState(badge[1], badge[2], nil, badge[3])
    end
    -- The row's second line (the list builds it only where it is on), in this shape's
    -- own form: the compact line, or the source line alone (subSource).
    local subline = row.subline
    if subline ~= nil and type(subline.SetUntrusted) == "function" then
        local key = self.sublineKey or "sub"
        local full = self.cache:Get(index, key) or ""
        -- WHOLE FRAGMENTS, never a cut one: where the line is wider than its row the
        -- least needed fragment goes first (sublineParts). Latched on line and width.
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
    -- RULE 2. A row's cells read its live figure where it has one and its ESTIMATE —
    -- the quote's figure, which the lane re-reads at every call — where it does not;
    -- the source column (or the subline) beside them names which, and how old it is.
    local unit, total = self:figures(model)
    if cells.unit ~= nil and type(cells.unit.SetCopper) == "function" then
        cells.unit:SetCopper(unit)
    end
    if cells.total ~= nil and type(cells.total.SetCopper) == "function" then
        cells.total:SetCopper(total)
    end
end

-- The compact mount's provider: the same rows, cache and bind over the compact
-- column set. A list keeps the provider it is handed, so each mount is handed the
-- one for its shape (paintView).
local compactProvider = setmetatable({ columns = QUEUE_COMPACT_COLUMNS, sublineKey = "sub" },
    { __index = queueProvider })

-- THE WINDOW'S BAGS LIST NAMES EACH FIGURE'S SOURCE ON THE ROW'S SECOND LINE: a
-- translated source and its age outrun any column the others leave, and a cut there
-- lands on the age. The window has the height for two lines, so it takes the wide set
-- without that column; the legacy well (296 units) keeps the column.
local QUEUE_WINDOW_COLUMNS = {}
for _, column in ipairs(QUEUE_COLUMNS) do
    if column.key ~= "source" then QUEUE_WINDOW_COLUMNS[#QUEUE_WINDOW_COLUMNS + 1] = column end
end

local windowProvider = setmetatable({ columns = QUEUE_WINDOW_COLUMNS,
    sublineKey = "subSource" }, { __index = queueProvider })

-- THE PANE'S BAGS LIST (the auction house's own frame, UI/AHPane.lua, one fixed width):
-- In bags and Qty are as wide as their heads or their rows' words, Unit and Total as wide as
-- the largest figure each draws, Price from as wide as the lines its rows say and never wider
-- (its floor the widest shortest form one of them falls back to), and the item takes the
-- rest. The duration, the first column to drop, is left out: at this width it could stand
-- only on Price from's words or a name's. Total stands right of Unit on every row; what gives
-- it room, in order: Price from falls to its shorter lines, the names cut their heads (a
-- version's words kept, as everywhere), then In bags drops. Price from is measured from its
-- rows' lines with every age at its widest (surface.wideAges), so an age turning over moves
-- no column; the cells say the lines as they are.
surface.pane = { columns = {}, base = {}, none = {}, head = {},
    own = { item = true, have = true, qty = true, unit = true, total = true, source = true,
        state = true } }

-- Whether the mount is the dock's pane inside the auction house's own frame, asked of
-- the dock it was built on at every paint: one content tree serves every mount.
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
-- State's floor is its rows' widest word, so its room past that goes before a Price from line
-- falls to a shorter form.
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
-- Its floor while every row still names its figure's source (surface.SOURCE_KEEP_WIDE).
surface.pane.sourceKeep = function(measure)
    return surface.paneWidest("sourceWide", measure, surface.SOURCE_KEEP_WIDE)
end
surface.pane.source.floorSample = surface.pane.sourceFloor
surface.pane.provider = setmetatable({ columns = surface.pane.columns },
    { __index = queueProvider })

-- THE SOLD PER DAY COLUMN (Retail and WoW Forever): each row's delivered estimate as a list
-- cell words it (BBB:SoldPerDayCell over the row's own quote, AHPost.lua rowModel's
-- `salesQuote`), under the short head UI.ColumnLabel("SOLD") whose hover says the full
-- term, display only: no figure, state, order or press reads it. Whether a list lays it is
-- decided once a visit, from whether the market's held prices carry the estimate at all and
-- whether it fits beside every other column at its full width, Price from's whole lines and
-- every whole name (surface.soldDecided), and again only on a resize or a Settings change, so
-- an estimate arriving mid-visit fills a cell and moves no column. Where it does not stand,
-- the row's hover says it (queueProvider:hoverLines). The dock's column says it as each row's
-- last subline fragment, the first to go (SUB_SHORTER).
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

-- A row's cell, "" for none; `named`: beside the tooltip's own term, the figure unmarked.
function surface.soldCell(model, named)
    if type(model) ~= "table" or type(model.salesQuote) ~= "table" then return "" end
    local text = ask("SoldPerDayCell", model.salesQuote, named == true or nil)
    return type(text) == "string" and text or ""
end

-- This visit's decisions, made on first use; a visit's edge and a Settings change drop them.
function surface.soldState()
    surface.sold.state = surface.sold.state or { decided = {} }
    return surface.sold.state
end

-- Whether this visit's lists may lay the column: on Retail or WoW Forever, the kill switch and
-- the Sold per day switch on, and the market's held prices carrying the estimate at all, asked
-- of the price source once a visit and never read off a row.
function surface.soldShown()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or ask("AHPostRetailOrForever") ~= true
        or ask("Preference", "tooltip.sold") ~= true then
        return false
    end
    local state = surface.soldState()
    if state.held == nil then state.held = ask("SalesEstimatesHeld") == true end
    return state.held
end

-- The column's width, padded as the counts are, onto both copies: its head, a five-digit
-- estimate and every cell the rows hold when it is measured, fixed until a list decides again.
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

-- Whether `columns`, `base` with the column, leaves the item column `need` across (`floor`
-- its floor in the set) with every other column at its floor, in the money form `base`
-- takes at `width`.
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

-- `fits()` with the columns that shrink to their rows' words at their full width: Price from
-- at its whole lines, State at its widest word.
function surface.soldFitsWhole(columns, fits)
    local held = {}
    for _, column in ipairs(columns) do held[column] = column.floorSample end
    for column in pairs(held) do column.floorSample = nil end
    local ok, answer = pcall(fits)
    for column, sample in pairs(held) do column.floorSample = sample end
    return ok and answer == true
end

-- Whether a list on screen holding `provider` draws the column now: the list's own answer, since
-- it can give the column up at a width the decision did not see.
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

-- Whether `rows` give a decision anything to measure: at least one, each with its name.
function surface.soldReady(rows)
    if #rows == 0 then return false end
    for _, model in ipairs(rows) do
        local name = surface.versionName(model) or UI.ItemName(model.itemId)
        if type(name) ~= "string" or name == "" then return false end
    end
    return true
end

-- Whether `mount`'s list lays the column: decided by `decide()` the first time this visit it
-- is laid at a width and text size over rows that are `ready` (surface.soldReady), and kept
-- until either moves or the visit ends, save that rows which outgrow it take its room back
-- for the rest of the visit: the same measure, asked again, only ever withdraws it.
function surface.soldDecided(mount, width, decide, ready)
    if width <= 0 then return false end
    local size = nil
    local probe = columnProbe()
    if probe and type(probe.GetFont) == "function" then
        local ok, _, named = pcall(probe.GetFont, probe)
        if ok then size = named end
    end
    local key = tostring(width) .. "\1" .. tostring(size)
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

-- The window's list: its set with the column where it stands.
function surface.windowFor(view)
    local columns = QUEUE_WINDOW_COLUMNS
    if surface.soldShown() then
        local list = view.queuePane and view.queuePane.list
        local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
        local stands = surface.soldDecided("window", width, function()
            return surface.soldFitsWhole(QUEUE_WINDOW_COLUMNS, function()
                return surface.soldFits(QUEUE_WINDOW_COLUMNS, surface.sold.window, width,
                    surface.nameNeed(queueProvider.rows),
                    tonumber(QUEUE_WINDOW_COLUMNS[1].min) or 0)
            end)
        end, surface.soldReady(queueProvider.rows))
        if stands then columns = surface.sold.window end
    end
    windowProvider.columns = columns
    return windowProvider
end

-- The largest unit (`k` 1) or total (`k` 2) figure a row of the bags list draws, nil with
-- none.
function surface.paneMost(k)
    local most = nil
    for _, model in ipairs(queueProvider.rows) do
        local figure = tonumber((select(k, queueProvider:figures(model))))
        if figure ~= nil and (most == nil or figure > most) then most = figure end
    end
    return most
end

-- The widest of the rows' `key` cells as the list measures them; with `forms`, of each
-- row's narrowest among that cell's words and its shorter forms. nil with no rows.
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

-- The room the item has past the set's other columns at their floors (the item's own at
-- 1), with the first `k` columns the list drops set aside, in the money form that needs
-- least there: the list draws that form wherever the other would cost it a column. nil
-- where nothing measures.
function surface.paneRoom(width, k)
    local ok, needs = pcall(UI.ListMoneyNeeds, surface.pane.columns)
    local at = ok and type(needs) == "table" and needs.at or nil
    if type(at) ~= "table" then return nil end
    local least = math.min(tonumber(at[2 * k + 1]) or math.huge,
        tonumber(at[2 * k + 2]) or math.huge)
    if least == math.huge then return nil end
    return math.floor(width - least + 1)
end

-- What a cut head the kit still draws beside its version's words keeps (UI.ItemCell).
UI.AUCTIONING_HEAD_LEAST = 24

-- THE PANE'S COLUMNS HOLD FOR THE VISIT on Retail and WoW Forever: In bags' and Qty's
-- widths and every measure the list takes of Unit, Total, Price from and State (their
-- `hold`) only grow while the visit lasts, so a figure that shrinks or a line that turns
-- shorter moves no column, and one that grows moves them once. A new visit, another
-- width or another text scale measures afresh, and so does `fresh`. nil elsewhere.
function surface.paneHoldFor(width, fresh)
    if ask("AHPostRetailOrForever") ~= true then
        surface.paneHold = nil
        return nil
    end
    local size = nil
    local probe = columnProbe()
    if probe and type(probe.GetFont) == "function" then
        local ok, _, named = pcall(probe.GetFont, probe)
        if ok then size = named end
    end
    local key = tostring(width) .. "\1" .. tostring(size)
    local hold = surface.paneHold
    if fresh or hold == nil or hold.key ~= key then
        hold = { key = key, measures = {} }
        surface.paneHold = hold
    end
    return hold
end

-- The pane's provider for the rows it holds now: the item's floor raised toward the
-- widest name. A NAME FIRST TAKES WHAT LEAVES EVERY PRICE FROM LINE WHOLE (a figure names
-- its source and age, as the separate window's line under a row does); short of that, what
-- Price from's shorter lines leave it while each still names its source, then what its
-- shortest lines leave it, cut no further than its version's words beside the head's least;
-- short of that, In bags drops and the name has what that leaves, down to the column's
-- floor. Every other column stands until then, Total right of Unit. Answers the provider
-- and whether every name stands whole beside every column.
--
-- A HOLD NEVER COSTS A COLUMN: where the held measures would drop a column the live ones
-- keep, the hold gives up what cost it: for In bags only the names' room, and only where that
-- stands it again, so it comes back in the room a leaving name gave up; for any other column
-- every measure but the cut, so a squeezed pane shows what its rows now need.
function surface.paneBaseFor(view)
    local list = view.queuePane and view.queuePane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    local hold = surface.paneHoldFor(width)
    local names = surface.paneSet(width, hold)
    if hold == nil then return surface.pane.provider, names end
    surface.paneCut(list, hold, names)
    local held = UI.ListShownFor(list, surface.pane.columns)
    if type(held) ~= "table" then return surface.pane.provider, names end
    local whole = true
    for _, column in ipairs(surface.pane.columns) do
        if not held[column.key] then whole = false end
    end
    if whole then return surface.pane.provider, names end
    surface.paneCut(list, nil, surface.paneSet(width, nil))
    local live = UI.ListShownFor(list, surface.pane.columns)
    -- In bags gives way before the cut (surface.paneCut) and the cut holds for the visit, so In
    -- bags comes back only for the names: once the name that cost it leaves, the names are
    -- measured again from the rows held now, every other measure and the cut kept, and where
    -- that does not stand In bags again the hold stays as it was. A hold that would cost any
    -- other column starts afresh at the cut it reached.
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
        surface.paneCut(list, hold, surface.paneSet(width, hold))
        local back = UI.ListShownFor(list, surface.pane.columns)
        if not (type(back) == "table" and back.have) then
            hold.need, hold.keep, hold.cut = need, keep, was
        end
    end
    names = surface.paneSet(width, hold)
    surface.paneCut(list, hold, names)
    return surface.pane.provider, names
end

-- A ROW'S PRICE FROM LINE NEVER COSTS A FIGURE (Retail and WoW Forever): where the bags list
-- would drop Qty, Unit or Total with every line whole, Price from gives way first. Once In bags
-- has gone it may narrow to its caption, its line cut and whole on the row's hover (the kit's
-- cut text), while State keeps the width of every word it says, so a row changing its line or
-- its state moves no column (level 1). Where a figure still would not stand, State gives the
-- room past its rows' words as well (level 2). Decided for the list as a whole, and once a
-- visit: a hold keeps the deepest level it reached (`hold.cut`). With no hold (`hold` nil) it
-- is asked of the live measures.
surface.PANE_FIGURES = { "qty", "unit", "total" }

-- The set with every Price from line whole and State at its rows' words: what the names are
-- measured beside (surface.paneSet), and what the cut is asked of.
function surface.paneWhole()
    local pane = surface.pane
    pane.source.shrinksAfterDrops, pane.source.minWidth = nil, nil
    pane.state.floorSample = pane.base.state.floorSample
end

function surface.paneCutTo(level)
    local pane = surface.pane
    surface.paneWhole()
    if level < 1 then return end
    pane.source.shrinksAfterDrops, pane.source.minWidth = 2, surface.paneCutFloor()
    if level < 2 then pane.state.floorSample = nil end
end

-- Whether `list` laid with the set as it stands now drops Qty, Unit or Total; `every`: with
-- State at the width of every word it can say, as a row's state may turn to any of them.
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

-- `whole`: every name stands whole (surface.paneSet). Where one is cut, a wider State word later
-- takes its room from the names, which surface.paneSet measures at every paint; where none is,
-- nothing would give it back, so no cut is left only where every figure would stand beside
-- State at its widest word and a row's state turning never forces a cut mid-visit. The first
-- paint with rows decides which for the visit (`hold.every`).
function surface.paneCut(list, hold, whole)
    local level = hold ~= nil and tonumber(hold.cut) or 0
    local every = whole == true
    if hold ~= nil and #queueProvider.rows > 0 then
        if hold.every == nil then hold.every = every end
        every = hold.every
    end
    surface.paneCutTo(level)
    while level < 2 and surface.paneLosesFigure(list, level == 0 and every) do
        level = level + 1
        surface.paneCutTo(level)
    end
    if hold ~= nil and level > (tonumber(hold.cut) or 0) and #queueProvider.rows > 0 then
        hold.cut = level
    end
    return level > 0
end

-- Price from's least once it may cut: its caption's width in the cells' face, never over its
-- widest shortest line (its floor while In bags stands), so the cut lowers no floor it had.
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

-- The pane's set for the rows it holds now at `width`, its measures held in `hold` (or live).
-- Answers whether every name stands whole beside every column.
function surface.paneSet(width, hold)
    local pane = surface.pane
    surface.paneWhole()
    local item, base = pane.item, pane.base.item.min
    -- The ceiling and the State width the mount's build measured (sizeCountColumns), and
    -- the two counts at their head's width or their widest words', padded as the build
    -- pads them.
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
    -- The names' needs hold for the visit with the other measures: a row that leaves (its
    -- last stack posted) moves no column.
    local rows = queueProvider.rows
    local need, keepNeed = surface.nameNeed(rows), surface.nameNeed(rows, true)
    if hold ~= nil then
        need, keepNeed = math.max(need, hold.need or 0), math.max(keepNeed, hold.keep or 0)
        hold.need, hold.keep = need, keepNeed
    end
    if width <= 0 or need <= base or type(UI.ListMoneyNeeds) ~= "function" then
        -- Every name narrower than the column's floor: the floor is the widest of them, its
        -- head's caption whole, and Price from has the rest.
        if width > 0 and need > 0 and probe then
            probe:SetResolver(COLUMN_TEXT.item)
            item.min = math.max(need, math.ceil(UI.TextWidth(probe, 0) + 2 * themeSpace("sm", 4)))
        end
        return true
    end
    item.min = 1
    pane.source.floorSample = nil
    local whole = surface.paneRoom(width, 0)
    -- Asked of a copy of the held measures: the name is given the room the floor the list
    -- lays leaves it, and a floor the set may not take raises none the hold keeps.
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
    if whole ~= nil and whole >= need then
        item.min = need
        return true
    elseif kept ~= nil and kept >= keep then
        -- Every line keeps its source while a name can still keep its version's words.
        pane.source.floorSample = pane.sourceKeep
        item.min = math.min(need, kept)
        return kept >= need
    elseif room ~= nil and room >= keep then
        if keepNeed < need and room < need and (surface.paneRoom(width, 1) or 0) >= need then
            item.min = need
            return false
        end
        item.min = math.min(need, room)
        return room >= need
    else
        item.min = math.max(base, math.min(need, surface.paneRoom(width, 1) or base))
    end
    return false
end

-- The pane's provider over its set, with the sold per day column where this visit laid it:
-- beside every whole name and every other column at its full width, Price from's whole lines
-- included.
function surface.paneQueueFor(view)
    local provider, whole = surface.paneBaseFor(view)
    local pane, columns = surface.pane, surface.pane.columns
    local list = view.queuePane and view.queuePane.list
    local width = tonumber(call(list, "LaidWidth")) or widthOf(list)
    -- Worked out before the list had a width: surface.paneRefit works it out again once it has.
    view.paneUnlaid = width <= 0 or nil
    if surface.soldShown() then
        local stands = surface.soldDecided("pane", width, function()
            return whole and surface.soldFitsWhole(pane.columns, function()
                return surface.soldFits(pane.columns, surface.sold.pane, width, 0, pane.item.min)
            end)
        end, surface.soldReady(queueProvider.rows))
        if stands then columns = surface.sold.pane end
    end
    provider.columns = columns
    return provider
end

-- The width an item column needs for the widest name `models` hold, its icon's room
-- beside it, as the cell draws a version's name or the client's; 0 with none to measure.
-- `keep`: a version's name counts its own words beside the head's least, not its head.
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

-- THE PANE'S OWN LISTINGS: the room past the columns' least is shared out, twice to the
-- item what the time left and the status each take, so the figures stand across the
-- table and not packed at its right edge. A held Lowest says its figure's age in the
-- Status column (myProvider:bind) wherever the column holds that word, so the column
-- takes the width it needs out of the item's room past its widest name, as the dock's
-- column does (surface.myCompactFor).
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
    -- The time left as wide as the mount's build measured it (sizeTimeLeftColumn).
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
        -- The form that says "updated" where the room holds it, else the age alone.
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
    -- The item's share starts at its widest name wherever the others' least leaves it, so
    -- the room shared out never cuts a name a whole column of room could hold.
    if width > 0 then
        item.min = math.max(base, math.min(name, width - declaredListWidth(own.columns) + base))
    end
    return own.provider
end

-- Which of the three list shapes a mount takes: the dock's column (`compact`), the
-- legacy well (`wide`, and any dock mount the dock has not laid out yet), or the
-- window's section.
local function listShape(view)
    if view.mode == "compact" then return "compact" end
    if view.mode == "wide" or view.kind ~= "window" then return "wide" end
    return "window"
end

-- A row's estimate on its hover where its list laid no column for it and the item's own
-- tooltip, whose price block draws the estimate under the Prices switch, does not say it.
function queueProvider:hoverLines(_, index, write)
    -- A row the lock refuses for another locked stack keeps its sentence; the way past it is here.
    local model = self.rows[index]
    if type(model) == "table" and model.state == "blocked" and model.reason == "player_locked"
        and model.sentence == label("ITEM_LOCK_OTHER_STACK",
            "Another stack is locked.") then
        write:Text(label("ITEM_LOCK_OTHER_STACK_TIP", "Bank the locked stack to post the rest."))
    end
    -- A row under the player's min price names it here, never in the list.
    local min = surface.underMinCopper(model)
    if min ~= nil then write:Pair(label("AUC_RULES_FLOOR", "Min price"), surface.coins(min)) end
    if surface.soldListed(self) then return end
    if ask("Preference", "tooltip") == true then return end
    local text = surface.soldCell(self.rows[index], true)
    if text ~= "" then write:Pair(surface.soldTerm(), text) end
end

-- The unit and total a row's money cells render: the live figure where the row has
-- one, else the estimate, else nothing.
function queueProvider:figures(model)
    -- A bags row the player can still price under their min price shows the figure that
    -- fell under it, which its Price from line names, and no total: nothing posts at it.
    local under = underFloorFigure(model)
    if under ~= nil then return under, nil end
    -- Any other row skipped under its min price carries the estimate it measured, a
    -- price no press would post: its cells stay empty (figureSource says why).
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
    -- The Total column stands beside the row's Qty ("20 (x2)"): it is every unit that
    -- quantity lists at the unit, where the lane's total is one press's (the bar's).
    local units = (tonumber(model.stackSize) or 0) * (tonumber(model.numStacks) or 1)
    if unit ~= nil and units > 0 then total = unit * units end
    return unit, total
end

-- The sentence a row's state stands for: the ROW's own `state` and `reason`, never the
-- word a confirm call returned (about one attempt, not the row). On the detail line
-- once the row is focused (`full`); the row carries the one-word badge.
local function rowStateText(model, full)
    -- A task list's row shown away from the house (AHPost.lua mintPlanRows' preview).
    if model.state == "blocked" and model.reason == "house_closed" then
        return label("AUC_PREVIEW_TASK", "open the auction house to post this")
    end
    if model.state == "deferred" and type(model.held) == "table" then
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
        -- The row's own sentence first: a waiting row can say more than its reason
        -- word does (a reading that could not be taken, AHPost.lua's `unreadText`).
        if type(model.sentence) == "string" and model.sentence ~= "" then
            return model.sentence
        end
        local sentence = ask("AHPostDeferText", model.reason)
        if type(sentence) == "string" then return sentence end
    end
    -- The floor's own skip. It is a SKIP rather than a refusal, so the adapter's
    -- refusal table does not carry it and the lane keeps its sentence in its own
    -- accessor — consumed here rather than re-spelled, because three homes for one
    -- word is how a player comes to believe two of them are different states.
    if model.state == "skipped" and model.reason == BBB.AH_SKIP_REASON_BELOW_MIN then
        -- A bag row names the two figures and the way past them: "the price this would
        -- post at is under your minimum" stood beside a row still showing its estimate,
        -- which is not under anything.
        -- The bar says what to do about it (STATE_TEXT.below_floor).
        local skip = type(model.skip) == "table" and model.skip or nil
        if skip ~= nil then
            local low, min = surface.coins(skip.lowestCopper), surface.coins(skip.minCopper)
            -- A min price the house's whole silver put over the max price: both figures,
            -- whatever the listing.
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
            -- The min price is the vendor's: the line names it as that.
            local vendor = tonumber(skip.vendorCopper) ~= nil and surface.coins(skip.vendorCopper)
                or nil
            if low ~= nil and vendor ~= nil then
                if tonumber(skip.ageSeconds) ~= nil then
                    return BBB.FormatLabel("AUC_SKIP_VENDOR_AGED",
                        "lowest listing %s · %s · vendor price %s", low,
                        (ageWords(skip.ageSeconds)), vendor)
                end
                return BBB.FormatLabel("AUC_SKIP_VENDOR",
                    "lowest listing %s · vendor price %s", low, vendor)
            end
            -- The listing the offered price undercuts, where the lane passed the ones
            -- under the min price over.
            local nextOver = tonumber(skip.offerCopper) ~= nil and tonumber(skip.nextCopper) ~= nil
                and surface.coins(skip.nextCopper) or nil
            -- A min price that is the vendor's price in whole silver is named as that.
            local silver = skip.vendorSilver == true
            -- A min price that is the posting rules' share of the min buyout says so, so it
            -- never reads as a figure the player typed.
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
                -- The lowest listing is a figure and names its age where the lane says
                -- it (`skip.ageSeconds`).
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
        -- The row itself goes with its word: a plan row refused at a neutral house
        -- carries the wire's `wrong_realm` and says the house is neutral.
        local sentence = ask("AHPostRowText", model.reason, model)
        -- A task the search cannot address (its item has versions no search here tells
        -- apart): the way past it, in posting's words.
        if full and model.state == "blocked" and model.searchReason == "item_key_ambiguous" then
            local post = surface.variantText(model)
            if post ~= nil then return post end
        end
        -- A refused row's OWN sentence where the lane said more than its word can (a
        -- search that cannot tell variants apart, a caged pet, an unreadable market),
        -- on the detail line only; the row's state cell still says blocked.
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
            -- A refusal that left a split portion in the bags says so beside its
            -- reason (spec 03 AUC-D10 step 8), in the lane's words, on the separator
            -- every two-sentence line here uses. The reason code cannot carry it.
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

-- A row's subline: its figure's source and age (or what it waits on), the bag count, the
-- stack shape, the duration and the sold per day estimate, in the order a narrow row gives
-- them up (the estimate, duration, stack shape, bag count; never the source and age). Every
-- figure says what it counts ("2 stacks of 20", "24 to post", "24 h listing", "16 of 24
-- listed"). Answers the whole line, its four shorter forms and the lead alone.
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
    elseif stackSize > 0 then
        shape = BBB.FormatLabel("AUC_SUB_STACKS_ONE", "stack of %d", stackSize)
    end
    -- A task row's share of the bags, beside the bag row that holds the rest: "in bags"
    -- on both read as two counts of one bag.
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

-- The In bags cell: the count, and on a task-list row its share of what the bags hold
-- where they hold more ("24 of 40"), since the bag row beside it counts the rest.
function surface.haveText(model, have)
    if have == nil then return "" end
    local total = tonumber(model.bagTotal)
    if model.source == "plan" and total ~= nil and total > have then
        return BBB.FormatLabel("AUC_HAVE_SHARE", "%d of %d", have, total)
    end
    return tostring(have)
end

-- A plan row's mark. Its terms are the task list's, so it opens no editor, and it can
-- stand beside a bag row of the same item — the task list's share and the stock the
-- bags carry over it — which read as two identical rows, one of them inexplicably
-- not editable. Nil on a row the bags made.
local function planTag(model)
    if type(model) ~= "table" or model.source ~= "plan" then return nil end
    return label("AUC_PLAN_TAG", "task list")
end

-- Which stack of the row the next press lists: on the item paths one press is one
-- stack (AUC-D5), so a row of two stacks of twenty takes two presses and the bar's
-- total is one stack's. The LAST stack of several says so too ("stack 3 of 3"): the
-- line went quiet there, and a task half listed read as one that had not begun. Nil
-- where one press lists the whole row (a commodity, one stack).
local function stackOfText(row)
    if type(row) ~= "table" or row.commodity == true then return nil end
    local size = tonumber(row.stackSize) or 0
    local stacks = tonumber(row.numStacks) or 1
    local left, press = tonumber(row.leftQty), tonumber(row.pressQty)
    if size <= 0 or stacks <= 1 or left == nil or press == nil then return nil end
    -- A row of single items one press lists several of (Retail and WoW Forever): what it
    -- lists of what is left, where that is not all of it.
    if size == 1 and row.commodity == false and ask("AHPostSeveralPerPress") == true then
        if press >= left then return nil end
        return BBB.FormatLabel("AUC_PRESS_LISTS", "lists %d of %d", press, left)
    end
    if press >= left and left >= size * stacks then return nil end
    local index = stacks - math.ceil(left / size) + 1
    if index < 1 then index = 1 end
    return BBB.FormatLabel("AUC_PRESS_STACK", "stack %d of %d", index, stacks)
end

-- The window queue's State floor (UI.List floorSample): the widest word its rows say now,
-- so the column gives back what they do not before Total drops. Off the models the last
-- refill read, never a second read of the queue.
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
-- (nil for none). `wide`: every age at its widest (surface.wideAges).
function surface.sourceForms(model, tag, wide)
    local source, tick, short, age, shortest = figureSource(model, wide)
    -- With posting switched off a row asking for the player's price would invite a price
    -- nothing can post: it says posting is paused instead.
    if surface.postingOff and model.state == "deferred" and model.reason == "needs_price" then
        source, tick, short, age = label("AUC_SUB_POSTING_PAUSED", "posting paused"), nil, nil, nil
    end
    local bare = source or ""
    local line = bare
    if tag ~= nil then line = bare ~= "" and metaText(tag, bare) or tag end
    local aged = age or short
    return line, (tag ~= nil and aged ~= nil) and metaText(tag, aged) or "", bare, short or "",
        tick, source, shortest or ""
end

local function refillQueue()
    if queueProvider.cache == nil then queueProvider.cache = newQueueCache() end
    if queueProvider.cache == nil then return queueProvider end
    -- RULE 4, again: a pane in a rowless state carries NO rows, so the list blanks
    -- every row it had. Away from the house the rows stay — the list is a preview of
    -- the bags — and carry no live figure, because the lane drops every reading when
    -- the visit ends (`AHPostVisitClosed`); what they show is the estimate, which goes
    -- with the price window on its own.
    local rows = {}
    local sectionState = BBB:AuctioningState()
    if not ROWLESS_STATES[sectionState] then rows = queueRows() end
    surface.postingOff = sectionState == "adapter_disabled"
        and (ask("ActionFamilyReleaseOff", "post") == true and "paused" or true)
    -- A run of searches is pricing the list: its waiting rows are queued for it. On Retail and
    -- WoW Forever one row's own search is no such run, so the row the page picks as the house
    -- opens turns no other row's word.
    surface.queueRunning = (sectionState == "building" or sectionState == "throttled"
        or sectionState == "waiting_coordinator")
        and (queueState().building == true or ask("AHPostRetailOrForever") ~= true)
    surface.away = sectionState == "ah_closed"
    local _, _, left = ask("WorkflowSearchBudget")
    surface.searchesSpent = left == 0
    -- The player's filter, here so every per-row cache below follows the rows shown; the
    -- head still counts every row (queueProvider.allRows).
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
    -- When the soonest age on these rows next reads differently, in seconds, nil where
    -- none is shown (armAgeTick).
    local ticking = nil
    local wideAges = surface.wideAges()
    for index, model in ipairs(rows) do
        local stackSize = tonumber(model.stackSize) or 0
        local numStacks = tonumber(model.numStacks) or 1
        local have = tonumber(model.bagShare)
        local hours = tonumber(model.durationHours)
        -- A plan row says so where the figure's source is named, in every shape.
        local tag = planTag(model)
        local source, sourceTag, bare, short, tick, lead, shortest = surface.sourceForms(model, tag)
        local wideLine, wideTag, wideBare, wideShort, _, _, wideShortest =
            surface.sourceForms(model, tag, wideAges)
        if tick ~= nil and (ticking == nil or tick < ticking) then ticking = tick end
        -- The focused row's offer names its reading's age on the detail line (offerText),
        -- which no cell of the row shows.
        if model.taskUid == selected and model.fixedCopper == nil and model.state == "deferred"
            and model.reason == "needs_price" and type(model.suggest) == "table" then
            local step = select(2, ageWords(model.suggest.ageSeconds))
            if step ~= nil and (ticking == nil or step < ticking) then ticking = step end
        end
        -- So do the focused row's other ages: what its max price was measured off, and
        -- the reading a row asking over that max price took.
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
            -- A row with no stack shape (a task the choke refused before it read one)
            -- says the task's own count, or nothing rather than "0". A commodity is one
            -- post of every unit, so it says that one count, never stacks.
            local asked = model.source == "plan" and tonumber(model.qty) or nil
            queueProvider.cache:Set(index, "qty",
                (stackSize > 0 and (model.commodity == true
                    and quantityText(stackSize * numStacks, 1)
                    or quantityText(stackSize, numStacks)))
                or (asked ~= nil and asked > 0 and tostring(math.floor(asked))) or "")
            -- What the row draws on from the bags: a bag row's free count, a plan
            -- row's own share of the item, so the two add up to what the bags hold. A
            -- plan row's share says what it is a share of ("24 of 40").
            queueProvider.cache:Set(index, "have", surface.haveText(model, have))
            queueProvider.cache:Set(index, "duration",
                hours ~= nil and durationText(hours) or "")
            queueProvider.cache:Set(index, "source", source)
            -- The cell's shorter forms (surface.SOURCE_SHORTER), and every form again at
            -- the widest age (surface.SOURCE_SHORTER_WIDE).
            queueProvider.cache:Set(index, "sourceTag", sourceTag)
            queueProvider.cache:Set(index, "source2", bare)
            queueProvider.cache:Set(index, "source3", short)
            queueProvider.cache:Set(index, "source4", shortest)
            queueProvider.cache:Set(index, "sourceWide", wideLine)
            queueProvider.cache:Set(index, "sourceTagWide", wideTag)
            queueProvider.cache:Set(index, "source2Wide", wideBare)
            queueProvider.cache:Set(index, "source3Wide", wideShort)
            queueProvider.cache:Set(index, "source4Wide", wideShortest)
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

-- ── The bags list's filter (Retail and WoW Forever) ─────────────────────────
--
-- A name and a state the player picks, held for the session only and shared by every
-- mount. A filter only hides rows: the focused row always stays in the list, the advance
-- after a post never lands on a hidden one (advanceAfterPost), and the head still counts
-- every row.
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

-- The name a row's item cell draws: its version's, the client's for its item, else the
-- task's own words.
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

-- The rows the filter shows, the focused one always among them.
function surface.filterRows(rows)
    if not surface.filterActive() then return rows end
    local out = {}
    for _, model in ipairs(rows) do
        if model.taskUid == selected or surface.filterPasses(model) then out[#out + 1] = model end
    end
    return out
end

-- Whether the filter row stands under pane 2's head: rows to filter, on a client it is
-- offered on, in the dock's column, the auction house's pane or the window (the legacy
-- house's well, the other wide mount, is a Classic one), with the list (not the posting
-- rules) shown.
function surface.filterShown(view)
    local all = queueProvider.allRows
    return (view.mode ~= "wide" or surface.inPane(view)) and surface.filterOffered()
        and not rulesOpen and type(all) == "table" and #all > 0
end

-- What the filter row adds to the dock's column, where it is offered.
function surface.filterNeed()
    if not surface.filterOffered() then return 0 end
    return surface.pressHeight("dock") + themeSpace("sm", 4)
end

-- What the player typed or picked: the next paint filters by it, on every mount.
function surface.setFilter(query, state)
    local changed, ours = false, selected ~= nil and selected == surface.ownPick
    if query ~= nil then
        -- A name the player typed: the row is theirs to pick.
        surface.buildPick, surface.openPick, surface.ownPick = nil, nil, nil
        local raw = tostring(query)
        local folded = UI.SearchFold((raw:gsub("^%s+", ""):gsub("%s+$", "")))
        surface.filterRaw = raw
        if folded ~= surface.filterQuery then surface.filterQuery, changed = folded, true end
    end
    if state ~= nil and state ~= surface.filterState then
        surface.filterState, changed = state, true
    end
    -- A row the page picked itself is no reason to show it among rows it does not match.
    local row = changed and ours and ask("AHPostRow", selected) or nil
    if type(row) == "table" and not surface.filterPasses(row) then
        surface.ownPick = nil
        moveFocus(nil, true)
    end
    if changed then BBB:AuctioningRefresh() end
    return changed
end

-- A Market jump narrows the list without picking, pricing or posting a row.
function BBB:AuctioningShowItem(itemId)
    if type(itemId) ~= "number" or not surface.filterOffered() then return false end
    local name = surface.rowName({ itemId = itemId })
    if not name or (rulesOpen and self:AuctioningToggleRules(false)) then return false end
    surface.releaseSearchFocus()
    if selected then moveFocus(nil, false) end
    if not surface.setFilter(name, "all") then self:AuctioningRefresh() end
    return true
end

-- The filter row shown or put away, and its two controls saying the filter in force (the
-- other mount's box may be the one the player typed in).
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

-- The filter row: a box over the item names and the state picker at its right, the
-- picker as wide as its widest word.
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
        -- A shift-clicked item: the box shows its name, which is the filter.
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

-- THE AGES MOVE: a shown list naming a reading's age repaints itself when the soonest
-- of its age words next reads differently (ageStep). A REPAINT, never an action. One
-- pending tick, moved earlier when a paint needs one sooner (a later one is left to the
-- repaint the earlier one makes); a paint over no visible mount arms none.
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
    -- A tick past its own instant that never fired is no tick at all.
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

-- The ids both lists carry right now, refilled in place.
local function noteDisplayed()
    for id in pairs(displayedItems) do displayedItems[id] = nil end
    for _, model in ipairs(myProvider.rows) do
        if model.itemId ~= nil then displayedItems[model.itemId] = true end
    end
    for _, model in ipairs(queueProvider.allRows or queueProvider.rows) do
        if model.itemId ~= nil then displayedItems[model.itemId] = true end
    end
end

-- THE CHECK CAN CHANGE A ROW'S WORD WITH NO EVENT OF THE GAME'S (a lookup the house never answers
-- is given up by the clock), and the Undercuts tab counts it at once (Undercuts.lua): this list is
-- drawn again in the same frame, and as it opens, where a word it shows is no longer the one it
-- would say. Retail and WoW Forever.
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

-- The lane's refusal words mapped onto the diff panel's closed reason set
-- (UI/Confirm.lua), only where they MEAN the same; anything else renders the generic
-- review.
local DIFF_REASON_FOR = {
    plan_stale = "plan_stale",
    wrong_realm = "realm_changed",
    price_stale = "price_changed",
    price_moved = "price_changed",
    -- A row whose figure aged past the display bound between the paint and the
    -- click: the price on the bar is no longer the one the lane would post at.
    not_priced = "price_changed",
    cap_exceeded = "cap_exceeded",
    qty_short = "qty_changed",
    -- Another row of this queue took the stock this one was counting on.
    reserved = "qty_changed",
    item_absent = "item_changed",
    revalidation_diff = "quote_changed",
    -- A latched shortfall and a reduced cap are latches the acceptance press answers,
    -- so they name a reason.
    shortfall = "qty_changed",
    cap_reduced = "cap_exceeded",
}

-- Which field each latched difference moved and how its two figures render: the lane's
-- `row.diff` is `{ kind, was, now }`, drawn as one field. A shortfall and a reduced cap
-- are COUNTS, never money.
local DIFF_FIELD_FOR = {
    shortfall = { key = "qty", kind = "count" },
    price_moved = { key = "unitPrice", kind = "money" },
    cap_reduced = { key = "cap", kind = "count" },
}

-- The diff a latched difference stands for: its reason and its one field.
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

-- A pane's head row: its title on the left and its counters on the right, one bounded
-- line cut short with its whole self in a tooltip. The title stands at the nested-head
-- step Cancel scan's head wears under the dock's tab.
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
    -- The handle the CONTAINER keeps, and it is what makes the fences able to see
    -- this pane at all: every price walk in the suite follows non-underscore handles
    -- down from the frame it was given.
    view.container.myPane = pane
    local rowHeight = buildHead(pane, TEXT.myAuctions)
    pane.list = UI.List(pane, {
        height = UI.AUCTIONING_MY_HEIGHT,
        -- The pane's own note carries this list's empty sentence, and the list is
        -- hidden while it does: an empty list is a header over nothing.
        emptyState = {},
        selectionMode = "none",
        -- An Undercut one opens Undercuts with that auction picked (Retail and WoW Forever).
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
    -- The fold press, at the head's right, shown only where the pane folds (relayout).
    pane.toggle = UI.Button(pane, {
        kind = "ghost", width = 80, minWidth = 60, height = surface.pressHeight(view.kind),
        key = "AUC_MY_SHOW", fallback = "Show",
        point = { "RIGHT", pane, "TOPRIGHT", 0, -rowHeight / 2 },
        onClick = function() BBB:AuctioningToggleMyAuctions(nil, view) end,
    })
    call(pane.toggle, "Hide")
    return pane
end

-- Whether the filter hides every row there is.
function surface.filterHidesAll()
    local all = queueProvider.allRows
    return type(all) == "table" and #all > 0 and #queueProvider.rows == 0
end

function surface.queueEmptyTitle()
    if surface.filterHidesAll() then return label("UI_LIST_NO_MATCH_TITLE", "No matches") end
    return TEXT.emptyTitle()
end

-- The queue's empty sentence is whatever state pane 2 is in, resolved when the list
-- paints its empty view rather than captured when the list was built; it stands alone
-- there, so it opens on a capital where the bar's title would have led it.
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
    -- The counters' hover, over the line while it says how many searches are left or the
    -- item lock leaves something out (surface.placeCountsHover): a frame of its own, since a
    -- text region takes no pointer.
    pane.countsHover = UI.Frame(pane, {})
    if pane.countsHover ~= nil then
        call(pane.countsHover, "EnableMouse", true)
        call(pane.countsHover, "SetScript", "OnEnter", function(owner) surface.countsEnter(owner) end)
        call(pane.countsHover, "SetScript", "OnLeave", function(owner) surface.countsLeave(owner) end)
        call(pane.countsHover, "Hide")
    end
    pane.list = UI.List(pane, {
        height = UI.AUCTIONING_QUEUE_HEIGHT,
        -- The section's own empty title ("Nothing to post"), so the view says what
        -- there is none of over the sentence saying why: the shared "Nothing here yet"
        -- said nothing the sentence did not.
        emptyState = { titleResolver = surface.queueEmptyTitle, becauseResolver = queueEmptyText },
        -- The pane's own state: centred in the well the list fills, not at its top.
        stateFill = true, columnsId = "auctioning",
        point = {
            { "TOPLEFT", pane, "TOPLEFT", 0, -rowHeight },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 },
        },
        -- On Retail and WoW Forever a click on the row already picked keeps it picked, so a
        -- double-click leaves the row and its editor as one click did. Over a press its last
        -- post spent, or a row the page picked by itself, that click is the player's fresh pick
        -- of the row, and arms it as one.
        keepsPick = function(uid)
            if ask("AHPostRetailOrForever") ~= true then return false end
            if uid ~= nil and uid == selected and (spent[uid] or uid == surface.ownPick) then
                surface.noteActive()
                focusRow(uid, true)
            end
            return true
        end,
        -- The list announces a selection by handing back ITSELF, so the ids are read
        -- off it rather than expected as an argument — a callback reading its
        -- argument as the array would index the LIST FRAME, get nil, and release the
        -- focus on every click.
        onSelectionChanged = function(list)
            local uid
            if type(list) == "table" and type(list.Selection) == "function" then
                local ok, ids = pcall(list.Selection, list)
                if ok and type(ids) == "table" then uid = ids[1] end
            end
            -- The mirror below re-states a focus the list already shows; it is not
            -- the player choosing again.
            if uid == selected then return end
            surface.noteActive()
            focusRow(uid, true)
        end,
    })
    -- THE STACK'S FILL: pane 2 hands its list the whole height under its head. The list
    -- draws whole rows from its top and its well runs to the pane's foot (UI.List).
    function pane:SetListSize(width, height)
        local h = tonumber(height)
        if h ~= nil then call(self, "SetHeight", h) end
        -- Kept, so a change of row height alone (the compact list's second line,
        -- paintView) sizes the list again without waiting for the stack to move.
        self._sizeW, self._sizeH = width, h or self._sizeH
        if self.list ~= nil and h ~= nil then
            -- Under the head, which takes a second line where its counters need one
            -- (fitQueueHead).
            local listHeight = h - (self._headHeight or rowHeight)
            if listHeight < 0 then listHeight = 0 end
            call(self.list, "SetListSize", width, listHeight)
        end
    end
    return pane
end

-- ── The focused bag row's editor (rule 9) ───────────────────────────────────

-- The editor's own captions, one home each.
local EDIT_TEXT = {
    price = function() return label("AUC_EDIT_PRICE", "Price") end,
    priceHint = function() return label("AUC_EDIT_PRICE_HINT", "type a price") end,
    stack = function() return label("AUC_EDIT_STACK", "Stack") end,
    quantity = function() return label("AUC_EDIT_QUANTITY", "Quantity") end,
    stacks = function() return label("AUC_EDIT_STACKS", "Stacks") end,
    duration = function() return label("AUC_EDIT_DURATION", "Duration") end,
}

-- The duration words, wherever a word stands for a code: the dropdowns' own words
-- where the client cannot say its hours. Spelled once here, as resolvers.
local DURATION_WORD = {
    short = function() return label("AUC_DURATION_SHORT", "Short") end,
    medium = function() return label("AUC_DURATION_MEDIUM", "Medium") end,
    long = function() return label("AUC_DURATION_LONG", "Long") end,
}

-- The three durations in this client's own hours, read at call time from the lane's one
-- mapping (`BBB:AHPostDuration`): "Medium" is 8 h on one house and 24 h on another. The
-- word only where it answers none.
local DURATION_ITEMS = {}
for _, code in ipairs({ "short", "medium", "long" }) do
    DURATION_ITEMS[#DURATION_ITEMS + 1] = { id = code, text = function()
        local _, hours = ask("AHPostDuration", code)
        if tonumber(hours) then return durationText(tonumber(hours)) end
        return DURATION_WORD[code]()
    end }
end

-- The lines the editor takes at a width: one where the whole row of controls fits,
-- two where the price and the stack shape each take a line, three in the dock's
-- companion column.
UI.AUCTIONING_EDITOR_ONE_LINE = 840
UI.AUCTIONING_EDITOR_TWO_LINES = 480

-- What the coin echo of a typed amount takes on the editor's one line.
UI.AUCTIONING_ECHO_ROOM = 96

local function editorLines(width, mode)
    if mode == "compact" then return 3 end
    local w = tonumber(width)
    if w == nil or w >= UI.AUCTIONING_EDITOR_ONE_LINE then return 1 end
    if w >= UI.AUCTIONING_EDITOR_TWO_LINES then return 2 end
    return 3
end

-- Is a press on any mount waiting on the game? An edit then would move figures a
-- post is already being made at, so it is refused and the editor repainted.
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

-- The sentence an edit the lane refused without one says.
local function defaultEditRefusal()
    return label("AUC_DEFAULT_REFUSED_INVALID",
        "That is not a value this setting takes. Nothing was changed.")
end

-- Hand one edit to the lane and repaint; never while a paint writes the controls, and
-- never under a press waiting on the game. AN EDIT BELONGS TO THE ROW IT WAS TYPED FOR:
-- `uid` is the row the editor was painted over (`editor._uid`), since a WoW edit box
-- keeps focus when the player clicks another row; an edit whose row is no longer
-- selected is dropped, and the focus is released before any selection moves
-- (releaseEditorFocus). `typed`: a figure committed as it is typed (surface.typedPrice),
-- which waits out a press in flight as the draft it is; its refusal is the caller's to
-- say (answered second, the lane's sentence), and the caller repaints.
local function commitTerms(terms, uid, typed)
    if painting or selected == nil or uid == nil or uid ~= selected then return false end
    surface.noteActive()
    surface.ownPick = nil
    if typed and pressInFlight() then return false end
    -- The player's own press on the focused row means the last post's record has been
    -- read (sectionLine keeps it until the player presses or picks again).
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

-- The price box's own commit (Enter, or leaving the box). An unchanged box commits
-- nothing, an EMPTY box means "use the suggested price", and an unreadable amount
-- commits nothing (the box's echo says so).
local function commitPrice(box, editor, fromEnter)
    if painting or type(box) ~= "table" or type(editor) ~= "table" then return end
    local copper, valid = box:Reparse()
    if not valid then return end
    if copper == nil then
        surface.emptyLetGo(editor, box, commitTerms({ unitCopper = false }, editor._uid))
        return
    end
    -- Enter over the price on offer TAKES it, like the offer's own press; merely
    -- leaving the box does not — a player who clicked into it and then picked another
    -- row has chosen nothing.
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
    -- A house that posts whole silver took the figure rounded down, which may be the one
    -- the box was last painted with: the box is painted again, with what the lane took.
    local grain = tonumber((ask("AHPostPriceGrain"))) or 1
    if grain > 1 and copper % grain ~= 0 and box:GetCopper() == copper then
        box._painted = nil
        scheduleRefresh()
    end
end

-- A price the player's own press takes over the price box ("Use this price", "Use
-- suggested"). On Retail and WoW Forever the box first lets go of the keyboard without
-- committing what it held, and its draft goes, so the repaint writes the price the row
-- took into it and the next press posts that price.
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
    -- Noted before the commit, whose repaint reads it.
    local uid = editor._uid
    local was = uid ~= nil and surface.tookUnder[uid] or nil
    if type(terms) == "table" and terms.unitCopper then
        surface.noteTook(uid, terms.unitCopper, editor._floorMin)
    end
    local ok = commitTerms(terms, uid)
    if not ok and uid ~= nil then surface.tookUnder[uid] = was end
    return ok
end

-- BY ROW (the task's uid): the price a bag row under its min price took from the editor (its
-- offer's press, a step, Enter over the offer) and that min price, on Retail and WoW Forever.
-- While its reading still lists the item under that min price, a row that took the min price
-- itself has no suggested price to go back to.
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

-- Hide over the focused bag row, greyed with its reason while the list is full.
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

-- The press: the row leaves the list at once, with no confirmation, since it moves no
-- money and Settings shows it again. The focus moves on by advanceAfterPost's rule, from
-- where the row stood. The Hide that takes its place under the pointer acts only once it
-- has stood UI.CONFIRM_SETTLE_SECONDS, so a double-click hides one item.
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

-- The editor's own boxes holding the keyboard, on every mount: the bags list's search box is the
-- player's to leave, and keeps the keyboard through a post and the move after it.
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

-- Let go of the editor's keyboard focus on every mount, BEFORE the selection or the
-- panel moves: the box's own OnEditFocusLost commits to its row (commitTerms), and the
-- next paint writes into boxes nobody is typing in.
releaseEditorFocus = function()
    for _, box in ipairs(surface.typingBoxes()) do call(box, "ClearFocus") end
end

local buildEditorControls

-- One Tab order over a form's boxes (UI.ChainFocus), from a list that may hold a
-- missing control (a widget the client could not build, or one this client has none of)
-- as `false`; `slots` is the list's length where it is over four.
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

-- The echo reads back a TYPED amount only: shown while the box reads an amount other
-- than the one it was painted with, emptied while hidden (rule 4). Text no money reading
-- accepts (`invalid`) shows the warn mark in its place instead. The two presses after
-- it close up to the box while both are away.
function surface.showEcho(editor, copper, invalid)
    local echo = editor.priceEcho
    if type(echo) ~= "table" then return false end
    local box = editor.price
    local painted = type(box) == "table" and box._painted or nil
    local shown = copper ~= nil and copper ~= painted
    invalid = invalid == true
    -- Coin boxes say the amount themselves: neither echo is drawn beside them, though the
    -- typed amount still stands (surface.priceDraft).
    local drawn = shown and not surface.inCoins(box)
    -- A bare number is copper (BBB:ParseMoneyText): its echo spells every coin in the
    -- client's letters ("0g 0s 15c"), so a figure meant as gold reads as what it is.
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

-- The price box's text colour: muted for a figure only on offer, the text's own colour
-- otherwise. Latched, so a repaint writes nothing.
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

-- Whether the focused row's price box, on a mount the player can see, holds text no
-- money reading accepts: a press over it would post the figure it was armed over.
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

-- Whether the focused row's price box holds an amount the player typed and has not set
-- (its echo is up): the press still stands over the figure it was armed with.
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
-- A figure the player types into the focused row's price, stack or stacks box is the
-- row's as it is typed, through the commit Enter makes, so the bar and the press always
-- show what the boxes show; the press re-armed over it waits out the dwell from the last
-- keystroke (surface.settleFor), so a click never lands on a figure that appeared under
-- it. Nothing here writes the box, moves its caret, takes its keyboard or sends the game
-- a message. A price the house would round stays a draft its press stops on (boxStop),
-- and a figure the lane does not take is HELD: the press stands down under the lane's own
-- reason until the box reads again (surface.draftHeld).

-- Whether `box` is the player typing into the focused row's editor on these clients.
function surface.typing(editor, box)
    if painting or type(editor) ~= "table" or type(box) ~= "table" then return false end
    if editor._uid == nil or editor._uid ~= selected then return false end
    if ask("AHPostRetailOrForever") ~= true then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused == true
end

-- The price box's keystroke. Answers whether it repainted.
function surface.typedPrice(editor, copper, valid)
    local box = editor.price
    if not surface.typing(editor, box) then return false end
    -- Every figure typed is the player at the surface, whichever box the field has now.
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

-- An emptied price box let go: the suggested price where the lane took it, else (a post of
-- the item still confirming) a draft the press stands down on, so no press posts the typed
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

-- On Retail and WoW Forever, whether the price box reads the price its row already has:
-- a figure committed as it was typed is no draft, and letting go does not commit it again.
function surface.priceTaken(editor)
    if ask("AHPostRetailOrForever") ~= true then return false end
    local row = ask("AHPostRow", editor._uid)
    local ok, copper = pcall(function() return editor.price:GetCopper() end)
    return ok and copper ~= nil and type(row) == "table" and row.fixedCopper == copper
end

-- A stepper box's keystroke, `key` the term it sets.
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
    local taken, sentence = commitTerms({ [key] = value or 0 }, editor._uid, true)
    if not taken then
        return surface.holdDraft(editor, handle, box, sentence or defaultEditRefusal(), false)
    end
    return surface.holdDraft(editor, handle, box, nil, true)
end

-- Letting go of a stepper's box gives back the number its stepper holds where what was
-- typed is not one it takes: the draft that held the press goes with it, and the bar is
-- drawn again (Retail and WoW Forever).
function surface.countLetGo(editor, handle)
    local draft = editor._draft
    if type(draft) ~= "table" or draft.handle ~= handle then return end
    editor._draft = nil
    scheduleRefresh()
end

-- Escape in a stepper's box takes back what was typed: the row goes back to the number the
-- stepper held before it, which the box shows again (Retail and WoW Forever).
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
function surface.takeTypedDraft()
    if ask("AHPostRetailOrForever") ~= true or pressInFlight() then return end
    for _, view in ipairs(views) do
        local editor = type(view.detail) == "table" and view.detail.editor or nil
        if type(editor) == "table" and editor._uid ~= nil and editor._uid == selected then
            local price = editor.price
            if surface.typing(editor, price) then
                local read, copper, valid = pcall(function() return price:Reparse() end)
                if read then surface.typedPrice(editor, copper, valid) end
            end
            for handle, key in pairs({ stack = "stackSize", stacks = "numStacks" }) do
                local stepper = editor[handle]
                local box = type(stepper) == "table" and stepper.box or nil
                if box ~= nil and surface.typing(editor, box) then
                    surface.typedCount(editor, handle, key, box)
                end
            end
        end
    end
end

-- A stepper's own commit (Enter, leaving the box, a step). On these clients a value its
-- box already committed as it was typed is not committed again: a second commit of the
-- same terms would drop a difference the bar stands on.
function surface.commitCount(editor, key, value)
    if ask("AHPostRetailOrForever") == true then
        local row = ask("AHPostRow", editor._uid)
        if type(row) == "table" and row[key] == value then return false end
    end
    return commitTerms({ [key] = value }, editor._uid)
end

-- Hold `sentence` as the draft `handle`'s box stands on, or let go of that box's draft
-- (nil), and repaint where the draft moved or terms were `committed`. `focused`: a draft
-- that stands only while the player types in the box (an empty price box, which leaving
-- takes as the suggested price).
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

-- The draft the row's editor holds on a mount the player can see, or nil. A draft whose
-- box no longer holds its text, or that needed the keyboard the box has let go, is let
-- go here.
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

-- Nothing arms over a held draft, and a press armed or stopped before it, or one still
-- showing the post it ended on, stands down: what the boxes show is not what it would post.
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
    -- The controls announce their construction values (the dropdown selects its first
    -- item as it is built); none of that is the player editing anything.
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
    -- THE ECHO IS THE EDITOR'S OWN. The box's built-in echo hangs outside the box it
    -- is parented to; this one is the editor's child, placed after the box, and says
    -- the same thing — the amount the box read, in coins.
    editor.priceEcho = UI.MoneyText(editor, { mode = "table", justify = "LEFT", pad = false })
    editor.priceEchoBare = UI.MoneyText(editor, { icons = false, justify = "LEFT", pad = false })
    call(editor.priceEchoBare, "Hide")
    -- The echo's stand-in while the box holds text no money reading accepts: the warn
    -- mark and a word, never the colour alone.
    editor.priceInvalid = UI.Badge(editor, { wordColor = "text" })
    call(editor.priceInvalid, "Hide")
    editor.price = UI.MoneyInput(editor, {
        width = surface.PRICE_BOX_WIDTH, height = editor._press,
        -- The coin boxes and the one box differ in width: the editor lays out again.
        onMode = function() scheduleRefresh() end,
        onEnter = function() commitPrice(editor.price, editor, true) end,
        onChange = function(copper, valid)
            -- What the player types is theirs, in full colour.
            if not painting then surface.boxTone(editor, false) end
            local draft, bad = editor._echoShown, editor._invalidShown
            surface.showEcho(editor, valid and copper or nil, not valid)
            if not painting and surface.typedPrice(editor, copper, valid) then return end
            -- The bar and the detail line say what the box now holds (sectionLine,
            -- paintDetail): one repaint when that flips, never one per keystroke.
            if not painting and (draft ~= editor._echoShown or bad ~= editor._invalidShown) then
                scheduleRefresh()
            end
        end,
    })
    if editor.price ~= nil then
        call(editor.price.echo, "Hide")
        -- A hint with no figure in it: the box's own example amount would put digits
        -- on the tree that describe nothing the player owns or the market holds.
        if editor.price.placeholder then
            editor.price.placeholder:SetResolver(EDIT_TEXT.priceHint)
        end
        -- Hooked, not replaced: the box's own handlers keep running (the kit's focus
        -- edge among them), and leaving it commits what was typed.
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
    -- The offer's own press, beside a row nothing else prices: the figure the lowest
    -- listing less the undercut comes to becomes the player's price, which is what
    -- the next press posts (AHPost.lua `suggestionFor`). Nothing is posted by it.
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
    })
    -- The picked row's estimate where its list laid no Sold/day column (surface.paintEditorSold).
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
    -- What the player types in a stepper's box is the row's as it is typed, as in the price
    -- box (surface.typedCount).
    for handle, key in pairs({ stack = "stackSize", stacks = "numStacks" }) do
        local box = type(editor[handle]) == "table" and editor[handle].box or nil
        if box ~= nil then
            -- Only the player's own keystroke: a box the stepper rewrites is no typing.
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
    -- Tab and Shift-Tab walk the editor's three boxes in reading order (price, stack,
    -- stacks), skipping one a commodity hides; leaving a box commits it, as a click
    -- away does.
    surface.chainBoxes({ editor.price, type(editor.stack) == "table" and editor.stack.box,
        type(editor.stacks) == "table" and editor.stacks.box })
end

-- Place the editor's controls for `lines` lines: each control anchored to the one
-- before it, so a caption that grew (a translation) pushes the rest along instead of
-- running under it. `quantityOnly` is a commodity's shape: one quantity, no stacks.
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
    -- ONE LEFT EDGE FOR THE CONTROLS: where the captions stand in a column they take the
    -- widest one's width; on one line each keeps its own.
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
    -- The offer's press takes the reset's place: a row shows one or the other (a
    -- typed price has nothing on offer, an offered one nothing to take back). Both
    -- follow the echo (or the unreadable mark) while it stands, the box otherwise.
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
    -- Hide at the duration's line's right end, away from the post's own controls.
    if editor.hide ~= nil then
        call(editor.hide, "ClearAllPoints")
        call(editor.hide, "SetPoint", "RIGHT", editor, "TOPRIGHT", 0, -(lines - 0.5) * line)
    end
    -- The estimate at the price line's right end, over Hide.
    call(editor.sold, "ClearAllPoints")
    call(editor.sold, "SetPoint", "RIGHT", editor, "TOPRIGHT", 0, -0.5 * line)
    call(editor.soldLabel, "ClearAllPoints")
    call(editor.soldLabel, "SetPoint", "RIGHT", editor.sold, "LEFT", -gap, 0)
    call(editor, "SetHeight", lines * line)
end

-- What the duration's line holds before Hide at `lines` lines, measured as layoutEditor
-- places it: on one line the price's own controls too, with room for the coin echo a
-- typed amount puts up.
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

-- What the price's line holds on a line of its own, at its widest: its caption in the
-- captions' column, the box, the coin echo a typed amount puts up and the wider of the two
-- presses after it, whichever stands.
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

-- THE PICKED ROW'S ESTIMATE ON ITS DETAIL (Retail and WoW Forever): where the row's list laid
-- no Sold/day column, the price line's free right end says it under the tooltip's own term,
-- the cell's words beside it. Drawn only where that line is the price's alone and holds it
-- beside the price's controls at their widest, so it moves nothing and no typing reaches it;
-- else the row's hover says it (queueProvider:hoverLines). Display only.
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

-- The editor's lines at `width`: one more wherever the duration's line, with Hide where
-- it stands, has no room at the controls' own widths (a stepper widens for its largest
-- value), three at most.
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

-- ── The posting rules: the local default operation ──────────────────────────
--
-- The defaults are EDITABLE (the undercut, the undercut where the house posts whole
-- silver, the floor and ceiling as percents of market value, the floor's share of the min
-- buyout where the lane holds the min price to it, the vendor-price floor, the duration:
-- `db.profile.auctioning`, AHPost.lua's `AuctioningDefaults`). Edited HERE,
-- never in the window's Settings section, which carries no price control (GUARD 18's
-- in-game half). The panel takes pane 2's place while open.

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
    -- The unit the percent steppers count in; the sign is the code's, so no translation
    -- carries a bare "%" its checks would read as a format conversion.
    percent = function() return "% " .. label("AUC_RULES_OF_VALUE", "of value") end,
    -- Where the min price is also a share of the min buyout (BBB:AuctioningFloorOffBuyout):
    -- that share's unit, and the caption the share of value then stands under.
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

-- A realm with no price source (Classic Era in China): nothing delivered or scanned
-- prices the bags, so the note goes on to say where prices come from there.
function RULE_TEXT.noPool()
    return RULE_TEXT.note() .. " " .. label("AUC_RULES_ERA_NOTE",
        "On this version prices come from live listings and your last posted price.")
end

-- Whether no market value or banked scan prices an item on this realm: no price pool,
-- and no own sweep either (LocalSweepOnlyMarket). An unresolved region is not an answer.
function surface.noValueSource()
    if ask("GetUploadRegionKey") == nil then return false end
    return ask("HasPricePool") == false and ask("LocalSweepOnlyMarket") ~= true
end

-- The lane's own sentence for a rule it refused, said under the rules until the next
-- edit succeeds.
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

-- The editor's captions' measured words, for the layout's key.
function surface.captionsKey(editor)
    local key = ""
    for _, region in ipairs({ editor.priceLabel, editor.stackLabel, editor.stacksLabel,
        editor.durationLabel }) do
        key = key .. ":" .. math.ceil(UI.TextWidth(region, 0))
    end
    return key
end

-- The editor's one price box (Settings' Price entry in copper): as wide as its hint where a
-- translation makes the hint wider, whether or not the hint shows, so typing moves nothing.
-- The coin boxes keep the kit's width.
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

-- Whether a money box is the kit's coin boxes (UI.MoneyInCoins), and the width it takes:
-- theirs, else `single`, the one box's.
function surface.inCoins(box)
    return type(UI.MoneyInCoins) == "function" and UI.MoneyInCoins(box) == true
end

function surface.moneyWidth(box, single)
    if type(UI.MoneyInputWidth) ~= "function" then return single end
    return UI.MoneyInputWidth(box, single) or single
end

-- Each money rule's row as wide as its box, the grid laid out again where one moved.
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

-- A money rule's commit: an amount the box reads, and a change. An empty box or an
-- unreadable one changes nothing (the box's own echo says what it cannot read).
local function commitMoneyRule(field, box)
    if painting or type(box) ~= "table" then return end
    local copper, valid = box:Reparse()
    if not valid or copper == nil or copper == box._painted then return end
    commitRule(field, copper)
end

-- A money rule's echo, by the editor's rule (surface.showEcho): the coins read back an
-- amount the player is typing, never the stored figure the box already holds.
function surface.ruleEcho(echo, box, copper)
    if type(echo) ~= "table" then return false end
    local painted = type(box) == "table" and box._painted or nil
    local shown = copper ~= nil and copper ~= painted and not surface.inCoins(box)
    echo:SetCopper(shown and copper or nil)
    call(echo, shown and "Show" or "Hide")
    return shown
end

-- What a value is, said on the hover of every "% of value" (the rules' only help).
function surface.rulesNote()
    return surface.noValueSource() and RULE_TEXT.noPool() or RULE_TEXT.note()
end

-- The rules are one form on two grids (UI.FieldRows), the floor's rules and then the
-- max price and the duration: one over the other they share one caption column and stand
-- as one grid did, and in the auction house's pane they stand side by side (layoutRules).
local function buildRulesControls(rules)
    local header = rules._press or themeRow("header", 22)
    for _, handle in ipairs({ "grid", "grid2" }) do
        rules[handle] = UI.FieldRows(rules, { density = rules._density or "header", gap = "xs",
            labelMin = 96,
            point = { "TOPLEFT", rules, "TOPLEFT", 0, 0 } })
    end
    local grid, more = rules.grid, rules.grid2
    -- Each money rule's echo is the panel's own child, for the reason the editor's is.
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
            -- Hooked, not replaced: the box's own handlers keep running (the kit's
            -- focus edge among them), and leaving it commits what was typed.
            call(box, "HookScript", "OnEditFocusLost", function(self)
                commitMoneyRule(field, self)
            end)
            call(echo, "SetPoint", "LEFT", box, "RIGHT", themeSpace("sm", 4), 0)
            call(echo, "Hide")
            -- What an undercut of 0 does, on the clients where 0 is the default.
            if ask("AHPostRetailOrForever") == true and type(UI.AttachTooltip) == "function" then
                UI.AttachTooltip(box, { bodyFn = RULE_TEXT.undercutTip })
            end
        end
    end
    -- Built only on a client whose lane ever holds the min price to the min buyout, so
    -- every other client's panel is the frames it was.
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
            -- The words take no pointer: a frame of their own carries their hover.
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
    -- The vendor floor's caption is part of its press (UI.CheckBox's row shape): a
    -- click on the words ticks it, where a separate label beside an empty box did not.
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
        -- The captions under their old handles, for whatever reads them by name.
        rules.undercutLabel = grid.copper and grid.copper.label or nil
        rules.silverLabel = grid.silver and grid.silver.label or nil
        rules.buyoutLabel = grid.buyout and grid.buyout.label or nil
        rules.floorLabel = grid.floor and grid.floor.label or nil
        rules.ceilingLabel = more.ceiling and more.ceiling.label or nil
        rules.durationLabel = more.duration and more.duration.label or nil
    end
    -- A REFUSED RULE LOOKS REFUSED: the lane's sentence on its own line under the rules,
    -- the warn mark before it (glyph and hue), in the high text colour.
    rules.refusalMark = UI.Badge(rules, { width = 16, state = "warn" })
    rules.refusal = UI.TextBlock(rules, { maxLines = 3, font = "small", color = "text.hi" })
    call(rules.refusalMark, "Hide")
    call(rules.refusal, "Hide")
end

local function buildRules(view)
    local pane = view.queuePane
    if type(pane) ~= "table" then return nil end
    -- The form stands on a card in the list's place, as the list stood in its well: one
    -- without its drop, since it reaches the pane's foot.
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
    -- The controls were built holding their construction values; the first paint of
    -- a closed panel empties them.
    rules._painted = true
    -- The press that opens and closes it, at the head's right, as wide as its own
    -- word (a translation's longer one included): the counters beside it keep every
    -- unit the press does not need.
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

-- Place the rules for `width`, `pad` inside the card's edge (surface.detailPad): the
-- two grids one over the other (only the undercut this house posts under takes a row,
-- paintRules), then a refused rule's line. `beside`: the auction house's pane, whose
-- width stands the second grid and the vendor floor's row beside the first.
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
    -- Side by side only at a width the client has given: one over the other before it.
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
        -- One over the other the two grids keep one caption column; beside, each its own.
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
        -- From the well's top, as the list's rows stand in it.
        call(more, "SetPoint", "TOPLEFT", rules, "TOPLEFT", x, -pad)
    end
    local header = rules._press or themeRow("header", 22)
    -- The vendor floor's check row under the grids, across the panel's whole width (in
    -- the pane, its column's): its words are its own caption, and in the controls'
    -- column a translation or a larger text scale cut them.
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
    -- A block's own height at the panel's width, measured where it stands.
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
    -- The room before the refusal is its own to close up in a panel too short to stand it
    -- a whole step under the rules (the line keeps the room inside its own row): it is the
    -- panel's last line and ends inside it.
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

--- Open or close the posting rules (`open` nil toggles). Opening lets go of the
--- focused row: the rules take the list's place, and a press armed over a row the
--- player cannot see would be a press nobody chose.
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

-- Paint the rules from the lane's own reading of them (never a copy of ours), with
-- the list put away while they are open and brought back when they close.
local function paintRules(view)
    local pane = view.queuePane
    local rules = type(pane) == "table" and pane.rules or nil
    if type(rules) ~= "table" then return end
    local toggle = pane.rulesToggle
    -- In the auction house's pane the open rules stand in the list's well, and the way
    -- back is the press under it (surface.rulesBack).
    local inPane = surface.inPane(view)
    if toggle ~= nil then
        -- The press fits its own word (`fit`), so the counters beside it keep every
        -- unit it does not need.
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
        -- Rule 4: a closed panel carries no figure. Its boxes are emptied and painted
        -- again from the stored rules the next time it opens.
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
    -- ONE UNDERCUT, the one this client posts under: the lane undercuts by copper where
    -- the house takes copper and by silver where it does not (AHPost.lua `localBlock`,
    -- AHCancel.lua). A client whose grain cannot be read shows both.
    local grain = ask("AHPostPriceGrain")
    local applies = nil
    if type(grain) == "number" then applies = grain > 1 and "silver" or "copper" end
    rules._undercutRows = applies
    -- The one undercut shown is simply the undercut: "where copper cannot be posted"
    -- told the player about a house they are not standing in. Both shown (a grain
    -- nobody could read), the second says which it is.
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
                    -- The box says the stored figure; the echo waits for typing.
                    surface.ruleEcho(echo, box, nil)
                end
            else
                -- Rule 4: put away AND emptied, so no walk reads a figure off it.
                pcall(box.SetCopper, box, nil)
                box._painted = nil
                surface.ruleEcho(echo, box, nil)
                call(box, "Hide")
                call(caption, "Hide")
            end
        end
    end
    surface.fitRuleBoxes(rules)
    -- The share of the min buyout only where the lane holds the min price to it: there it
    -- is the Min price row and the share of value stands under "At least".
    local shared = rules.buyout ~= nil and ask("AuctioningFloorOffBuyout") == true
    rules._buyoutRow = shared
    setResolver(rules.floorLabel, shared and RULE_TEXT.atLeast or RULE_TEXT.floor)
    if type(rules.buyout) == "table" then
        for _, part in ipairs({ rules.buyout, rules.buyoutUnit, rules.buyoutLabel }) do
            call(part, shared and "Show" or "Hide")
        end
        if not shared and type(rules.buyout.box) == "table" then
            -- Rule 4, as the undercut that does not apply: put away and emptied.
            pcall(rules.buyout.box.SetContents, rules.buyout.box, "")
        end
    end
    -- Never under the player's own cursor, as the money boxes above.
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
    -- A refusal is its own line under the rules (layoutRules).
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

-- The focused row's detail: the editor over a bag row, and one labelled line under it
-- (the deposit or the words for an unpriced legacy deposit, then the figure's source,
-- age and the duration), or the row's own sentence for a row that cannot post.
local function buildDetail(view, host)
    -- The focused row's editor and line stand on a card (surface.padDetail).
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
    -- Sized to its own text: this is a line, not a table column.
    detail.deposit = UI.MoneyText(detail, {
        mode = "table", justify = "LEFT",
        point = { "LEFT", detail.depositLabel or detail, "RIGHT", themeSpace("sm", 4), 0 },
    })
    -- Up to four lines where one does not hold it (a translated source and verdict, a
    -- blocked row's reason and the way past it), and five under no editor (placeNote): a
    -- row that cannot post opens no editor, so the band has the room (the dock budgets
    -- three editor lines over it), and relayout grows it.
    detail.note = UI.TextBlock(detail, {
        maxLines = 5, font = "small", color = "text.mid",
    })
    return detail
end

-- ── The presses ─────────────────────────────────────────────────────────────

local inFlight = Surface.inFlight

-- The codes a failed press returns that are STOPS rather than endings: the row
-- itself now says what happened (a latched difference, a re-price, the client's own
-- second press), and the next paint re-derives the bar from it.
local STOP_CODES = {
    revalidation_diff = true, price_stale = true, awaiting_client_confirmation = true,
    -- A bag row nothing prices any more (the window closed under it): the row now
    -- says so and asks for a price, which is a stop rather than an ending.
    needs_price = true,
    -- A capped task-list row whose posting cap has no read of this visit's auctions to
    -- be measured against: the row waits for that read ("reading your auctions") and is
    -- priced again when it lands, so the press is a stop, not an ending.
    owned_unread = true,
    -- The game's message gate was shut: nothing was sent, and the press comes back when
    -- it reopens (surface.gateHeld).
    client_busy = true,
    -- The stack is in a locked slot (Blizzard's own Sell slot, or another lock): nothing
    -- was sent, and the press comes back when the lock clears (surface.lockHeld).
    sell_slot = true, slot_locked = true,
    -- The task list changed the task under the row: it is drawn and priced again.
    plan_changed = true,
}

-- THE GAME'S MESSAGE GATE. A press refused while it was shut (`client_busy`) holds its
-- row's press down until the gate reads open again; the reopen repaints and re-arms,
-- and only the player's next press posts.
function surface.gateHeld(row)
    local wait = surface.gateWait
    if wait == nil or type(row) ~= "table" or wait.taskUid ~= row.taskUid then return false end
    if ask("AHPostGateOpen") ~= false then
        surface.gateWait = nil
        return false
    end
    return true
end

-- On Retail and WoW Forever a shut gate never takes a press down: it stands where it is,
-- drawn not ready (surface.holdPress), so only a refusal's own wait holds the arm here.
function surface.gateShut(row)
    return surface.gateHeld(row)
end

-- A price the player typed into a bag row, which no reading ages (AHPost.lua `rowFresh`).
function surface.typedRow(row)
    return type(row) == "table" and row.source == "local" and type(row.live) == "table"
        and row.live.basis == "fixed"
end

-- THE PRESS STANDS WHERE IT IS, DRAWN NOT READY, on Retail and WoW Forever: while the game's
-- message gate reads shut (a click then would meet `client_busy`), while the row's own
-- search is out over the reading it replaces (never over a price the player typed), or
-- while a locked stack holds it; it is drawn ready again when that ends, and is never
-- removed, replaced or retargeted for any of them. `bar.heldSince` dates the hold,
-- which the bar names only past surface.QUIET_WAIT seconds (sectionLine). Answers why it
-- is held: "gate", "read", "lock" or nil.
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

-- While a press is held for the gate the gate is read again each second, a repaint only: the
-- client may reopen it with no event to say so.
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

-- Whether the section's wait has no name of its own on Retail and WoW Forever: the pacer's
-- or the gate's (a market scan holding the gate is named), or the focused row's own search
-- outside a build the player started.
function surface.quietWait(state)
    if ask("AHPostRetailOrForever") ~= true then return false end
    if state == "building" then
        local queue = ask("AHPostQueueState")
        return not (type(queue) == "table" and queue.building == true)
    end
    return state == "throttled" and not surface.scanHoldsGate()
end

-- Whether a whole-market scan of ours is what holds the game's gate: a wait with a name of its
-- own, said at once (STATE_TEXT.throttled names it). One a search of ours has gone out past, as
-- the page's own does past a scan the house ignores, holds nothing.
function surface.scanHoldsGate()
    return ask("AHScanHoldsHouse") == true
end

-- A press armed over a reading is drawn in its stale form the moment that reading passes the
-- press's window (Retail and WoW Forever): one repaint-only timer, at the latest reading's
-- edge.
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

-- Whether `bar`'s press has been held past surface.QUIET_WAIT for `why` (any reason when nil).
function surface.heldLong(bar, why)
    local since = bar.heldSince
    if since == nil or (why ~= nil and since.why ~= why) then return false end
    local now = frameNow()
    return since.at == nil or now == nil or (now - since.at) >= surface.QUIET_WAIT
end

-- A LOCKED STACK. A press refused because the stack it lists is in a locked slot holds
-- its row's press down while the lane still finds it locked (AHPost.lua
-- `AHPostStackHeld`), saying why; ITEM_LOCK_CHANGED, heard only while the hold stands,
-- repaints, and the press comes back once the lock has cleared.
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

-- Whether the task under a press is not the one it was armed over: the plan changed it
-- under the same revision, and the read just drew it again. The lane's own confirm stops
-- that press and says so (AHPost.lua `steps.checkChoke`), so the press is handed to it.
function surface.replanned(ctx, row)
    local opts = type(ctx) == "table" and type(ctx.opts) == "table" and ctx.opts or nil
    return opts ~= nil and opts.shapeKey ~= nil and row.shapeKey ~= nil
        and opts.shapeKey ~= row.shapeKey
end

-- The press's own words for the codes this lane refuses with before any call.
function surface.pressFailure(code)
    if code == "client_busy" then return ask("AHPostRowText", code) end
    return nil
end

-- The outcome sentences a settled post carries, in the lane's own words. A listing
-- says what its deposit came to where the lane read one at the click (`record` is
-- the lane's outcome): on the legacy house that read is the first moment the figure
-- exists, since the press stages, reads, posts and empties the sell slot in one click.
local function postOutcomeSentence(outcome, record)
    local deposit = outcome == "confirmed" and type(record) == "table"
        and surface.shownDeposit(record.depositCopper) or nil
    local clientError = type(record) == "table" and record.clientError or nil
    return function()
        local text = ask("AHPostOutcomeText", outcome, clientError) or ""
        local coins = deposit ~= nil and surface.coins(deposit) or nil
        if coins ~= nil then
            text = metaText(text, BBB.FormatLabel("AUC_OUTCOME_DEPOSIT", "deposit %s", coins))
        end
        return text
    end
end

-- The failure codes the client itself answered a post's call with (the adapter's commit,
-- the protected call raising, the protection events): only these are "the game refused".
surface.CLIENT_REFUSALS = { client_refused = true, client_error = true, commit_failed = true,
    action_blocked = true, action_forbidden = true }

-- The funds refusal's two figures in the coin form every other sentence here draws
-- (surface.coins), so the deposit and the purse never read in a second shape; nil
-- where either figure is missing or will not format.
function surface.fundsText(funds)
    if type(funds) ~= "table" then return nil end
    local need, have = surface.coins(funds.needed), surface.coins(funds.have)
    if need == nil or have == nil then return nil end
    return BBB.FormatLabel("AH_POST_BLOCK_INSUFFICIENT_FUNDS_NAMED",
        "this auction's deposit is %s and you have %s", need, have)
end

-- What a refusal the lane met before any client call says on the bar: the row's own
-- sentence where the refusal named its figures (the deposit and the purse), else the
-- lane's word for it.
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

-- The bar a press is mounted on, or nil.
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
-- A PRESS HANDED ON BY A CLICK ON THE BAR ACTS ONLY ONCE THE PLAYER HAS SEEN IT ARMED.
-- Many clicks here put a different press (or the same press over other numbers) on the
-- spot just clicked a frame later (a short stack's own "Post 8", the advance to
-- the next item, a re-price, the guided row's climb), and a double-click's second
-- click must not post what nobody saw armed. So a click leaves `surface.handOn`, and the
-- next arm carries the instant it was first shown (`shownAt`), which UI.ConfirmButton
-- holds for UI.CONFIRM_SETTLE_SECONDS; no timer acts in its place. The instant is kept
-- while the arm stands. The very arm the player clicked is not a hand-on; their own pick
-- (focusRow) or the visit's end ends it; a guided row has nothing to click.
--
-- `exempt` keeps the arm the bar showed at the click (`view.armedPress`/`armedKey`) as
-- needing no dwell; a confirmed post's hand-on has none (the next row is new).
function surface.noteHandOn(view, exempt)
    surface.handOn = {
        view = view,
        fromPress = (exempt and type(view) == "table") and view.armedPress or nil,
        fromKey = (exempt and type(view) == "table") and view.armedKey or nil,
    }
    return true
end

-- The view a press is mounted on, or nil.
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

-- The instant the arm this paint gives `press` (its reading's `key`) was first shown,
-- where it is handed on by a click and must stand before it acts; nil for one that acts
-- at once. `plain` names one of the bar's plain presses (settleEdge).
function surface.settleFor(view, press, key, plain)
    local pending = surface.handOn
    if type(pending) ~= "table" or press == nil then return nil end
    if pending.view ~= nil and pending.view ~= view then return nil end
    -- A pick's or a hover's record waits for the posting press, never a plain one.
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

-- THE PLAIN PRESS AT THE PRIMARY'S EDGE WAITS TOO: "Confirm the post" (the client's own
-- second press), "Price all items" and "Pause scan" act on one click and can arrive under a
-- double-click's second click. Neither is a confirm widget, so the dwell is held here:
-- the paint stamps when such a press was first shown after a click on the bar
-- (settleFor) and its click does nothing before UI.CONFIRM_SETTLE_SECONDS
-- (edgeSettling). Beside a primary that holds the edge the secondary needs none.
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
        -- The post the client is holding: a press over another held post is new.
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

-- Whether a click on `press` lands inside the dwell its paint stamped (settleEdge):
-- such a click does nothing at all.
function surface.edgeSettling(bar, press)
    local shown = type(bar) == "table" and bar.edgeShown or nil
    if type(shown) ~= "table" or shown.press ~= press then return false end
    local now = frameNow()
    return now ~= nil and (now - shown.at) < (UI.CONFIRM_SETTLE_SECONDS or 0.4)
end

-- Remember what a confirmed post listed, for `lastPostedText`: the lane's own outcome
-- where it is about this task, and the item the bar described (a bag row whose last
-- stack listed is gone from the list).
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

-- The bar's "Done" sentence for the last confirmed post, resolved when the bar draws
-- it: "listed Copper Ore ×8 for 96s 0c · deposit 40c" where the lane observed the
-- figures, the lane's bare word where it did not. A name the client has not answered
-- yet repaints when it arrives.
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
            -- A press of several the game listed only part of: the rest stays on the row.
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

-- The same line where the run has nothing left to post: "listed 5 items for 12g 40s 00c ·
-- deposit 38s 20c", the sums of what those posts listed; a run of one item names it, with all
-- its posts listed. The last post's own line where a post's figures were never read.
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

-- The lane's warning, said under "Your move": the post needs the auction house's own
-- window, where the client's Accept works. The client's own warning text follows the
-- lane's sentence where it is a plain string (a template with a slot in it is the
-- client's to fill, not ours).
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

-- AN AGED READING IS RE-READ, NEVER LEFT STANDING: a press past its belt stands stale,
-- and the lane's own `price_stale` stop (a press over the price quote) asks the same. The
-- focused row is searched again whatever the lane's own window (AHPost.lua
-- `AHPostRevalidateMaxAge`, never under the belt) says, unless its search is still out;
-- a SEARCH is guidance, and the post is still the player's next click.
local function repriceFocused(uid)
    if uid == nil or uid ~= selected or not visitOpen then return false end
    local _, _, refused = ask("AHPostFocus", uid, { reread = true })
    scheduleRefresh()
    -- The re-read refused over the reading it kept: the visit's searches are spent, or
    -- the market sweep holds them (AHPost.lua `searchRow`).
    return true, refused
end

-- An explicit Refresh's re-read the lane refused: the bar says why nothing was read, in
-- the wait's own words, and never that the price was checked again.
function surface.refreshRefused(uid, refused)
    if uid == nil or refused == nil then return false end
    surface.notPosted = { taskUid = uid, kind = "searches",
        sentence = refused == "scan_running" and STATE_TEXT.sweep_in_flight()
            or STATE_TEXT.budget_spent() }
    if refused == "scan_running" then surface.oweReread(uid) end
    return true
end

-- On Retail and WoW Forever a read the market scan turned back (a Refresh, or the focus of a
-- row standing on its delivered price) is made when the scan ends, so the press comes back
-- with no further input.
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

-- ON RETAIL AND WOW FOREVER the press is bounded by the reading's own window (AHPost.lua
-- `AHPostRevalidateMaxAge`), aged on the lane's clock; nil elsewhere, for the kit's own.
function surface.pressWindow()
    if ask("AHPostRetailOrForever") ~= true then return nil end
    return tonumber((ask("AHPostRevalidateMaxAge")))
end

function surface.drawsSettle()
    return ask("AHPostRetailOrForever") == true
end

-- A reading another search of the same item has overtaken since (AHPost.lua
-- `OnAHResultClaimed`) is past the press's window: the press stands in its stale form, and
-- one press reads the item again (Retail and WoW Forever).
function surface.crossedAt(row, readAt)
    if readAt == nil or not row.crossed or ask("AHPostRetailOrForever") ~= true then return readAt end
    local window, now = surface.pressWindow(), frameNow()
    if window == nil or now == nil then return readAt end
    return math.min(readAt, now - window - 1)
end

-- On Retail and WoW Forever, what a click on the press posts: the item and its version, the
-- quantity, the unit price and the duration. Every arm over them stands before a click acts,
-- whatever armed it, save the player's own pick (UI/Confirm.lua `confirmKit.noteStood`).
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

-- On Retail and WoW Forever the hover of a press held on a post the game never confirmed
-- says the way past it the bar names (TEXT.unknownWayOut); nil elsewhere, for the kit's own.
function surface.unknownHold()
    if ask("AHPostRetailOrForever") ~= true then return nil end
    return "AUC_UNKNOWN_WAY_OUT", TEXT.unknownWayOut()
end

-- The player at the posting surface (a press, a pick, a typed term, the pointer on Post):
-- the reads a post's own burst would send wait for the run to rest (OwnedAuctions.lua
-- `OwnedAuctionsNoteActivity`), so none shuts the game's gate under the press on offer.
function surface.noteActive()
    if ask("AHPostRetailOrForever") ~= true then return false end
    return ask("OwnedAuctionsNoteActivity") == true
end

-- What a press refused while the client lists an earlier post as several auctions is
-- waiting on, naming that post's item where the client has named it. A wait, so the
-- press comes back to the row once it is priced again; nothing posts by itself.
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

-- Inside a press's own click, once the editor has let go: a price box holding text no
-- money reading accepts STOPS the press, which would otherwise post the figure it was
-- armed over, and so does a typed amount the lane refused to take (letting go commits
-- the box, so one still read back is one the row did not take: under the house's
-- whole-silver floor, say); a figure this click just set is noted, so the lane's stop
-- over the moved terms says so (postOutcome). Answers the stop's difference, or nil.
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
    -- A figure typed and let go while an earlier post was confirming was refused then
    -- and kept in the box, and letting go above finds no focus to commit it: it is
    -- committed now, as letting go would have, so only a figure the lane refuses stops.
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
        -- The price leads the terms key (AHPost.lua termsKeyOf): the stop says whether
        -- this click set a price or another term.
        surface.typedMoved = { taskUid = uid, price = tostring(opts.termsKey):match("^[^:]*")
            ~= tostring(row.termsKey):match("^[^:]*") }
    end
    return nil
end

-- One press's outcome callback: `attempted` opens the watch the paint settles from; a
-- review (`blocked`) is a stop the bar shows; anything else is an ENDING, kept on the bar
-- until the player moves on.
local function postOutcome(pressRef)
    return function(ctx, result, code)
        local uid = type(ctx) == "table" and ctx.taskUid or nil
        local press = pressRef()
        surface.takeOver(uid)
        if result == "attempted" then
            -- The player's next press: the last post's record has been read.
            surface.lastPosted, surface.notPosted, surface.lateFailed = nil, nil, nil
            -- A click that calls the game hands the bar on: whatever arms here next,
            -- other than this very arm, stands on screen before it acts. A guided
            -- row's `attempted` is its arm, not a click.
            if press ~= nil and call(press, "Mechanism") == "insecure-call" then
                postWatch = { taskUid = uid, press = press }
                surface.notePostSent(uid, ctx)
                surface.noteHandOn(surface.viewOfPress(press), true)
            end
            return
        end
        -- A stop inside the click: the press the next paint arms in its place (the
        -- difference's own, or Post over the numbers that healed) waits out the dwell.
        if result == "blocked" then
            surface.noteHandOn(surface.viewOfPress(press), true)
            -- A price box's own stop (unreadable, or a typed amount the lane refused):
            -- nothing about the row moved, so the press stands down and the next paint
            -- arms it again under the bar's line saying what stopped it (a second click
            -- meets the same stop while the box holds it).
            local stop = surface.notPosted
            if stop ~= nil and stop.taskUid == uid
                and (stop.kind == "unreadable" or stop.kind == "refused") then
                call(press, "Disarm")
                scheduleRefresh()
            end
            return
        end
        -- The post is no longer in flight: what was typed meanwhile is taken next frame.
        if type(BBB.ClientAfter) == "function" then BBB.ClientAfter(0, surface.takeTypedDraft) end
        -- THE WIDGET'S OWN DEADLINE CAN BEAT THE LANE'S. Both windows are ten seconds
        -- from the same click, and the press settles UNKNOWN on its own clock while
        -- the lane may still be taking its last look at the owned list. What the lane
        -- saw decides the ending the player reads, so an unknown on a watched press
        -- is reconciled against the lane's own outcome once its window has closed.
        if result == "unknown" and postWatch ~= nil and postWatch.press == press then
            reconcile = { taskUid = uid, press = press, tries = 0 }
        end
        if result == "unknown" then surface.noteUnknown(uid) end
        if postWatch ~= nil and postWatch.press == press then postWatch = nil end
        local typed = surface.typedMoved
        surface.typedMoved = nil
        if result == "failed" and STOP_CODES[code] then
            -- The two stops that post nothing and re-arm the same press over the same
            -- row: the bar keeps saying so until the player presses or picks again.
            if code == "client_busy" then
                surface.gateWait = { taskUid = uid }
                surface.notPosted = { taskUid = uid, kind = "busy" }
                surface.watchGate()
                -- A wait on the game, said in the info register over the widget's own
                -- "Not done": nothing failed, and the press comes back on its own.
                local held = barOf(press)
                if held ~= nil then
                    pcall(held.SetState, held, "pending", { becauseResolver = function()
                        return surface.pressFailure("client_busy") or ""
                    end })
                end
            elseif code == "sell_slot" or code == "slot_locked" then
                -- Held until the lock clears (surface.lockHeld), saying why.
                surface.watchLock(uid, code)
                local held = barOf(press)
                if held ~= nil then
                    pcall(held.SetState, held, "disarmed", { titleResolver = TEXT.notPostedTitle,
                        becauseResolver = surface.lockText, tone = "warn" })
                end
            elseif code == "price_stale" then
                repriceFocused(uid)
                surface.notPosted = { taskUid = uid, kind = "stale" }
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
        -- A listing the client confirmed moves the focus on (advanceAfterPost), on the
        -- repaint this outcome asks for below. The confirmation can land inside the
        -- player's double-click, so the press armed there waits out the dwell, the
        -- same row's next stack included: nothing the advance arms is the arm clicked.
        if result == "confirmed" then
            advanceFrom = uid
            surface.notePosted(uid, press)
            surface.noteHandOn(surface.viewOfPress(press), false)
        end
        -- The lane's warning, said where the player is looking. Written AFTER the
        -- widget's own render of the failure, which `settle` emits this outcome after.
        local warning = uid ~= nil and warnings[uid] or nil
        local bar = barOf(press)
        if warning ~= nil and bar ~= nil then
            pcall(bar.SetState, bar, "guided", { becauseResolver = warningLine(warning) })
        elseif result == "failed" and code == "throttled" and bar ~= nil then
            -- A house still busy with a listing is a wait, never a stand-down.
            pcall(bar.SetState, bar, "pending", { becauseResolver = surface.stillListingText })
        elseif result == "failed" and bar ~= nil and bar.sentence ~= nil
            and bar.sentence:GetText() == UI.DisarmedText() then
            -- A refusal the confirm catalog has no words for read "something moved, so
            -- this stood down": a post the game refused says the lane's ending, and one the
            -- lane stopped before any call (the deposit, the bags) says the lane's reason.
            -- The game's own refusal wears the outcome's register; the lane's stays quiet.
            local refused = surface.CLIENT_REFUSALS[code] == true
            pcall(bar.SetState, bar, "disarmed", { becauseResolver =
                refused and postOutcomeSentence("failed")
                    or surface.laneRefusalText(uid, code), failed = refused or nil })
        end
        scheduleRefresh()
    end
end

-- A press the game refused hands the bar to the guided row its refusal mounts, on the same
-- row and the same visit, as Shopping's Buy next does: the refused press's ending goes with it.
function surface.dropRefusedEnding()
    if lastSettle ~= nil and lastSettle.code == "refused_by_client" then
        spent[lastSettle.taskUid] = nil
        lastSettle = nil
    end
end

-- The try press's words over the game's refusal of Post: the guided row shows it
-- greyed with them (UI.TryMechanismRow) until the visit ends, as Shopping's Buy next.
surface.TRY_REFUSED = { key = "AUC_TRY_REFUSED", fallback = "The game refused Post on"
    .. " this visit; post in the auction house's own window." }

-- The difference's press at the widest count a short bag leaves it: four digits, one
-- past the thousand a stack of the player's own is held to.
function surface.widestAcceptCount()
    return TEXT.acceptCount(9999)
end

-- The two posting affordances, BUILT FROM THE MECHANISM RECORD AND REBUILT WHEN IT MOVES
-- (`onMechanismChanged`, and the guided row's try press the other way): both are `post`
-- and must move together. Old controls are disarmed and hidden, never destroyed.
--
-- The confirm widget's own click, never a bare commit binder: its `perform` is
-- `AHPostConfirm`, which arms and commits through the registry INSIDE the lane's seven
-- checks, attempt receipt and observation window, all of which a binder would bypass.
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

    -- The posting affordance. `UI.ConfirmButton` is what makes the protected call
    -- happen inside the player's own click and nowhere else, and its `revalidate`
    -- is cache-only by contract — `AHPostConfirm` runs the lane's own seven checks
    -- again inside `perform`, which is what a *final* revalidation means.
    local post
    post = UI.ConfirmButton(slot, {
        family = "post",
        mechanism = (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("post")) or "insecure-call",
        caption = "POST_NEXT",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        actionBar = bar,
        -- On Retail and WoW Forever the reading's own window bounds the press, and a press
        -- inside its dwell is drawn not ready (surface.pressWindow).
        freshnessMax = surface.pressWindow,
        drawSettle = surface.drawsSettle,
        figuresOf = surface.pressFigures,
        stillWatching = surface.followsRun,
        -- The remount arms Post inside the click that moved the mechanism, on
        -- the spot the guided row's "Enable Post" stood (the bar's right edge, with
        -- no secondary beside it): the press it brings back waits out the dwell
        -- (surface.noteHandOn), or the double-click's second click posts. Every mount
        -- follows the family, the one not on screen too.
        onMechanismChanged = function()
            surface.dropRefusedEnding()
            surface.remountPosts(view)
            BBB:AuctioningRefresh()
        end,
        -- THE GUIDED FALLBACK, declared at build: the mechanism is a runtime answer, and
        -- `post` is guided on the legacy house (`PostAuction` is restricted), where a
        -- button without it would refuse to build. The catalog's generic instruction,
        -- since `UI.GuidedText` owns the shipped instruction keys.
        guided = { instructionId = "GENERIC" },
        tryRefused = surface.TRY_REFUSED,
        failureSentence = surface.pressFailure,
        unknownHold = surface.unknownHold,
        outcome = postOutcome(function() return post end),
        -- The stale press's own click: the reading it stood over is re-read, and the
        -- press armed over the new one waits out the dwell (surface.noteHandOn). On Retail
        -- and WoW Forever a click on Post as the bar drew it, which this click found
        -- aged, posted nothing, and the bar says so once the press is back.
        onRefresh = function(ctx)
            surface.noteActive()
            local uid = ctx and ctx.taskUid
            surface.takeOver(uid)
            local drawnArmed = view.armedPress == post
            surface.noteHandOn(view, true)
            local _, refused = repriceFocused(uid)
            if surface.refreshRefused(uid, refused) then return end
            if uid ~= nil and drawnArmed and ask("AHPostRetailOrForever") == true then
                surface.notPosted = { taskUid = uid, kind = "stale" }
            end
        end,
        revalidate = function(ctx)
            surface.noteActive()
            -- A figure the player typed and has not committed is committed FIRST: a
            -- WoW edit box keeps the keyboard across a click on a button, so the box
            -- could read 5 beside a press armed over the stack of 20 it would list.
            -- Letting go commits it (commitTerms), the row's terms move, and the lane's
            -- `steps.checkTerms` stops this click; the next paint arms the press over
            -- them. Text the box cannot read commits nothing, and stops here, and so does
            -- a held draft, before letting go would take an empty box's suggested price.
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
            -- A latched difference is drawn, both figures, in the bar's diff panel: the
            -- stop the player reads names what moved and by how much.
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
            -- The repaint waits a frame: it runs after the widget has entered its
            -- pending window, so it can never re-arm the press this click made.
            scheduleRefresh()
            if ok == true then return true end
            if uid ~= nil and type(detail) == "table" and detail.warning == true then
                warnings[uid] = detail
            end
            return false, (type(reason) == "string" and reason) or "client_error"
        end,
    })

    -- The difference's OWN press, AHPost.lua `steps.checkBags`'s "explicitly reduced
    -- post as its own button": a stop latches `row.diff`, the bar draws it, and THIS
    -- button (never Post) carries `acceptDiff` back. A confirmation, because accepting
    -- IS the protected call, inside the player's click and every confirm step but the
    -- one just read.
    local accept
    accept = UI.ConfirmButton(slot, {
        family = "post",
        mechanism = (type(UI.ConfirmMechanism) == "function"
            and UI.ConfirmMechanism("post")) or "insecure-call",
        width = UI.ACTION_BAR_PRIMARY_WIDTH or 150,
        key = "AUC_ACCEPT_DIFF", fallback = "Post the difference",
        -- The guided row's try press brings back the family's own press, "Post":
        -- "Enable Post the difference" named a press that only exists over a stop.
        tryCaption = "POST_NEXT",
        actionBar = bar,
        freshnessMax = surface.pressWindow,
        drawSettle = surface.drawsSettle,
        figuresOf = surface.pressFigures,
        stillWatching = surface.followsRun,
        -- The same remount, and the same dwell on the press it brings back.
        onMechanismChanged = function()
            surface.dropRefusedEnding()
            surface.remountPosts(view)
            BBB:AuctioningRefresh()
        end,
        -- The same declared fallback the Post button carries, and for the same
        -- reason: the mechanism is a runtime answer per (family, flavor, generation)
        -- and `post` is guided on the legacy house.
        guided = { instructionId = "GENERIC" },
        tryRefused = surface.TRY_REFUSED,
        failureSentence = surface.pressFailure,
        unknownHold = surface.unknownHold,
        outcome = postOutcome(function() return accept end),
        -- A stale acceptance is re-read like the Post press, and a fresh reading
        -- retires the difference it drew (AHPost.lua `priceRow`): the checks run again.
        onRefresh = function(ctx)
            surface.noteActive()
            surface.takeOver(ctx and ctx.taskUid)
            surface.noteHandOn(view, true)
            local _, refused = repriceFocused(ctx and ctx.taskUid)
            surface.refreshRefused(ctx and ctx.taskUid, refused)
        end,
        revalidate = function(ctx)
            surface.noteActive()
            -- A held draft stops it, as it stops the Post press: the boxes show another post.
            local held = surface.heldDraft(ctx and ctx.taskUid)
            if held ~= nil then
                surface.notPosted = { taskUid = ctx.taskUid, kind = "refused",
                    sentence = surface.draftText(held)() }
                return false, { reason = "price_refused" }
            end
            -- A typed figure commits first, as on the Post press, and unreadable text
            -- stops it the same way.
            releaseEditorFocus()
            local unreadable = surface.boxStop(ctx)
            if unreadable ~= nil then return false, unreadable end
            local row = ask("AHPostRow", ctx and ctx.taskUid)
            if type(row) ~= "table" then return false, { reason = "plan_stale" } end
            if surface.replanned(ctx, row) then return true end
            -- The latch is the whole precondition. A difference that healed on its
            -- own leaves nothing to accept, and the Post press is the row's again.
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
    -- The pointer on Post reads nothing and moves nothing; it only keeps a post's own
    -- reads waiting (surface.noteActive).
    if post ~= nil then
        call(post, "HookScript", "OnEnter", function() surface.noteActive() end)
    end
    -- Every word the primary's slot can wear, so the press stands at one width.
    local family = { surface.widestAcceptCount, TEXT.acceptLow }
    if post ~= nil then family[#family + 1] = post end
    if accept ~= nil then family[#family + 1] = accept end
    call(bar, "SetPrimaryFamily", family)
    if post ~= nil then call(post, "Hide") end
    if accept ~= nil then call(accept, "Hide") end
    -- The bar speaks for its CURRENT primary only; a press this remount replaced is
    -- taken off it, and the next paint mounts whichever of the two the row needs.
    if bar:Primary() ~= nil and bar:Primary() ~= post and bar:Primary() ~= accept then
        bar:SetPrimary(nil)
    end
    return post ~= nil
end

-- Both posting presses of every mount (Retail and WoW Forever; elsewhere `view`'s alone, as
-- before), built again for the family's mechanism as it now stands, each press it brings back
-- waiting out the dwell (surface.noteHandOn).
function surface.remountPosts(view)
    local mounts = { view }
    if ask("AHPostRetailOrForever") == true or view == nil then mounts = views end
    for _, mount in ipairs(mounts) do
        surface.noteHandOn(mount, false)
        mountPostConfirms(mount)
    end
end

-- A post the game refused for this addon that no press of the bar settles (the client's own
-- second press, Retail and WoW Forever): the guided row takes every mount, as it does when a
-- press's own refusal moves the family.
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
-- On the legacy house the automatic sweep holds every search of the visit, so Auctioning's
-- queue, Shopping's search and the cancel scan wait on it. Each bar names the sweep, never
-- the game, as the wait, and offers the player's own pause (Scanner.lua
-- PauseScanForVisit): one click, this visit only, the automatic-scan preference left on.
-- Shared through `UI.SweepHold`, resolved at the call by UI/Shopping.lua and
-- UI/CancelScan.lua, which load on either side of this file.
UI.SweepHold = {}

-- "pausable" (the pause can take the sweep now), "pausing" (it lands at the page in
-- hand), "held" (no press lifts it: a whole-market download finishes first) or nil.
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

-- `press`, offered while the pause can take the sweep and greyed while it lands; nil
-- where no press lifts the hold.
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

-- A plain press: pausing a scan moves nothing. `allowed()` is the host's dwell, read at
-- the click, and `repaint` its own; the watch follows a pause to its page's edge. It
-- sounds itself, where it takes the click: one inside the dwell is silent.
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

-- A bar saying the hold is repainted once the hold changed, on the scanner's own
-- notification (`BBB.OnScanStateChanged`: every start, pause, park and settle, the pause
-- landing at its page's edge included). `record` is the host's own ({ shown });
-- a host clears `record.shown` when its bar stops saying the hold, and `open` (optional)
-- says whether its visit still is. Only a repaint: it presses nothing, and it keeps no
-- clock (every exit of a hold is announced).
function UI.SweepHold.watch(record, repaint, open)
    record.shown = UI.SweepHold.which()
    record.repaint, record.open = repaint, open
    if record.shown == nil then return end
    surface.listenHold(record)
end

-- The press sound of a plain press that holds a dwell of its own, played where the click
-- is taken (the kit plays it for every other press).
function surface.pressSound()
    if type(UI.Sound) == "function" then UI.Sound("press") end
end

-- Whether `record`'s bar still says the hold as it is now; a visit that ended drops it,
-- and a hold that changed drops it and repaints its host.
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

-- The notification, chained ONCE per session at the first watch or painted head (never by
-- file-scope assignment, which would depend on load order), calling whatever was there
-- first, as UI/AHDock.lua chains it. A host's raise costs only itself.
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

-- One record per host.
function surface.listenHold(record)
    surface.hearScan()
    for _, each in ipairs(surface.holdRecords) do
        if each == record then return end
    end
    surface.holdRecords[#surface.holdRecords + 1] = record
end

-- The action bar and the two plain presses beside its primary. "Price all items"
-- is search, ranking and queueing, which the assisted-execution boundary makes
-- automatic — nothing economic happens, so it is a plain `UI.Button`; the client's
-- own second press completes an auction the player already confirmed, and the
-- client's own dialog is the confirmation, so it is a plain button too.
local function buildBar(view, host)
    local bar = UI.ActionBar(host, {
        family = "post",
        -- A press whose figures do not all fit keeps "total" beside the total.
        labelFigures = true,
        combatSentence = TEXT.combat,
        reviewCaption = TEXT.searchAgain,
        -- "Search again" RE-PRICES the row (a fresh reading retires a latched
        -- difference: AHPost.lua `priceRow`); the post is the primary's separate click.
        -- The press armed over the result waits out the dwell (surface.noteHandOn),
        -- noted before the re-price repaints.
        onReview = function()
            if selected == nil then return end
            surface.noteHandOn(view, true)
            standDownPresses()
            focusRow(selected, false, true)
        end,
    })
    if bar == nil then return nil end
    view.bar = bar
    -- The handle pane 2 keeps: the bar is pane 2's action, and the fences that walk
    -- pane 2 walk it with the pane.
    view.queuePane.confirm = bar
    -- The mount this bar paints for, whose head holds the price check on Retail and WoW
    -- Forever (paintPresses).
    bar._view = view
    -- TWO presses for the one price check, each parented to its own slot: the secondary
    -- while nothing on the bar posts, a ghost tertiary beside a press that does. Both, and
    -- the client's own second press, stand at the primary's edge while nothing is armed,
    -- so what their click brings up waits out the dwell (noteHandOn, settleEdge).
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
    -- What a press of either spends: one of the visit's searches per item.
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
            BBB:AuctioningConfirmClient()
        end,
    })
    call(bar.clientConfirm, "Refresh")
    call(bar.clientConfirm, "Hide")
    bar.pause = UI.SweepHold.press(slots.secondary or bar, function()
        if surface.edgeSettling(bar, bar.pause) then return false end
        surface.noteHandOn(view, true)
        return true
    end, scheduleRefresh)
    -- On Retail and WoW Forever the pane's and the window's price check and sweep pause
    -- stand in the bags list's head instead (surface.headPress): Post's place is Post's
    -- alone. The dock's column keeps the bar's, its head having no room for them.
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

-- How many of the player's own listings pane 1 shows for a section this tall. The
-- queue is the list the player works, so pane 1 gives rows back first; a height the
-- client has not reported yet takes the widest shape (the first layout corrects it).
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

-- Pane 1's counters between its title and its fold press (the pane's edge where the
-- press is away), `gap` off each. Latched.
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

-- A pane's title in the heading face, or (`plain`) in the body face where its counters
-- need the room. Latched; through the theme's own door, so a scale broadcast re-dresses
-- it at the step asked for.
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

-- The one measured stack (rule 8): pane 1 at a height its rows decide, pane 2 the fill,
-- then the detail line and the action bar. Pane 1's fold press, shown where the pane
-- folds; the counters beside it end at its left edge.
-- A pane title's width in the heading face and in the body's, measured on hidden labels
-- so the title itself changes face only once a head has chosen.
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

--- Unfold (or fold, `open` false; nil toggles) the player's own listings over a bag
--- row's editor in the dock's column, and in the auction house's pane for every visit.
--- `from`: the mount whose fold press was pressed, where one was.
function BBB:AuctioningToggleMyAuctions(open, from)
    -- The auction house's pane and the window's section keep the player's fold for every
    -- visit (surface.myOpen).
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

-- What the detail line's band takes beyond its one line: the second line of a note
-- that needs two (placeNote), measured, or nothing.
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

-- The least the detail line's band is cut to: the deposit's caption and figure are
-- centred ten units down it, and a line of the small face ends within these.
UI.AUCTIONING_DETAIL_LINE_MIN = 16

-- What the detail line's band holds beyond its own words: the blank under a one-line
-- note in its 20-unit band, which the dock's column hands to a list row that needs it
-- (relayout). Never under the line's own minimum, so the deposit keeps its place.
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

-- The second line pane 2's head takes where its counters do not fit beside its title
-- and its rules press: one line of the small font.
UI.AUCTIONING_HEAD_SECOND_LINE = 14

-- Pane 2's counters never shrink below themselves: where one line cannot hold the
-- title, the counters and the rules press, the gaps between them close up first, then
-- the title takes the body face, then the counters take a second line and the list
-- moves down by it (`held`: they stand there whatever they say). Answers the gap, whether the
-- counters take the second line, whether the title gives up its heading face, and whether
-- the counters are cut all the same.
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
        -- The price check's slot beside the rules press (surface.headPress) stands with it,
        -- one gap between them.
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
                -- The counters' second line is a row of the list's: the title gives its
                -- heading face back for the body's where that keeps the head on one line.
                if two and bare + rest + gaps * md <= width then two, plain = false, true end
            end
            if held then two, plain = true, false end
            cut = two and words > width
        end
        -- In the auction house's pane the head keeps one line whatever its counters say, so
        -- no count moves the bags list (surface.holdsStill): the counters give way first,
        -- cut on their line, and the title takes the body face.
        if two and surface.holdsStill(view) then two, plain, cut = false, true, true end
        -- With the counters under it or none, the title still shares its line with the
        -- rules press ("Back to your items" in German): it gives up the heading face
        -- rather than run under the press.
        if (two or not counted) and toggleWidth > 0
            and dressed + toggleWidth + (slotWidth > 0 and md or 0) > width then
            plain = true
        end
    end
    return md, two, plain, cut
end

-- The head measured on every relayout. A scan's words are never cut: where the whole
-- sentence has no room its short form stands. The second line they took stays until the house
-- closes, so no row moves as the scan ends.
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

-- Pane 2's head laid as surface.queueHeadFit measured it (`md` its gaps, `two` its
-- counters on a second line), its title in the body face where either pane's head needs
-- it (`plain`): the column's two titles wear one face.
local function fitQueueHead(view, md, two, plain)
    local pane = view.queuePane
    if type(pane) ~= "table" or pane.counts == nil then return false end
    local rowHeight = themeRow("nav", 24)
    surface.dressMyTitle(pane, plain)
    -- The filter row, where it stands, is the head's last line.
    local filter = pane.filter ~= nil and surface.filterShown(view)
    surface.paintFilter(pane, filter)
    -- In the auction house's pane the rules stand where the list's well does, and the
    -- counters end at the head's edge while the rules press is away (paintRules).
    local inPane = surface.inPane(view)
    local toggle = pane.rulesToggle ~= nil and call(pane.rulesToggle, "IsShown") ~= false
    local foot = surface.rulesFoot(view)
    -- The price check's slot (surface.headPress), at the rules press's left while both
    -- stand: the counters end at its left edge instead.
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

-- The fewest bag rows pane 2 keeps under an open editor before pane 1 folds for it in
-- a mount that is not the dock's column.
UI.AUCTIONING_QUEUE_ROWS_UNDER_EDITOR = 3

-- What the section's own title takes off the top of the stack: its band and the gap
-- under it, in the window's mount; nothing in a dock mount, which draws none.
function surface.headRoom(view)
    local header = view.header
    if type(header) ~= "table" or call(header, "IsShown") ~= true then return 0 end
    local ok, h = pcall(header.Height, header)
    if not ok or type(h) ~= "number" or h <= 0 then return 0 end
    return h + themeSpace("md", 8)
end

-- THE SENTENCE UNDER THE BAR on a legacy house whose post press the game has not
-- answered yet (no mechanism remembered for the family): the guided row's try press
-- keeps its quiet slot, and what that press does and what a refusal costs is said
-- here, in the stack under the bar, instead of only on the press's hover. Built
-- hidden; a stack takes no room for a hidden child.
function surface.buildTryNote(view, host)
    view.tryNote = UI.TextBlock(host, { maxLines = 3, font = "small", color = "text.mid" })
    if view.tryNote ~= nil then call(view.tryNote, "Hide") end
    -- Kept on pane 2 beside its bar, for the fences that walk pane 2.
    if type(view.queuePane) == "table" then view.queuePane.tryNote = view.tryNote end
    return view.tryNote
end

-- Whether `primary` is the legacy house's guided post row before any answer is stored.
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

-- What the sentence under the bar takes off the stack, its gap included; 0 hidden.
function surface.tryNoteRoom(view)
    local note = view.tryNote
    if note == nil or call(note, "IsShown") ~= true then return 0 end
    local ok, h = pcall(note.ContentHeight, note)
    if not ok or type(h) ~= "number" or h <= 0 then return 0 end
    return h + themeSpace("xs", 2)
end

-- The stack, placed. Where pane 2 at its floor and the gap over the sentence would run
-- past the stack's bottom (a translated head on two lines in the legacy well), the gap
-- gives way before anything leaves the well.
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

-- How far inside the detail's card its editor and line stand, over and under them and
-- from its sides: the theme's md step, and none in the legacy auction frame's fixed well,
-- whose 296 units hold no card's pad (its band stands on the well's ground, between the
-- list and the bar). A card the dock's column stood down for a row keeps its sides' inset,
-- so the line folds as it did on the card.
function surface.detailPad(view)
    if view.mode == "wide" then return 0, 0 end
    local md = themeSpace("md", 8)
    if view.cardDown == true then return 0, md end
    return md, md
end

-- The detail's one line where placeNote put it (`_noteX` after the deposit, `_noteTop`
-- down the band), inside the card's pad.
function surface.anchorLine(view)
    local detail = view.detail
    if type(detail) ~= "table" or detail._noteTop == nil then return end
    local pad, side = tonumber(detail._pad) or 0, tonumber(detail._padX) or 0
    local bandTop = pad + (view.editorShown and (view.editorLines or 1) * surface.editorLine(view)
        or 0)
    call(detail.depositLabel, "ClearAllPoints")
    if ask("AHPostRetailOrForever") == true then
        -- Its top is the line's (the note beside it): one baseline in whatever face draws.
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

-- Put the detail's card on or off for the view's mount and its editor and line inside the
-- pad. Latched.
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

-- What the action bar takes off the stack: its own measure, else what a bar the stack's
-- width stands at rest with one press row.
-- THE FIXED WELL KEEPS A STATE ROW: in the legacy well a bar at rest stands under a row
-- kept for the one-row states (a wait, a refusal, combat, done), which grow into it, so
-- the editor over the bar stays put; only a stop's taller bar moves it. Kept only while
-- it has that job, an open editor over a bar that holds a press: any other bar's row is
-- the bags list's. Answers the room kept now (the bar's gap over the stack's own).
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

-- Whether a mount other than the dock's column is too short to hold pane 1 unfolded
-- over an open editor: what pane 2 would keep with pane 1 at its rows, the detail at
-- the editor's lines and the bar at its height is under its header and
-- UI.AUCTIONING_QUEUE_ROWS_UNDER_EDITOR rows. A height the client has not reported
-- is not tight.
local function tightUnderEditor(view, stack, rowHeight)
    local h = stack:Height()
    if type(h) ~= "number" or h <= 0 then return false end
    h = h - surface.headRoom(view)
    local header, row = themeRow("header", 22), themeRow(nil, 20)
    local mine = rowHeight + header + myRows(h, view.mode) * row
    local detail = UI.AUCTIONING_DETAIL_HEIGHT + 2 * (surface.detailPad(view))
        + (view.editorLines or 1) * surface.editorLine(view) + detailNoteExtra(view)
    -- The bar at one budget whatever it holds now (a line over its presses): the fold
    -- must not follow the bar's states, or the bags list moves under the cursor.
    local width = tonumber(stack:Width())
    local bar = UI.ActionBarRestHeight(width ~= nil and width > 0 and width or nil, 1)
    local gaps = themeSpace("md", 8) + 2 * themeSpace("sm", 4)
    local left = h - mine - detail - bar - surface.tryNoteRoom(view) - gaps
    return left < rowHeight + header + UI.AUCTIONING_QUEUE_ROWS_UNDER_EDITOR * row
end

-- THE AUCTION HOUSE'S PANE HOLDS STILL (Retail and WoW Forever, the clients it mounts on):
-- My auctions keeps one height for the visit, folded to its head unless the player opened
-- it, and the foot under the bags list (a picked row's editor and the bar) keeps the room
-- it takes with a bag row picked and a line over the press, whether or not a row is picked.
-- A pick, a read, a post or a state line then moves no row; only the player's fold does,
-- and a stop taller than that room takes the list's last rows, never its first.
function surface.paneFixed(view)
    return surface.inPane(view) and ask("AHPostRetailOrForever") == true
end

-- Whether the mount is the window's own Auctioning section (the dock's shapes aside).
function surface.inWindow(view)
    return view.kind == "window" and view.mode == nil
end

-- Whether a mount holds still as the auction house's pane does: the pane, and on Retail
-- and WoW Forever the window's own section while the house is open, where it is tall
-- enough (surface.windowHolds).
function surface.holdsStill(view)
    return surface.paneFixed(view)
        or (visitOpen and surface.inWindow(view) and ask("AHPostRetailOrForever") == true
            and surface.windowHolds(view))
end

-- Whether the window's section holds My auctions at one row, the bags list at its floor
-- under its tallest head and the foot at its budget (surface.paneFoot). A shorter one
-- lays out as it does away from the house.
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

-- Whether the player has My auctions open on this mount: theirs for every visit, in the
-- profile. The pane's unset is folded, the window's open.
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

-- The foot's budget under the bags list: a bag row's editor and its line, and the bar's
-- press row under a state line, with the gaps over each.
function surface.paneFoot(view, stack)
    local width = tonumber(stack:Width())
    if width ~= nil and width <= 0 then width = nil end
    local sm = themeSpace("sm", 4)
    local detail = UI.AUCTIONING_DETAIL_HEIGHT + 2 * (surface.detailPad(view))
        + editorLines(width, view.mode) * surface.editorLine(view)
    return sm + detail + sm + 2 * UI.ActionBarRowHeight(width) + surface.tryNoteRoom(view)
end

-- What the foot leaves of its budget, kept between the detail and the bar (an empty room,
-- over the bar so its presses stay at the foot); nothing outside the pane. Measured at
-- every pass of the stack, a bar's own re-height included, so no pass hands the bags list
-- the room for a moment.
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
    -- Over open rules the room their way back stands in is the foot's own (rulesFoot), so
    -- the rules take the bags list's well edge for edge and the way back stands clear of
    -- Post's place.
    return math.max(0, surface.paneFoot(view, view.stack) - used - surface.rulesFoot(view))
end

-- Whether a row picked on this mount folds My auctions (relayout), which takes the bags list up
-- by its rows.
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
    -- The list being worked gets the room: with a row focused (in the dock's column, or
    -- any mount too short for pane 1 over an open editor, such as the legacy well), pane
    -- 1 folds to its head and its press unfolds it on the player's word. Whatever KIND of
    -- row is focused: a fold that followed the editor moved the bags list under the
    -- cursor between a task row and a bag row. In the auction house's pane on Retail and
    -- WoW Forever it folds on the player's word alone, as does the window's section there
    -- (surface.holdsStill).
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
    -- Folded over a read that found nothing listed, there is nothing to show; the press's place
    -- stays.
    paintMyToggle(pane, foldable and not (folded and view.myNone == true), folded)
    local headGap, headTwo, headPlain = surface.queueHeadFit(view)
    local myPlain = surface.paintMyCounts(pane, folded, headPlain)
    if pane ~= nil and pane.list ~= nil and (view.myHasRows == true or fixed) then
        call(pane.list, folded and "Hide" or "Show")
    end
    -- Pane 2's floor: generous where the section's height is not known yet, and two
    -- rows where it is, so the smallest mount (the legacy auction frame's well) keeps
    -- the bar inside the section even with a difference standing.
    local known = type(stack:Height()) == "number" and stack:Height() > 0
    local listRow = themeRow(nil, 20)
    if listShape(view) ~= "wide" then
        listRow = listRow + (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    end
    fitQueueHead(view, headGap, headTwo, headPlain or myPlain == true)
    -- A search box the head has put away lets go of the keyboard (releaseEditorFocus
    -- leaves it alone).
    local filterBox = type(view.queuePane) == "table" and view.queuePane.filterBox or nil
    if filterBox ~= nil and not surface.filterShown(view) then
        local ok, focused = pcall(function() return filterBox:HasFocus() end)
        if ok and focused then call(filterBox, "ClearFocus") end
    end
    local queueHead = (view.queuePane and view.queuePane._headHeight) or rowHeight
    -- In the pane the bags list's floor is one row, so under a standing difference it keeps
    -- its focused row rather than move under it.
    view.queueSpec.min = queueHead + (known
        and (themeRow("header", 22) + (surface.inPane(view) and 1 or 2) * listRow)
        or UI.AUCTIONING_QUEUE_HEIGHT)
    -- The detail: its line or two, and the editor's lines over it while a bag row is
    -- focused (paintEditor decides the count from the width it is painted at).
    local detailHeight = 0
    -- Only the dock's column stands its card down for a row (below).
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
        -- ONE HEIGHT FOR THE VISIT: pane 1's rows by the stack's height alone, never by what
        -- it holds or a read in flight, and measured against pane 2's head at its tallest
        -- and the foot at its budget (surface.paneFoot), so nothing the bar, the editor or
        -- the counters do moves the bags list.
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
        -- NEVER PAST THE STACK. Unfolded over an open editor, pane 1's rows are what
        -- the stack leaves after pane 2's floor, the detail and the bar — at least one:
        -- a translated head or a detail line on two lines otherwise pushed the bar
        -- under the dock's bottom edge.
        if known then
            local room = stack:Height() - surface.headRoom(view) - view.queueSpec.min
                - detailHeight - surface.barRoom(view, stack) - surface.tryNoteRoom(view)
                - themeSpace("md", 8) - 2 * themeSpace("sm", 4)
                - rowHeight - themeRow("header", 22)
            local fit = math.floor(room / themeRow(nil, 20))
            if fit < 1 then fit = 1 end
            if fit < rows then rows = fit end
            -- What pane 1 could still take above pane 2's floor: the most it is ever
            -- handed out of pane 2's spare (below), so it never runs past the stack.
            myRoom = fit - rows
        end
        -- And the rows the dock's column handed it out of pane 2's spare last time, so a
        -- relayout that lands where the last one did sizes nothing again.
        myBaseRows = rows
        local granted = 0
        -- Only over the bags list: the posting rules in its place hold no spare of the
        -- list's to give, and keep their whole height.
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
    -- THE FIXED WELL KEEPS THE BAR INSIDE IT, whatever the bar holds: where pane 2 at
    -- its floor, the detail and the bar come to more than the well (an open editor under
    -- a stop), pane 2 keeps one row. The bar's foot is the well's, so its presses stay. Our
    -- window at its smallest gives the same row up, so Post never stands on its footer.
    if (view.mode == "wide" or surface.inWindow(view)) and known and type(placed) == "number"
        and placed > stack:Height() + 0.5 then
        view.queueSpec.min = queueHead + themeRow("header", 22) + listRow
        placed = surface.reflowStack(view, stack)
    end
    -- NO BLANK STRIP ON THE PANEL GROUND in the dock: the list draws whole rows, so the
    -- spare under them (up to a row) goes, in order, to (1) one more bags row where rows
    -- are scrolled away and the spare plus the detail band's slack (surface.detailSlack)
    -- makes a row, (2) the same with the detail's card stood down, its pad being
    -- decoration and the row not, (3) else whole rows of an unfolded pane 1 with listings
    -- scrolled away; (4) what is left stays in the list's own well, under its rows.
    -- Measured once, after the stack placed the pane; never past the stack (pane 1's rows
    -- and a stood-down card's pad from the last decision are counted back first, so a
    -- repaint makes the same decision).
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
                    -- With every bags row on screen, the whole of what stands empty under
                    -- them is pane 1's to take, not only what is left of a row.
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

-- A PRICE THAT LANDS REACHES THE LIST ON SCREEN: a delivery that arrives and a scan that is
-- stored (or either one's end) ask for one repaint, which reads every row's figure again and
-- searches nothing. Rows that drew no figure at all have their columns measured afresh, once,
-- since the visit's first measures were taken without one; any other row keeps its place.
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

-- Registered with the first mount: the scan's notice is of a file loaded after this one.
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
    -- THE SECTION'S TITLE in the window: the kit's header band, as every section opens.
    -- A dock mount draws none (its tab names the surface). The two pane heads stay in
    -- every mount: they carry each list's counters and press.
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

    -- `md` under the title's band (the kit's rule for a header and its first list); a
    -- stack places no gap before its first child, so a dock mount starts on pane 1.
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
    -- The room the auction house's pane keeps over its bar (surface.footRoom); no
    -- height, so no place, anywhere else.
    view.footRoom = UI.Frame(stackHost, { width = 1, height = 1,
        point = { "TOPLEFT", stackHost, "TOPLEFT", 0, 0 } })
    if view.footRoom ~= nil then
        call(view.footRoom, "Hide")
        -- With no room left it stands empty over the bar, never as tall as it last was.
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
        -- The bar keeps the stack's foot and hugs what it shows. Pane 1's rows are
        -- budgeted against its height, so a row it takes or gives outside a paint
        -- (which re-lays the stack itself) lays them out again.
        call(view.bar, "OnHeight", function()
            if not view.barPaint then relayout(view) end
        end)
    end
    if view.tryNote ~= nil then
        view.tryNoteSpec = { measure = true, gap = "xs" }
        stack:Add(view.tryNote, view.tryNoteSpec)
    end

    -- The stack re-flows itself on a size change; pane 1's height is decided from
    -- the size FIRST, in the same handler run, so that reflow places the new height.
    if type(stack.HookScript) == "function" then
        pcall(stack.HookScript, stack, "OnSizeChanged", function()
            relayout(view)
            surface.paneRefit(view)
        end)
    end
    -- A mount that was hidden while the data moved repaints the moment it shows
    -- (D11), and one that hides lets go of the task its armed press was holding, so
    -- the other mount can take it.
    local hook = type(container.HookScript) == "function" and container.HookScript or nil
    if hook ~= nil then
        pcall(hook, container, "OnShow", function()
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
        -- No rows: the list steps aside for one sentence, and pane 2 takes the room. With
        -- nothing posted there is nothing to say, and the pane is not drawn at all.
        pane._counts = nil
        clearLabel(pane.counts)
        local said = MY_STATE_TEXT[state]
        -- Away from the house the window's own My auctions page lists them as last read
        -- (MyAuctionsView.lua): no line here sends the player to the house for them.
        if state == "ah_closed" and type(UI.SectionReachable) == "function"
            and UI.SectionReachable("myauctions") then
            said = nil
        end
        -- In the auction house's pane a read in flight stands in the list's own well, at
        -- the list's floor of rows (relayout), so the bags list does not jump twice. On
        -- Retail and WoW Forever the pane keeps its head and its well whatever it holds
        -- (surface.holdsStill): its sentence stands in the well, and an empty well is rows
        -- with nothing in them.
        local fixed = surface.holdsStill(view)
        local held = said ~= nil and (fixed or (state == "reading" and surface.inPane(view)))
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
    -- What is posted is what is still listed: a sold row is in the list until its
    -- money is mailed, and counting it said "2 posted" over one listing.
    local current = ask("AHPostRetailOrForever") == true
    local counts = { undercut = 0, posted = 0, unchecked = 0, lowest = 0, expiring = 0,
        sold = 0, unpriced = 0, current = current }
    -- A post's own read waits while the player keeps posting (OwnedAuctions.lua's rest): an
    -- auction the client announced and no read lists yet is posted, and nothing checked it.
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
            -- A listing nothing compared: no check, and no held verdict (a figure too old,
            -- one that may be the player's own, or none at all judges nothing).
            local held = model.held
            if model.status == "unpriced" then
                counts.unpriced = counts.unpriced + 1
            elseif not model.checked and not (held and surface.HELD_WORDS[held.verdict])
                and not (model.status == "expiring" and current) then
                -- On Retail and WoW Forever only a row that says Unchecked is counted so.
                counts.unchecked = counts.unchecked + 1
            end
        end
    end
    -- The rows' own word for a listing nothing checked, as this list lays its status column.
    counts.notChecked = surface.holdsNotChecked(call(pane.list, "ColumnWidth", "status"))
    pane._counts = counts
    setResolver(pane.counts, function()
        return postedText(counts.posted, counts.undercut, counts.unchecked, counts.lowest,
            counts.unpriced, counts.notChecked)
    end)
    return true
end

-- How many auctions the client announced as created since the last read that no row of
-- `rows` lists (OwnedAuctions.lua's createdUnread, a sale or a cancel left out).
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

-- What the folded pane's rows would have said that cannot wait: the listings about to
-- expire and the sales waiting in the mail, or nil with neither.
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

-- PANE 1 FOLDED KEEPS WHAT ITS ROWS WOULD HAVE TOLD: the head leads with the listings
-- about to expire and the sales in the mail, then the posted and unchecked counts where
-- the head has room for them, else the posted count alone. Open, the rows say it; on
-- Retail and WoW Forever the head still leads with the sales, so its counts sum to the rows.
-- The folded head's forms, in the order it takes them: { gaps closed up, title plain }.
-- `plainToo`: pane 2's head already needs the body face, which both titles then wear.
-- Answers whether pane 1's title stands in it.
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
    -- A COUNT OUTRANKS THE HEAD'S DRESS: before a fragment drops, the gaps beside the
    -- counters close up, then the title gives its heading face back for the body's.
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

-- While the posting rules stand in the bags list's place its head names them and counts
-- nothing (Retail and WoW Forever). Answers whether the rules hold the head.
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

-- The lock's lines (Retail and WoW Forever): how many locked stacks the list leaves out,
-- then each good whose free stacks it leaves out beside a locked one, and the way past that
-- once. Empty where the lock leaves nothing out.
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

-- The counters' hover over `region` while the budget's count stands (`budget`) or the lock
-- leaves something out; down otherwise, so the region's own hover (the whole words of cut
-- text) stands.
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

-- What the region under the hover already says on its own hover leads: its whole words
-- where the client cut them.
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

-- What the bags head says in its counts' place while our scan is out at the open house and
-- nothing prices the realm: what to do until it is over (`short`: that a scan runs, where the
-- line has no room for both). How far it is stands on the Scan tab. nil with any price held,
-- where that tab's own word is the sign.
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

-- Answers whether the scan's words hold the head.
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
            -- A preview counts what it lists; ready and blocked are about a visit.
            counts = function() return itemsText(items) end
        elseif state == "building"
            and (status.building == true or ask("AHPostRetailOrForever") ~= true) then
            local done = tonumber(status.searched) or 0
            local total = tonumber(status.toSearch) or tonumber(status.ceiling) or 0
            counts = function() return pricedText(done, total) end
        else
            -- Every row by the word its badge says, off the models the list draws: the
            -- lane's tally reads no quote and counts a row the quote makes Ready waiting. On
            -- Retail and WoW Forever a row whose own read is out counts as it stood, so a pick
            -- changes the head's words once, when the read lands, and folds no head meanwhile.
            local tally, resting = {}, ask("AHPostRetailOrForever") == true
            for _, model in ipairs(queueProvider.allRows or queueProvider.rows) do
                local word = rowBadgeKey(model, surface.postingOff, surface.queueRunning,
                    surface.away, surface.searchesSpent, resting)
                if word == "armed_stale" then word = "checking" end
                tally[word] = (tally[word] or 0) + 1
            end
            counts = function() return queueText(tally) end
        end
        -- The counts are every row's; where the filter hides some, how many it shows.
        local all = queueProvider.allRows
        if type(all) == "table" and #queueProvider.rows < #all then
            local whole, shown = counts, #queueProvider.rows
            counts = function()
                return metaText(whole(), BBB.FormatLabel("AUC_STATUS_SHOWN", "%d shown", shown))
            end
        end
        -- The visit's search budget, re-read at paint time and only while a visit is
        -- open; the companion column shows it once it runs low. Its hover says what it
        -- counts.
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
    -- The two rowless states render their own sentence over pane 2 (the list's empty
    -- view) and no counter at all; what the lock left out is said on the head's title.
    clearLabel(pane.counts)
    surface.placeCountsHover(pane, pane.title, false)
    return true
end

-- The bags head alone again, where a scan's start or end changed its words: the scan is heard a
-- turn a frame, and nothing else on the page moves with it.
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

-- Rule 4 for the action bar: `ClearContext` only HIDES what it no longer shows, so
-- every value it carried is cleared as well.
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

-- The diff panel's rows are pooled and only hidden by `ClearDiff`; a difference the
-- bar no longer shows leaves no figure behind in them.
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

-- Rule 4 for the editor: a hidden editor carries no figure — the price box and its
-- echo are emptied and the two steppers' boxes cleared — so a row the player left
-- does not stay on the tree under the next one.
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
-- UI.ConfirmButton ages a context from `ctx.asOf` (else from its arm, which every repaint
-- resets), so the surface declares the READING: the row as the lane priced it (state,
-- live figure, quantities, duration, latched difference) plus the plan legend entry the
-- provenance names. KEYED BY CONTENT, STAMPED AT THE READING'S OWN AGE: the lane
-- publishes each live figure's age in whole seconds (`live.ageSeconds`; `row.pricedAt`
-- is private and on another clock), so the instant is this clock's now less that age,
-- taken when the content first stands and kept while it does. A reading minutes old is
-- judged stale at once, and the lane's own `steps.checkFreshness` stops a press over it
-- regardless. On Retail and WoW Forever the key holds only what the post depends on (the
-- figure, the quantities, the duration, the listing it undercuts, the task's shape, a
-- latched difference); the reading's own instant and the delivery's are its STAMP, so a
-- re-read that moved nothing else re-stamps the press without counting as a new one
-- (surface.settleFor). Elsewhere the stamp is part of the key.
local reading = nil

local function readingKey(uid, row, sourceName)
    local live = type(row.live) == "table" and row.live or nil
    local diff = type(row.diff) == "table" and row.diff or nil
    return table.concat({
        tostring(uid), tostring(row.state), tostring(row.reason),
        -- A task the plan changed under its uid is another post, whatever its figures.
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

-- ONE SLOT, never a keyed table (an unbounded cache on a repaint path). Alternating rows
-- re-stamp from their own reading's age.
local function noteReading(uid, row, sourceName, sourceAsOf)
    local key = readingKey(uid, row, sourceName)
    local live = type(row.live) == "table" and row.live or nil
    local stamp = tostring(live and live.lowestAt) .. "\1" .. tostring(sourceAsOf)
    if ask("AHPostRetailOrForever") ~= true then key = key .. "\1" .. stamp end
    if reading == nil or reading.key ~= key or reading.stamp ~= stamp then
        local at = frameNow()
        local age = live and tonumber(live.ageSeconds) or nil
        if at ~= nil and age ~= nil and age > 0 then at = at - age end
        -- The lane's own instant on this clock, where it gives one: the press and the lane
        -- age the reading alike (AHPost.lua `rowFresh`).
        if live ~= nil and tonumber(live.readOn) ~= nil and ask("AHPostRetailOrForever") == true then
            at = tonumber(live.readOn)
        end
        reading = { key = key, stamp = stamp, at = at }
    end
    return reading.at
end

-- Whether a press must be (re-)armed for this context: not armed, armed for another
-- reading, or one the belt now judges stale (only `SetContext` decides that, so an aged
-- context is always handed back). A fresh arm is left alone (re-arming would take down
-- the difference beside it). `shownAt` is a handed-on press's first-shown instant.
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
    -- A bag row's terms the player edited are a different post: the press is armed
    -- again over them, and the lane stops a click that carries the old ones.
    if opts.termsKey ~= termsKey then return true end
    -- So is a task-list row the plan has changed since: the lane stops the old arm.
    if opts.shapeKey ~= shapeKey then return true end
    local now = frameNow()
    if asOf ~= nil and now ~= nil
        and (now - asOf) > (surface.pressWindow() or UI.CONFIRM_FRESHNESS_MAX or 30) then
        return true
    end
    return false
end

-- The press this paint gives the primary slot, for the focused row and the state.
local function pickPrimary(bar, row, state)
    -- A press waiting on the game stays exactly where the player saw it.
    for _, press in ipairs({ bar.post, bar.accept }) do
        if inFlight(press) then return press end
    end
    if row == nil then
        -- A bag row whose last units that post listed is gone from the list, and its
        -- ending still stands on the bar until the player picks another row.
        if selected ~= nil and spent[selected] and lastSettle ~= nil
            and lastSettle.taskUid == selected
            and (lastSettle.press == bar.post or lastSettle.press == bar.accept) then
            return lastSettle.press
        end
        return nil
    end
    -- The house is shut, posting is off or out of reach, or the player is in combat:
    -- the rows render and nothing arms.
    if DISARMED_STATES[state] then return nil end
    -- An ending on this row keeps saying how it ended until the player moves on.
    if spent[row.taskUid] then
        if lastSettle ~= nil and lastSettle.taskUid == row.taskUid
            and (lastSettle.press == bar.post or lastSettle.press == bar.accept) then
            return lastSettle.press
        end
        return nil
    end
    -- On Retail and WoW Forever the press stays where it stands while the row's own search is
    -- out, drawn not ready, and arms over the answer (surface.holdPress).
    if row.pricing and ask("AHPostRetailOrForever") == true then
        if type(row.diff) == "table" then return bar.accept end
        if row.state == "ready" or row.state == "armed_stale" then return bar.post end
        return nil
    end
    if type(row.diff) == "table" then return bar.accept end
    -- A row Ready off the price quote arms only where its live check can run now: not
    -- while its search is out, nor while the sweep or the spent budget holds it.
    if row.state == "ready" and row.quoted and (row.pricing or row.waits ~= nil) then
        return nil
    end
    if row.state == "ready" then return bar.post end
    return nil
end

-- Whether a row opens the editor: one the bags made, with a stack shape to edit. A
-- task list's row is the task list's terms and opens none.
function surface.editableRow(row)
    return type(row) == "table" and row.source == "local" and row.kind == nil
        and row.stackSize ~= nil
end

-- The editor over the focused row, where the row is one the bags made: the price the
-- next press would post (the player's own where they typed one), the stack shape and
-- the duration, each painted from the lane's model and never read back as an edit.
-- Any other row gets no editor, and its controls are emptied (rule 4).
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
    -- The row this editor now speaks for: every edit it hands the lane goes to THIS
    -- uid (commitTerms), and a row change repaints every control whatever it last
    -- held.
    local moved = editor._uid ~= row.taskUid
    editor._uid = row.taskUid
    -- The price box: the typed price, else the figure the next press posts (live, else
    -- the estimate), else the price on offer. Never rewritten under the player's cursor,
    -- and never a figure no press posts: a row skipped under the min price OFFERS a
    -- price (the next listing less the undercut, else the min price), beside a press that
    -- takes it, save on a row that says a vendor pays more (the offer would be a post
    -- against the row's own words). On Retail and WoW Forever the min price stays out of the
    -- box until it is taken: the row's line names it, and a figure there read as set.
    local live = type(row.live) == "table" and row.live or nil
    local belowFloor = row.state == "skipped" and row.reason == BBB.AH_SKIP_REASON_BELOW_MIN
    local estimate = (not belowFloor and type(row.estimate) == "table") and row.estimate
        or nil
    local offered = (row.fixedCopper == nil and type(row.suggest) == "table")
        and row.suggest.unitCopper or nil
    local floorOffer = false
    if offered == nil and row.fixedCopper == nil and belowFloor and type(row.skip) == "table"
        and tonumber(row.skip.minCopper) ~= nil and tonumber(row.skip.vendorCopper) == nil then
        -- The price that passes the listings under the min price over, where the lane
        -- found one (AHPost.lua steps.skipOffer); else the min price itself.
        offered = tonumber(row.skip.offerCopper) or tonumber(row.skip.minCopper)
        floorOffer = tonumber(row.skip.offerCopper) == nil
    end
    local boxed = offered
    if floorOffer and ask("AHPostRetailOrForever") == true then boxed = nil end
    -- The min price a row under it fell under, and the one it keeps while the price it took
    -- from the editor stands (surface.noteTook).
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
        -- A house that posts whole silver takes no copper box.
        if type(UI.MoneyInputGrain) == "function" then
            UI.MoneyInputGrain(box, ask("AHPostPriceGrain"))
        end
        local ok, focused = pcall(function() return box:HasFocus() end)
        if not (ok and focused) and (moved or box._painted ~= shown) then
            pcall(box.SetCopper, box, shown)
            box._painted = shown
            -- The box says the figure; the echo stays away until the player types.
            surface.showEcho(editor, nil)
        end
    end
    editor._offered = offered
    -- A figure only OFFERED reads as offered until the player takes it: the press over the
    -- row is not armed at it, where a figure in full colour is the one the press posts.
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
    -- The two steppers, like the price box, are never rewritten under the player's own
    -- cursor: the list repaints once a second while an age counts seconds.
    if type(editor.stack) == "table" and not stepperFocused(editor.stack) then
        pcall(editor.stack.SetRange, editor.stack, 1, tonumber(row.stackCap) or 1)
        pcall(editor.stack.SetValue, editor.stack, tonumber(row.stackSize) or 1, true)
    end
    if type(editor.stacks) == "table" and not commodity and not stepperFocused(editor.stacks) then
        pcall(editor.stacks.SetRange, editor.stacks, 1, tonumber(row.stacksCap) or 1)
        pcall(editor.stacks.SetValue, editor.stacks, tonumber(row.numStacks) or 1, true)
    end
    if type(editor.duration) == "table" and row.durationCode ~= nil then
        pcall(editor.duration.Select, editor.duration, row.durationCode)
    end
    -- "Use suggested" only where there is a typed price to take back: the min price a row under
    -- it took goes back to no suggested price, only to the same offer, while its reading still
    -- lists the item under that min price.
    local lowest = live and tonumber(live.lowestCopper) or nil
    local stillUnder = tookHere and took.copper == took.min and lowest ~= nil and lowest < took.min
    call(editor.reset, (row.fixedCopper ~= nil and not stillUnder) and "Show" or "Hide")
    surface.paintHide(editor)
    painting = false
    local width = type(detail.GetWidth) == "function" and tonumber(detail:GetWidth()) or nil
    if width ~= nil and width > 0 then width = width - 2 * select(2, surface.detailPad(view)) end
    -- The one box is fitted before anything measures it, and the key holds what a change
    -- of text size moves: the box's width and the captions' words.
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
    -- The price steps the row's own reading found, picked to post at (UI/PostSteps.lua).
    if UI.PostSteps ~= nil then
        UI.PostSteps.paint(editor, row, lines, width, surface.takePrice,
            surface.priceLineWidth(editor), row.matchFloor)
    end
    return true
end

-- The warning a price the player typed carries when a competing listing is cheaper:
-- a statement, never a substitution — the press still posts the typed price.
local function cheaperText(copper)
    return BBB.FormatLabel("AUC_CHEAPER_WARNING", "a listing at %s each is cheaper",
        surface.coins(copper) or "")
end

-- The last sighting of an item nothing prices and its age ("last seen 1g 20s 00c · 3 d ago"),
-- in the scan's own words where the player's own scan (`own`) saw it.
function surface.seenText(copper, seconds, own)
    local age, now = (ageWords(seconds)), own and ask("ServerNow") or nil
    if type(now) == "number" and type(seconds) == "number" then
        age = (quoteAge({ source = "scan", asOf = now - seconds }, nil, nil, true))
    end
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", BBB.FormatLabel("TOOLTIP_LAST_SEEN",
        "last seen %s", surface.coins(copper) or ""), age)
end

-- What a row nothing prices is measured against (AHPost.lua steps.beside), with its age: the
-- min buyout held for the item in any version, named as that, or the last sighting, with "vendor
-- pays more" where one does; then the seconds until those words move. Nil for none.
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

-- The line a row nothing prices says about the price on offer (the figure itself is
-- in the editor's box, beside its "Use this price" press): why it is only offered,
-- where it came from and how old that reading is. Short enough for the dock's
-- companion column. `beside`: the figure that keeps the listing an offer, said after it.
local function offerText(offer, beside)
    local age = (ageWords(offer.ageSeconds))
    if tonumber(offer.seenCopper) ~= nil then
        return surface.seenText(offer.seenCopper, offer.ageSeconds, offer.ownScan)
    end
    local lowest, unit = tonumber(offer.lowestCopper), tonumber(offer.unitCopper)
    local listing = lowest ~= nil and surface.coins(lowest) or nil
    local named = (listing ~= nil and unit ~= nil and not offer.own)
        and surface.undercutNamed(offer.undercutCopper, lowest, unit) or nil
    -- Past a bait the listing named is not the lowest; matched, it is the player's own.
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

-- Why a focused row at the house waits for the player's price, without the
-- instruction the bar beside it gives: nothing prices it (a search that found nobody
-- selling; what is known of it, where anything is: surface.besideText), or no listings could
-- be read (one the client did not answer).
function surface.needsPriceWhy(row)
    if row.unread == true then
        return label("AUC_NEEDS_PRICE_UNREAD_WHY", "No listings could be read for this item yet.")
    end
    return (surface.besideText(row.beside))
        or label("AUC_NEEDS_PRICE_WHY", "No price for this item yet.")
end

-- What a max price was measured off (AHPost.lua `steps.referenceOf`), as its age
-- sentence and the seconds until those words move: the quote's own for a market value or
-- a min buyout, the instant of the last post.
function surface.maxFromAge(from)
    if type(from) ~= "table" then return nil end
    if from.kind == "last" then return sinceWords(from.at) end
    return quoteAge(from.quote, from.kind == "market" and "market" or nil)
end

-- The seconds until an age only the focused row's detail line names next reads
-- differently, or nil.
function surface.focusedTick(model)
    local live = type(model.live) == "table" and model.live or nil
    local asks = type(model.asks) == "table" and model.asks or nil
    local soonest = nil
    local function take(step)
        if step ~= nil and (soonest == nil or step < soonest) then soonest = step end
    end
    if live ~= nil and live.maxFrom ~= nil then take(select(2, surface.maxFromAge(live.maxFrom))) end
    take(select(2, surface.besideText(model.beside)))
    take(select(2, surface.fallenText(model)))
    if asks ~= nil then
        take(select(2, ageWords(asks.ageSeconds)))
        if asks.maxFrom ~= nil then take(select(2, surface.maxFromAge(asks.maxFrom))) end
    end
    return soonest
end

-- The line a row asking over its max price says: the listing its reading found, less the
-- undercut where that is the price on offer (`offer`, the row's own), at that reading's
-- age; then the max price the listing stands over and what it was measured off, at its own
-- source and age. Short facts, so the dock's column keeps each figure whole on a line. nil
-- where the lane names neither figure.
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
            -- A version's max price asks even off its market value (AHPost.lua localAction).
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

-- A task-list row whose item has versions no search here tells apart is posted by hand
-- in the house's own window: the tab that posts there (the Sell tab on the modern
-- house, Auctions on the legacy one), and what the task asks for. nil without an item.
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

-- The same way past, short enough for the bar's two lines.
function surface.variantBarText()
    if ask("AuctionGeneration") == "modern" then
        return label("AUC_VARIANT_BAR_SELL", "post it yourself in the auction house's Sell tab.")
    end
    return label("AUC_VARIANT_BAR_AUCTIONS",
        "post it yourself in the auction house's Auctions tab.")
end

-- A line that names a reading's lowest listing, with what that reading passed where it
-- passed a bait (BaitListing.lua): the lowest it names is then the first price past it.
function surface.passed(text, bait)
    if type(bait) ~= "table" or tonumber(bait.units) == nil or tonumber(bait.percent) == nil then
        return text
    end
    return BBB.FormatLabel("AUC_STATUS_JOIN", "%s · %s", text, BBB.FormatLabel("AUC_BAIT_PASSED",
        "skipped %s listed %s%% lower", tostring(bait.farUnits or bait.units), tostring(bait.percent)))
end

-- Whether a reading passed a bait (the note surface.passed says).
function surface.baitPassed(bait)
    return type(bait) == "table" and tonumber(bait.units) ~= nil and tonumber(bait.percent) ~= nil
end

-- A reading's listing with no undercut taken off, at its age: the player's own (`own`), the
-- price past a bait (`passed`, never the lowest: the bait is cheaper), else the lowest.
function surface.listingAt(listing, ageSeconds, own, passed)
    local age = (ageWords(ageSeconds))
    if own then
        return BBB.FormatLabel("AUC_SOURCE_LIVE_OWN_AT", "your listing %s · %s", listing, age)
    elseif passed then
        return BBB.FormatLabel("AUC_SOURCE_LISTING_AT", "next listing %s · %s", listing, age)
    end
    return BBB.FormatLabel("AUC_SOURCE_LIVE_AT", "lowest listing %s · %s", listing, age)
end

-- The undercut a line names under `lowest` for a price of `unit`: the amount the player
-- set (`set`), or the smaller gap where something else held the price nearer the listing;
-- nil where they set none, so a price the house's grain alone put under the listing names
-- no undercut. A figure that carries no setting names the gap.
function surface.undercutNamed(set, lowest, unit)
    local gap = lowest - unit
    if gap <= 0 then return nil end
    set = tonumber(set)
    if set == nil then return gap end
    if set <= 0 then return nil end
    return math.min(set, gap)
end

-- The focused row's own reading, with its figures: the listing it undercuts and by how
-- much, so the arithmetic behind the press can be checked. The row's own line stays the
-- short form (the list's cells have no room). nil where the figure was not the lowest
-- listing less the undercut.
function surface.undercutLine(live)
    if type(live) ~= "table" or live.basis ~= "lowest" then return nil end
    local lowest, unit = tonumber(live.lowestCopper), tonumber(live.unitCopper)
    if lowest == nil or unit == nil then return nil end
    local bait = type(live.bait) == "table" and live.bait or nil
    local named = surface.undercutNamed(live.undercutCopper, lowest, unit)
    if named == nil then
        -- No undercut to name: the line is only said for what the reading passed.
        local said = bait ~= nil and tonumber(bait.units) ~= nil and tonumber(bait.percent) ~= nil
        local listing = said and surface.coins(lowest) or nil
        if listing == nil then return nil end
        -- Matched to the player's own listing, which no undercut is taken off, or to the
        -- price past the bait.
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

-- The focused row's figure where its max or min price decided it, in two answers: the
-- listing it was held under or over, at that reading's age; then that the max price held
-- it, and for a bag row what the max price was measured off, at its own age, or that the
-- min price did. nil where neither decided, or no listing was read.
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

-- The lane's sentence for a standing difference, its money in this surface's one
-- spelling (surface.coins), as the difference row above it draws the same figure.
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

-- A task-list row's price under the vendor's or the market value's floor (the lane's
-- `low`, in its stop's shape), as the facts of the detail line, on a bar whose post is the
-- player's own in the game's window. Nil where it stands under neither, or a press of ours
-- posts it (and stops on it).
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

-- A task-list row whose bags hold part of what it has left: each press lists one stack
-- the bags hold (AHPost.lua `steps.checkBags`), so the shortfall is said before the
-- press rather than as a stop on it. Nil where the bags hold it all, or none of it.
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

-- What a typed price brings once the house takes its cut, beside what a vendor pays: the
-- Sell tab's own two figures (AHSellSlot.lua). Nil where the cut cannot be read.
function surface.typedVendorNets(unit, vendor)
    unit, vendor = tonumber(unit), tonumber(vendor)
    local bps = tonumber(ask("AHPostVendorCutBps"))
    if unit == nil or vendor == nil or bps == nil or bps ~= bps or bps < 0 or bps >= 10000 then
        return nil
    end
    -- Rounded down: the house cuts a whole sale, not each unit.
    local net = math.floor(unit * (10000 - bps) / 10000)
    return BBB.FormatLabel("AUC_TYPED_VENDOR_NETS", "nets %s after the cut · a vendor pays %s",
        surface.coins(net), surface.coins(vendor))
end

-- What a price the player typed stands under by their rules, which it posts under all
-- the same (AHPost.lua `estimateFor`): nil where it stands under neither. A price over the
-- vendor's that nets under it once the house takes its cut (`vendorMore`) names what it
-- nets and what a vendor pays.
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

-- The Low price bar's sentence for a typed `row`: what a vendor pays where that alone stands
-- over the price (Retail and WoW Forever), else the posting rules.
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

-- The Low price bar's sentence where a row follows a market that has fallen far under the min
-- buyout held for it (AHPost.lua steps.farFallen), or a price typed there does: that min
-- buyout, at its age; then the seconds until those words move. Nil for any other row.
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

-- Whether the bar's Low price line over `row` is behind the player: their own last press on the
-- row, which `bar` still says listed, went out at a price as low.
function surface.tookFall(bar, row)
    local posted = surface.lastPosted
    if type(posted) ~= "table" or posted.bar ~= bar or posted.taskUid ~= row.taskUid then
        return false
    end
    local quantity, total = tonumber(posted.quantity) or 0, tonumber(posted.totalCopper)
    local unit = type(row.live) == "table" and tonumber(row.live.unitCopper) or nil
    return quantity > 0 and total ~= nil and unit ~= nil and unit * quantity >= total
end

-- FACTS BREAK BETWEEN THEMSELVES, never inside one ("stack 1 / of 3"): the parts joined
-- by the separator, each new line starting at a whole fact where the next one would run
-- past `width`. Measured in the small face the line draws in (the badge probe), through
-- the trusted setter: the parts are this surface's own text, and the untrusted one strips
-- the `|` of every coin's icon escape, so a coin measured as its escape's letters.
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

-- A composed sentence's facts, split where it joins them (AUC_STATUS_JOIN's separator,
-- which every translated line uses), or nil for a sentence of one fact.
function surface.facts(text)
    if type(text) ~= "string" then return nil end
    local sep = surface.joinSeparator()
    local parts = {}
    for part in (text .. sep):gmatch("(.-)" .. (sep:gsub("%p", "%%%0"))) do
        if part ~= "" then parts[#parts + 1] = part end
    end
    return #parts > 1 and parts or nil
end

-- What AUC_STATUS_JOIN puts between two facts in this client's language (BBB.JoinSeparator).
function surface.joinSeparator()
    return BBB.JoinSeparator()
end

-- The facts on one line: a sentence a clause follows ends at the separator, not at its
-- own period ("meanwhile · set by your task list"). Only a period after a word is
-- dropped, never an abbreviation's ("24 Std.", "24 ч."): the last word is read by its
-- bytes, so a Cyrillic word (two bytes a letter) counts as an English one does.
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

-- Put the detail's one line after `anchor` (or at the line's start): beside the deposit
-- where one line holds it, else the full width under it, up to two lines; relayout grows
-- the band (detailNoteExtra, from `detail._noteTop`).
local function placeNote(view, detail, anchor, line, parts)
    local note = detail.note
    surface.padDetail(view)
    local pad = tonumber(detail._padX) or 0
    -- Measured where the deposit's caption stands, before the line is placed after it.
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
        -- Under the deposit, from the band's left edge.
        x = 0
        top = UI.AUCTIONING_DETAIL_HEIGHT - UI.AUCTIONING_DETAIL_NOTE_INSET
    end
    -- A line of several facts that does not hold on one line breaks between them.
    if type(parts) == "table" and #parts > 1 and width > 0
        and UI.TextWidth(note.text, 0) > width - x then
        local wrapped = surface.factLines(parts, width - x)
        if wrapped ~= nil then setResolver(note, function() return wrapped end) end
    end
    detail._noteX, detail._noteTop = x, top
    surface.anchorLine(view)
    -- The block folds at the width it now has.
    if type(note.Fit) == "function" then pcall(note.Fit, note) end
end

-- In the dock's column (whose bar keeps the count and the total): the post the press
-- lists as quantity and unit price, labelled ("8 × 12s 0c each"), for a row with no
-- editor only (a bag row's editor already states both). Nil without a unit figure.
local function pressLine(row)
    local quantity, unit = pressPost(row)
    quantity = tonumber(quantity)
    if quantity == nil or quantity < 1 or tonumber(unit) == nil then return nil end
    local coins = surface.coins(unit)
    if coins == nil then return nil end
    return BBB.FormatLabel("AUC_DETAIL_POST", "%d × %s each", quantity, coins)
end

-- The detail for the focused row: the editor over a bag row, then one line — deposit
-- and provenance for a row carrying the lane's figure, the estimate's own source for a
-- row showing one, and the row's own sentence for one that is not postable.
local function paintDetail(view, row, name, asOf)
    local detail = view.detail
    if type(detail) ~= "table" then return end
    if row == nil then
        clearDetail(detail)
        -- Nothing focused, no editor: the stack stops reserving its lines, and the
        -- dock's column unfolds pane 1 (relayout).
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
    -- A plan row's line says where its terms come from (it has no editor). A row that
    -- cannot post says its reason FIRST, so a cut takes the provenance, never the reason.
    local planTerms = row.source == "plan"
        and label("AUC_PLAN_TERMS", "set by your task list") or nil
    local function withPlan(text)
        if planTerms == nil then return text end
        if text == nil or text == "" then return planTerms end
        return metaText(text, planTerms)
    end
    -- An edit the lane refused is said first, where the player just typed; so is how a
    -- price is written, while the box holds text no money reading accepts.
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
            -- A row waiting only for its reading says where its estimate came from (the
            -- bar says what holds the reading); a
            -- row nothing prices says what the lowest listing would make it, which is
            -- on offer in the editor; every other row says its own sentence. A row a
            -- press was refused on while an earlier post lists keeps its figure's line:
            -- the bar says what it waits for.
            -- A row Ready off the price quote says that figure's line, as its row does.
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
                -- The bar asks for the price (sectionLine): the line says only why.
                sentence = surface.needsPriceWhy(row)
            else
                sentence = source ~= nil and withHours(source) or rowStateText(row, true)
            end
            sentence = withPlan(sentence)
        end
        -- Its facts break between themselves, never inside one: a coin figure split
        -- over two lines ("less your 1s / 00c undercut") reads as two amounts.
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
    -- The live figure's provenance (the reading that set it, one source per figure),
    -- then the duration, then the warning a typed price carries when a listing is
    -- cheaper. Only an unmoved task-list figure names its legend entry and age.
    local source
    if row.source == "plan" and live.basis == "normal" and type(name) == "string" then
        source = sourceLine(name, asOf)
    else
        source = figureSource(row)
    end
    -- The press lists one stack of several (AUC-D5): the line says which, so the
    -- bar's total beside it reads as that stack's rather than the row's. A held post
    -- and a standing difference carry their own quantity on the bar.
    local stackOf = (row.pending == nil and row.diff == nil) and stackOfText(row) or nil
    -- THE ORDER A NARROW LINE KEEPS: where the terms come from, then (in the dock) the
    -- post the press lists, then the figure's source and age and the warning, and only
    -- then which stack and the duration (the editor states those too). Up to two lines.
    -- An unstaged legacy deposit is the line's first fact, set off by the separator.
    local parts = {}
    local function add(part)
        if part ~= nil and part ~= "" then parts[#parts + 1] = part end
    end
    -- Where the player posts by hand, a task list's price under what this client holds for
    -- the item is said first, in the stop's own words: no press of ours stops it there.
    local low = surface.guidedLow(view, row)
    for _, fact in ipairs(low or { planTerms }) do add(fact) end
    if deposit == nil and why == "unstaged" then add(TEXT.depositAtStaging()) end
    if view.mode == "compact" and not view.editorShown then add(pressLine(row)) end
    -- A figure its max price held down: the listing with its age stays one fact, as the
    -- undercut line is, and what held it breaks between its own.
    local read, held = surface.heldLine(live)
    -- A version priced off its own listing alone names that listing, and beside it what any
    -- version of the item goes for.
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

-- The section's own line on the bar, for whatever the primary press is not saying.
local WAIT_STATES = {
    building = true, throttled = true, waiting_coordinator = true, sweep_in_flight = true,
}

local function sectionLine(bar, state, row)
    local primary = bar:Primary()
    local phase = primary ~= nil and call(primary, "Phase") or nil
    -- A Refresh the lane could not read for (surface.refreshRefused) says why over the
    -- press it left, aged or armed.
    local refused = surface.notPosted
    if row ~= nil and type(refused) == "table" and refused.kind == "searches"
        and refused.taskUid == row.taskUid and (phase == "stale" or phase == "armed") then
        local said = refused.sentence
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = function() return said end, tone = "warn" })
        return true
    end
    -- A row its second press listed in full waits out the second the game may still refuse it in.
    if row ~= nil and (tonumber(row.leftQty) or 0) <= 0 and ask("AHPostConfirmWaits", row.taskUid) == true then
        bar:SetState("pending")
        return true
    end
    -- A post the game never confirmed holds its item to review; on Retail and WoW Forever
    -- the bar names the way past it.
    if surface.unknownHeld(row, phase) then
        bar:SetState("unknown", { becauseResolver = TEXT.unknownWayOut })
        return true
    end
    -- A press still waiting on a run of auctions the lane follows for another row: the row
    -- picked meanwhile is told what still lists, over the press standing not ready.
    if phase == "pending" and row ~= nil then
        local ctx = call(primary, "Context")
        if type(ctx) == "table" and ctx.taskUid ~= row.taskUid and surface.followsRun(ctx) then
            bar:SetState("pending", { becauseResolver = surface.stillListingText })
            return true
        end
        -- Its own run gone quiet past the lane's wait: the house's close is the way out, until
        -- the game is heard again and the press's own wait comes back.
        if type(ctx) == "table" and ctx.taskUid == row.taskUid then
            surface.quietLine = surface.quietLine or { becauseResolver = TEXT.unknownWayOut }
            if ask("AHPostQuiet", row.taskUid) == true then
                bar:SetState("unknown", surface.quietLine)
                return true
            end
            if bar:Model() == surface.quietLine then
                bar:SetState("pending")
                return true
            end
        end
    end
    -- The press speaks for itself while it waits, stops, ages or has ended, and a
    -- guided row armed on the bar says "Your move" with its own instruction.
    if phase == "pending" or phase == "blizzard_confirm" or phase == "review"
        or phase == "stale" or phase == "done" then
        return false
    end
    if phase == "armed" and call(primary, "Mechanism") == "player-executes" then
        return false
    end
    -- The posting rules have taken the list's place: nothing on the bar is about them,
    -- and "pick an item" over a panel with no items on it is an instruction the player
    -- cannot follow.
    if rulesOpen then
        bar:SetState("idle")
        return true
    end
    -- THE RUN ENDS ON WHAT IT CAME TO: nothing is left to post, so no row is picked, and the
    -- line stands until the player's next pick or press (surface.lastPosted goes with it).
    if row == nil and surface.runOver and not DISARMED_STATES[state]
        and surface.lastPosted ~= nil and surface.lastPosted.bar == bar then
        bar:SetState("done", { becauseResolver = surface.runText })
        return true
    end
    -- A box holding a figure the lane does not take: the press stands down under the
    -- lane's own reason until the box reads (surface.draftHeld).
    local draft = row ~= nil and surface.heldDraft(row.taskUid) or nil
    if draft ~= nil then
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = surface.draftText(draft), tone = "warn" })
        return true
    end
    if row ~= nil and type(row.diff) == "table" then
        local latched = row.diff
        bar:SetState("review", {
            -- A short bag is not a changed quantity: the press lists what it always did,
            -- and the task (or the bag row) ends short of its count.
            titleResolver = (latched.kind == "shortfall" and TEXT.shortfallTitle)
                or (latched.kind == "low_price" and TEXT.typedLowTitle) or nil,
            becauseResolver = function() return surface.diffText(latched) end,
        })
        return true
    end
    -- A press refused over a locked stack, held until the lock clears (surface.lockHeld).
    if row ~= nil and not DISARMED_STATES[state] and surface.lockHeld(row) then
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = surface.lockText, tone = "warn" })
        return true
    end
    if row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state] and surface.gateHeld(row) then
        bar:SetState("pending", { becauseResolver = function()
            return ask("AHPostRowText", "client_busy") or ""
        end })
        return true
    end
    if row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state] then
        -- The client's own warning for the held post follows the lane's sentence, as
        -- warningLine says it: the lane took the client's dialog down.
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
    -- Post drawn ready over a price the player typed waits on none of these (surface.holdPress):
    -- the bar says the row's own line, its Low price warning included, never a wait.
    local typedReady = row ~= nil and phase == "armed" and bar.heldSince == nil
        and surface.typedRow(row) and ask("AHPostRetailOrForever") == true
    if state == "sweep_in_flight" and not typedReady then
        -- The addon's own sweep, under its own title, never the game's wait; the way
        -- past it is the pause beside the line (paintPresses).
        bar:SetState("pending", { titleResolver = UI.SweepHold.title,
            becauseResolver = UI.SweepHold.line })
        UI.SweepHold.watch(surface.sweepWatch, scheduleRefresh, surface.visitOpen)
        return true
    end
    -- A WAIT WITH NO NAME OF ITS OWN IS SAID ONLY PAST surface.QUIET_WAIT (Retail and WoW
    -- Forever): the game's gate, or the focused row's own search, holding the press drawn
    -- not ready (surface.holdPress) changes nothing else on the bar before then, and never over
    -- the page's own first pick, which the player asked nothing of. A market scan holding the
    -- gate is named at once.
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
    -- A figure typed into the focused row's box and not set yet: the armed press still
    -- stands over the price it was armed with. A figure a press already found refused
    -- keeps that stop's sentence instead.
    local stop = surface.notPosted
    if row ~= nil and primary ~= nil and phase == "armed" and surface.priceDraft(row.taskUid)
        and not (stop ~= nil and stop.taskUid == row.taskUid and stop.kind == "refused") then
        bar:SetState("guided", { becauseResolver = TEXT.priceDraft })
        return true
    end
    -- A press that posted nothing and re-armed the same press over the same row says so
    -- until the player presses or picks again: the screen would otherwise look exactly as
    -- it did before the click. Not over a typed price the click only set under the player's own
    -- rules, nor over one read again that has fallen far: the Low price warning below is what
    -- the next press needs said.
    local fallen = row ~= nil and surface.fallenText(row) ~= nil and surface.typedUnderText(row) == nil
    if stop ~= nil and row ~= nil and stop.taskUid == row.taskUid and primary ~= nil
        and phase == "armed" and TEXT.NOT_POSTED[stop.kind] ~= nil
        and not (stop.kind == "typed" and surface.typedUnderText(row) ~= nil)
        and not (stop.kind == "stale" and fallen) then
        local said = stop.sentence
        bar:SetState("disarmed", { titleResolver = TEXT.notPostedTitle,
            becauseResolver = said ~= nil and function() return said end
                or TEXT.NOT_POSTED[stop.kind], tone = "warn" })
        return true
    end
    -- A row that follows a market fallen far under the price held for it says so over its Post,
    -- ahead of the last post's own line: it was priced low by a rule, not by the player. Over its
    -- own next lot the last post's line stands (surface.tookFall): that press took the price.
    if fallen and primary ~= nil and (phase == "armed" or held) and not surface.tookFall(bar, row) then
        bar:SetState("disarmed", { titleResolver = TEXT.typedLowTitle,
            becauseResolver = function() return (surface.fallenText(row)) or "" end, tone = "warn" })
        return true
    end
    -- THE LAST POST STAYS SAID. A confirmed post hands the press on to the next one
    -- (advanceAfterPost), and the armed press then took the bar over at once, so
    -- nothing on screen said anything had listed. The bar keeps naming what listed —
    -- the item, the count, the total and the deposit — beside the press now armed on
    -- the next post, until the player presses or picks again.
    local posted = surface.lastPosted
    if posted ~= nil and posted.bar == bar and primary ~= nil and (phase == "armed" or held) then
        bar:SetState("done", { becauseResolver = surface.lastPostedText })
        return true
    end
    -- A price the player typed under their own min price or the vendor price is posted as
    -- typed (never overridden): the bar says so before the press, in the warn register.
    if row ~= nil and primary ~= nil and phase == "armed" and surface.typedUnderText(row) ~= nil then
        bar:SetState("disarmed", { titleResolver = TEXT.typedLowTitle,
            becauseResolver = surface.typedLowReason(row), tone = "warn" })
        return true
    end
    -- A focused bag row skipped under the player's lowest price: the one way past it,
    -- ahead of "nothing here can be posted", which is the section's word and not this
    -- row's (a typed price posts it).
    if primary == nil and row ~= nil and row.state == "skipped" and row.source == "local"
        and row.reason == BBB.AH_SKIP_REASON_BELOW_MIN and state ~= "budget_spent"
        and not DISARMED_STATES[state] then
        local overMax = type(row.skip) == "table" and tonumber(row.skip.maxCopper) ~= nil
        -- A row a vendor pays more for asks nothing: its own word, in the quiet register.
        if not overMax and type(row.skip) == "table" and tonumber(row.skip.vendorCopper) ~= nil then
            bar:SetState("disarmed", { titleResolver = ROW_BADGE[row.betterKept and "skipped" or "vendor"][2],
                becauseResolver = STATE_TEXT.vendor_more })
            return true
        end
        -- With a price on offer that is not the min price, the bar asks as it does over
        -- any offered price; the detail line names the figures.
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
    -- A focused task the search cannot address: the way past it on the bar, in the
    -- tab's words (the detail line says why and what the task asks for).
    if row ~= nil and row.state == "blocked" and row.searchReason == "item_key_ambiguous"
        and not DISARMED_STATES[state] then
        bar:SetState("guided", { becauseResolver = surface.variantBarText })
        return true
    end
    -- A focused plan row the choke refused at a neutral house: the bar says why in the
    -- row's own words ahead of "nothing here can be posted", which blames each row and
    -- names none — and the task is this realm's, so no "another realm" either.
    if row ~= nil and row.state == "blocked" and row.neutralHouse == true
        and not DISARMED_STATES[state] then
        -- Titled for where the player is, as Shopping and Cancel scan title it: a house
        -- that refuses the task outright is not an attempt that went wrong.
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
    -- The rows render in these, and the bar says why nothing on it arms: the house is
    -- shut (the list is a preview of the bags), posting is off or out of reach, the
    -- player is in combat.
    if state == "ah_closed" then
        bar:SetState("disarmed", { titleResolver = TEXT.closedTitle,
            becauseResolver = STATE_TEXT.ah_closed })
        return true
    end
    if DISARMED_STATES[state] then
        -- The website's switch for this release: nothing was tried, so not "Not done";
        -- titled in the word the rows say it in.
        local paused = state == "adapter_disabled" and surface.postingOff == "paused"
        bar:SetState("disarmed", { becauseResolver = STATE_TEXT[state],
            titleResolver = paused and ROW_BADGE.paused[2] or nil })
        return true
    end
    -- A focused row that waits for the player's own price: what to do about it.
    if primary == nil and row ~= nil and row.state == "deferred"
        and row.reason == "needs_price" then
        local offered = row.fixedCopper == nil and type(row.suggest) == "table"
        local because = offered and STATE_TEXT.needs_price or STATE_TEXT.needs_price_typed
        if offered and type(row.asks) == "table" then because = STATE_TEXT.asks end
        bar:SetState("guided", { becauseResolver = because })
        return true
    end
    -- A focused row the held min buyout prices under the min price: the detail line names
    -- the figures, and the bar the way past them; a held figure offers no price.
    if primary == nil and row ~= nil and row.state == "deferred" and type(row.held) == "table" then
        if tonumber(row.held.vendorCopper) ~= nil then
            bar:SetState("disarmed", { titleResolver = ROW_BADGE[row.betterKept and "skipped" or "vendor"][2],
                becauseResolver = STATE_TEXT.vendor_more })
            return true
        end
        bar:SetState("guided", { becauseResolver = STATE_TEXT.needs_price_typed })
        return true
    end
    -- A focused row a press was refused on while an earlier post still lists: what it
    -- waits for, said once, here (the detail line keeps the row's own figure).
    if primary == nil and row ~= nil and row.state == "deferred" and row.reason == "throttled" then
        bar:SetState("pending", { becauseResolver = surface.stillListingText })
        return true
    end
    -- A focused row Ready off the price quote whose live check the sweep or the spent
    -- budget holds: what its post waits for, in the quiet register a wait takes.
    if primary == nil and row ~= nil and row.quoted and row.waits ~= nil then
        bar:SetState("disarmed", { becauseResolver = function()
            return ask("AHPostDeferText", row.waits) or ""
        end })
        return true
    end
    -- A focused row that waits: its own sentence, never "nothing selected" under its
    -- highlight, on Retail and WoW Forever beside rows that are Ready too, since the page has
    -- read one as the house opened. A wait on the game (its auctions or the item's data not read
    -- yet) in the info register; any other wait in the quiet one.
    if primary == nil and row ~= nil and row.state == "deferred" and (state == "choose"
        or (state == "ready" and ask("AHPostRetailOrForever") == true)) then
        local onGame = row.reason == "owned_unread" or row.reason == "item_data_pending"
        local sentence = rowStateText(row, true)
        bar:SetState(onGame and "pending" or "disarmed",
            { becauseResolver = function() return sentence end })
        return true
    end
    -- Rows waiting or ready and none focused say nothing: the list and the presses beside
    -- it are the whole of what there is to do.
    bar:SetState(primary ~= nil and "ready" or "idle")
    return true
end

-- Settle the press a post is waiting on, from the lane's own observation window. The
-- window is CLOSED once the lane stops observing, and the outcome it closed on is
-- the lane's last: a listing the client announced is confirmed, a listing the owned
-- list shows is confirmed for the player (the lane keeps the receipt at `unknown`,
-- which is the honest attribution), a refusal fails, and silence stays unknown.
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
        -- The game refused the call for this addon: the settle hands every mount to the guided
        -- row, whose own instruction the bar says, as a refusal inside the click does, until the
        -- call's own answer names the post listed (surface.followLate).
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

-- Whether the lane still follows the run of auctions the press over `ctx` set the client listing
-- (Retail and WoW Forever): the press waits on it, and settles from its end.
function surface.followsRun(ctx)
    local uid = type(ctx) == "table" and ctx.taskUid or nil
    return uid ~= nil and ask("AHPostFollowsRun", uid) == true
end

-- An unknown the press's own deadline settled while the lane was still observing,
-- decided by what the lane saw once its window closed: an observed listing clears the
-- latch (`UI.ClearUnknownLatch`) and the bar says Done; a refusal clears it too;
-- silence keeps it. An open window is looked at again, a bounded number of times.
local RECONCILE_TRIES = 3

local function reconcilePost()
    surface.releaseUnknowns()
    if surface.releaseCarried() then scheduleRefresh() end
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
        -- The lane saw the listing after the press had settled, so the press played none.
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
    elseif bar ~= nil then
        bar:SetState("unknown", { becauseResolver = postOutcomeSentence("unknown") })
    end
    return true
end

-- ── An unconfirmed post frees itself (Retail and WoW Forever) ───────────────
--
-- A post the game never confirmed holds its item to review (UI/Confirm.lua's latch), so
-- one press never posts twice. A bag row's hold lets go on EVIDENCE alone, never on a timer
-- and never on an announcement the client's own list cannot name: a whole read of the
-- player's auctions this visit, newer than the read the post was measured from, listing the
-- post's own units at its own version and price beyond what that read did; or a FRESH VISIT,
-- since the next one reads the bags and the auctions afresh and what the bags then hold is
-- what posts (surface.releaseVisit). A task-list row's post counts toward its task, which a
-- bag read cannot tell: Price all items lets it go (BBB:AuctioningBuild), as the lane's own
-- sentence over it says.

-- A read of the player's auctions this visit that is whole and has nothing newer coming.
function surface.wholeRead(snapshot)
    return type(snapshot) == "table" and snapshot.current == true
        and type(snapshot.rows) == "table" and not snapshot.truncated
        and not snapshot.incomplete and not snapshot.pending
end

-- The units a read lists of a post's own version (`record.version`) at its unit price.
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

-- What a bag row's post was as it went out, which is all its release is matched against: the
-- version it posts, the units and unit price its press sends (the bar's own post, pressPost,
-- and an accepted moved price's new figure), and the read standing then, which its listing is
-- measured beyond.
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

-- A bag row's post that ended unknown is held for this visit, whatever its bags do next.
function surface.noteUnknown(uid)
    if uid == nil or ask("AHPostRetailOrForever") ~= true then return end
    local sent = surface.sentRead
    if type(sent) ~= "table" or sent.taskUid ~= uid or not sent.bagRow then return end
    local held = surface.unknowns or {}
    if held[uid] == nil and type(sent.version) == "table" and sent.quantity ~= nil
        and sent.quantity > 0 and sent.unit ~= nil then
        held[uid] = { version = sent.version, quantity = sent.quantity, unit = sent.unit,
            from = sent.snapshot }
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
        -- The read the post was sent over is the baseline, else the first whole read after
        -- its ending; a later one listing more of its units than that shows the listing.
        if not seen and snapshot ~= nil then
            local from = record.from
            if record.baseline == nil and from ~= nil then
                record.baseline = surface.listedUnits(from, record)
                record.serial = from.serial
            end
            local units = surface.listedUnits(snapshot, record)
            if record.baseline == nil then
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
                surface.endSeen(uid)
            end
        end
    end
    if next(held) == nil then surface.unknowns = nil end
    return released
end

-- The bar still ending on a post just seen listed says so, in place: the press stays
-- where it is until the player picks the row again.
function surface.endSeen(uid)
    local ended = lastSettle
    if ended == nil or ended.taskUid ~= uid or ended.result ~= "unknown" then return end
    ended.result = "seen"
    local bar = barOf(ended.press)
    if bar ~= nil then
        bar:SetState("done", { becauseResolver = postOutcomeSentence("confirmed") })
    end
end

-- The house's edges. Closing lets go every bag row this visit held, its stack in the bags or
-- not: the next opening reads the bags and the auctions afresh.
function surface.releaseVisit(opening)
    local held = surface.unknowns
    surface.unknowns, surface.sentRead = nil, nil
    if opening or ask("AHPostRetailOrForever") ~= true
        or type(UI.ClearUnknownLatch) ~= "function" then
        return
    end
    for uid in pairs(held or {}) do pcall(UI.ClearUnknownLatch, uid) end
end

-- The bags list's search box lets go of the keyboard when the house closes: nothing is left
-- there to type for, and a held box would take the movement keys.
function surface.releaseSearchFocus()
    for _, view in ipairs(views) do
        local box = type(view.queuePane) == "table" and view.queuePane.filterBox or nil
        if box ~= nil and call(box, "HasFocus") == true then call(box, "ClearFocus") end
    end
end

-- At the close a post press still waiting on the game settles on what the lane concluded
-- (Retail and WoW Forever): a post it closed refused or listed ends so (settlePost), and one
-- still unanswered ends unknown, since no visit is left to observe it in and no press of this
-- visit stands into the next. A press whose run the lane follows past the close is held so
-- until the lane settles that run (surface.releaseCarried).
function surface.settleInFlight()
    if ask("AHPostRetailOrForever") ~= true then return end
    settlePost()
    for _, view in ipairs(views) do
        local bar = view.bar
        for _, press in ipairs(type(bar) == "table" and { bar.post, bar.accept } or {}) do
            if inFlight(press) then
                local ctx = call(press, "Context")
                if surface.followsRun(ctx) then
                    surface.carried = surface.carried or {}
                    surface.carried[ctx.taskUid] = true
                end
                call(press, "Settle", "unknown", "no_outcome_observed")
            end
        end
    end
    postWatch, reconcile = nil, nil
end

-- A press held over a run the house closed on lets go once the next visit's whole read of the
-- player's auctions has settled that run; a run a read could settle only in part keeps it held,
-- as any post the game never confirmed.
function surface.releaseCarried()
    local carried = surface.carried
    if carried == nil or type(UI.ClearUnknownLatch) ~= "function" then return false end
    local released = false
    for uid in pairs(carried) do
        if not surface.followsRun({ taskUid = uid }) then
            carried[uid] = nil
            if ask("AHPostAwayEnded", uid) == "read" then
                local ok, cleared = pcall(UI.ClearUnknownLatch, uid)
                released = released or (ok and cleared == true)
            end
        end
    end
    if next(carried) == nil then surface.carried = nil end
    return released
end

-- Whether the bar's press stands on a post the game never confirmed (Retail and WoW
-- Forever): held to review over the row, or the ending the post left.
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

-- A post the bar settled failed that the lane booked after all, when the client's late
-- answer named it (AHPost.lua errorTail): while the bar still shows that row it stops
-- saying nothing was listed. The focus stays where the player has it. The watch ends at
-- the next press or another row.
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
    -- A refusal's guided row may have replaced the press: every bar on the row says it.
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

-- What the bar says as a post settles listed: on Retail and WoW Forever the sentence it keeps
-- saying beside the next press (surface.lastPostedText), said once from the settle on; on the
-- Classic clients the lane's word, as before.
function surface.settledText(outcome)
    local rec = surface.lastPosted
    if ask("AHPostRetailOrForever") == true and type(rec) == "table"
        and rec.taskUid == outcome.taskUid then
        return surface.lastPostedText
    end
    return postOutcomeSentence("confirmed", outcome)
end

-- The bar's presses for this state: the primary, the price-check press (the
-- secondary while nothing on the bar posts, a tertiary beside a press that does) and
-- the client's own second press.
-- The way back from the posting rules in the auction house's pane, under their well
-- (paintRules hides the head's). Made the first time it is
-- needed, so no other mount carries it. Not one of the bar's slots, whose ceiling cuts a
-- long translation: the bar holds nothing over the rules and folds, and the press stands
-- at the foot of pane 2 in the row the rules leave it (surface.rulesFoot), its right end
-- where the bar's is, as wide as its words.
function surface.rulesBack(view)
    local bar = view.bar
    if bar.rulesBack == nil then
        bar.rulesBack = UI.Button(view.queuePane or bar, {
            kind = "secondary", fit = true, minWidth = 120,
            key = "AUC_RULES_CLOSE", fallback = "Back to your items",
            onClick = function()
                -- "Price all items" comes back under the same click's twin.
                surface.noteHandOn(view, true)
                BBB:AuctioningToggleRules(false)
            end,
        }) or false
        call(bar.rulesBack, "Hide")
    end
    return bar.rulesBack or nil
end

-- What the open rules leave under their well in the auction house's pane: the bar's press
-- row and the gap over it, for the way back; 0 elsewhere.
function surface.rulesFoot(view)
    if not (rulesOpen and surface.inPane(view)) then return 0 end
    local width = widthOf(view.queuePane)
    return UI.ActionBarRowHeight(width > 0 and width or nil) + themeSpace("sm", 4)
end

-- Drawn only once the bar has folded: a press still in flight keeps the bar standing over
-- the foot, and the way back would drop by the bar's height as that press settles.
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

-- The bags list's head holds the price check, left of "Posting rules", in the pane and the
-- window on Retail and WoW Forever, and the sweep's pause in the same place while a sweep
-- holds the queue: one slot as wide as the wider of the two, kept while the list stands, so
-- the counts beside it never move for a press that comes or goes. `press` is the one
-- offered now, or nil; `shown` whether the head holds the slot at all; `ready` whether the
-- price check takes a click: while a build or a row's read is out, or a stop stands on the bar,
-- it stands greyed in its place rather than leaving it, its hover saying why (`why`, a
-- surface.headReason pair).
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

-- Why Price all items stands greyed, as a reason key and its words: the stop on the bar, or
-- the section's own word for the wait it comes back after.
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
    -- The gate a read of the addon's own holds is that read's wait, not the house's.
    if state == "throttled" then
        if surface.scanHoldsGate() then return surface.HEAD_WAIT.sweep_in_flight end
        local queue = ask("AHPostQueueState")
        if (row ~= nil and row.pricing) or (type(queue) == "table" and queue.building == true) then
            return surface.HEAD_WAIT.building
        end
    end
    return surface.HEAD_WAIT[state] or surface.HEAD_WAIT.building
end

-- Whether the section waits on nothing but the read of the row the page picked by itself: no
-- wait of the player's, and a price check starts over it (AHPost.lua AHPostQueueBuild).
function surface.ownReadOnly(state)
    if surface.ownPick == nil or (state ~= "building" and state ~= "throttled") then return false end
    local queue, row = ask("AHPostQueueState"), ask("AHPostRow", surface.ownPick)
    return type(queue) == "table" and queue.building ~= true and tonumber(queue.pricing) == 1
        and type(row) == "table" and row.pricing == true
end

local function paintPresses(bar, state, row, primary)
    -- NOT WHILE THE QUEUE IS BEING PRICED. A build resets the queue whatever it holds
    -- (AHPostQueueBuild), so "Price all items" pressed beside "priced 1 of 6" threw
    -- away every reading already taken and spent the visit's shared search budget on
    -- them again. The press comes back when the wait ends. Nor over the posting rules,
    -- which have taken the list's place: there is no list on screen to price.
    local buildable = not ROWLESS_STATES[state] and not DISARMED_STATES[state]
        and (not WAIT_STATES[state] or surface.ownReadOnly(state)) and not rulesOpen
    -- The client's second press is offered only where the bar arms at all: over a
    -- house the player has left, in combat or with posting off, "Confirm the post"
    -- would be a live call on a state that disarms everything else.
    local awaiting = row ~= nil and row.reason == "awaiting_client_confirmation"
        and not DISARMED_STATES[state]
    local secondary, tertiary = nil, nil
    -- No detour beside a stop: while a difference stands, the bar's presses are the
    -- stop's own.
    local stopped = row ~= nil and type(row.diff) == "table"
    local view = bar._view
    local pane = type(view) == "table" and view.queuePane or nil
    local head = pane ~= nil and pane.headSlot ~= nil and view.mode ~= "compact"
    -- In the dock's column Post's place stays Post's with nothing armed: the price check and
    -- the pause stand beside it, never in it (Retail and WoW Forever).
    call(bar, "HoldPrimaryPlace", type(view) == "table" and view.mode == "compact"
        and ask("AHPostRetailOrForever") == true)
    -- Over the market sweep the one press is the player's pause, offered while the sweep
    -- can take it and greyed while it lands at the page in hand.
    local pause = state == "sweep_in_flight" and not rulesOpen
        and UI.SweepHold.offer(head and pane.headPause or bar.pause) or nil
    local offered = nil
    if head then
        -- POST'S PLACE IS POST'S: the price check and the sweep's pause stand in the bags
        -- list's head (surface.headPress), so a click aimed at Post never lands on them.
        -- The client's own second press is the same post's, and keeps the bar.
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
    -- The price check stands only where the list holds rows at an open house; where it does not
    -- (nothing to price, no house, posting off, a fight) the head holds no slot for it.
    if pane ~= nil then
        local shown = head and not ROWLESS_STATES[state] and not DISARMED_STATES[state]
        surface.headPress(view, offered, shown, buildable and not stopped,
            shown and surface.headReason(state, stopped, row) or nil)
    end
    -- The game's second press confirms money, so it never leaves row 1.
    if bar:Secondary() ~= secondary then
        bar:SetSecondary(secondary, { mayDrop = secondary ~= bar.clientConfirm })
    end
    local current = bar:Tertiaries()
    if (current[1] ~= tertiary) or (#current > 1) then
        bar:SetTertiary(tertiary ~= nil and { tertiary } or nil)
    end
    if secondary == bar.build then call(bar.build, "Refresh") end
    if tertiary == bar.rebuild then call(bar.rebuild, "Refresh") end
    if secondary == bar.clientConfirm then call(bar.clientConfirm, "Refresh") end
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

    -- THE DOCK'S PRESSES NEVER MOVE: its bar is held to the dock's foot, so a state line
    -- that comes, goes or wraps stands above them rather than pushing them up.
    call(bar, "SetStateOnTop", view.mode == "compact")
    -- The primary. Every press that is not it stands down, unless it is in flight.
    local primary = pickPrimary(bar, row, state)
    for _, press in ipairs({ bar.post, bar.accept }) do
        if press ~= nil and press ~= primary and not inFlight(press)
            and call(press, "Phase") ~= "idle" then
            call(press, "Disarm")
        end
        if press ~= nil and press ~= primary then call(press, "Hide") end
    end
    -- The difference's own press says what its click lists: the moved price, or the
    -- count a short bag (or a lowered cap) leaves this press.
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

    -- The context line and the detail line, for the focused row alone: the task's
    -- own item and quantity, and the lane's live figure where the row carries one.
    local name, asOf = nil, nil
    if row ~= nil then
        -- The item the bar describes, for the record a confirmed post leaves
        -- (notePosted). Replaced only when it moves: this runs on every repaint.
        local seen = surface.lastContext
        if seen == nil or seen.taskUid ~= uid or seen.itemId ~= row.itemId then
            surface.lastContext = { taskUid = uid, itemId = row.itemId }
        end
        name, asOf = BBB:AuctioningSource(uid)
        -- The post the next press lists (pressPost). What is shown for a held post is
        -- what its press hands back.
        local quantity, unit, total, held = pressPost(row)
        if held ~= nil then
            shownHeld = { taskUid = uid, quantity = held.quantity,
                unitCopper = held.unitCopper }
        elseif shownHeld ~= nil and shownHeld.taskUid == uid then
            shownHeld = nil
        end
        -- A TASK-LIST ROW IN THE DOCK: the count and the total, labelled; such a row has
        -- no editor, so its detail line says the unit price (pressLine). A bag row keeps
        -- the bar's own order (the unit gives way first) with the item's name whole.
        local barUnit = unit
        if view.mode == "compact" and not surface.editableRow(row) then barUnit = nil end
        -- One unit's price is its total: the bar says the amount once (Retail and WoW
        -- Forever).
        if tonumber(quantity) == 1 and ask("AHPostRetailOrForever") == true then barUnit = nil end
        local versionName = surface.versionName(row)
        local contextKey = table.concat({ tostring(uid), tostring(row.itemId),
            tostring(quantity), tostring(barUnit), tostring(total), tostring(versionName) },
            "\1")
        if view.contextKey ~= contextKey then
            view.contextKey = contextKey
            clearBarContext(bar)
            -- A row the task list's choke refused (a neutral house) carries no item
            -- and no quantity: the bar's line says nothing rather than a stray "×0".
            local count = tonumber(quantity) or 0
            bar:SetContext({
                item = row.itemId,
                -- A version by its own name and link, as its row names it.
                itemName = versionName, itemLink = versionName and row.link or nil,
                itemTail = versionName and row.versionTail or nil,
                itemQuality = versionName and surface.itemQuality(row.itemId) or nil,
                qtyResolver = count >= 1 and function() return quantityText(count, 1) end
                    or nil,
                unit = barUnit,
                total = total,
            })
        end
    elseif view.contextKey ~= nil then
        view.contextKey = nil
        clearBarContext(bar)
    end
    -- The context just set may have moved the bar's money form: the pane follows.
    surface.fitMoney(view)
    paintDetail(view, row, name, asOf)

    -- Arm the primary, on the mount the player is looking at, against the reading the
    -- bar is showing (never the arm: the belt bounds the figure's age).
    local armedPress, armedKey = nil, nil
    view.shownKey = nil
    -- Nothing arms over a reading the row's own search is about to replace (Retail and WoW
    -- Forever; a typed price excepted): the press stands as it was, drawn not ready.
    local replaced = row ~= nil and row.pricing and ask("AHPostRetailOrForever") == true
        and not surface.typedRow(row)
    if primary ~= nil and not inFlight(primary) and row ~= nil and not spent[row.taskUid]
        and not replaced and not surface.gateShut(row) and not surface.lockHeld(row)
        and not surface.draftHeld(row, primary) then
        local readAt = surface.crossedAt(row, noteReading(uid, row, name, asOf))
        local key = type(reading) == "table" and reading.key or nil
        view.shownKey = key
        -- On Retail and WoW Forever a price the player typed depends on no reading: its
        -- press declares none, and its whole input is read again inside the click
        -- (AHPost.lua `rowFresh`).
        local typed = row.source == "local" and type(row.live) == "table"
            and row.live.basis == "fixed" and ask("AHPostRetailOrForever") == true
        if typed then readAt = nil end
        -- The figure the bar shows (pressPost): the live one, or the price quote's.
        local quantity, unit = pressPost(row)
        local acceptDiff = primary == bar.accept
        local shownAt = surface.settleFor(view, primary, key)
        local figures = surface.figuresKey(uid, row, quantity, unit, acceptDiff)
        if needsArm(primary, uid, readAt, unit, acceptDiff, row.termsKey, shownAt,
            row.shapeKey, figures) then
            -- The count rides with the press too: a press of several that would list another
            -- count than the bar drew posts nothing (AHPost.lua `steps.checkCount`).
            local opts = { unitCopper = unit, termsKey = row.termsKey, shapeKey = row.shapeKey,
                figures = figures, quantity = tonumber(quantity) }
            if acceptDiff then opts.acceptDiff = true end
            -- A press the game's gate holds is drawn not ready before it is armed, so the arm
            -- never offers it for an instant inside the repaint (surface.holdPress decides the
            -- rest).
            if ask("AHPostRetailOrForever") == true and ask("AHPostGateOpen") == false then
                call(primary, "SetNotReady", true)
            end
            pcall(primary.SetContext, primary, { taskUid = uid, asOf = readAt, opts = opts,
                -- When a press handed on by a click on the bar was first shown armed,
                -- so it acts only once it has stood on screen (surface.settleFor).
                shownAt = shownAt, freshnessFromRevalidate = typed or nil,
                picked = (surface.picked ~= nil and surface.picked == uid) or nil,
                unasked = surface.unasked })
        end
        if call(primary, "Phase") == "armed" then
            armedPress, armedKey = primary, key
            surface.staleTick(readAt)
        end
        -- A guided row renders its instruction on `Refresh`, so the sentence resolves at
        -- call time. A confirm BUTTON is never refreshed from here: its caption is the
        -- confirm state's to write.
        if call(primary, "Mechanism") == "player-executes" then call(primary, "Refresh") end
    end
    surface.holdPress(bar, row, primary)
    -- What the bar shows armed, for the next click on it (surface.noteHandOn).
    view.armedPress, view.armedKey = armedPress, armedKey
    -- The plain press standing where the primary stands, after the held post above is
    -- read, so a press over another held post is a new one (surface.settleEdge).
    surface.settleEdge(view, bar, primary)

    -- The difference, then the state line over it: a stop titled in no words of its own
    -- is titled from the difference the bar shows (`UI.ActionBar` SetState "review").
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
    -- The sweep's watch follows only a bar that says the hold (sectionLine re-arms it).
    if state ~= "sweep_in_flight" then surface.sweepWatch.shown = nil end
    sectionLine(bar, state, row)
    surface.paintTryNote(view, primary)
    return true
end

-- Whether a pick of the page's own waits, owed or made: its read takes the one search slot, and
-- so may not cut short a price check, an Undercuts check, a list being searched or any search of
-- another tab's; nor may a pick move while the player has the keyboard in the search box or in
-- one of the picked row's boxes. What ends each of them repaints the page, which picks then.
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

-- The first row in the list's order that reads Ready and the page may pick (surface.neverPicks),
-- or `keep`, the row it stands on, while that still reads Ready; never `except`.
function surface.firstToPick(keep, except)
    local first = nil
    for _, model in ipairs(queueProvider.rows) do
        if model.state == "ready" and not model.pricing and model.taskUid ~= except then
            if model.taskUid == keep and not surface.runPasses(model) then return keep end
            if first == nil and not surface.neverPicks(model) then first = model.taskUid end
        end
    end
    return first
end

-- THE FIRST ROW THAT CAN BE POSTED IS PICKED FOR THE PLAYER (Retail and WoW Forever), as the
-- visit opens on this list (surface.openPick) and where a price check they started ends
-- (surface.buildPick): with no row picked, the first in the list's order that reads Ready
-- takes the focus and is read. Not as the player's pick, so Post arms behind its dwell and no
-- read waits on it as on their activity (surface.noteActive); no press, and the list scrolls
-- only where that row is out of sight, by the least that shows it (surface.revealRow). Past the
-- visit's first paint of the list a pick of its own moves nothing the player may be pointing at:
-- it scrolls no list, and waits where it would fold My auctions (surface.pickFolds). A price
-- check's pick is made where it ends or not at all, and keeps a row the page picked before
-- that still reads Ready; the visit's stays owed until a row reads Ready. A row the player
-- picks or a name they type leaves the choice to them (surface.pickWaits holds it off). Answers
-- whether a row was picked.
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

-- Whether the house never answered a first pick's search. Once a visit: a house that answers
-- nothing would otherwise be asked down the whole list, each row left without its price.
function surface.pickUnread(model)
    if model.unread ~= true or surface.unreadPick ~= nil then return false end
    surface.unreadPick = true
    return true
end

-- A ROW THE PAGE PICKED THAT ITS OWN READ SAYS NOTHING POSTS (a vendor pays more, its stack got
-- locked) IS PASSED, as the run passes any such row: a first pick, as where it could not be read,
-- goes to the next Ready row, and is owed again where none is left (or stays, where letting go
-- would unfold My auctions over the list); a run goes on to the next row or ends. Answers
-- whether the pick moved.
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

-- The list scrolled by the least that shows the row of `uid`, where it stands out of sight.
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

-- Draw the surface's own focus on the list, once, when it was taken from outside it.
local function mirrorSelection(view)
    local list = view.queuePane and view.queuePane.list or nil
    if type(list) ~= "table" or type(list.SetSelection) ~= "function" then return end
    local ids = list:Selection()
    if ids[1] ~= selected or #ids > (selected ~= nil and 1 or 0) then
        list:SetSelection(selected ~= nil and { selected } or {})
    end
    -- A row the player picked off the list is scrolled back only where the pick left it
    -- out of sight altogether (Retail and WoW Forever): a part-row under the clip stays, so
    -- a second click lands where the first did.
    local picked = view.keepPick and selected ~= nil and ask("AHPostRetailOrForever") == true
    if (view.mirror or picked) and selected ~= nil then
        local index = nil
        for i, model in ipairs(queueProvider.rows) do
            if model.taskUid == selected then index = i break end
        end
        -- Against the rows WHOLLY on screen: the list's range counts the part-row its
        -- pool keeps under the clip, and a focus landed there was drawn out of sight.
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
    -- The row the page picked first, shown by the least scroll (surface.pickFirst).
    local reveal = view.reveal
    view.reveal = nil
    if reveal ~= nil and reveal == selected then surface.revealRow(list, reveal) end
    -- The seat the advance after a post starts from: where the focus stands as drawn, and
    -- what the bags held of it. Held while a press waits on the game and until the advance
    -- has read it, so a bag event that lands inside the post leaves the seat the press was
    -- pressed over.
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

-- THE PANE'S FIRST PAINT OF A VISIT DECIDES NOTHING FOR THE VISIT: its hold and its sold per day
-- decision start at the next paint, so rows read before their prices land decide neither.
-- surface.paneOpening stands from the visit's edge to that paint (`painted`: the call ends a
-- paint), whichever way the tab came up. Opened on, the dock laid it out before its first
-- paint. Pressed later, that paint has no width (the stack gives the bags list its width only
-- in the relayout after its set was handed over), and the set worked out with none (the names
-- at the item column's floor, Price from given the room) is first worked out again.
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
    -- Each shape's own column set, and the second line the compact list and the
    -- window's list carry (QUEUE_COMPACT_COLUMNS, QUEUE_WINDOW_COLUMNS); a mount whose
    -- shape changed is handed its own.
    local shape = listShape(view)
    if call(pane.list, "SetSubline", shape ~= "wide") == true and pane._sizeH ~= nil then
        -- The rows changed height under a pane that did not: whole rows again.
        pane:SetListSize(pane._sizeW, pane._sizeH)
    end
    call(pane.list, "SetProvider", (shape == "compact" and compactProvider)
        or (shape == "window" and surface.windowFor(view))
        or (surface.inPane(view) and surface.paneQueueFor(view)) or queueProvider)
    view.barPaint = true
    paintBar(view, state)
    paintRules(view)
    surface.paintRulesBack(view)
    view.barPaint = nil
    relayout(view)
    surface.paneRefit(view, true)
    -- The focus is drawn and scrolled into view AFTER the stack has placed the list:
    -- a list whose rows just grew a second line (or whose height the relayout moved)
    -- answers its visible range for the size it now has.
    mirrorSelection(view)
    -- THE FIGURES GO WITH THE WINDOW (rule 2). A list showing rows may be showing
    -- estimates read through the quote, so while it is shown ONE repaint is armed at
    -- the earliest price window's end, which re-reads every figure and draws what the
    -- sources answer then; the hide stands it down (UI.ArmPriceRetraction). The ages
    -- move on this surface's own tick (armAgeTick).
    if type(UI.ArmPriceRetraction) == "function" then
        if #queueProvider.rows > 0 then
            pcall(UI.ArmPriceRetraction, view.container, retractNow, true)
        elseif type(UI.StandDownPriceRetraction) == "function" then
            pcall(UI.StandDownPriceRetraction, view.container)
        end
    end
    return true
end

--- Repaint every mounted view. Called by this file's own presses, by the events
--- below (coalesced to one per frame), by the ages' own tick and by the harness.
function BBB:AuctioningRefresh()
    notePlanSequence()
    -- NOBODY LOOKING, NOTHING READ. The rows carry estimates read through the price
    -- quote and the lane walks the bags to re-derive them, so a repaint with no mount
    -- on screen marks every mount dirty (each repaints the moment it shows, D11) and
    -- costs nothing else.
    local shown = false
    for _, view in ipairs(views) do
        if viewIsVisible(view) then shown = true else view.dirty = true end
    end
    if not shown then return #views end
    if advanceFrom == nil then advanceFrom = surface.postLeft() end
    if advanceFrom ~= nil then
        local from = advanceFrom
        advanceFrom = nil
        advanceAfterPost(from)
    end
    -- A lock that took the picked row off the list lets the pick go, saying nothing: the
    -- player's own press moved it, or a hold the lock took at the bags' settle with no notice
    -- of its own (ItemLock.lua, Retail and WoW Forever).
    local lockMoved = surface.lockMoved or surface.pickedLocked()
    surface.lockMoved = nil
    if lockMoved and selected ~= nil and not pressInFlight()
        and type(ask("AHPostRow", selected)) ~= "table" then
        surface.ownPick = nil
        moveFocus(nil, true)
    end
    -- The rows' own sentences are spelled as they are read, so the mount on screen says
    -- its money form before the refill (surface.fitMoney).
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

-- The hidden items moved (a Hide on another mount, Show again in Settings): every mount
-- repaints from the lane.
if type(BBB.OnPreferenceChanged) == "function" then
    BBB:OnPreferenceChanged(function(id)
        local sold = tostring(id):find("^tooltip%.sold") ~= nil
        -- A Settings change is the player's own: the lists lay the column afresh.
        if sold then surface.sold.state = nil end
        if id == "auctioning.hidden" or id == "sell.bait" or id == "sell.bait.percent" or sold then
            scheduleRefresh()
        end
    end)
end

-- ── The registration ────────────────────────────────────────────────────────

-- The mode a dock mount was told, if any: the companion is `compact`, the legacy well
-- `wide`. A window section chooses from its height, through `myRows`.
local function viewFor(container)
    for _, view in ipairs(views) do
        if view.container == container then return view end
    end
    return nil
end

-- The mode a measurement is for: the one the dock passes, else the one this mount
-- was last laid out in.
local function modeFor(container, mode)
    if mode == "compact" or mode == "wide" then return mode end
    local view = viewFor(container)
    return view ~= nil and view.mode or nil
end

-- What the compact stack needs, measured the way `relayout` stacks it: each pane at
-- its head, its header and two rows (the floors the census holds at), the gaps
-- between them, the focused row's detail line, and the action bar at the larger of
-- what it measures now and its two rows with a standing difference.
local function compactNeed(container)
    local listFloor = themeRow("nav", 24) + themeRow("header", 22) + 2 * themeRow(nil, 20)
    -- Pane 2's rows carry their subline in the companion column (QUEUE_COMPACT_COLUMNS).
    local queueFloor = listFloor + 2 * (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    -- The bar at its most, two press rows over a one-field difference with its review
    -- press and a sentence that wraps: it grows in place (UI.ActionBar), and the dock
    -- does not refit for that.
    local barHeight = UI.ActionBarMostHeight(UI.AUCTIONING_COMPACT_WIDTH, 2, 1, true)
    local view = viewFor(container)
    local bar = view ~= nil and view.bar or nil
    if type(bar) == "table" and type(bar.Height) == "function" then
        local ok, h = pcall(bar.Height, bar)
        if ok and type(h) == "number" and h > barHeight then barHeight = h end
    end
    -- The detail at its tallest in this column: the editor's three lines over its one,
    -- and one bags row the line takes when it wraps to a second line (the dock does not
    -- refit for that), so the list never gives up the last row it showed. That row also
    -- holds the card's pad over and under the band (surface.detailPad) with the wrap.
    local wrapReserve = themeRow(nil, 20) + (tonumber(UI.LIST_SUBLINE_HEIGHT) or 14)
    return listFloor + themeSpace("md", 8) + queueFloor + surface.filterNeed()
        + themeSpace("sm", 4) + UI.AUCTIONING_DETAIL_HEIGHT
        + 3 * UI.AUCTIONING_EDITOR_LINE + wrapReserve
        + themeSpace("sm", 4) + barHeight
end

-- The two queue columns the wide mount does not ask the host to widen for.
local WIDE_OPTIONAL_COLUMNS = { source = true, duration = true }

local entry = {
    contentWidth = function(container, mode)
        if modeFor(container, mode) == "compact" then
            return tonumber(UI.DOCK_COMPACT_CONTENT_WIDTH) or UI.AUCTIONING_COMPACT_WIDTH
        end
        -- The wide mount asks for the figures and the count, not for the two widest
        -- columns: the source line and the duration come back where the width allows
        -- and drop first where it does not, so asking for them would widen a host
        -- the rest of the list already fits.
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
    -- The dock's say on the shape: after the build and on every refit.
    layout = function(container, mode)
        local view = viewFor(container)
        if view == nil then return false end
        if mode ~= "compact" and mode ~= "wide" then mode = nil end
        if view.mode ~= mode then
            view.mode = mode
            view.myListHeight = nil
            -- The legacy well's height is fixed: its bar stands at its least there, closed
            -- up, since every unit it gives back is a bags row's.
            call(view.bar, "SetFixed", mode == "wide")
            call(view.bar, "SetSnug", mode == "wide")
            -- The title's band is the window's own shape: a mount told a dock's shape
            -- stands under a tab that already names it.
            if view.header ~= nil then call(view.header, mode == nil and "Show" or "Hide") end
        end
        relayout(view)
        surface.paneRefit(view)
        return true
    end,
    activate = function()
        -- The owned read is ASKED FOR on activation and never polled: pane 1 is the
        -- player's own listings, and a section nobody is looking at must not spend
        -- the visit's one query slot.
        ask("AHOwnedRead", {})
        BBB:AuctioningRefresh()
        return true
    end,
    tabKey = "UI_NAV_AUCTIONING",
    tabFallback = "Auctioning",
}

-- The one entry, registered twice, with a build that says WHICH host a mount is in:
-- the window's list takes its own shape (listShape), and a dock mount the dock has not
-- laid out yet takes the legacy well's rather than the window's.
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
-- OUR OWN FRAME, never the AceEvent registry (a bare AUCTION_HOUSE_CLOSED there would
-- take the event from the fan-out the scanner's close rides), each registration its own
-- pcall (RegisterEvent raises on an event the client lacks). The search-result events
-- are here because the lane prices on them; every one repaints on the NEXT frame, after
-- the lanes' own handlers.
--
-- TWO SETS: the visit's edges and the bags are held from load (the latch must see the
-- open edge; pane 2 lists the bags at any time, so a bag change marks the lane dirty,
-- `AHPostMarkDirty`, and repaints only a visible mount); everything else is registered
-- only while a visit is open AND a mount exists.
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

-- The wait a gate refusal holds (surface.gateHeld) ends on the client's READY event,
-- heard only while the wait stands, or on a re-read each second where the client never
-- fires it; the visit's end drops it. Both only repaint.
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

-- A message of anybody's shut the game's gate (Retail and WoW Forever): the press on offer is
-- drawn not ready at once, and the repaint this event asks for draws the rest
-- (surface.holdPress).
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

-- Ends the wait without a repaint, for a caller that repaints at once itself.
function surface.gateRelease()
    surface.gateWait = nil
    if surface.gateHeard and listener ~= nil and not surface.gateListening then
        pcall(listener.UnregisterEvent, listener, "AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
    end
    surface.gateHeard = nil
end

-- The hold a locked stack set (surface.lockHeld) listens for the client's lock changes
-- while it stands; the visit's end or the lock clearing drops it. Both only repaint.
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
    -- On Retail and WoW Forever the press follows the game's gate as Blizzard's own Sell tab
    -- does: every message shutting it and the reopen (surface.holdPress).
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
            surface.openPick = ask("AHPostRetailOrForever") == true or nil
            surface.unreadPick, surface.openPainted, surface.leftPicks = nil, nil, {}
            surface.run, surface.runOver = nil, nil
            surface.releaseVisit(true)
            syncDataEvents()
            pcall(BBB.AuctioningRefresh, BBB)
            return
        elseif event == "AUCTION_HOUSE_CLOSED" then
            -- The visit ended: the lane drops the readings (the bags' rows stay as a
            -- preview) and the surface drops its selection, and repaints NOW so no
            -- figure outlives the visit.
            visitOpen = false
            surface.sold.state = nil
            syncDataEvents()
            releaseEditorFocus()
            surface.releaseSearchFocus()
            -- The lane concludes first, so a press settles on what it concluded.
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
            -- The game's refusal of Post was this visit's: the next one offers the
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
            -- Drawn not ready in this very event, so no click lands on it before the repaint.
            surface.gateSent()
        elseif event == "ITEM_LOCK_CHANGED" then
            if surface.lockWait == nil then return end
        elseif event == "GET_ITEM_INFO_RECEIVED" then
            local id = tonumber(first)
            if id == nil or not displayedItems[id] then return end
            -- An item's stack limit and vendor price arrive with its data, and both
            -- size a bag row: the rows are re-derived on the next read.
            ask("AHPostMarkDirty")
        end
        scheduleRefresh()
    end)
    for _, event in ipairs(LIFECYCLE_EVENTS) do
        pcall(frame.RegisterEvent, frame, event)
    end
    listener = frame
    syncDataEvents()
    return frame
end

ensureListener()

-- Whether the item of the picked row, as the list last drew it, has a carried stack the lock
-- holds now.
function surface.pickedLocked()
    local picked, containers = surface.pickedRow, BBB.Containers
    if type(picked) ~= "table" or picked.uid ~= selected or picked.itemId == nil
        or type(containers) ~= "table" or type(containers.playerHeldKey) ~= "function" then
        return false
    end
    return containers.playerHeldKey(picked.itemId) == true
end

-- A lock pressed or released moves nothing in the bags, so no bag event re-reads the bags
-- list; the lock's own notice does (ItemLock.lua, Retail and WoW Forever only).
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
