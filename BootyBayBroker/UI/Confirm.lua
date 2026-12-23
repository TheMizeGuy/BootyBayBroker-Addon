-- UI/Confirm.lua — the confirmation half of the widget catalog: UI.ConfirmButton and its
-- mechanism ladder (arm, revalidate, commit, the degrade ladder, the combat and stale
-- states), the vocabularies and mechanism registry it reads, UI.TryMechanismRow,
-- UI.DiffPanel and UI.ActionBar. Built on UI/Widgets.lua's private kit (UI._kit), so it
-- loads right after that file, takes the kit off UI as it loads and defines nothing when
-- the kit is absent. Widgets.lua's rules hold here: every string through the kit's
-- applyText, no SetText, no price read.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- The auction bar key's entry point (Bindings.xml BBB_PRESS_AUCTION_BAR), published on
-- every load, the kit's absence included: the client loads the XML whatever this file
-- reached. Answers whether a press was handed the key; false where none was.
--
-- A global is reachable from a /run macro or another addon too, and a call the client
-- refuses there is booked as its verdict on the whole family. Only the binding's body
-- hands on the key's state, so a call without "down" is not the key's and presses
-- nothing. The body runs only under a key bound to it, the player's own or another
-- addon's override, so while the client says none is bound the call presses nothing
-- either. A client that cannot answer leaves the key working.
--
-- Where Watch loaded (WoW Forever), a key named after an empty first one counts too, but
-- only for a press over a listing Watch found, whose wheel rule reads every key of the
-- binding. Watch hears each press as the player's input, and one with nothing to press on
-- the Watch tab with no item selected as one it counts toward its stop.
function _G.BBB_PressAuctionBar(keystate)
    if keystate ~= "down" then return false end
    local bound = rawget(_G, "GetBindingKey")
    local watchOnly = false
    if type(bound) == "function" then
        local function first(read, key, ...)
            if not read or (type(key) == "string" and key ~= "") then return true, false end
            if type(BBB.WatchState) ~= "function" then return false end
            for index = 1, select("#", ...) do
                local later = select(index, ...)
                if type(later) == "string" and later ~= "" then return true, true end
            end
            return false
        end
        local named
        named, watchOnly = first(pcall(bound, "BBB_PRESS_AUCTION_BAR", true))
        if not named then return false end
    end
    local press = UI.PressAuctionBar
    if type(press) ~= "function" then return false end
    local ok, pressed = pcall(press, watchOnly)
    pressed = ok and pressed == true
    if type(BBB.WatchNoteInput) == "function" then pcall(BBB.WatchNoteInput, BBB, pressed) end
    if not pressed and type(BBB.WatchDeadPress) == "function"
        and type(BBB.ShoppingWatchView) == "function" then
        local okView, view = pcall(BBB.ShoppingWatchView, BBB)
        if okView and type(view) == "table" and view.shown == true and view.selected == nil then
            pcall(BBB.WatchDeadPress, BBB)
        end
    end
    return pressed
end

-- Captured as a FUNCTION at load and resolved to a string at call time.
local label = BBB.LocaleLabel

-- Taken off UI so no other file or addon reaches applyText, the raw sink, through it.
local kit = UI._kit
UI._kit = nil
if type(kit) ~= "table" then return end
local ctl, call, options, anchor = kit.ctl, kit.call, kit.options, kit.anchor
local createFrame, applyText, paintText = kit.createFrame, kit.applyText, kit.paintText
local themeSpace, themeRow, stateGlyph = kit.themeSpace, kit.themeRow, kit.stateGlyph
local lineHeightOf, moneyWidthListener = kit.lineHeightOf, kit.moneyWidthListener

-- ════════════════════════════════════════════════════════════════════════════
-- THE CONFIRMATION HALF — UI.DiffPanel, UI.ConfirmButton
-- ════════════════════════════════════════════════════════════════════════════
--
-- The mechanical form of invariant 1: every purchase, post, cancel, craft, mail, move,
-- vendor and destroy is PLAYER-CONFIRMED after a final revalidation that STOPS and
-- shows the difference when any input changed.
--
-- 1. `perform` is dereferenced at exactly ONE place, inside onConfirmClick, installed
--    by UI.ConfirmButton's single OnClick registration, and kept in a file-local side
--    table, never on the frame: no timer, event or accessor can reach the call.
--    A staged press may also FINISH what its own click began (`stage.finish`, a stackable's
--    purchase): only on the game's answer to that click, inside UI.CONFIRM_FINISH_SECONDS of
--    it, after the click's own checks run again, and never from a timer, which may only
--    offer the completing press instead (confirmKit.finish).
-- 2. `revalidate` is a CACHE-ONLY re-read and never issues a query (no auction house
--    answers synchronously); the asynchronous refresh belongs to the SURFACE, before
--    the click.
-- 3. Two mechanisms: `insecure-call` for calls the capability matrix tags #hwevent and
--    not #protected; `player-executes`, the guided-manual arm with no button, its
--    outcome OBSERVED. An uncleared family defaults to player-executes.
-- 4. An outcome never arms the next action, and an `unknown` outcome LATCHES its
--    taskUid: that task is review-only until a fresh observation clears it.
-- 5. Blizzard's own confirmation is never suppressed or clicked; while a StaticPopup
--    stands, the pending deadline is suspended.
-- Rules 1 and 2 are source guards in test_ui_confirm.lua.

-- How old a context may be when the player clicks it. Beyond this the button is in
-- the `stale` presentation and the click routes to the surface's own refresh phase
-- instead of to the action: freshness is VISIBLE, never assumed.
UI.CONFIRM_FRESHNESS_MAX = 30

-- How long a press handed on to an action the player has not been shown must stand
-- armed before a click acts on it (`ctx.shownAt`, on this file's GetTime clock): a
-- click before it does nothing, so the second click of a double-click cannot act on
-- the next listing. The addon's bound for "a double-click is one intent", as
-- VendorHistory.lua's CLEAR_CONFIRM_MIN_SECONDS; no timer ever acts in its place.
UI.CONFIRM_SETTLE_SECONDS = 0.4

-- How long we wait for the client to say what happened before recording `unknown`.
-- Used only where the client offers no deadline of its own — the modern commodity
-- quote offers one and it wins.
UI.CONFIRM_PENDING_TIMEOUT = 10

-- The SECONDARY filter on refusal attribution. The primary filter is the payload:
-- the client names the offending addon and the refused function, so a refusal is
-- ours only when it is blamed on us AND names a call our family makes. The window
-- is what stops a refusal from ten minutes ago being read as this click's.
UI.CONFIRM_REFUSAL_WINDOW = 1.0

-- How long after a click the game's answer may still finish the purchase that click began.
-- Past it the completing press stands, and only the player's click on it pays.
UI.CONFIRM_FINISH_SECONDS = 3

-- ── The confirmation vocabularies ───────────────────────────────────────────
--
-- One-line functions, for the presentation half's reason: the literal key beside its
-- literal fallback (the shape test_locales reads), resolved at call time.

local CONFIRM_CAPTIONS = {
    BUY_NEXT = function() return label("UI_CONFIRM_BUY_NEXT", "Buy next") end,
    POST_NEXT = function() return label("UI_CONFIRM_POST_NEXT", "Post") end,
    CANCEL_NEXT = function() return label("UI_CONFIRM_CANCEL_NEXT", "Cancel next") end,
    CRAFT_NEXT = function() return label("UI_CONFIRM_CRAFT_NEXT", "Craft next") end,
    SEND_NEXT = function() return label("UI_CONFIRM_SEND_NEXT", "Send next") end,
    TAKE_NEXT = function() return label("UI_CONFIRM_TAKE_NEXT", "Take next") end,
    MOVE_NEXT = function() return label("UI_CONFIRM_MOVE_NEXT", "Move next") end,
    DESTROY_NEXT = function() return label("UI_CONFIRM_DESTROY_NEXT", "Destroy next") end,
    COMPLETE_PURCHASE = function()
        return label("UI_CONFIRM_COMPLETE_PURCHASE", "Complete purchase")
    end,
    -- What a press stopped on a moved price does on its NEXT click: it buys or posts at
    -- the figure the difference shows, after its own fresh re-check.
    BUY_NEW_PRICE = function() return label("UI_CONFIRM_BUY_NEW_PRICE", "Buy at new price") end,
    POST_NEW_PRICE = function()
        return label("UI_CONFIRM_POST_NEW_PRICE", "Post at new price")
    end,
    IN_COMBAT = function()
        return label("UI_CONFIRM_IN_COMBAT", "not while you are in combat.")
    end,
    -- The stale press's word: its click re-reads the list (the surface's refresh
    -- phase). The sentence below is the state line's, never the caption.
    REFRESH = function() return label("UI_CONFIRM_REFRESH", "Refresh") end,
    STALE = function()
        return label("UI_CONFIRM_STALE", "refresh the list, then press again.")
    end,
    -- The vendor-sell mark: a plain press that records the player's own sale, not an
    -- action the addon takes, so it is a non-action verb.
    MARK_SOLD = function() return label("UI_CONFIRM_MARK_SOLD", "Mark as sold") end,
}

-- The caption or sentence for a confirmation id, or nil for an id this build does
-- not ship. nil rather than the id, for the reason UI.ColumnLabel gives: a caption
-- that renders "BUY_NEXTT" is a typo shipped to a player.
function UI.ConfirmCaption(id)
    local entry = type(id) == "string" and CONFIRM_CAPTIONS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The fifteen reasons a revalidation stops an action. CLOSED: a surface that needs
-- a sixteenth adds it here, beside its locale key, rather than passing a sentence.
local DIFF_REASONS = {
    price_changed = function()
        return label("UI_DIFF_REASON_PRICE_CHANGED",
            "the price changed before this could be confirmed.")
    end,
    qty_changed = function()
        return label("UI_DIFF_REASON_QTY_CHANGED",
            "the quantity changed before this could be confirmed.")
    end,
    listing_gone = function()
        return label("UI_DIFF_REASON_LISTING_GONE", "that listing is no longer there.")
    end,
    identity_unprovable = function()
        return label("UI_DIFF_REASON_IDENTITY_UNPROVABLE",
            "the game cannot say which listing that row is.")
    end,
    funds_short = function()
        return label("UI_DIFF_REASON_FUNDS_SHORT",
            "you no longer have the money for this.")
    end,
    cap_exceeded = function()
        return label("UI_DIFF_REASON_CAP_EXCEEDED",
            "this would go over the max price you set.")
    end,
    realm_changed = function()
        return label("UI_DIFF_REASON_REALM_CHANGED",
            "this task list was built for another realm.")
    end,
    item_changed = function()
        return label("UI_DIFF_REASON_ITEM_CHANGED", "that is not the item this task named.")
    end,
    plan_stale = function()
        return label("UI_DIFF_REASON_PLAN_OUT_OF_DATE",
            "your task list is out of date; the next one from the desktop app can load on its own,"
            .. " or right away after a reload.")
    end,
    quote_changed = function()
        return label("UI_DIFF_REASON_QUOTE_CHANGED",
            "the auction house quoted a different price.")
    end,
    revalidation_raised = function()
        return label("UI_DIFF_REASON_REVALIDATION_RAISED",
            "the addon hit an error, so it did nothing.")
    end,
    -- The cancel scan's two (AHCancel.lua IDENTITY_REASONS): a bid on the player's own
    -- listing, which is what a modern cancel costs, and its time left ticking into a
    -- shorter band — the listing's own clock, not a listing the game cannot name.
    bid_changed = function()
        return label("UI_DIFF_REASON_BID_CHANGED",
            "a bid landed on that listing before this could be confirmed.")
    end,
    time_left_changed = function()
        return label("UI_DIFF_REASON_TIME_LEFT_CHANGED",
            "the time left on that listing changed before this could be confirmed.")
    end,
    -- A price the player typed that the money box cannot read (UI/Auctioning.lua): the
    -- press stops rather than post the figure it was armed over.
    price_unreadable = function()
        return label("UI_DIFF_REASON_PRICE_UNREADABLE",
            "the price in the box could not be read, so nothing was posted.")
    end,
}

-- Whether `taskUid`'s own `validUntil` has passed under a task list that is still
-- current: the choke answers plan_stale for both, and only the list's own expiry is
-- the list being out of date. WorkflowTasks answers nothing for an expired list.
local function taskExpired(taskUid)
    if type(taskUid) ~= "string" or type(BBB.WorkflowTasks) ~= "function" then
        return false
    end
    local ok, tasks = pcall(BBB.WorkflowTasks, BBB)
    if not ok or type(tasks) ~= "table" then return false end
    local okNow, now = pcall(BBB.ServerNow, BBB)
    if not okNow or type(now) ~= "number" then return false end
    for _, task in ipairs(tasks) do
        if task.taskUid == taskUid then
            local untilAt = tonumber(task.validUntil)
            return untilAt ~= nil and now >= untilAt
        end
    end
    return false
end

-- The sentence for a stop's reason; `taskUid` (optional) is the task the stop is about,
-- whose own expiry says its own sentence, not the list's.
function UI.DiffReasonText(reason, taskUid)
    if reason == "plan_stale" and taskExpired(taskUid) then
        return label("UI_DIFF_REASON_TASK_EXPIRED",
            "this task's time ran out; a new task list replaces it.")
    end
    local entry = type(reason) == "string" and DIFF_REASONS[reason] or nil
    if not entry then return nil end
    return entry()
end

-- WHAT CHANGED, as the stop's title: the title names the thing, the sentence beside it
-- says what it means where the title does not (confirmKit.reviewModel). A reason with no
-- title of its own keeps UI.DiffTitle.
do
    local DIFF_REASON_TITLES = {
        price_changed = function() return label("UI_DIFF_TITLE_PRICE", "Price changed") end,
        quote_changed = function() return label("UI_DIFF_TITLE_PRICE", "Price changed") end,
        qty_changed = function() return label("UI_DIFF_TITLE_QTY", "Quantity changed") end,
        listing_gone = function() return label("UI_DIFF_TITLE_LISTING_GONE", "Listing gone") end,
        identity_unprovable = function()
            return label("UI_DIFF_TITLE_LISTING_UNCLEAR", "Listing unclear")
        end,
        funds_short = function() return label("UI_DIFF_TITLE_FUNDS", "Not enough gold") end,
        cap_exceeded = function() return label("UI_DIFF_TITLE_CAP", "Over your max price") end,
        realm_changed = function() return label("UI_DIFF_TITLE_REALM", "Another realm") end,
        item_changed = function() return label("UI_DIFF_TITLE_ITEM", "Different item") end,
        plan_stale = function()
            return label("UI_DIFF_TITLE_TASK_LIST", "Task list out of date")
        end,
        revalidation_raised = function()
            return label("UI_DIFF_TITLE_CHECK_FAILED", "The re-check failed")
        end,
        bid_changed = function() return label("UI_DIFF_TITLE_BID", "Bid placed") end,
        time_left_changed = function()
            return label("UI_DIFF_TITLE_TIME_LEFT", "Time left changed")
        end,
        price_unreadable = function()
            return label("UI_DIFF_TITLE_PRICE_UNREADABLE", "Price not read")
        end,
        -- A vendor sale stopped on the auction figure its row was listed by: the title and
        -- the difference row both name the auction price, so this stop has no sentence.
        auction_price_changed = function()
            return label("UI_DIFF_TITLE_AUCTION_PRICE", "Auction price changed")
        end,
    }

    -- The title for a stop's reason, or the general one for a reason with none.
    -- `taskUid` (optional) is the task the stop is about.
    function UI.DiffReasonTitle(reason, taskUid)
        if reason == "plan_stale" and taskExpired(taskUid) then
            return label("UI_DIFF_TITLE_TASK_EXPIRED", "This task expired")
        end
        local entry = type(reason) == "string" and DIFF_REASON_TITLES[reason] or nil
        if entry == nil then return UI.DiffTitle() end
        return entry()
    end
end

-- The fifteen field labels the diff renders, and the ONLY keys a diff row may carry.
-- A field a surface cannot name is a field the player cannot read.
local DIFF_FIELD_LABELS = {
    unitPrice = function() return label("DIFF_FIELD_UNIT_PRICE", "Unit price") end,
    totalPrice = function() return label("DIFF_FIELD_TOTAL_PRICE", "Total price") end,
    qty = function() return label("DIFF_FIELD_QTY", "Quantity") end,
    item = function() return label("DIFF_FIELD_ITEM", "Item") end,
    variant = function() return label("DIFF_FIELD_VARIANT", "Variant") end,
    realm = function() return label("DIFF_FIELD_REALM", "Realm") end,
    slot = function() return label("DIFF_FIELD_SLOT", "Listing") end,
    funds = function() return label("DIFF_FIELD_FUNDS", "Your money") end,
    -- The player's names for these two (house style): "Max price", the figure every
    -- pane labels the same way, and "your task list", never "plan".
    cap = function() return label("DIFF_FIELD_CAP", "Max price") end,
    planFreshness = function() return label("DIFF_FIELD_PLAN_FRESHNESS", "Task list age") end,
    -- The current bid on one of the player's own listings (the cancel scan's stop).
    bid = function() return label("DIFF_FIELD_BID", "Bid") end,
    -- A mail's own three (Logistics.lua `S.mailMoved`): who it goes to, under the task
    -- list's column word for that, and the words it carries.
    recipient = function() return label("UI_COL_FOR", "For") end,
    subject = function() return label("DIFF_FIELD_SUBJECT", "Subject") end,
    message = function() return label("DIFF_FIELD_MESSAGE", "Message") end,
    -- One unit's auction figure beside a vendor sale, never the price the sale pays.
    auctionUnit = function() return label("DIFF_FIELD_AUCTION_UNIT", "Auction price, each") end,
}

-- How each field renders when a caller does not say. Money is the default for every
-- copper-valued field because a raw integer of copper on a diff panel is the one
-- number a player cannot read at a glance.
UI.DIFF_FIELD_KINDS = {
    unitPrice = "money", totalPrice = "money", funds = "money", cap = "money",
    bid = "money", auctionUnit = "money", qty = "count", planFreshness = "count",
    item = "text", variant = "text", realm = "text", slot = "text",
    recipient = "text", subject = "text", message = "text",
}

-- The guided-manual instructions. The matrix recommends the checklist shape for
-- vendoring, destroying and sending mail; the auction families have one per house;
-- and the generic sentence a family with no instruction of its own gets is what keeps
-- "this client will not let us do it for you" from rendering as silence.
local GUIDED_TEXTS = {
    VENDOR = function()
        return label("UI_GUIDED_VENDOR",
            "open the merchant and right-click this stack to sell it.")
    end,
    DESTROY = function()
        return label("UI_GUIDED_DESTROY",
            "drag this item out of your bags and answer the game's warning.")
    end,
    MAIL_SEND = function()
        return label("UI_GUIDED_MAIL_SEND",
            "open the mailbox, attach this stack and send it yourself.")
    end,
    GENERIC = function()
        return label("UI_GUIDED_GENERIC",
            "the game does not let addons do this; do it yourself and this list updates.")
    end,
    -- The auction families' own (item 13): what to do and in which tab, in the words
    -- each house's own frame uses — the legacy AuctionFrame's Browse / Bids / Auctions,
    -- the modern house's Buy / Sell / Auctions. Short enough for the separate window's
    -- compact column (`UI.DOCK_COMPACT_CONTENT_WIDTH`).
    -- UI.GuidedTextFor picks the one for the house the player is at.
    -- A purchase made in the house's own frame is not one this list can always see (a
    -- commodity's names neither item nor quantity), so the buy rows promise no count.
    BUY_LEGACY = function()
        return label("UI_GUIDED_BUY_LEGACY",
            "buy it in the Browse tab, then check the count.")
    end,
    BUY_MODERN = function()
        return label("UI_GUIDED_BUY_MODERN", "buy it in the Buy tab, then check the count.")
    end,
    POST_LEGACY = function()
        return label("UI_GUIDED_POST_LEGACY",
            "post it in the Auctions tab and this list updates.")
    end,
    POST_MODERN = function()
        return label("UI_GUIDED_POST_MODERN",
            "post it in the Sell tab and this list updates.")
    end,
    CANCEL = function()
        return label("UI_GUIDED_CANCEL",
            "cancel it in the Auctions tab and this list updates.")
    end,
    -- The merchant dock's sale, said to a player already standing at the merchant.
    VENDOR_SELL = function()
        return label("VENDOR_GUIDED_SALE", "right-click it in your bags to sell it.")
    end,
}

function UI.GuidedText(id)
    local entry = type(id) == "string" and GUIDED_TEXTS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The four shapes a confirmation button REFUSES TO BUILD in, each with the sentence
-- the surface's own state view shows. A button that cannot revalidate is a button
-- that can only violate invariant 1, so it does not build — and it says so where
-- the player is looking rather than in the chat frame.
local BUILD_REASONS = {
    NO_REVALIDATE = function()
        return label("UI_CONFIRM_NO_REVALIDATE",
            "this action has no way to re-check itself, so it is not offered.")
    end,
    NO_MECHANISM = function()
        return label("UI_CONFIRM_NO_MECHANISM",
            "this action does not say how it would be confirmed, so it is not offered.")
    end,
    NO_PERFORM = function()
        return label("UI_CONFIRM_NO_PERFORM",
            "this action is not offered because of an addon bug.")
    end,
    NO_GUIDED = function()
        return label("UI_CONFIRM_NO_GUIDED",
            "this action has no instructions to give you, so it is not offered.")
    end,
}

-- The diff panel's own three strings, as functions for the vocabularies' reason.
function UI.DiffTitle()
    return label("UI_DIFF_TITLE", "Something changed")
end

function UI.DiffReviewCaption()
    return label("UI_DIFF_REVIEW", "Check the new numbers")
end

-- The review press's words on a stop about a listing that has LEFT: its click only
-- moves the list on to the next listing, armed to be read, never acted on by that click.
function UI.DiffNextListingCaption()
    return label("UI_DIFF_NEXT_LISTING", "Show the next listing")
end

function UI.DiffSkipCaption()
    return label("UI_DIFF_SKIP", "Skip this task")
end

function UI.RefusedTitle()
    return label("UI_REFUSED_TITLE", "The game refused that")
end

function UI.RefusedNext()
    return label("UI_REFUSED_NEXT",
        "you can still do it yourself, and this list updates.")
end

-- The same next step said ON ITS OWN, where it is not spliced after the action bar's
-- title and colon: a section's refused state (Window.lua) gives it its own row, and
-- a standalone sentence starts with a capital (house style). UI.RefusedNext stays the
-- bar's fragment.
function UI.RefusedNextStep()
    return label("UI_REFUSED_NEXT_STEP",
        "You can still do it yourself, and this list updates.")
end

-- What a refusal the client blamed on us says: the blocked press by the words the
-- player read on it, never the family token or the client's event constant.
function UI.RefusedBecauseText(caption)
    if type(caption) == "string" and caption ~= "" then
        return BBB.FormatLabel("UI_REFUSED_BECAUSE", "the game blocked the addon's %s press.",
            caption)
    end
    return label("UI_REFUSED_BECAUSE_PRESS", "the game blocked the addon's press.")
end

-- The title already says to answer the game's window; the sentence says what that
-- wait means, short enough to sit beside the title in the separate window's compact column.
function UI.BlizzardConfirmText()
    return label("UI_STATE_BLIZZARD_CONFIRM", "nothing goes ahead until you answer it.")
end

-- THE TRY PRESS NAMES WHAT IT UNLOCKS ("Enable Buy next"): the click only moves the
-- family up one rung, and the purchase is still that separate press after its own
-- re-check. Without a caption, the plain words.
function UI.TryButtonText(caption)
    if type(caption) == "string" and caption ~= "" then
        return BBB.FormatLabel("UI_CONFIRM_TRY_ENABLE", "Enable %s", caption)
    end
    return label("UI_CONFIRM_TRY_BUTTON", "Use the addon's button")
end

function UI.TryWarningText()
    return label("UI_CONFIRM_TRY_WARNING",
        "The game may answer with a blocked-action message; nothing else happens if it does.")
end

function UI.TaskHeldText()
    return label("UI_CONFIRM_TASK_HELD",
        "this task is already waiting for your press in another copy of this list.")
end

function UI.UnknownLatchText()
    return label("UI_CONFIRM_UNKNOWN_LATCH",
        "The game never said whether that went through. Check"
        .. " your bags and mail before trying again.")
end

function UI.DisarmedText()
    return label("UI_CONFIRM_DISARMED", "something changed just before your press.")
end

-- ONE TITLE PER STATE (spec 2026-09-22 section 2.4): an UNKNOWN purchase titled
-- "refused" invites a second purchase by hand. `idle` and `ready` carry none (the
-- action bar hides its state line for both); the danger register is `refused` alone.
local ACTION_TITLES = {
    pending = function() return label("UI_ACTION_TITLE_PENDING", "Waiting for the game") end,
    blizzard_confirm = function()
        return label("UI_ACTION_TITLE_ASK", "Answer the game's window")
    end,
    review = UI.DiffTitle,
    stale = function()
        -- Short enough to sit beside the dock's row-2 presses.
        return label("UI_ACTION_TITLE_STALE", "Numbers out of date")
    end,
    unknown = function() return label("UI_ACTION_TITLE_UNKNOWN", "Not confirmed") end,
    refused = UI.RefusedTitle,
    -- A word that promises nothing: it heads permanent limits, by-hand instructions,
    -- refusals and transient stops alike, so neither "Paused" (no timer resumes) nor
    -- "Not available" (the press may be offered again at once).
    disarmed = function() return label("UI_ACTION_TITLE_DISARMED", "Not done") end,
    -- A row the surface cannot act on yet, in the row badge's own word and register
    -- (UI.STATUS_IDS "blocked": the amber "!").
    blocked = function() return UI.StatusWord("blocked") end,
    guided = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end,
    done = function() return label("UI_ACTION_TITLE_DONE", "Done") end,
    -- The fight: every press greys, and the line says so and when it returns.
    combat = function() return label("UI_ACTION_TITLE_COMBAT", "In combat") end,
}

function UI.ActionTitle(kind)
    local entry = type(kind) == "string" and ACTION_TITLES[kind] or nil
    if entry == nil then return nil end
    return entry()
end

-- The pending state's sentence: what the player is looking at while the game has
-- the action and nothing has answered yet.
function UI.PendingText()
    return label("UI_ACTION_PENDING_BECAUSE",
        "the game has not answered yet; nothing else will be pressed.")
end

-- The combat state's sentence. True on every path that greys a press for a fight: the
-- press's own PLAYER_REGEN_ENABLED hands it back over the task it holds then, and the
-- window lets go of the idle presses it stood down (Window.lua OnUIWindowCombatEnd).
-- Nothing acts on its own when it does.
function UI.CombatText()
    return label("UI_ACTION_COMBAT_BECAUSE", "this works again when the fight ends.")
end

-- ── The mechanism registry (per family, per flavor, per generation) ─────────
--
-- Which mechanism a family gets is a CLIENT fact: the defaults below are the
-- capability matrix's section 11.3 rows, a "try the button" press lets the player
-- attempt the plain call once, a clean click upgrades and a refusal degrades, and the
-- answer is remembered per (family, flavor, generation).
--
--   buy      legacy PlaceAuctionBid              #hwevent, no protected column
--            modern PlaceBid / StartCommodities  protected since 9.1.5
--   post     legacy PostAuction                  "restricted"
--            modern PostItem / PostCommodity     #hwevent, no protected column
--   cancel   legacy CancelAuction                no restriction row at all
--            modern C_AuctionHouse.CancelAuction macro-protected since 9.1.5
--   craft    legacy DoTradeSkill                 no restriction row at all
--            modern C_TradeSkillUI.CraftRecipe   "requires untainted execution"
--   mail     SendMail                            #protected
--   vendor_sell  C_Container.UseContainerItem at an open merchant: "may still be called
--            ... When the Merchant frame is open: Sell the item"
--   vendor_buy   BuyMerchantItem                 #hwevent
--   move     C_Container.PickupContainerItem     "AllowedWhenUntainted"
--   destroy  the cast / UseContainerItem         #protected
--
-- A FAMILY THIS TABLE DOES NOT NAME GETS player-executes: a guessed plain call ships a
-- button that fires ADDON_ACTION_FORBIDDEN on the first click.
--
-- `craft` on the modern house, `move` on both and `vendor_sell` start on the plain call
-- by decision (a call from our own OnClick is untainted until something taints it). The
-- ladder keeps that safe: a client refusal on our press degrades the family to
-- player-executes through the registry and the surface builds the guided row. Their
-- evidence cells (Actions.lua) flip only with in-game evidence.
local MECHANISM_INSECURE = "insecure-call"
local MECHANISM_GUIDED = "player-executes"

local MECHANISMS = {
    [MECHANISM_INSECURE] = true,
    [MECHANISM_GUIDED] = true,
}

local MECHANISM_DEFAULTS = {
    buy = { legacy = MECHANISM_INSECURE, modern = MECHANISM_GUIDED },
    post = { legacy = MECHANISM_GUIDED, modern = MECHANISM_INSECURE },
    cancel = { legacy = MECHANISM_INSECURE, modern = MECHANISM_GUIDED },
    craft = { legacy = MECHANISM_INSECURE, modern = MECHANISM_INSECURE },
    mail = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    vendor_sell = { legacy = MECHANISM_INSECURE, modern = MECHANISM_INSECURE },
    vendor_buy = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    move = { legacy = MECHANISM_INSECURE, modern = MECHANISM_INSECURE },
    destroy = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
}

-- A client's own reading, consulted apart from the table above: WoW Forever has one house,
-- and the owner's own client ran all three plain presses there (his saved record holds them,
-- with a booked purchase and booked cancels); a mail goes the same way, and one the game refuses
-- falls back to the player's own Send (MailAdapter.lua). Retail's cancel is that same call; where
-- the game ever refuses one, the refusal brings the guided row (DegradeMechanism).
local CLIENT_MECHANISM_DEFAULTS = {
    forever = { buy = MECHANISM_INSECURE, post = MECHANISM_INSECURE,
        cancel = MECHANISM_INSECURE, mail = MECHANISM_INSECURE },
    retail = { cancel = MECHANISM_INSECURE },
}

-- ONE STORE, AND IT IS THE REGISTRY'S: this half reads and writes the record through
-- `BBB:StoredActionMechanism` / `BBB:RememberActionMechanism` /
-- `BBB:DegradeActionMechanism` (Actions.lua), so an adapter's degrade and the button
-- this half builds can never disagree. What stays here is the per-generation DEFAULT
-- for a family nothing has been observed about, and it is never more permissive than
-- the registry's: where this table says insecure-call, the registry does too
-- (test_ui_confirm pins it), so no surface builds a button the arm gate refuses.
local function currentGeneration()
    if type(BBB.AuctionGeneration) ~= "function" then return "unknown" end
    local ok, value = pcall(BBB.AuctionGeneration, BBB)
    if ok and type(value) == "string" then return value end
    return "unknown"
end

-- A registry read that answers rather than raises, and answers nil on a build whose
-- Actions.lua never loaded. Nil there is the fail-safe direction: the surface falls
-- back to this file's own default table, which is the stricter of the two.
local function registryAnswer(method, ...)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end

-- Which instruction an auction family gives, per house: buying and posting name the
-- tab the player is looking at; cancelling is the Auctions tab on both. A house this
-- addon cannot identify gets no tab name (nil, and the generic sentence stands). The
-- vendor sale names no house, so it says the same on every one.
local FAMILY_GUIDED = {
    buy = { legacy = "BUY_LEGACY", modern = "BUY_MODERN" },
    post = { legacy = "POST_LEGACY", modern = "POST_MODERN" },
    cancel = { legacy = "CANCEL", modern = "CANCEL", unknown = "CANCEL" },
    vendor_sell = { legacy = "VENDOR_SELL", modern = "VENDOR_SELL", unknown = "VENDOR_SELL" },
}

-- The family's own guided instruction on THIS client's auction house, or nil where it
-- has none. Resolved at call time, so a house identified after the build is read.
function UI.GuidedTextFor(family)
    local row = type(family) == "string" and FAMILY_GUIDED[family] or nil
    if row == nil then return nil end
    local id = row[currentGeneration()]
    if id == nil then return nil end
    return UI.GuidedText(id)
end

-- The shipped default for a family on THIS client, with no stored record consulted.
function UI.MechanismDefault(family, generation)
    local running = currentGeneration()
    if generation == nil then generation = running end
    local row = type(family) == "string" and MECHANISM_DEFAULTS[family] or nil
    local byGeneration = row and row[generation] or nil
    if byGeneration == nil then return MECHANISM_GUIDED end
    -- A client's own reading answers for the house it runs, never for another.
    if generation ~= running then return byGeneration end
    local client = CLIENT_MECHANISM_DEFAULTS[registryAnswer("GetGameVersion") or ""]
    return client and client[family] or byGeneration
end

-- The `tryMechanism` the registry declares for a family, or nil where it declares
-- none: the one reader of the registry's own rung table.
local function declaredTry(family)
    local families = type(BBB.ACTION_FAMILIES) == "table" and BBB.ACTION_FAMILIES or nil
    local declared = families and families[family] or nil
    return declared and declared.tryMechanism or nil
end

-- What this family's surfaces should build TODAY: the record the registry holds
-- where the player's own client has already answered, the matrix default where it
-- has not.
function UI.ConfirmMechanism(family)
    local stored = registryAnswer("StoredActionMechanism", family)
    if MECHANISMS[stored] then return stored end
    return UI.MechanismDefault(family)
end

-- What "try the button" would attempt, or nil when the family is already on the
-- strongest mechanism it has; never player-executes (a press that does nothing). The
-- rung is the registry's `tryMechanism`, the plain call for every declared family
-- (`cancel` has no forward: Blizzard's cancel button acts on the owner-list SELECTION
-- this addon never writes); an undeclared family gets the plain call too.
function UI.MechanismCandidate(family)
    local current = UI.ConfirmMechanism(family)
    if current ~= MECHANISM_GUIDED then return nil end
    local candidate = declaredTry(family) or MECHANISM_INSECURE
    if not MECHANISMS[candidate] or candidate == MECHANISM_GUIDED then return nil end
    return candidate
end

-- The upgrade half: a mechanism that produced a clean outcome is remembered, so the
-- player is asked once, not once per session.
--
-- `confirmKit`: one table for the confirm machinery's newer helpers (the main chunk is
-- at Lua's 200-local cap). Its `refusals` hold the refusal the player just met, per
-- family and for this session only, keyed to the TASK it happened on (`task`: the task
-- uid or a local row's key): the guided row the refusal rebuilds says "The game refused
-- that" over that task alone, until the press is tried again or done by hand. Its
-- `climbed` hold, per family, the instant the try press last moved it up
-- (confirmKit.noteShown).
local confirmKit = { refusals = {}, climbed = {} }

-- The identity a refusal is recorded under and a guided row is matched by: the
-- task's uid, else the local key a surface's own row carries (a Logistics rule row,
-- a local list line), else none.
function confirmKit.refusalKey(ctx)
    if type(ctx) ~= "table" then return nil end
    if ctx.taskUid ~= nil then return ctx.taskUid end
    return ctx.localKey
end

-- What the guided row's title says over `key`: the refusal, only over the task it was
-- met on (or anything, for a refusal with no identity). PURE: a render retires nothing.
-- The record goes on a confirmed outcome, the press asked back (UpgradeMechanism), or a
-- newer refusal.
function confirmKit.refusalSays(family, key)
    local held = type(family) == "string" and confirmKit.refusals[family] or nil
    return held ~= nil and (held.task == nil or held.task == key)
end

function UI.UpgradeMechanism(family, mechanism)
    if mechanism == MECHANISM_GUIDED or not MECHANISMS[mechanism] then return false end
    local remembered = registryAnswer("RememberActionMechanism", family, mechanism) and true
        or false
    if remembered and type(family) == "string" then confirmKit.refusals[family] = nil end
    return remembered
end

-- Whether the game's refusal of `family` still stands (the try row stays down over it).
function UI.MechanismRefused(family)
    return type(family) == "string" and confirmKit.refusals[family] ~= nil
end

-- A surface ends the refusal's life where the place it was met ends: the auction
-- families at the end of the house visit, so the next visit offers the try press again.
-- Answers whether one stood.
function UI.ForgetMechanismRefusal(family)
    if not UI.MechanismRefused(family) then return false end
    confirmKit.refusals[family] = nil
    return true
end

-- The degrade half, never skipped: a refused family goes to guided-manual and STAYS
-- there until the player asks again. The registry's own degrade runs, so the same
-- refusal also drops the family's standing arm. `taskUid` (optional) is the task the
-- refused press was armed for.
function UI.DegradeMechanism(family, reason, taskUid)
    if type(reason) ~= "string" then reason = "refused_by_client" end
    -- On Retail and WoW Forever a lane that degraded the family inside the refused call
    -- already moved the record: it is not degraded twice, and the surface still rebuilds.
    local version = registryAnswer("GetGameVersion")
    local degraded = (reason == "refused_by_client" and (version == "retail" or version == "forever")
        and registryAnswer("StoredActionMechanism", family) == MECHANISM_GUIDED)
        or registryAnswer("DegradeActionMechanism", family, reason)
    degraded = degraded and true or false
    if degraded and reason == "refused_by_client" and type(family) == "string" then
        confirmKit.refusals[family] = { task = taskUid }
    end
    return degraded
end

-- ── What the confirmation half is made of ───────────────────────────────────
--
-- Every piece is made where its owner is built and only re-tinted, shown or hidden
-- after; each answers nil where the client or the kit cannot make it, and its caller
-- then keeps the flat look.

-- A named surface (Theme.material) on `frame`.
function confirmKit.surface(frame, name)
    local material = UI.Material
    if type(material) ~= "table" or type(material.surface) ~= "function" then return nil end
    local ok, surface = pcall(material.surface, frame, name)
    if ok and type(surface) == "table" then return surface end
    return nil
end

function confirmKit.sound(key)
    if type(UI.Sound) ~= "function" then return false end
    local ok, played = pcall(UI.Sound, key)
    return ok and played == true
end

-- A register's hue, or nil for none and for the muted one, which lights nothing.
function confirmKit.hue(register)
    local theme = UI.Theme
    if register == nil or register == "muted" or type(theme) ~= "table"
        or type(theme.state) ~= "function" then
        return nil
    end
    local ok, hue = pcall(theme.state, register)
    if ok and type(hue) == "table" and hue.key == register then return hue end
    return nil
end

function confirmKit.texture(frame, layer, sublevel)
    local ok, texture = call(frame, "CreateTexture", nil, layer, nil, sublevel)
    if ok and type(texture) == "table" then return texture end
    return nil
end

-- A rule in a register's hue, or in `token` where the register has none.
function confirmKit.paintRule(texture, register, token)
    if texture == nil then return false end
    local hue = confirmKit.hue(register)
    if hue ~= nil then
        if not call(texture, "SetColorTexture", hue.r, hue.g, hue.b, 1) then return false end
        ctl.recordPaint(texture, nil, 1, false, register)
        return true
    end
    local theme = UI.Theme
    if type(theme) ~= "table" or type(theme.color) ~= "function" then return false end
    local r, g, b, a = theme.color(token, texture)
    if r == nil or not call(texture, "SetColorTexture", r, g, b, a) then return false end
    ctl.recordPaint(texture, token)
    return true
end

-- Two colour objects for the file: SetGradient reads them at the call.
function confirmKit.gradeStops()
    local stops = confirmKit.stops
    if stops == nil then
        stops = {}
        confirmKit.stops = stops
        local create = _G.CreateColor
        if type(create) == "function" then
            local okLow, low = pcall(create, 1, 1, 1, 1)
            local okHigh, high = pcall(create, 1, 1, 1, 1)
            if okLow and okHigh and type(low) == "table" and type(high) == "table" then
                stops.low, stops.high = low, high
            end
        end
    end
    return stops.low, stops.high
end

-- THE LIGHT A STATE THROWS from its rule into the state zone: the register's hue,
-- fading to nothing at the band's edge so the band's round corners are never lit.
-- Nil on a client that grades no texture, where the rule and the mark carry the state.
function confirmKit.glow(frame)
    if confirmKit.gradeStops() == nil then return nil end
    local texture = confirmKit.texture(frame, "BORDER", -6)
    if texture == nil then return nil end
    call(texture, "Hide")
    if type(texture.SetGradient) ~= "function" then return nil end
    call(texture, "SetColorTexture", 1, 1, 1, 1)
    call(texture, "SetBlendMode", "ADD")
    return texture
end

-- Light the glow in `register`'s hue from its rule: at the zone's top (`fromTop`) or
-- at its foot. No register, or the muted one, puts it out.
function confirmKit.lightGlow(texture, register, fromTop)
    if texture == nil then return false end
    local hue = confirmKit.hue(register)
    local theme = UI.Theme
    if hue == nil or type(theme) ~= "table" or type(theme.color) ~= "function" then
        call(texture, "Hide")
        return false
    end
    local _, _, _, strength = theme.color("wash.select")
    local low, high = confirmKit.gradeStops()
    if low == nil or strength == nil then
        call(texture, "Hide")
        return false
    end
    low.r, low.g, low.b, low.a = hue.r, hue.g, hue.b, fromTop and 0 or strength
    high.r, high.g, high.b, high.a = hue.r, hue.g, hue.b, fromTop and strength or 0
    if not call(texture, "SetGradient", "VERTICAL", low, high) then
        call(texture, "Hide")
        return false
    end
    call(texture, "Show")
    return true
end

-- THE CHANGED FIGURE'S MARK: a wash behind a difference's new value that flares once and
-- settles, the way the game's own trade window flags an item that changed under the
-- player. It draws the eye and nothing else: no press reads it or waits for it.
confirmKit.FLASH = { rise = 0.15, fall = 1.2, rest = 0.45 }

function confirmKit.flash(frame)
    local material = UI.Material
    local theme = UI.Theme
    if type(material) ~= "table" or type(material.wash) ~= "function"
        or type(theme) ~= "table" or type(theme.color) ~= "function" then
        return nil
    end
    local _, _, _, strength = theme.color("lip.accent")
    local ok, wash = pcall(material.wash, frame, { token = "accent", alpha = strength,
        layer = "BACKGROUND", sublevel = 1 })
    local region = ok and type(wash) == "table" and wash.regions[1] or nil
    if region == nil then return nil end
    local shape = confirmKit.FLASH
    call(region, "SetAlpha", shape.rest)
    local made, group = call(region, "CreateAnimationGroup")
    if made and type(group) == "table" then
        local rose, rise = call(group, "CreateAnimation", "Alpha")
        local fell, fall = call(group, "CreateAnimation", "Alpha")
        if rose and fell and type(rise) == "table" and type(fall) == "table" then
            call(rise, "SetFromAlpha", shape.rest)
            call(rise, "SetToAlpha", 1)
            call(rise, "SetDuration", shape.rise)
            call(rise, "SetOrder", 1)
            call(fall, "SetFromAlpha", 1)
            call(fall, "SetToAlpha", shape.rest)
            call(fall, "SetDuration", shape.fall)
            call(fall, "SetSmoothing", "OUT")
            call(fall, "SetOrder", 2)
            wash.group = group
        end
    end
    return wash
end

-- ── Presses sized to their captions ─────────────────────────────────────────
--
-- A press is its caption plus ACTION_BAR_PRESS_PAD each side, never under the width it
-- declared and never over its ceiling. THE MOST ONE PRESS MAY TAKE, 280: the widest
-- primary caption the confirm machinery writes, padded, at a 40%-wider translation; a
-- 688-px well still leaves the context line its minimum beside it. In a narrow bar the
-- context line's minimum bounds the primary first (UI.ActionBar's Layout).
UI.ACTION_BAR_PRESS_MAX = 280
local ACTION_BAR_PRESS_PAD = 12

-- A press's OWN width: the size SetWidth gave it, never the rectangle anchors
-- resolve it to. `ignoreRect` asks a modern client for exactly that; an older one
-- ignores the argument, and a press with no anchor left answers its own size there
-- too, which is why the bar clears a press's anchors before it asks. nil for a press
-- that declared none.
local function ownWidth(button)
    local ok, w = call(button, "GetWidth", true)
    if ok and type(w) == "number" and w > 0 then return w end
    return nil
end

-- The region a press draws its word in, or nil for a press with no word of its own
-- (Shopping's "Load page N" hangs its word on a child label, and keeps its declared
-- width).
local function captionRegion(button)
    if type(button) ~= "table" then return nil end
    if type(button.caption) == "table" then return button.caption end
    local ok, region = call(button, "GetFontString")
    if ok and type(region) == "table" then return region end
    return nil
end

-- What a press needs to show its whole caption: the word's own width and
-- ACTION_BAR_PRESS_PAD either side, or 0 for a press with no word.
local function captionNeed(button)
    local region = captionRegion(button)
    if region == nil then return 0 end
    local w = UI.TextWidth(region, 0)
    if w <= 0 then return 0 end
    return math.ceil(w + 2 * ACTION_BAR_PRESS_PAD)
end

-- A press as wide as its caption asks, never under `floor` (its declared width) and
-- never over `ceiling`.
local function fitWidth(button, floor, ceiling)
    local width = captionNeed(button)
    if floor ~= nil and width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

-- The caption held INSIDE its press (2 px each side): a word region has no width of
-- its own, so a press narrower than its word would draw it across its neighbours; the
-- client cuts it with an ellipsis instead.
local function boundCaption(button, width)
    local region = captionRegion(button)
    if region == nil or type(width) ~= "number" then return false end
    local inner = width - 2 * themeSpace("xs", 2)
    if inner < 1 then inner = 1 end
    return (call(region, "SetWidth", inner))
end

-- Size a free-standing press to its caption and hold the word inside it.
local function fitPress(button, floor, ceiling)
    if type(button) ~= "table" then return nil end
    local width = fitWidth(button, floor, ceiling)
    call(button, "SetWidth", width)
    boundCaption(button, width)
    return width
end

-- ── UI.TryMechanismRow ──────────────────────────────────────────────────────
--
-- THE WAY BACK UP THE LADDER: a degrade persists per (flavor, generation, family), and
-- one ADDON_ACTION_FORBIDDEN (another addon's taint, a client bug) must not strand a
-- family on guided manual (ruling B.3's "try again" affordance). Mounted once, by the
-- guided row UI.ConfirmButton builds, so every family has the same press; each surface
-- owns only `onMechanismChanged`, its remount. NOT a confirmation: it records which call
-- the NEXT attempt may make, and that attempt is still a separate press after its own
-- revalidation. The warning beside it says what a client that still refuses looks like.
function UI.TryMechanismRow(parent, opts)
    opts = options(opts) or {}
    local family = opts.family
    if type(family) ~= "string" then return nil end

    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("nav", 24),
        point = opts.point,
    })
    if not frame then return nil end
    frame._family = family

    local pressFloor = opts.pressWidth or 120
    -- The surface's own sentence for its family refused this visit (`{ key, fallback }`),
    -- which the row shows greyed over the refusal instead of hiding.
    local refusedWords = type(opts.refused) == "table" and opts.refused or nil
    -- The surface's own sentence for what the press turns on and what the game's refusal of
    -- it looks like (`{ key, fallback }`), said where the shared warning would be.
    local tipWords = type(opts.tip) == "table" and opts.tip or nil
    -- The press the upgrade would bring back, in the words the player would read on
    -- it ("Buy next"), resolved at call time; nil where the caller names none.
    local captionFn = type(opts.captionFn) == "function" and opts.captionFn or nil
    local function words()
        local caption = nil
        if captionFn ~= nil then
            local ok, text = pcall(captionFn)
            if ok and type(text) == "string" then caption = text end
        end
        return UI.TryButtonText(caption)
    end
    frame._words = words
    -- A GHOST press, never the accent: a choice beside the player's own move, not the
    -- action, and not an attempt the game may refuse dressed as the call to action.
    frame.press = UI.Button(frame, {
        kind = "ghost", width = pressFloor,
        point = { "LEFT", frame, "LEFT", 0, 0 },
        onClick = function()
            if type(opts.onPress) == "function" then pcall(opts.onPress) end
            frame:Try()
        end,
    })
    if frame.press ~= nil then frame.press:SetWords(words) end
    frame.warning = UI.Label(frame, {
        font = "small", color = "text.low", wrap = true,
        width = opts.warningWidth or 240,
        point = { "LEFT", frame.press or frame, frame.press and "RIGHT" or "LEFT",
            themeSpace("sm", 4), 0 },
    })

    function frame:Family() return family end

    --- What this press would attempt, or nil when there is nothing to offer.
    function frame:Candidate() return UI.MechanismCandidate(family) end

    --- Offered only while the family is on guided manual. A row that stayed on
    --- screen after the upgrade would be a press that does nothing, which is the
    --- affordance this one exists to replace.
    function frame:Refresh()
        -- Not offered over the game's own refusal of this family: the same press would
        -- meet the same answer. A surface that words the refusal shows the press greyed
        -- with it; any other hides it. Either way it comes back when the refusal goes:
        -- the player's own move went through, the surface's place ended
        -- (UI.ForgetMechanismRefusal), or a reload.
        local held = confirmKit.refusals[family] ~= nil
        if self:Candidate() == nil or (held and refusedWords == nil) then
            call(self, "Hide")
            self:RelayoutBar()
            return false
        end
        if held then
            call(self.press, "SetReason", refusedWords.key, refusedWords.fallback)
            self._refusalShown = true
        elseif self._refusalShown then
            -- Only this row's own words come off: a surface's later reason stays.
            self._refusalShown = nil
            local _, said = call(self.press, "Reason")
            if said == label(refusedWords.key, refusedWords.fallback) then
                call(self.press, "SetReason", nil)
            end
        end
        call(self.press, "Refresh")
        -- As wide as its own word; on a bar, placed among the quiet presses at that width.
        fitPress(self.press, pressFloor, UI.ACTION_BAR_TERTIARY_MAX)
        if self.warning ~= nil then applyText(self.warning, self:TipText()) end
        call(self, "Show")
        self:RelayoutBar()
        return true
    end

    --- The press's words, as the bar's hover reads them.
    function frame:Words() return words() end

    --- Whether the press stands to be pressed: a call it can bring back, and no refusal by
    --- the game greying it.
    function frame:Offered()
        return self:Candidate() ~= nil and confirmKit.refusals[family] == nil
    end

    --- What the warning beside the press and the bar's hover say under its words.
    function frame:TipText()
        if tipWords ~= nil then return label(tipWords.key, tipWords.fallback) end
        return UI.TryWarningText()
    end

    --- A bar this row's press sits on lays itself out again when the press comes or
    --- goes, so the presses beside it close the gap rather than leave one.
    function frame:RelayoutBar()
        local bar = self._bar
        if type(bar) == "table" and type(bar.Layout) == "function" then
            pcall(bar.Layout, bar)
        end
    end

    --- The press: moves the family up one rung through the single store and hands the
    --- surface its repaint. Both halves are written: the registry's
    --- `UpgradeActionMechanism` also clears the degraded level and re-probes, and
    --- `UI.UpgradeMechanism` covers a family the registry does not declare.
    function frame:Try()
        local candidate = self:Candidate()
        if candidate == nil then return false end
        -- Stamped before the record moves, so whatever press a listener or the surface's
        -- remount arms over the climb waits out its dwell (confirmKit.noteShown).
        local climbedBefore = confirmKit.climbed[family]
        confirmKit.climbed[family] = confirmKit.now()
        local upgraded = registryAnswer("UpgradeActionMechanism", family) and true or false
        local remembered = UI.UpgradeMechanism(family, candidate)
        if not (upgraded or remembered) then
            confirmKit.climbed[family] = climbedBefore
            return false
        end
        self:Refresh()
        if type(opts.onUpgrade) == "function" then pcall(opts.onUpgrade, candidate) end
        return true
    end

    frame:Refresh()
    return frame
end

-- ── UI.DiffPanel ────────────────────────────────────────────────────────────
--
-- The panel a stopped action renders into: the TASK'S OWN numbers only (the
-- workflow-plans section 4.2 contract), and only the fields the diff carries. The row
-- pool GROWS ONCE and never shrinks: a diff renders on the click path.
local DIFF_ROW_HEIGHT = 16

-- A resolved word onto a UI.Button that declared none at build, through the button's
-- own three steps: the caption region made on demand (a template-less button has
-- none), the one text sink, and the arm for a client with no SetFontString.
local function writeCaption(button, text)
    if type(button) ~= "table" then return false end
    call(button, "EnsureCaption")
    local placed = applyText(button, text)
    if button._ownCaption ~= nil then return applyText(button._ownCaption, text) end
    return placed
end

-- The bar layout's figures (spec section 2.4): a sunk ledger of one 16-px row per moved
-- field inside its own padding, then, only while the panel carries a press, a row of the
-- bar's presses under it at the bar's row gap. Never over DIFF_BAR_MAX, which holds
-- four fields over the presses.
local DIFF_BAR_MAX = 104

-- How tall the bar layout stands for `fields` field rows over a foot `foot` tall (0:
-- no press), `gap` between them, the ledger `pad` inside its top and foot (nil: its own).
function confirmKit.diffHeight(fields, foot, gap, pad)
    pad = pad or themeSpace("sm", 4)
    local h = fields > 0 and (2 * pad + DIFF_ROW_HEIGHT * fields) or 0
    if foot > 0 then h = h + (h > 0 and gap or 0) + foot end
    if h > DIFF_BAR_MAX then h = DIFF_BAR_MAX end
    return h
end
-- The panel's two presses' declared widths, the floors their captions size them from.
local DIFF_REVIEW_WIDTH = 160
local DIFF_SKIP_WIDTH = 120

-- A bar-layout row's place on the ledger: the ledger's pad under its top, then the lines
-- of the rows above it (one each, two for a row whose sides stand stacked).
function confirmKit.placeBarDiffRow(panel, row, index)
    local pad = themeSpace("md", 8)
    local ledger = panel.ledger or panel
    local top = -(panel._ledgerPad + (row._line or (index - 1)) * DIFF_ROW_HEIGHT)
    call(row, "ClearAllPoints")
    call(row, "SetPoint", "TOPLEFT", ledger, "TOPLEFT", pad, top)
    call(row, "SetPoint", "TOPRIGHT", ledger, "TOPRIGHT", -pad, top)
end

-- A bar-layout row, read left to right as a small table: the field's name (measured to
-- the widest name), what it was (text.mid), the arrow, what it is now (text.hi, over the
-- changed figure's mark). Money in table form, every denomination kept. The arrow stays
-- ASCII for the client font check in test_locale_translations.
local function barDiffRow(panel, index)
    local row = UI.Frame(panel.ledger or panel, { height = DIFF_ROW_HEIGHT })
    if not row then return nil end
    confirmKit.placeBarDiffRow(panel, row, index)
    row.flash = confirmKit.flash(row)
    -- Every cell starts at the row's left; layoutDiffColumns places them.
    local at = { "LEFT", row, "LEFT", 0, 0 }
    row.name = UI.Label(row, { font = "body", color = "text.mid", point = at })
    row.wasMoney = UI.MoneyText(row, { mode = "table", color = "text.mid", point = at,
        tight = panel._tight })
    row.wasValue = UI.Value(row, { color = "text.mid", point = at })
    row.arrow = UI.Label(row, { font = "body", color = "text.mid", justify = "CENTER",
        point = at })

    row.nowMoney = UI.MoneyText(row, { mode = "table", color = "text.hi", point = at,
        tight = panel._tight })
    row.nowValue = UI.Value(row, { color = "text.hi", point = at })
    panel.rows[index] = row
    return row
end

-- The changed figure's mark across a row's new value, `outset` wider each side and never
-- past the row's own edges (`rowWidth`, where the panel knows it).
-- `line` (0-based, nil: the row's only one) is the line of a stacked row it marks.
local function placeDiffFlash(row, left, width, outset, rowWidth, line)
    local region = row.flash ~= nil and row.flash.regions[1] or nil
    if region == nil then return end
    local from, to = math.max(0, left - outset), left + width + outset
    if rowWidth ~= nil and to > rowWidth then to = rowWidth end
    call(region, "ClearAllPoints")
    if line == nil then
        call(region, "SetPoint", "TOPLEFT", row, "TOPLEFT", from, 0)
        call(region, "SetPoint", "BOTTOMRIGHT", row, "BOTTOMLEFT", to, 0)
        return
    end
    call(region, "SetPoint", "TOPLEFT", row, "TOPLEFT", from, -line * DIFF_ROW_HEIGHT)
    call(region, "SetPoint", "BOTTOMRIGHT", row, "TOPLEFT", to, -(line + 1) * DIFF_ROW_HEIGHT)
end

-- Flare the mark on every row a NEW difference drew; the same difference drawn again (a
-- bar mounted mid-review, a repaint) flares nothing.
local function flashDiff(panel, diff)
    if panel._flashed == diff then return false end
    panel._flashed = diff
    for i = 1, panel._rowCount or 0 do
        local flash = panel.rows[i].flash
        if flash ~= nil and flash.group ~= nil then
            call(flash.group, "Stop")
            call(flash.group, "Play")
        end
    end
    return true
end

-- THE BAR ROWS' COLUMNS ARE MEASURED: the name column as wide as the widest name (never
-- under DIFF_NAME_MIN, never over two fifths of the row); both value columns one width,
-- the widest value's, so arrows line up; a long text value is cut at its column.
local DIFF_NAME_MIN = 60

local function shownDiffCell(row, side)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local ok, shown = call(money, "IsShown")
    if ok and shown then return money end
    return side == "was" and row.wasValue or row.nowValue
end

-- How many ledger lines the bar layout draws under its cap.
function confirmKit.diffLinesFit(panel)
    local foot = panel._barFoot > 0 and (panel._barFoot + panel._footGap) or 0
    return math.floor((DIFF_BAR_MAX - foot - 2 * panel._ledgerPad) / DIFF_ROW_HEIGHT)
end

-- `line` (0-based, nil: the row's only one) is where on a stacked row the cell stands.
local function placeDiffCell(region, width, offset, row, line)
    call(region, "ClearAllPoints")
    if line == nil then
        call(region, "SetPoint", "LEFT", row, "LEFT", offset, 0)
    else
        call(region, "SetPoint", "LEFT", row, "TOPLEFT", offset,
            -(line + 0.5) * DIFF_ROW_HEIGHT)
    end
    call(region, "SetWidth", width)
end

-- One side of one row. `kind` decides which cell shows; the other is hidden, so a
-- money value can never be left standing beside the count that replaced it. `bytes`
-- bounds a text the field says may run longer than a cell's default admission.
local function fillDiffCell(row, side, value, kind, bytes)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local plain = side == "was" and row.wasValue or row.nowValue
    if kind == "money" then
        if plain then call(plain, "Hide") end
        if not money then return false end
        call(money, "Show")
        return money:SetCopper(value)
    end
    if money then call(money, "Hide") end
    if not plain then return false end
    call(plain, "Show")
    -- A figure ends on its column's right edge, so a column of figures lines up; a
    -- word (an item's name) starts on its left, where a reader starts it.
    call(plain, "SetJustifyH", kind == "count" and "RIGHT" or "LEFT")
    if kind == "count" then return plain:SetNumber(value) end
    -- Everything else is a STRING the plan or the client answered, so it takes the
    -- sanitized route: an item name off a website-authored task is off-disk text.
    return plain:SetRaw(value, bytes)
end

-- A WORDS ROW (a field carrying `changed`, the sentence for a change its row cannot
-- show): one too long for the shared columns takes the room its sides need instead of
-- being cut, so two sides never read alike while they differ. In order: its own split
-- of the line ("split"), the two sides stacked at the ledger's width under the field's
-- name ("stack", two lines), and the field's one sentence ("changed") where neither
-- holds both whole, the shown sides read alike, or the ledger has no lines left.
local function wordsShape(row, cap, region, arrowW, gap)
    if row._words == nil then return "line" end
    local _, wasText = call(row.wasValue, "GetText")
    local _, nowText = call(row.nowValue, "GetText")
    if wasText == nowText then return "changed" end
    local was = math.ceil(UI.TextWidth(row.wasValue, 0))
    local now = math.ceil(UI.TextWidth(row.nowValue, 0))
    if was <= cap and now <= cap then return "line" end
    if was + now + arrowW + 2 * gap <= region then return "split" end
    if was <= region and now <= region - arrowW - gap then return "stack" end
    return "changed"
end

-- A words row's cells for `shape`: the sides as the field carries them, or the field's
-- one sentence across the was cell with the arrow and the now cell down.
local function fillWords(row, shape)
    local field = row._words
    if field == nil then return end
    local sentence = shape == "changed"
    if row._wordsShown == sentence then return end
    row._wordsShown = sentence
    if sentence then
        local text = field.changed
        if type(text) == "function" then text = text() end
        fillDiffCell(row, "was", text, "text")
        -- Through its own setter, so the side it carried is written again when it
        -- comes back.
        call(row.nowValue, "SetRaw", nil)
        call(row.nowValue, "Hide")
        call(row.arrow, "Hide")
        return
    end
    fillDiffCell(row, "was", field.was, "text", field.bytes)
    fillDiffCell(row, "now", field.now, "text", field.bytes)
    call(row.arrow, "Show")
end

local function layoutDiffColumns(panel)
    local count = panel._rowCount or 0
    if panel._layout ~= "bar" or count == 0 then return false end
    local gap = themeSpace("sm", 4)
    -- Between the name column and the first value: wider than the gaps inside the
    -- comparison, so the name reads as the row's label rather than a third value.
    local nameGap = themeSpace("lg", 12)
    local nameW, valueW, arrowW = 0, 0, 0
    for i = 1, count do
        local row = panel.rows[i]
        -- Every words row is measured on its own two sides.
        fillWords(row, "line")
        local name = UI.TextWidth(row.name, 0)
        if name > nameW then nameW = name end
        local arrow = UI.TextWidth(row.arrow, 0)
        if arrow > arrowW then arrowW = arrow end
    end
    nameW, arrowW = math.ceil(nameW), math.ceil(arrowW)
    if nameW < DIFF_NAME_MIN then nameW = DIFF_NAME_MIN end
    local rowWidth = panel._rowWidth
    local cap, region = math.huge, math.huge
    if rowWidth ~= nil then
        local nameCap = math.floor(rowWidth * 2 / 5)
        if nameCap < DIFF_NAME_MIN then nameCap = DIFF_NAME_MIN end
        if nameW > nameCap then nameW = nameCap end
        cap = math.floor((rowWidth - nameW - nameGap - arrowW - 2 * gap) / 2)
        if cap < 1 then cap = 1 end
        region = rowWidth - nameW - nameGap
    end
    -- Each row's shape, then the lines the ledger holds: a stacked row past them says
    -- its one sentence instead, from the last up.
    local lines = 0
    for i = 1, count do
        local row = panel.rows[i]
        row._shape = rowWidth ~= nil and wordsShape(row, cap, region, arrowW, gap) or "line"
        lines = lines + (row._shape == "stack" and 2 or 1)
    end
    local fits = confirmKit.diffLinesFit(panel)
    for i = count, 1, -1 do
        if lines <= fits then break end
        local row = panel.rows[i]
        if row._shape == "stack" then
            row._shape = "changed"
            lines = lines - 1
        end
    end
    for i = 1, count do
        local row = panel.rows[i]
        if row._shape == "line" then
            local was = UI.TextWidth(shownDiffCell(row, "was"), 0)
            local now = UI.TextWidth(shownDiffCell(row, "now"), 0)
            if was > valueW then valueW = was end
            if now > valueW then valueW = now end
        end
    end
    valueW = math.ceil(valueW)
    if valueW < 1 then valueW = 1 end
    if valueW > cap then valueW = cap end
    local wasLeft = nameW + nameGap
    local arrowLeft = wasLeft + valueW + gap
    local nowLeft = arrowLeft + arrowW + gap
    local line, extra = 0, 0
    for i = 1, count do
        local row = panel.rows[i]
        local shape = row._shape
        fillWords(row, shape)
        local tall = shape == "stack" and 2 or 1
        row._line = line
        call(row, "SetHeight", tall * DIFF_ROW_HEIGHT)
        confirmKit.placeBarDiffRow(panel, row, i)
        line, extra = line + tall, extra + tall - 1
        placeDiffCell(row.name, nameW, 0, row, shape == "stack" and 0 or nil)
        if shape == "stack" then
            local nowW = region - arrowW - gap
            placeDiffCell(row.wasValue, region, wasLeft, row, 0)
            placeDiffCell(row.arrow, arrowW, wasLeft, row, 1)
            placeDiffCell(row.nowValue, nowW, wasLeft + arrowW + gap, row, 1)
            placeDiffFlash(row, wasLeft + arrowW + gap, nowW, gap, rowWidth, 1)
        elseif shape == "changed" then
            placeDiffCell(row.wasValue, region, wasLeft, row)
            placeDiffFlash(row, wasLeft, region, gap, rowWidth)
        elseif shape == "split" then
            -- The arrow keeps the column where the was side fits it.
            local was = math.ceil(UI.TextWidth(row.wasValue, 0))
            local now = math.ceil(UI.TextWidth(row.nowValue, 0))
            local at = (was <= valueW and now <= rowWidth - nowLeft) and arrowLeft
                or (wasLeft + was + gap)
            local nowAt = at + arrowW + gap
            placeDiffCell(row.wasValue, at - gap - wasLeft, wasLeft, row)
            placeDiffCell(row.arrow, arrowW, at, row)
            placeDiffCell(row.nowValue, rowWidth - nowAt, nowAt, row)
            placeDiffFlash(row, nowAt, rowWidth - nowAt, gap, rowWidth)
        else
            placeDiffCell(row.wasMoney, valueW, wasLeft, row)
            placeDiffCell(row.wasValue, valueW, wasLeft, row)
            placeDiffCell(row.arrow, arrowW, arrowLeft, row)
            placeDiffCell(row.nowMoney, valueW, nowLeft, row)
            placeDiffCell(row.nowValue, valueW, nowLeft, row)
            placeDiffFlash(row, nowLeft, valueW, gap, rowWidth)
        end
    end
    panel._extraLines = extra
    return true
end

local function diffRow(panel, index)
    local existing = panel.rows[index]
    if existing then return existing end
    if panel._layout == "bar" then return barDiffRow(panel, index) end
    local pad = themeSpace("md", 8)
    local top = -(pad + themeRow("nav", 24) + (index - 1) * DIFF_ROW_HEIGHT)
    local row = UI.Frame(panel, {
        height = DIFF_ROW_HEIGHT,
        point = {
            { "TOPLEFT", panel, "TOPLEFT", pad, top },
            { "TOPRIGHT", panel, "TOPRIGHT", -pad, top },
        },
    })
    if not row then return nil end
    row.name = UI.Label(row, {
        font = "body", color = "text.mid", width = 120,
        point = { "LEFT", row, "LEFT", 0, 0 },
    })
    -- Two cells per side, one money and one plain, because a diff carries both kinds
    -- and UI.MoneyText is the ONLY money formatter in this toolkit: a Value that
    -- learned to format copper would be the second formatter this file exists to
    -- prevent.
    row.wasMoney = UI.MoneyText(row, {
        width = 110, point = { "LEFT", row.name or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.wasValue = UI.Value(row, {
        width = 110, point = { "LEFT", row.name or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.arrow = UI.Label(row, {
        font = "body", color = "text.low",
        point = { "LEFT", row.wasMoney or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.nowMoney = UI.MoneyText(row, {
        width = 110, point = { "LEFT", row.arrow or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.nowValue = UI.Value(row, {
        width = 110, point = { "LEFT", row.arrow or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.flash = confirmKit.flash(row)
    local mark = row.flash ~= nil and row.flash.regions[1] or nil
    local cell = row.nowMoney or row.nowValue
    if mark ~= nil and cell ~= nil then
        call(mark, "ClearAllPoints")
        call(mark, "SetPoint", "TOPLEFT", cell, "TOPLEFT", -themeSpace("sm", 4), 0)
        call(mark, "SetPoint", "BOTTOMRIGHT", cell, "BOTTOMRIGHT", themeSpace("sm", 4), 0)
    end
    panel.rows[index] = row
    return row
end

-- NAMED ShowDiff, not Show: `Show` is the client's own frame method, and shadowing one
-- would let Blizzard's code call ours.
--
-- TWO LAYOUTS: standalone (the default) is a raised card that titles itself and states
-- the reason above its rows, Review and Skip at its foot; `layout = "bar"` is the one
-- UI.ActionBar mounts, whose state line already carries the title and reason, so the
-- panel holds only its sunk ledger of field rows and, under it, its presses, their right
-- edge the bar's own (BarHeight).
--
-- A REVIEW PRESS ONLY WHERE THE CALLER HANDS A REVIEW (`opts.onReview`): otherwise the
-- primary is the one review press. A surface whose review is a different,
-- non-committing action (re-price, re-read) hands its own.
function UI.DiffPanel(parent, opts)
    opts = options(opts) or {}
    local bar = opts.layout == "bar"
    -- The material draws the ground and, where the art is missing, the edge; a build
    -- without the material module keeps the flat panel.
    local dressed = type(UI.Material) == "table" and type(UI.Material.surface) == "function"
    local ground, edge = nil, "line.hard"
    if bar or dressed then ground, edge = false, false end
    local frame = UI.Panel(parent, {
        width = opts.width, height = opts.height, point = opts.point,
        bg = ground, border = edge,
    })
    if not frame then return nil end
    frame.rows = {}
    frame._layout = bar and "bar" or "panel"
    -- `opts.tight`: the bar's money form, which its rows' figures spell (SetTight).
    frame._tight = opts.tight == true
    local pad = frame.padding or themeSpace("md", 8)
    local hasReview = type(opts.onReview) == "function"
    local hasSkip = type(opts.onSkip) == "function"
    -- On a bar its presses are the bar's own row height (SetPressHeight).
    local pressHeight = bar and (tonumber(opts.pressHeight) or themeRow("bar", 24)) or nil
    frame._barFoot = (bar and (hasReview or hasSkip)) and pressHeight or 0
    frame._footGap = themeSpace("sm", 4)
    frame._ledgerPad = themeSpace("sm", 4)
    -- A surface whose review does something more particular than "check" names it.
    frame._reviewCaption = type(opts.reviewCaption) == "function" and opts.reviewCaption
        or UI.DiffReviewCaption

    if bar then
        -- The ledger: the rows' own sunk ground, as tall as the rows it shows.
        frame.ledger = UI.Frame(frame, { height = 1, point = {
            { "TOPLEFT", frame, "TOPLEFT", 0, 0 }, { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } } })
        if frame.ledger ~= nil then
            frame.ledger.surface = confirmKit.surface(frame.ledger, "well")
            if frame.ledger.surface == nil then
                frame.ledger.ground = ctl.stateGround(frame.ledger, "bg.well", nil, -7)
                if frame.ledger.ground ~= nil then call(frame.ledger.ground, "Show") end
            end
            call(frame.ledger, "Hide")
        end
    else
        frame.surface = confirmKit.surface(frame, "card")
        frame.heading = UI.Label(frame, {
            font = "head", color = "text.head",
            point = { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
        })
        if frame.heading then frame.heading:SetResolver(UI.DiffTitle) end
        local reasonTop = pad + themeRow("compact", 16)
        frame.reason = UI.Label(frame, {
            font = "body", color = "text.hi", wrap = true, maxLines = 2,
            point = { { "TOPLEFT", frame, "TOPLEFT", pad, -reasonTop },
                { "TOPRIGHT", frame, "TOPRIGHT", -pad, -reasonTop } },
        })
    end
    -- On a bar the presses take the bar's height along the panel's foot, and a surface's
    -- own review is SECONDARY: the primary is the one accent press, the one that commits.
    frame.skip = UI.Button(frame, {
        kind = "ghost", width = DIFF_SKIP_WIDTH, height = pressHeight,
        point = bar and { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 }
            or { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function()
            if type(opts.onSkip) == "function" then pcall(opts.onSkip, frame._diff) end
        end,
    })
    -- No Skip where nobody handles one: a press that does nothing is the silence
    -- invariant 9 forbids, dressed as a control.
    if frame.skip and not hasSkip then call(frame.skip, "Hide") end
    if hasReview then
        local reviewPoint
        if bar then
            if frame.skip and hasSkip then
                reviewPoint = { "TOPRIGHT", frame.skip, "TOPLEFT", -themeSpace("sm", 4), 0 }
            else
                reviewPoint = { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 }
            end
        else
            reviewPoint = { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad }
        end
        frame.review = UI.Button(frame, {
            kind = bar and "secondary" or "primary", width = DIFF_REVIEW_WIDTH,
            height = pressHeight, point = reviewPoint,
            onClick = function() pcall(opts.onReview, frame._diff) end,
        })
    end
    call(frame, "Hide")

    local barFits = confirmKit.diffLinesFit

    -- The ledger's own height for the lines its rows draw: zero for none.
    function frame:LedgerHeight()
        local rows = self._rowCount or 0
        if rows <= 0 then return 0 end
        return 2 * self._ledgerPad + DIFF_ROW_HEIGHT * (rows + (self._extraLines or 0))
    end

    -- How tall the bar layout is for the diff it shows: the ledger of its fields, then
    -- its presses while it carries one, never over DIFF_BAR_MAX. Zero for no diff, and
    -- zero for a diff that moved no field on a panel with no press to offer: that panel
    -- stays down rather than drawing an empty strip (item 9f).
    -- `snug` asks for the height in that form (nil: the form it stands in).
    function frame:BarHeight(snug)
        if self._diff == nil then return 0 end
        local ledgerPad = self._ledgerPad
        if snug ~= nil then ledgerPad = snug and 0 or themeSpace("sm", 4) end
        return confirmKit.diffHeight((self._fieldCount or 0) + (self._extraLines or 0),
            self._barFoot, self._footGap, ledgerPad)
    end

    -- The owning bar's snug form: the ledger as tall as its rows, no room over or under
    -- them. Answers whether it moved.
    function frame:SetSnug(snug)
        local ledgerPad = snug == true and 0 or themeSpace("sm", 4)
        if not bar or self._ledgerPad == ledgerPad then return false end
        self._ledgerPad = ledgerPad
        if not layoutDiffColumns(self) then
            for index = 1, #self.rows do
                confirmKit.placeBarDiffRow(self, self.rows[index], index)
            end
        end
        local ledger = self.ledger
        if ledger ~= nil then
            call(ledger, "SetHeight", math.max(self:LedgerHeight(), 1))
            if ledger.surface ~= nil then ledger.surface:Recut() end
        end
        return true
    end


    -- Re-resolved on demand, like every other captioned widget here: this file loads
    -- before the locale table exists, and a translation installed later has to be
    -- seen without a /reload.
    function frame:Refresh()
        if self.heading then self.heading:Refresh() end
        -- Each press as wide as its word, re-measured for a translation installed later;
        -- the review at least the width it was aligned to (AlignReview).
        if self.review then
            writeCaption(self.review, self._reviewCaption())
            local floor = self._reviewFloor or DIFF_REVIEW_WIDTH
            fitPress(self.review, floor, math.max(floor, UI.ACTION_BAR_PRESS_MAX))
        end
        if self.skip then
            writeCaption(self.skip, UI.DiffSkipCaption())
            fitPress(self.skip, DIFF_SKIP_WIDTH, UI.ACTION_BAR_PRESS_MAX)
        end
        return true
    end

    frame:Refresh()

    -- Render a diff. Answers how many FIELD rows were drawn, so a caller can tell a
    -- reason-only stop (a listing that vanished carries no field pair) from a
    -- rendering that silently drew nothing.
    function frame:ShowDiff(diff)
        if type(diff) ~= "table" then return false end
        self._diff = diff
        local reason = UI.DiffReasonText(diff.reason)
        if self.reason then
            -- An unnamed reason renders the muted glyph rather than the raw token: a
            -- player reading "qty_chagned" learns nothing, and a test reading a
            -- glyph learns the vocabulary is short a row.
            applyText(self.reason, reason or stateGlyph("muted"))
        end
        local fields = type(diff.fields) == "table" and diff.fields or {}
        local drawn, named = 0, 0
        -- The bar layout draws the rows that fit under its cap; the rest of a long diff
        -- is still counted, so the panel's height says it was capped.
        local fits = self._layout == "bar" and barFits(self) or math.huge
        for i = 1, #fields do
            local field = fields[i]
            if type(field) == "table" and DIFF_FIELD_LABELS[field.key] ~= nil then
                named = named + 1
                local row = drawn < fits and diffRow(self, drawn + 1) or nil
                if row then
                    drawn = drawn + 1
                    local kind = field.kind or UI.DIFF_FIELD_KINDS[field.key] or "text"
                    if row.name then row.name:SetResolver(DIFF_FIELD_LABELS[field.key]) end
                    local bytes = tonumber(field.bytes)
                    fillDiffCell(row, "was", field.was, kind, bytes)
                    if row.arrow then
                        applyText(row.arrow, label("UI_DIFF_WAS_TO_NOW", "to"))
                        call(row.arrow, "Show")
                    end
                    fillDiffCell(row, "now", field.now, kind, bytes)
                    row._words = (kind == "text" and field.changed ~= nil) and field or nil
                    row._wordsShown, row._line, row._shape = false, nil, nil
                    call(row, "SetHeight", DIFF_ROW_HEIGHT)
                    call(row, "Show")
                end
            end
        end
        self._fieldCount = named
        -- The pool grew once and never shrinks, so what this diff does not cover has
        -- to be hidden: a row left standing is the PREVIOUS stop's numbers drawn
        -- beside this one's, with nothing saying so.
        for i = drawn + 1, #self.rows do call(self.rows[i], "Hide") end
        self._rowCount, self._extraLines = drawn, 0
        layoutDiffColumns(self)
        local ledger = self.ledger
        if ledger ~= nil then
            call(ledger, "SetHeight", math.max(self:LedgerHeight(), 1))
            call(ledger, drawn > 0 and "Show" or "Hide")
            if ledger.surface ~= nil then ledger.surface:Recut() end
        end
        -- Nothing to draw on a bar: no field moved and no press to offer. The diff is
        -- still recorded (the stop stands), but no empty strip goes up for it.
        if self._layout == "bar" and self:BarHeight() <= 0 then
            call(self, "Hide")
            return true
        end
        call(self, "Show")
        flashDiff(self, diff)
        return true
    end

    function frame:Clear()
        self._diff, self._rowCount, self._fieldCount, self._extraLines = nil, 0, 0, 0
        self._flashed = nil
        for i = 1, #self.rows do
            local row = self.rows[i]
            if row.flash ~= nil and row.flash.group ~= nil then call(row.flash.group, "Stop") end
            -- The figures go with the stop: a hidden cell still holds its string, and a
            -- price whose window closed must not stand in the tree.
            call(row.wasMoney, "Clear")
            call(row.nowMoney, "Clear")
            call(row.wasValue, "Clear")
            call(row.nowValue, "Clear")
            call(row, "Hide")
        end
        if self.ledger ~= nil then call(self.ledger, "Hide") end
        return (call(self, "Hide"))
    end

    function frame:Diff() return self._diff end
    function frame:RowCount() return self._rowCount or 0 end
    function frame:Reason() return self._diff and self._diff.reason or nil end

    -- The width the owning bar lays its rows out in (item 9g), so a long value can be
    -- held to what leaves the field's name its floor.
    function frame:LayoutColumns(width)
        local w = tonumber(width)
        self._rowWidth = w and (w - 2 * pad) or nil
        local laid = layoutDiffColumns(self)
        -- A width that stacks a words row or lets it go back to one line moves the
        -- ledger's height with it; the owning bar reads BarHeight again.
        local ledger = self.ledger
        if laid and ledger ~= nil then
            local h = math.max(self:LedgerHeight(), 1)
            local _, was = call(ledger, "GetHeight")
            if was ~= h then
                call(ledger, "SetHeight", h)
                if ledger.surface ~= nil then ledger.surface:Recut() end
            end
        end
        return laid
    end

    -- The owning bar's row height for the panel's presses. Answers whether it moved.
    function frame:SetPressHeight(height)
        height = tonumber(height)
        if not bar or height == nil or height == pressHeight then return false end
        pressHeight = height
        if self._barFoot > 0 then self._barFoot = height end
        if self.review then call(self.review, "SetHeight", height) end
        if self.skip then call(self.skip, "SetHeight", height) end
        return true
    end

    -- The review press under the owning bar's primary, `width` its slot's (nil: none to
    -- stand under): one right edge and one width, so the two presses read as a column;
    -- wider only where its own word needs more.
    function frame:ReviewNeed()
        if self.review == nil or hasSkip then return 0 end
        return captionNeed(self.review)
    end

    function frame:AlignReview(width)
        width = tonumber(width)
        if hasSkip or (width ~= nil and width <= 0) then width = nil end
        if self._reviewFloor == width then return false end
        self._reviewFloor = width
        if self.review then
            local floor = width or DIFF_REVIEW_WIDTH
            fitPress(self.review, floor, math.max(floor, UI.ACTION_BAR_PRESS_MAX))
        end
        return true
    end

    -- The owning bar's money form, followed as the bar's line moves it: every row built
    -- spells its figures again, measured again. Answers whether it moved.
    function frame:SetTight(tight)
        tight = tight == true
        if self._tight == tight then return false end
        self._tight = tight
        for i = 1, #self.rows do
            local row = self.rows[i]
            if row.wasMoney ~= nil then call(row.wasMoney, "SetTight", tight) end
            if row.nowMoney ~= nil then call(row.nowMoney, "SetTight", tight) end
        end
        layoutDiffColumns(self)
        return true
    end

    return frame
end

-- ── UI.ActionBar (spec 2026-09-22 section 2.4, D3) ──────────────────────────
--
-- ONE BAR PER EXECUTION SURFACE, AND IT HAS A BODY: one raised band (the theme's card)
-- holding a primary press (the surface's UI.ConfirmButton or its guided row), an optional
-- secondary, ghost tertiaries, a context line of the CURRENT TASK'S OWN numbers (the
-- section 4.2 fence), the mounted diff panel and a titled state line in a zone of its own.
-- The rows stand the band's padding inside its sides and the row gap apart. A narrower bar
-- than UI.ACTION_BAR_ROOMY (a dock, the window at its least) has the dock's 22-unit rows;
-- the room over the first row is confirmKit.barMetrics':
--
--   diff panel  above the presses, the bar's inner width (UI.DiffPanel:BarHeight)
--   row 1       context on the left · tertiaries · try press · secondary · primary
--   row 2       the quiet presses, only where row 1 cannot also carry the context
--   the rule    one pixel across the band, in the state's hue, only while a state is said
--   state zone  mark · title (body, text.hi) · ":" · sentence (small, text.mid), lit
--               from the rule in the state's hue
--
-- TWO FORMS, by what the host does with the bar's height:
--
--   reserved  (a host that budgets the bar once and hears nothing) THE STATE ZONE IS
--             RESERVED under the presses: it keeps its one line while it says nothing,
--             so a state that comes, changes or goes moves nothing above the bar; only a
--             sentence past that line grows the bar, a line at a time, never by more than
--             UI.ACTION_BAR_SENTENCE_RESERVE.
--   hugging   (a host that takes the height, `bar:OnHeight`) the bar is as tall as what
--             it shows and THE PRESS ROW STANDS AT ITS FOOT: the state zone (only while a
--             state is said), the difference, the context line's own row and the quiet
--             presses' row stack over it, so with the bar's bottom edge held by its host
--             the primary press is at one place on screen in every state.
--
-- UI.ActionBarRestHeight and UI.ActionBarMostHeight answer the reserved form's heights,
-- which the hugging form never passes for the same rows: a budget made from them holds.
--
-- Height changes re-flow the UI.Stack holding the bar. The accent slot holds only a press
-- that ACTS: a guided row takes no primary width (its instruction is the state line
-- under "Your move", its try press a quiet press left of the secondary).
-- `opts.contextYields` gives the primary its whole caption before the context line keeps
-- more than the item's floor.
-- The bar RENDERS and decides nothing; it calls no price accessor in any state.
UI.ACTION_BAR_PRIMARY_WIDTH = 150
UI.ACTION_BAR_SECONDARY_MAX = 200
UI.ACTION_BAR_TERTIARY_MAX = 200
-- The narrowest a guided row's try press is cut to beside the tertiaries on row 2;
-- under it a translated caption is unreadable, so the press stays on row 1.
UI.ACTION_BAR_TRY_MIN = 100
-- THE MOST THE STATE SENTENCE ADDS TO THE STATE ZONE'S ONE LINE: two lines under the
-- title at the small face's line, never more. A narrow bar's reserved second line is
-- inside it.
UI.ACTION_BAR_SENTENCE_RESERVE = 32
-- The narrowest column a sentence may take BESIDE its title (or two fifths of the bar
-- where that is more); narrower, it hangs under the title from the title's own edge.
UI.ACTION_BAR_BESIDE_MIN = 200
-- A bar under this width stands its rows four units inside its sides, not eight, and
-- reserves its context line's minimum in the compact money form.
UI.ACTION_BAR_NARROW = 480
-- The narrowest bar that takes room above and between its rows: the window's section at
-- its default width. Under it, at the window's least size with either sidebar and in
-- every dock, the band sits behind the rows and the bar is as tall as its rows.
UI.ACTION_BAR_ROOMY = 680
local ACTION_BAR_ITEM_WIDTH = 180
local ACTION_BAR_ITEM_MIN = 60
local ACTION_BAR_QTY_WIDTH = 60
local ACTION_BAR_NOTE_MIN = 40
-- The frame height a bar folded away whole keeps (it answers 0 to its host): enough
-- for the client to give the frame a rectangle, too little to show or to catch a click.
local ACTION_BAR_FOLDED_FRAME = 0.001

-- The band's figures for a bar `width` wide (nil: not yet given one), read at call
-- time: its padding inside its sides (the press gap in a narrow bar, where every unit is
-- the context line's), the gap between presses, a row, the room over its first row and
-- the gap between its rows. A bar under UI.ACTION_BAR_ROOMY has the dock's 22-unit press
-- rows, the press gap apart. A roomy bar, and one under UI.ACTION_BAR_NARROW, stands its
-- first row its side padding under its top; between the two (the window at its least) the
-- band stays behind its first row, where that padding would cost a pane a list row.
function confirmKit.barMetrics(width)
    local gap = themeSpace("sm", 4)
    local narrow = type(width) == "number" and width < UI.ACTION_BAR_NARROW
    local pad = narrow and gap or themeSpace("md", 8)
    if type(width) ~= "number" or width >= UI.ACTION_BAR_ROOMY then
        return pad, gap, themeRow("bar", 24), pad, gap
    end
    return pad, gap, themeRow("header", 22), narrow and pad or 0, gap
end

-- What a bar `width` wide stands at rest: `pressRows` rows of presses (1) over the
-- state zone's one line, with no difference shown and no sentence past it.
function UI.ActionBarRestHeight(width, pressRows)
    local _, _, row, lift, rowGap = confirmKit.barMetrics(tonumber(width))
    local rows = math.max(1, math.floor(tonumber(pressRows) or 1))
    return lift + rows * (row + rowGap) + row
end

-- THE MOST a bar `width` wide stands, for a host that budgets its pane before the bar
-- grows in place: its rest height, the state sentence at its longest, and a standing
-- difference of `diffFields` field rows (0: none) with the panel's own presses under
-- them where the bar was built with a review or a skip (`diffPresses`).
function UI.ActionBarMostHeight(width, pressRows, diffFields, diffPresses)
    local _, gap, row, _, rowGap = confirmKit.barMetrics(tonumber(width))
    local most = UI.ActionBarRestHeight(width, pressRows) + UI.ACTION_BAR_SENTENCE_RESERVE
    local diff = confirmKit.diffHeight(tonumber(diffFields) or 0,
        diffPresses and row or 0, gap)
    if diff > 0 then most = most + diff + rowGap end
    return most
end

-- How far inside its edge a bar `width` wide stands its rows.
function UI.ActionBarInset(width)
    return (confirmKit.barMetrics(tonumber(width)))
end

-- The height of a bar `width` wide's press rows, for a surface's own press that stands
-- level with them.
function UI.ActionBarRowHeight(width)
    local _, _, row = confirmKit.barMetrics(tonumber(width))
    return row
end

-- The register a state wears on the state line: its mark, its rule and the light under
-- it. A wait is info, a stop is warn, an outcome the game never stated (`unknown`) wears
-- the amber its list row wears, and danger is a refusal's and a failed outcome's.
local ACTION_KIND_STATE = {
    pending = "info", blizzard_confirm = "warn", review = "warn", stale = "warn",
    unknown = "warn", refused = "danger", disarmed = "muted", guided = "warn",
    done = "ok", combat = "warn", blocked = "warn",
}

-- The registers a surface may name for a state line in its own words
-- (`model.tone`): a stand-down that is only waiting reads as info, one that is a
-- limit as warn. Never danger, which is `refused` alone.
ctl.ACTION_TONES = { muted = true, info = true, warn = true, ok = true }

-- The sentence a state says when the caller supplies none. `review` has none of its
-- own (the diff's reason is its sentence) and neither has `done` (the lane's outcome
-- sentence is the surface's to give).
local ACTION_KIND_SENTENCE = {
    pending = UI.PendingText,
    blizzard_confirm = UI.BlizzardConfirmText,
    stale = CONFIRM_CAPTIONS.STALE,
    unknown = UI.UnknownLatchText,
    refused = UI.RefusedNext,
    disarmed = UI.DisarmedText,
    guided = function() return UI.GuidedText("GENERIC") end,
    combat = UI.CombatText,
}

-- The context line's parts left to right. The order they give way in is LayoutContext's.
local CONTEXT_ORDER = { "contextItem", "contextQty", "contextUnit", "contextTotal" }
local ELLIPSIS = "..."

-- A whole-silver amount in the money cell's table form without its zero copper coin
-- ("23g 80s" for 23g 80s 0c), or nil where the copper is not zero or no higher coin
-- stands: the figure is exact either way.
function ctl.wholeSilverMoney(copper, tight)
    local n = tonumber(copper)
    if n == nil or n < 100 or n % 100 ~= 0 or type(BBB.FormatMoneyIcons) ~= "function" then
        return nil
    end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, n)
    if not ok or type(text) ~= "string" then return nil end
    local trimmed, cut = text:gsub(" ?0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    if cut ~= 1 then return nil end
    return UI.CompactMoney(trimmed, nil, nil, tight) or trimmed
end

-- A protected (secure-template) press cannot be moved, shown or hidden in combat:
-- insecure code trying is a blocked-action line in the player's chat, and the press
-- keeps its last place until combat ends. Every other press moves freely.
local function movable(button)
    local ok, protected = call(button, "IsProtected")
    if not (ok and protected) then return true end
    return not BBB.ActionKit.inCombat("open")
end

-- Mount a press across its slot and answer the press's OWN width, read BEFORE the
-- anchors are replaced (anchored across a slot, GetWidth answers the slot's width). nil
-- when the press cannot move (combat) or declared no width.
local function mount(button, slot)
    if not movable(button) then return nil end
    call(button, "ClearAllPoints")
    local natural = ownWidth(button)
    call(button, "SetPoint", "TOPLEFT", slot, "TOPLEFT", 0, 0)
    call(button, "SetPoint", "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0)
    call(button, "Show")
    return natural
end

function UI.ActionBar(parent, opts)
    opts = options(opts) or {}
    -- The words a figure carries: the unit price is "each", the total "total".
    local CONTEXT_WORDS = { contextUnit = "contextUnitWord", contextTotal = "contextTotalWord" }
    -- Bare digits read as a count ("×20"); anything else the resolver answers is the
    -- surface's own words and is kept.
    local function contextCount(text)
        if type(text) ~= "string" then return text end
        if text:find("^%d[%d,%.' ]*$") then return "×" .. text end
        return text
    end

    local frame = createFrame("Frame", parent)
    if not frame then return nil end
    local pad, gap, rowHeight, lift, rowGap = confirmKit.barMetrics(tonumber(opts.width))
    -- What the context line keeps clear before the press it stops at, at every text
    -- scale, so a figure never crowds a money press.
    local gutter = themeSpace("md", 8)
    frame._family = opts.family
    frame._rowHeight = rowHeight
    frame._kind = "idle"
    -- Hoisted once: the guided sentence this bar says when a caller names none.
    frame._guidedSentence = function()
        return UI.GuidedTextFor(frame._family) or UI.GuidedText("GENERIC")
    end
    frame._diffHeight = 0
    frame._snug = false
    -- The hugging form (OnHeight), its foot under the press row (SetFixed takes it), and
    -- whether the context line stands on a row of its own.
    frame._hug = false
    frame._fixed = false
    frame._keepLine = false
    frame._keepLineSnug = false
    frame._contextUp = false
    frame._tertiaries = {}
    -- The figures' money form, the context line's first rung (LayoutContext): spaced until
    -- a line the spaces would cost a part sets each coin against the next figure.
    frame._tightMoney = false
    frame._moneyWidth = UI.MoneyColumnWidth(false)
    -- The money column the line's minimum reserves, by the bar's width alone, so where the
    -- presses stand never hangs on the form the line then draws.
    frame._reserveMoney = UI.MoneyColumnWidth(type(opts.width) == "number"
        and opts.width < UI.ACTION_BAR_NARROW)
    frame._contextYields = opts.contextYields == true
    -- `opts.figureRow`: the line takes a row of its own wherever that keeps its count and
    -- figure whole, the item's name cut there, rather than losing the figure beside the
    -- presses.
    frame._figureRow = opts.figureRow == true
    -- `opts.splitName`: on Retail and WoW Forever a name neither row holds whole beside its
    -- figures stands whole on the line's own row, its figures on the press row (splitLine).
    frame._splitName = opts.splitName == true
    -- `opts.labelFigures`: a whole-silver total may drop its zero copper coin where that
    -- alone keeps its "total" beside the name's floor.
    frame._labelFigures = opts.labelFigures == true
    -- `opts.tryAtPrimary`: a guided primary's try press stands in the primary's own slot at
    -- the right edge, as wide as the plain press it enables, so a bar whose states swap the
    -- two stands each press at one place. Its surface names the try's words in the slot's
    -- family (SetPrimaryFamily), which a guided row cannot answer for.
    frame._tryAtPrimary = opts.tryAtPrimary == true
    -- `opts.combatSentence`: the surface's own words for the combat line, naming its press.
    frame._combatSentence = type(opts.combatSentence) == "function" and opts.combatSentence
        or nil
    frame._onHeightChanged = type(opts.onHeightChanged) == "function"
        and opts.onHeightChanged or nil

    -- THE BAND: the bar's own raised ground, put away while the bar holds nothing. A card
    -- without its drop, which would fall past the pane's foot.
    frame.band = confirmKit.surface(frame, "band")
    -- The state zone's rule across the band, and the light a state throws from it.
    frame.rule = ctl.rule(frame, "BORDER", "line.soft", "h", 1)
    frame.glow = confirmKit.glow(frame)
    if frame.rule ~= nil then call(frame.rule, "Hide") end

    frame.diffPanel = UI.DiffPanel(frame, {
        layout = "bar", pressHeight = rowHeight,
        point = { { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
            { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } },
        -- ONE REVIEW PRESS PER STOP: without a review of the surface's own the primary
        -- is it. A different, non-committing review is offered here as a secondary, or
        -- handed to the primary (`UI.ConfirmButton`'s `onReview`), which then carries it.
        onReview = type(opts.onReview) == "function"
            and function(diff) pcall(opts.onReview, diff) end or nil,
        onSkip = type(opts.onSkip) == "function"
            and function(diff) pcall(opts.onSkip, diff) end or nil,
        reviewCaption = opts.reviewCaption,
        tight = frame._tightMoney,
    })
    if frame.diffPanel then frame.diffPanel._ownerBar = frame end

    -- Every part is the BAR's child, whichever row it sits on: a tertiary moved down
    -- to row 2 is still inside its parent's rectangle. Row 2 holds only the quiet
    -- presses row 1 had no room for; the state line has a row of its own, always.
    frame.row1 = createFrame("Frame", frame)
    frame.row2 = createFrame("Frame", frame)
    frame.stateRow = createFrame("Frame", frame)
    -- The context line's own row, over the presses, in the hugging form (Layout).
    frame.contextRow = createFrame("Frame", frame)
    if not frame.row1 or not frame.row2 or not frame.stateRow or not frame.contextRow then
        return nil
    end
    call(frame.row1, "SetHeight", rowHeight)
    call(frame.row2, "SetHeight", rowHeight)
    call(frame.stateRow, "SetHeight", rowHeight)
    call(frame.contextRow, "SetHeight", rowHeight)
    call(frame.contextRow, "Hide")
    call(frame.row2, "Hide")
    frame._stateRow = frame.stateRow
    -- Whether row 2 holds presses now.
    frame._pressesDown = false
    -- The state zone ABOVE the presses (SetStateOnTop), for a host that reads the state
    -- first and keeps its presses at the bar's foot.
    frame._stateOnTop = false

    -- The four slots are anchor PARENTS the surface builds its presses into; the bar
    -- sizes and places them and never builds a press of its own. The primary slot
    -- sits at row 1's right edge, except under a guided row (Layout).
    local slots = {}
    slots.primary = UI.Frame(frame, { width = UI.ACTION_BAR_PRIMARY_WIDTH,
        height = rowHeight, point = { "TOPRIGHT", frame.row1, "TOPRIGHT", 0, 0 } })
    slots.secondary = UI.Frame(frame, { width = 1, height = rowHeight })
    slots.tertiary = UI.Frame(frame, { width = 1, height = rowHeight })
    slots.context = UI.Frame(frame, { height = rowHeight })
    frame.slots = slots
    if not (slots.primary and slots.secondary and slots.tertiary and slots.context) then
        return nil
    end
    frame._primaryAt = "edge"
    -- The primary's family (SetPrimaryFamily), its measured need, and the one-press list
    -- an undeclared bar measures its press through.
    frame._slotMembers, frame._slotNeed, frame._slotOne = nil, nil, {}
    call(slots.primary, "Hide")
    call(slots.secondary, "Hide")
    call(slots.tertiary, "Hide")

    -- The context line: the task's own item, quantity, unit and total, each shown only
    -- while set and as wide as what it shows. Money keeps every denomination.
    local context = slots.context
    -- The item stands alone at the line's head, so a task with no icon to show (a
    -- recipe's own name) starts its name at the line's edge rather than 24 units in
    -- beside an empty slot.
    frame.contextItem = UI.ItemCell(context, { width = ACTION_BAR_ITEM_WIDTH,
        size = themeRow("bar", 24) - 4, iconSlot = "fit" })
    frame.contextQty = UI.Label(context, { font = "num", color = "text.hi",
        justify = "LEFT", width = ACTION_BAR_QTY_WIDTH })
    -- Spelled as the listing tables above the bar spell the same figures ("11s 00c"), so
    -- one price reads one way on the pane; the line places each at what it shows.
    frame.contextUnit = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth, tight = frame._tightMoney })
    frame.contextUnitWord = UI.Label(context, { font = "small", color = "text.mid" })
    frame.contextTotal = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth, tight = frame._tightMoney })
    frame.contextTotalWord = UI.Label(context, { font = "small", color = "text.mid" })
    if frame.contextUnitWord then
        frame.contextUnitWord:SetResolver(function()
            return label("UI_ACTION_CONTEXT_EACH", "each")
        end)
    end
    if frame.contextTotalWord then
        frame.contextTotalWord:SetResolver(function()
            return label("UI_ACTION_CONTEXT_TOTAL", "total")
        end)
    end
    frame.contextNote = UI.TextBlock(context, { maxLines = 1, font = "small",
        color = "text.mid" })
    -- A cut name is the line's own words, measured in the name's face through a hidden
    -- probe, so the line keeps the whole name it was handed (`_contextName`) to measure
    -- again; each reads its words off the bar, so no pass builds a closure.
    frame._contextProbe = UI.Label(context, { font = "body" })
    if frame._contextProbe then
        call(frame._contextProbe, "Hide")
        frame._contextProbe:SetResolver(function() return frame._probeWords end)
    end
    frame._contextCutWords = function() return frame._contextCut end
    for _, handle in ipairs(CONTEXT_ORDER) do
        if frame[handle] then call(frame[handle], "Hide") end
    end
    for _, handle in pairs(CONTEXT_WORDS) do
        if frame[handle] then call(frame[handle], "Hide") end
    end
    if frame.contextNote then call(frame.contextNote, "Hide") end

    -- The state line: the mark, the title, a colon setting the title off, and the
    -- sentence (up to two lines; the zone grows for them past its reserve,
    -- LayoutSentence). Hidden while idle or ready. All of it is the BAR's child, since
    -- the sentence reaches below its row.
    frame.badge = UI.Badge(frame, { width = 16, state = "muted" })
    frame.title = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.titleSep = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.sentence = UI.TextBlock(frame, { maxLines = 2, font = "small",
        color = "text.mid" })
    frame._sentenceExtra = 0
    frame._waiting = false
    -- THE WAIT'S MARK: it turns in the state mark's place while the game has the action,
    -- and at no other time. A client that turns nothing keeps the state's own mark.
    do
        local material = UI.Material
        local glyph = frame.badge ~= nil and frame.badge.glyph or nil
        if glyph ~= nil and type(material) == "table" and type(material.spinner) == "function" then
            local ok, spinner = pcall(material.spinner, frame, { token = "text.hi",
                size = ctl.markUnits("body"), point = { "CENTER", glyph, "CENTER", 0, 0 } })
            if ok and type(spinner) == "table" then
                spinner:Hide()
                if spinner.group ~= nil then frame.spinner = spinner end
            end
        end
    end

    -- A run's progress, two pixels along the state zone's rule (the bar's foot where the
    -- zone has none): moved only by the surface that observes each step settle, never by
    -- a timer.
    frame.progress = UI.ProgressBar(frame, { height = 2,
        width = 1, color = "accent" })
    if frame.progress then
        -- Whole pixels, so its track and fill draw two wherever the strip lands.
        ctl.pixelSize(frame.progress, 2, "h")
        call(frame.progress, "Hide")
    end

    -- ROW 1 FOLDS AWAY while it holds nothing and a state line is shown, and comes back
    -- the moment a press or a context arrives (the host is told through its stack or
    -- `onHeightChanged`). `collapseEmptyRow = false` keeps both rows always. The WHOLE
    -- BAR folds away while it holds nothing at all (idle, no press, context, note,
    -- difference or progress), so its stack hands the room to the list's state view
    -- (`refold`).
    frame._collapseEmpty = opts.collapseEmptyRow ~= false
    frame._row1Folded = false
    frame._emptyFolded = false
    -- A stack anchors this bar where it would start even while it folds to no
    -- height, so its rows always have a place to come back to (UI.Stack).
    frame._stackAnchorEmpty = true

    -- THE BAND'S ROWS, top to bottom, for what the bar holds now: its height, where the
    -- difference, row 1, row 2 and the state row start, and where the rule lies (nil
    -- where the state zone is the whole band). The state zone is one row and the larger
    -- of its sentence's further lines.
    -- `snug` asks for the figures of that form (nil: the form the bar stands in): no room
    -- over the first row or between the rows, and the difference at its rows' own height.
    -- THE HUGGING FORM (OnHeight), from the bar's foot up: the press row, the quiet
    -- presses' row, the context line's own row, the difference, and the state zone only
    -- while a state is said. The press row keeps its distance from the bar's bottom edge
    -- in every state and in both forms of SetSnug: the foot is the pane's alone (SetFixed).
    local function measureHug(self, snug)
        if snug == nil then snug = self._snug end
        local over, between = lift, rowGap
        if snug then over, between = 0, 0 end
        local foot = self._fixed and 0 or lift
        local diff = self._diffHeight
        if diff > 0 and snug ~= self._snug and self.diffPanel ~= nil then
            diff = self.diffPanel:BarHeight(snug)
        end
        local said = self._kind ~= "idle" and self._kind ~= "ready"
        local shares = said and self._stateShares == true and self._pressesDown
        local zone = rowHeight + self._sentenceExtra
        local rows = diff > 0 or not self._row1Folded or self._pressesDown or self._contextUp
        -- A bar that keeps its line (SetKeepLine) stands the zone's row while it holds one; the
        -- snug form gives that room back with the rest, unless the line is kept there too.
        local kept = self._keepLine == true and (not snug or self._keepLineSnug == true) and rows
            and not shares
        -- The quiet presses' row kept while none stands on it (SetContextRow). Beside a line on a
        -- row of its own it is kept only once the bar has stood on all three rows under this ask,
        -- so a bar that never needs the third row is no taller for it, and one that did never
        -- gives it back as its presses come and go.
        if self._quietKept == true and self._pressesDown and self._contextUp then
            self._tallSeen = true
        end
        local quiet = self._pressesDown or (self._quietKept == true and rows
            and (not self._contextUp or self._tallSeen == true))
        local y, stateTop, ruleAt = 0, 0, nil
        if (said and not shares) or kept then
            y = zone
            if rows then ruleAt, y = zone, zone + between end
        elseif rows then
            y = over
        end
        local diffTop = y
        if diff > 0 then y = y + diff + between end
        local contextTop = y
        if self._contextUp then y = y + rowHeight + between end
        local row2Top = y
        if quiet then
            y = y + rowHeight
            if shares then
                stateTop, y = row2Top, y + self._sentenceExtra
                ruleAt = y
            end
            y = y + between
        end
        local row1Top = y
        if not self._row1Folded then y = y + rowHeight + between end
        if rows then y = y - between + foot end
        return y, diffTop, row1Top, row2Top, stateTop, ruleAt, contextTop
    end

    local function measure(self, snug)
        if self._emptyFolded then return 0, 0, 0, 0, 0, nil, 0 end
        if self._hug then return measureHug(self, snug) end
        if snug == nil then snug = self._snug end
        local over, between = lift, rowGap
        if snug then over, between = 0, 0 end
        local zone = rowHeight + self._sentenceExtra
        local diff = self._diffHeight
        if diff > 0 and snug ~= self._snug and self.diffPanel ~= nil then
            diff = self.diffPanel:BarHeight(snug)
        end
        local body = diff > 0 or not self._row1Folded or self._pressesDown
        local y, stateTop, ruleAt = 0, 0, nil
        if self._stateOnTop then
            y = zone
            if body then ruleAt, y = zone, zone + between end
        elseif body then
            y = over
        end
        local diffTop = y
        if diff > 0 then y = y + diff + between end
        local row1Top = y
        if not self._row1Folded then y = y + rowHeight + between end
        local row2Top = y
        if self._pressesDown and not self._stateShares then y = y + rowHeight + between end
        if self._stateOnTop then
            if body then y = y - between + over end
            return y, diffTop, row1Top, row2Top, stateTop, ruleAt, row1Top
        end
        if body then ruleAt = y end
        return y + zone, diffTop, row1Top, row2Top, y, ruleAt, row1Top
    end
    -- Whether the state zone stands over the presses, its light falling from the rule
    -- under it.
    local function stateAbove(self)
        return self._hug or self._stateOnTop
    end

    function frame:Height()
        return (measure(self))
    end
    -- Whether the bar stands in its snug form (SetSnug).
    function frame:IsSnug() return self._snug end
    -- What the snug form gives back of the roomy one's height, for what the bar holds now.
    function frame:SnugSaves()
        return (measure(self, false)) - (measure(self, true))
    end
    -- Whether row 1 is folded away now.
    function frame:IsRowFolded() return self._row1Folded end
    -- Whether the whole bar is folded away now (it holds nothing at all).
    function frame:IsEmptyFolded() return self._emptyFolded end
    function frame:ContentHeight() return self:Height() end
    function frame:State() return self._kind end
    -- The model the current state was set with (nil for a state set with none).
    function frame:Model() return self._model end
    function frame:Primary() return self._primary end
    function frame:Secondary() return self._secondary end
    function frame:Tertiaries() return self._tertiaries end
    function frame:TertiaryRow() return self._tertiaryRow end
    -- The row a guided primary's try press sits on: 1 beside the secondary, 2 at the
    -- head of the quiet presses, nil while there is none.
    function frame:TryPressRow() return self._tryRow end
    -- The row the state line sits on: 2 under row 1 or beside the quiet presses on it,
    -- 3 under the quiet presses' row, 0 above row 1.
    function frame:StateRow()
        if self._hug then return (self._stateShares and self._pressesDown) and 2 or 0 end
        if self._stateOnTop then return 0 end
        return (self._pressesDown and not self._stateShares) and 3 or 2
    end
    -- Whether the bar stands in the hugging form (OnHeight), and whether its context line
    -- has the row over its presses there.
    function frame:IsHugging() return self._hug end
    function frame:IsContextUp() return self._contextUp end
    function frame:IsFixed() return self._fixed end
    -- How far over the bar's bottom edge its press row stands in the hugging form, for a
    -- press beside the bar that stands level with them.
    function frame:Foot()
        if not self._hug or self._fixed then return 0 end
        return lift
    end
    -- Whether the state line shares row 2 with the quiet presses (a compact bar).
    function frame:StateShares() return self._stateShares == true end
    function frame:IsStateOnTop() return self._stateOnTop end

    -- The state's register on the zone: the rule's hue and the light under it. A zone
    -- that says nothing keeps its room but draws no rule, so the band reads as one surface.
    -- Latched, so a surface repainting the same state touches nothing.
    local function paintZone(self, force)
        local hidden = self._kind == "idle" or self._kind == "ready"
        local register = (not hidden) and self._register or nil
        local ruled = self._ruleShown == true and not hidden
        local lit = register ~= nil and ruled
        local key = (register or "") .. (ruled and "-" or "")
            .. (lit and (stateAbove(self) and "^" or "v") or "")
        if not force and self._zonePaint == key then return false end
        self._zonePaint = key
        if self.rule ~= nil then call(self.rule, ruled and "Show" or "Hide") end
        confirmKit.paintRule(self.rule, register, "line.soft")
        if lit then
            confirmKit.lightGlow(self.glow, register, not stateAbove(self))
        elseif self.glow ~= nil then
            call(self.glow, "Hide")
        end
        return true
    end

    -- A row across the band, the padding inside its edges, `top` under its top.
    local function span(region, top)
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", pad, -top)
        call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -pad, -top)
    end

    -- Keep the bar's height and its rows' places, and the stack around it, in step with
    -- what it holds, and TELL THE HOST (`opts.onHeightChanged`): a host that budgets its
    -- pane from its own layout must hear a later growth. Only on a change after the
    -- first height, never from inside its own answer; a height the answer moved again is
    -- told after it returns, at most twice more.
    local function reheight(self)
        local h, diffTop, row1Top, row2Top, stateTop, ruleAt, contextTop = measure(self)
        local shape = self._applied
        if shape == nil then
            shape = {}
            self._applied = shape
        end
        local above = stateAbove(self)
        if shape.h == h and shape.diff == diffTop and shape.row1 == row1Top
            and shape.row2 == row2Top and shape.state == stateTop and shape.rule == ruleAt
            and shape.top == above and shape.context == contextTop then
            return false
        end
        local first = shape.h == nil
        local resized = shape.h ~= h
        shape.h, shape.diff, shape.row1, shape.row2 = h, diffTop, row1Top, row2Top
        shape.state, shape.rule, shape.top, shape.context = stateTop, ruleAt, above, contextTop
        -- A bar folded away whole answers no height, but its FRAME keeps a hair of
        -- one: the client gives a frame of no size on a single vertical anchor no
        -- rectangle at all, and a frame with none is a frame nothing can be placed on.
        call(self, "SetHeight", h > 0 and h or ACTION_BAR_FOLDED_FRAME)
        local band = self.band
        if band ~= nil then
            band:SetShown(h > 0)
            if h > 0 then band:Recut() end
        end
        if self.diffPanel ~= nil then span(self.diffPanel, diffTop) end
        span(self.row1, row1Top)
        span(self.row2, row2Top)
        span(self.stateRow, stateTop)
        call(self.contextRow, self._contextUp and "Show" or "Hide")
        if self._contextUp then span(self.contextRow, contextTop) end
        -- The rule lies between the presses and the state zone; a zone that is the whole
        -- band has none, and its progress strip keeps the band's foot.
        self._ruleShown = ruleAt ~= nil
        if self.rule ~= nil then
            call(self.rule, "ClearAllPoints")
            if ruleAt ~= nil then
                call(self.rule, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -ruleAt)
                call(self.rule, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -ruleAt)
            end
        end
        if self.glow ~= nil and ruleAt ~= nil then
            call(self.glow, "ClearAllPoints")
            if above then
                call(self.glow, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -stateTop)
                call(self.glow, "SetPoint", "BOTTOMRIGHT", self, "TOPRIGHT", 0, -ruleAt)
            else
                call(self.glow, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -ruleAt)
                call(self.glow, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
            end
        end
        if self.progress ~= nil then
            call(self.progress, "ClearAllPoints")
            if ruleAt ~= nil then
                call(self.progress, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -ruleAt)
                call(self.progress, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -ruleAt)
            else
                call(self.progress, "SetPoint", "BOTTOMLEFT", self, "BOTTOMLEFT", pad, 0)
                call(self.progress, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", -pad, 0)
            end
        end
        paintZone(self, true)
        if not resized then return true end

        local stack = self._stackOwner
        if type(stack) == "table" and type(stack.Reflow) == "function" then
            pcall(stack.Reflow, stack)
        end
        local hook, heard = self._onHeightChanged, self._onHeight
        if not first and (type(hook) == "function" or heard ~= nil)
            and not self._tellingHost then
            self._tellingHost = true
            local told = nil
            for _ = 1, 3 do
                if told == shape.h then break end
                told = shape.h
                if type(hook) == "function" then pcall(hook, self, told) end
                if heard ~= nil then pcall(heard, self, told) end
            end
            self._tellingHost = nil
        end
        return true
    end

    -- A figure's width on the line: what it shows, measured. A region the client
    -- cannot measure keeps the width it was built with.
    local function shownWidth(region, fallback)
        local w = UI.TextWidth(region, 0)
        if w <= 0 then return fallback end
        return math.ceil(w)
    end

    -- On Retail and WoW Forever a figure's word keeps the room a client drawing the game's own,
    -- wider face takes past it (UI.FaceRoom), in the gap after it: what the line holds is
    -- measured without it, so no part gives way for it.
    local function faceRoom(region)
        if BBB.FIRST_OPEN ~= true then return 0 end
        return math.min(UI.FaceRoom(UI.TextWidth(region, 0)), gap)
    end

    local function naturalWidth(self, handle)
        if handle == "contextQty" then
            return shownWidth(self.contextQty, ACTION_BAR_QTY_WIDTH)
        end
        return shownWidth(self[handle], self._moneyWidth)
    end

    -- THE CONTEXT LINE'S MINIMUM: the item's floor and one money column, measured so it
    -- follows the number face.
    local function contextMinimum(self)
        return ACTION_BAR_ITEM_MIN + gap + self._reserveMoney
    end

    -- Whether the line carries any of the task's own numbers. A note alone reserves
    -- nothing: it takes what the presses leave, or steps aside, or up where its surface asks (`noteRow`).
    local function contextLive(self)
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil and element._contextShown then return true end
        end
        return false
    end

    -- The whole-bar fold (`_emptyFolded`): idle and holding nothing at all. Its rows
    -- and the context slot step down with it, so nothing of the bar's hangs past a
    -- bar of no height; answers whether the fold moved (the caller re-heights).
    local function refold(self)
        local note = self.contextNote
        local empty = self._collapseEmpty and self._kind == "idle"
            and self._primary == nil and self._secondary == nil
            and #self._tertiaries == 0 and self._diffHeight == 0
            and not self._progressShown and not contextLive(self)
            and (note == nil or note._contextShown ~= true)
        -- Row 1 folded away alone steps down with its context slot as well: nothing of
        -- an empty row stands past the band.
        local rowUp = not empty and not self._row1Folded
        if self._rowUp ~= rowUp then
            self._rowUp = rowUp
            call(self.row1, rowUp and "Show" or "Hide")
            call(slots.context, rowUp and "Show" or "Hide")
        end
        if self._emptyFolded == empty then return false end
        self._emptyFolded = empty
        call(self.stateRow, empty and "Hide" or "Show")
        return true
    end

    -- Where the item's name starts in its cell.
    local function nameInset(cell)
        if type(cell.NameInset) == "function" then return cell:NameInset() end
        return (tonumber(cell._iconSize) or (themeRow("bar", 24) - 4)) + themeSpace("sm", 4)
    end

    -- How wide `words` draw in the item name's face, or nil with no probe to ask.
    local function nameWidth(self, words)
        local probe = self._contextProbe
        if probe == nil then return nil end
        self._probeWords = words
        probe:Refresh()
        return UI.TextWidth(probe, 0)
    end

    -- THE ITEM'S OWN WIDTH: icon, gap and its whole name. `capped` holds it to the
    -- cell's 180, what the unit is weighed against; the item then grows into what the
    -- kept numbers leave. A name not answered yet keeps 180 (the id standing in is
    -- narrower).
    local function itemNeed(self, capped)
        local cell = self.contextItem
        if cell == nil or cell.text == nil or not self._contextItemNamed then
            return ACTION_BAR_ITEM_WIDTH
        end
        local name = self._contextName ~= nil and nameWidth(self, self._contextName) or nil
        local need = math.ceil(nameInset(cell) + (name or UI.TextWidth(cell.text, 0)))
        if capped ~= false and need > ACTION_BAR_ITEM_WIDTH then need = ACTION_BAR_ITEM_WIDTH end
        return need
    end

    -- The longest start of the whole name that fits `room` with the ellipsis after it,
    -- cut between characters with no space before the ellipsis (the client's own cut
    -- keeps one), and how wide it draws; nil where no start fits.
    local function cutName(self, name, room)
        local best, bestWidth, lo, hi = nil, nil, 1, #name - 1
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            local stop = mid
            local nextByte = name:byte(stop + 1)
            while stop > 0 and nextByte ~= nil and nextByte >= 0x80 and nextByte <= 0xBF do
                stop = stop - 1
                nextByte = name:byte(stop + 1)
            end
            local start = (name:sub(1, stop):gsub("%s+$", ""))
            local words = start ~= "" and (start .. ELLIPSIS) or nil
            local w = words ~= nil and nameWidth(self, words) or nil
            if w ~= nil and w <= room then
                best, bestWidth, lo = words, w, mid + 1
            else
                hi = mid - 1
            end
        end
        return best, bestWidth
    end

    -- The cell's own name again, as the client named it, after the line cut it.
    local function wholeName(self)
        if self._contextCut == nil then return end
        self._contextCut = nil
        local cell = self.contextItem
        if cell == nil then return end
        if cell.text ~= nil then cell.text:Clear() end
        if type(cell.Invalidate) == "function" then cell:Invalidate() end
    end

    -- The name in the width its cell has: whole where it fits, else cut by the line
    -- itself. Answers the cell's width, a cut name's own so the count sits at its gap.
    local function fitName(self, cell, cellWidth, whole)
        local name = self._contextName
        if cell._boundTail ~= nil then
            -- A variant's name keeps its tail whole: the cell cuts the head in what is left.
            self._contextCut = cellWidth < whole or nil
            return cellWidth
        end
        local cut, drawn = nil, nil
        if name ~= nil and cell.text ~= nil and cellWidth < whole then
            cut, drawn = cutName(self, name, cellWidth - nameInset(cell))
        end
        if cut == nil then
            wholeName(self)
            return cellWidth
        end
        local ok, shown = call(cell.text, "GetText")
        if self._contextCut ~= cut or not ok or shown ~= cut then
            self._contextCut = cut
            cell.text:SetResolver(self._contextCutWords)
        end
        return math.min(cellWidth, math.ceil(nameInset(cell) + drawn))
    end

    -- A figure's width in one money form (`tight`), measured once per amount whatever form the
    -- line draws, so one width has one form and a resize never flaps at the boundary.
    local function formWidth(self, cell, tight)
        local key, of = tight and "_tightW" or "_spacedW", tight and "_tightOf" or "_spacedOf"
        if cell[of] ~= cell._copper or cell[key] == nil then
            local was = cell._tight == true
            if was ~= tight then cell:SetTight(tight) end
            cell[key] = shownWidth(cell, self._moneyWidth)
            cell[of] = cell._copper
            if was ~= tight then cell:SetTight(was) end
        end
        return cell[key]
    end

    -- Whether the whole line holds `width` with its figures spaced: the item's whole name,
    -- the count, each figure with its word, and a note after them. A note the compact form
    -- would leave whole beside the whole name weighs whole (the spaces would cost its end);
    -- one cut in either form gives way to the figures, down to its floor.
    local function spacedHolds(self, width)
        local item, qty, note = self.contextItem, self.contextQty, self.contextNote
        local need = 0
        if item ~= nil and item._contextShown then need = itemNeed(self, false) + gap end
        if qty ~= nil and qty._contextShown then
            need = need + naturalWidth(self, "contextQty") + gap
        end
        local compact = need
        for handle, wordHandle in pairs(CONTEXT_WORDS) do
            local cell = self[handle]
            if cell ~= nil and cell._contextShown then
                local said = self[wordHandle] ~= nil and (shownWidth(self[wordHandle], 0) + gap) or 0
                need = need + formWidth(self, cell, false) + gap + said
                compact = compact + formWidth(self, cell, true) + gap + said
            end
        end
        if note ~= nil and note._contextShown and note.text ~= nil then
            local noted = math.ceil(UI.TextWidth(note.text, 0))
            if compact + noted > width then noted = math.min(noted, ACTION_BAR_NOTE_MIN) end
            return need + noted <= width
        end
        return need - gap <= width
    end

    -- The figures and the stop's ledger in one money form.
    local function setMoneyForm(self, tight)
        if self._tightMoney == tight then return false end
        self._tightMoney = tight
        self._moneyWidth = UI.MoneyColumnWidth(tight)
        for handle in pairs(CONTEXT_WORDS) do
            local cell = self[handle]
            if cell ~= nil and type(cell.SetTight) == "function" then cell:SetTight(tight) end
        end
        if self.diffPanel ~= nil then self.diffPanel:SetTight(tight) end
        return true
    end

    -- THE ORDER THE LINE GIVES WAY IN. Its figure is the total (the unit where no total
    -- is shown), and the count stays as long as it does: a stack's total read without
    -- its count reads as the price of one. As the line shortens, its money gives up the
    -- space after each coin first (only where the whole line no longer holds spaced), then
    -- the unit gives way with its "each", then the item name's tail (cut to an ellipsis,
    -- down to the name's floor), then the figure's word (a bare figure reads as a unit or a
    -- total), and only then the figure, before the item's floor; the count alone still
    -- says how many the press takes where it fits.
    function frame:LayoutContext(width)
        -- The note's whole words again, which the last pass may have shortened.
        if self._noteCut then
            self._noteCut = nil
            self.contextNote:SetResolver(self._noteWords)
        end
        -- Every layout measures the total whole; a short form is this pass's to decide.
        local shortened = self.contextTotal
        if shortened ~= nil and shortened._contextShort then
            shortened._contextShort = nil
            if self._contextTotalCopper ~= nil then
                shortened:SetCopper(self._contextTotalCopper)
            end
        end
        if width ~= nil then
            self._ownTight = not spacedHolds(self, width)
            setMoneyForm(self, self._ownTight or self._moneyHold == true)
        end
        local item = self.contextItem
        local itemShown = item ~= nil and item._contextShown == true
        local qty, unit, total = self.contextQty, self.contextUnit, self.contextTotal
        local figure, extra = nil, nil
        if total ~= nil and total._contextShown then
            figure = "contextTotal"
            if unit ~= nil and unit._contextShown then extra = "contextUnit" end
        elseif unit ~= nil and unit._contextShown then
            figure = "contextUnit"
        end
        local counted = qty ~= nil and qty._contextShown == true
        -- Each part as wide as it measures, with the gap after it.
        local count = counted and (naturalWidth(self, "contextQty") + gap) or 0
        local pair = count
        if figure ~= nil then pair = pair + naturalWidth(self, figure) + gap end
        local word = figure ~= nil and self[CONTEXT_WORDS[figure]] or nil
        local worded = word ~= nil and (shownWidth(word, 0) + gap) or 0
        local spare = 0
        if extra ~= nil then
            spare = naturalWidth(self, extra) + gap
            local each = self[CONTEXT_WORDS[extra]]
            if each ~= nil then spare = spare + shownWidth(each, 0) + gap end
        end
        local whole = item ~= nil and itemNeed(self, false) or 0
        local weighed = itemShown and math.min(whole, ACTION_BAR_ITEM_WIDTH) or 0
        local floor = math.min(whole, ACTION_BAR_ITEM_MIN)
        -- A variant's tail is part of the name's floor: the figures' words give way
        -- before it is cut, and the head before it, down to its ellipsis.
        if item ~= nil and item._boundTail ~= nil and item.tailText ~= nil then
            local kept = math.ceil(nameInset(item)
                + (item._tailNatural or UI.TextWidth(item.tailText, 0))
                + (nameWidth(self, ELLIPSIS) or 0))
            floor = math.min(whole, math.max(floor, kept))
        end
        local keepPair, keepLabel, keepSpare = pair > 0, word ~= nil, spare > 0
        local keepCount = counted
        if width ~= nil then
            -- A line with no item has no gap after its last part.
            local room = itemShown and width or (width + gap)
            local least = itemShown and floor or 0
            if weighed + pair + worded + spare > room then keepSpare = false end
            if not keepSpare and least + pair + worded > room then
                keepLabel = false
                -- `opts.labelFigures`: the zero copper coin goes where that alone keeps
                -- the word.
                if figure == "contextTotal" and self._labelFigures and word ~= nil then
                    local short = ctl.wholeSilverMoney(self._contextTotalCopper,
                        self._tightMoney)
                    if short ~= nil then
                        local full = naturalWidth(self, "contextTotal")
                        total:SetResolver(function() return short end)
                        local trimmed = pair - full + naturalWidth(self, "contextTotal")
                        if least + trimmed + worded <= room then
                            total._contextShort = true
                            pair, keepLabel = trimmed, true
                        else
                            total:SetCopper(self._contextTotalCopper)
                        end
                    end
                end
            end
            if not keepLabel and least + pair > room then keepPair = false end
            if not keepPair then keepCount = counted and least + count <= room end
        end
        if not keepPair then keepLabel, keepSpare = false, false end
        local numbers = 0
        if keepPair then
            numbers = pair + (keepLabel and worded or 0) + (keepSpare and spare or 0)
        elseif keepCount then
            numbers = count
        end
        if qty ~= nil then qty._contextKept = keepCount end
        if total ~= nil then total._contextKept = figure == "contextTotal" and keepPair end
        if unit ~= nil then
            unit._contextKept = keepPair and (figure == "contextUnit" or keepSpare)
        end
        for handle, wordHandle in pairs(CONTEXT_WORDS) do
            local region = self[wordHandle]
            if region ~= nil then
                region._contextKept = (handle == figure and keepLabel)
                    or (handle == extra and keepSpare)
            end
        end
        local itemWidth = ACTION_BAR_ITEM_WIDTH
        local note = self.contextNote
        if item ~= nil then
            itemWidth = whole
            if itemShown and width ~= nil and width - numbers < itemWidth then
                itemWidth = width - numbers
            end
            -- A name shorter than the floor is kept whole; a long one is kept while
            -- the floor still fits.
            item._contextKept = itemShown and itemWidth >= floor
            -- A NOTE THE LINE WOULD CUT (a task's progress, a mail's recipient) takes
            -- the width it lacks from the item's name, down to the name's floor, where
            -- that makes the note whole: the name is the selected row's too, and its
            -- hover says it. A yielding context keeps the name whole (`contextYields`).
            if item._contextKept and width ~= nil and not self._contextYields
                and note ~= nil and note._contextShown and note.text ~= nil then
                local short = math.ceil(UI.TextWidth(note.text, 0))
                    - (width - (itemWidth + gap) - numbers)
                if short > 0 and itemWidth - short >= floor then
                    itemWidth = itemWidth - short
                end
            end
        end
        local x = 0
        -- Where each part stands on the line, for a line split across two rows (Layout).
        local at = self._lineAt or {}
        for element in pairs(at) do at[element] = nil end
        self._lineAt = at
        local function place(element, w)
            at[element] = x
            call(element, "ClearAllPoints")
            call(element, "SetPoint", "LEFT", context, "LEFT", x, 0)
            call(element, "SetWidth", w)
            call(element, "Show")
            x = x + w + gap
        end
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil then
                if element._contextKept then
                    if handle == "contextItem" then
                        local drawn = fitName(self, element, itemWidth, whole)
                        at[element] = x
                        call(element, "ClearAllPoints")
                        call(element, "SetPoint", "LEFT", context, "LEFT", x, 0)
                        element:SetCellWidth(drawn)
                        call(element, "Show")
                        x = x + drawn + gap
                    else
                        place(element, naturalWidth(self, handle))
                    end
                else
                    if handle == "contextItem" then wholeName(self) end
                    call(element, "Hide")
                end
                local wordHandle = CONTEXT_WORDS[handle]
                local region = wordHandle and self[wordHandle] or nil
                if region ~= nil then
                    if region._contextKept then
                        local w = shownWidth(region, 0)
                        place(region, w)
                        local room = faceRoom(region)
                        if room > 0 then call(region, "SetWidth", w + room) end
                    else
                        call(region, "Hide")
                    end
                end
            end
        end
        -- Whether the line stands whole: the name uncut, the count, the figure and its
        -- word (what gives the line a row of its own, Layout). The unit beside a total
        -- is the line's spare and gives way either way.
        local figuresWhole = (not counted or keepCount) and (figure == nil or keepPair)
            and (word == nil or keepLabel)
            and not (total ~= nil and total._contextShort == true)
        self._contextFigures = figuresWhole
        local entire = (not itemShown or (item._contextKept == true and self._contextCut == nil))
            and figuresWhole
        if note ~= nil then
            local rest = width ~= nil and (width - x) or nil
            local stands = note._contextShown and (rest == nil or rest >= ACTION_BAR_NOTE_MIN)
            -- `ctx.noteShort`: words the line cannot hold whole give way to these, and to nothing where
            -- it cannot hold these either, never to a cut one.
            if stands and rest ~= nil and self._noteShort ~= nil and UI.TextWidth(note.text, 0) > rest then
                self._noteCut, entire = true, false
                note:SetResolver(self._noteShort)
                local short = UI.TextWidth(note.text, 0)
                stands = short > 0 and short <= rest
            end
            if stands then
                call(note, "ClearAllPoints")
                call(note, "SetPoint", "LEFT", context, "LEFT", x, 0)
                call(note, "SetPoint", "RIGHT", context, "RIGHT", 0, 0)
                if rest ~= nil then
                    note:SetTextWidth(rest)
                    if note.text ~= nil and UI.TextWidth(note.text, 0) > rest then entire = false end
                end
                call(note, "Show")
            else
                if note._contextShown then entire = false end
                call(note, "Hide")
            end
        end
        self._contextWhole = entire
        return x
    end

    -- The press that speaks for a primary: a guided row's try press, else itself.
    local function barPressOf(button)
        if type(button) == "table" and type(button.BarPress) == "function" then
            return button:BarPress()
        end
        return button
    end

    -- A guided row: the player's own move, which takes no primary width.
    local function guidedPrimary(self)
        local button = self._primary
        return type(button) == "table" and type(button.BarPress) == "function"
    end

    -- The guided primary's try row while it offers its press, or nil.
    local function mechanismRow(self)
        if not guidedPrimary(self) then return nil end
        local try = self._primary.tryMechanism
        if type(try) ~= "table" or try.press == nil then return nil end
        local ok, shown = call(try, "IsShown")
        if ok and shown == false then return nil end
        return try
    end

    -- What the widest word of `members` needs as a press: a press's every caption (the
    -- confirm machinery's own, CaptionFamily, else the word it wears), a caption id's
    -- (confirmKit.captionFamily) and a resolver's own words, each padded.
    local function familyNeed(self, members)
        local widest = 0
        local function take(text)
            if type(text) ~= "string" or text == "" then return end
            local w = nameWidth(self, text)
            if w ~= nil and w > widest then widest = w end
        end
        for i = 1, #members do
            local member = members[i]
            if type(member) == "function" then
                local ok, text = pcall(member)
                if ok then take(text) end
            elseif type(member) == "string" then
                confirmKit.captionFamily(member, take)
            elseif type(member) == "table" and type(member.BarPress) ~= "function" then
                if type(member.CaptionFamily) == "function" then
                    member:CaptionFamily(take)
                else
                    local ok, text = call(member, "GetText")
                    if ok then take(text) end
                end
            end
        end
        if widest <= 0 then return 0 end
        return math.ceil(widest + 2 * ACTION_BAR_PRESS_PAD)
    end

    -- The primary slot's floor and ceiling at `width`, for a press of declared width
    -- `natural` (nil: none past the floor). measurePrimary and SetContextRow both read it.
    local function slotBounds(self, width, natural)
        local floor = UI.ACTION_BAR_PRIMARY_WIDTH
        if natural ~= nil and natural > floor then floor = natural end
        -- A NARROW BAR'S PADDING COMES OUT OF THE PRIMARY'S FLOOR, never out of the task's
        -- own numbers: the context line keeps the width it had before the band.
        if self._outer ~= nil and self._outer < UI.ACTION_BAR_NARROW then
            floor = floor - 2 * pad
        end
        -- One column with the stop's review press over it, as wide as the wider word.
        local review = self.diffPanel ~= nil and self.diffPanel:ReviewNeed() or 0
        if review > floor then floor = review end
        local ceiling = UI.ACTION_BAR_PRESS_MAX
        -- Where the context line has a row of its own to go to (the hugging form outside
        -- a fixed pane) the slot owes it nothing beside the presses.
        if width ~= nil and not (self._hug and not self._fixed) then
            local room = width - gutter
                - (self._contextYields and ACTION_BAR_ITEM_MIN or contextMinimum(self))
            if room >= floor and room < ceiling then ceiling = room end
        end
        if width ~= nil and width < ceiling then ceiling = width end
        if ceiling < floor then ceiling = floor end
        return floor, ceiling
    end

    -- The widest word of the bar's family (SetPrimaryFamily) as a press, measured once.
    local function familySlotNeed(self)
        if self._slotNeed == nil then self._slotNeed = familyNeed(self, self._slotMembers) end
        return self._slotNeed
    end

    -- THE PRIMARY'S SLOT IS ONE WIDTH in every state of its bar: the widest caption of its
    -- family (SetPrimaryFamily), never under the primary's 150 (or a press's declared
    -- width) nor over UI.ACTION_BAR_PRESS_MAX; where the context line cannot take a row of
    -- its own, nor over what leaves that line its minimum at the bar's width while the
    -- floor leaves it that (a yielding context keeps only the item's floor). It reads the
    -- bar's width, its mount, its faces and its family, never its state, its context or
    -- the press beside it; a caption past it is cut and said whole on the press's hover.
    -- Zero for a guided row, unless `asPlain` asks what its family's plain press would
    -- take (opts.tryAtPrimary). A bar that declared no family reads its press: every caption
    -- the confirm machinery can write on it, and the word it wears.
    local function measurePrimary(self, width, asPlain)
        local button = self._primary
        -- A bar holding its primary's place (HoldPrimaryPlace) keeps the empty slot at the
        -- width its family's press takes while another press stands beside it, so that press
        -- never moves into it; with none, the bar's words take the room.
        if button == nil and not (self._holdPrimary and self._slotMembers ~= nil
            and (self._secondary ~= nil or #self._tertiaries > 0)) then
            return 0
        end
        if button ~= nil and guidedPrimary(self) and not asPlain then return 0 end
        local floor, ceiling = slotBounds(self, width, self._primaryNatural)
        local need
        if self._slotMembers ~= nil then
            need = familySlotNeed(self)
        else
            -- A press whose word hangs on a child label of its own says how wide it needs
            -- to be.
            if type(button.BarPressWidth) == "function" then
                need = tonumber(button:BarPressWidth()) or 0
            else
                need = captionNeed(button)
            end
            if type(button.CaptionFamily) == "function" then
                if self._slotNeed == nil then
                    self._slotOne[1] = button
                    self._slotNeed = familyNeed(self, self._slotOne)
                end
                if self._slotNeed > need then need = self._slotNeed end
            end
        end
        if need < floor then need = floor end
        if need > ceiling then need = ceiling end
        return need
    end

    -- What the try press needs for its whole caption: held to a quiet press's ceiling on
    -- row 1; on row 2 up to the press maximum where the row has room, cut beside
    -- tertiaries that leave it less, never under UI.ACTION_BAR_TRY_MIN.
    local function measureMechanism(try)
        local need = captionNeed(try.press)
        if need <= 0 then need = ownWidth(try.press) or 0 end
        return need
    end

    -- The tertiaries, placed across their slot left to right at the widths they were
    -- fitted to (SetTertiary), or with `whole` at their whole captions up to the press
    -- maximum, within `room` where one is given. A press that cannot move (combat) keeps
    -- its place.
    local function placeTertiaries(self, room, whole)
        local x = 0
        for i = 1, #self._tertiaries do
            local button = self._tertiaries[i]
            local w = (whole and self._tertiaryWhole[i]) or self._tertiaryWidths[i]
                or ownWidth(button) or 100
            if room ~= nil and x + w > room then w = math.max(1, room - x) end
            if movable(button) then
                call(button, "ClearAllPoints")
                call(button, "SetPoint", "TOPLEFT", slots.tertiary, "TOPLEFT", x, 0)
                call(button, "SetWidth", w)
                call(button, "SetHeight", self._rowHeight)
                call(button, "Show")
            end
            boundCaption(button, w)
            x = x + w + gap
        end
        return x > 0 and (x - gap) or 0
    end

    -- The line at `width`; one that keeps no figure and cuts the item's name takes the
    -- slot's own width (`slotWidth`) instead: the gutter keeps a figure off the press.
    local function figured(self)
        local total, unit = self.contextTotal, self.contextUnit
        return (total ~= nil and total._contextKept == true)
            or (unit ~= nil and unit._contextKept == true)
    end
    -- ON RETAIL AND WOW FOREVER A NAME NEITHER ROW HOLDS WHOLE BESIDE ITS FIGURES is split: the
    -- name alone on the line's own row, its figures on the press row in the room the presses
    -- leave (`room`). Lays the figures there and answers how wide they draw, or nil where the
    -- name does not hold that row whole or its figures do not stand whole in that room.
    local function splitLine(self, width, room)
        local version = registryAnswer("GetGameVersion")
        local item, note = self.contextItem, self.contextNote
        if not self._splitName or (version ~= "retail" and version ~= "forever")
            or width == nil or room == nil
            or item == nil or not item._contextShown or (note ~= nil and note._contextShown)
            or itemNeed(self, false) > width then
            return nil
        end
        item._contextShown = false
        local drawn = self:LayoutContext(room) - gap
        item._contextShown = true
        if not self._contextFigures or drawn <= 0 then return nil end
        for element, x in pairs(self._lineAt or {}) do
            call(element, "ClearAllPoints")
            call(element, "SetPoint", "LEFT", self.row1, "LEFT", x, 0)
        end
        -- The line's slot spans both rows, so each part stands inside it.
        call(context, "ClearAllPoints")
        call(context, "SetPoint", "TOPLEFT", self.contextRow, "TOPLEFT", 0, 0)
        call(context, "SetPoint", "BOTTOMRIGHT", self.row1, "BOTTOMRIGHT", 0, 0)
        local whole = itemNeed(self, false)
        fitName(self, item, whole, whole)
        call(item, "ClearAllPoints")
        call(item, "SetPoint", "LEFT", self.contextRow, "LEFT", 0, 0)
        item:SetCellWidth(whole)
        call(item, "Show")
        item._contextKept = true
        self._lineSplit = true
        return drawn
    end

    -- A NAME THAT DOES NOT STAND WHOLE BESIDE ITS FIGURES TAKES ITS OWN ROW (opts.splitName, on
    -- Retail and WoW Forever, in the hugging form outside a fixed pane and the snug form): the
    -- first layout of a line carrying its figures decides, and the line keeps that answer while
    -- it stands (SetContext keys it by its item and name), so no later state moves the name.
    -- Answers whether this layout holds or decides that row, and the figures' own width where
    -- the line holds it.
    local function nameRowFor(self, width)
        local item, unit, total = self.contextItem, self.contextUnit, self.contextTotal
        local version = registryAnswer("GetGameVersion")
        if not self._splitName or self._nameRow == nil or width == nil or not self._hug
            or self._fixed or self._snug or (version ~= "retail" and version ~= "forever")
            or item == nil or not item._contextShown or not contextLive(self)
            or (self._primary == nil and self._secondary == nil and #self._tertiaries == 0)
            or not ((unit ~= nil and unit._contextShown) or (total ~= nil and total._contextShown)) then
            return false, nil
        end
        if self._nameRow.split ~= true then return true, nil end
        item._contextShown = false
        local drawn = self:LayoutContext(nil) - gap
        item._contextShown = true
        return true, drawn > 0 and drawn or nil
    end

    local function layLine(self, width, slotWidth)
        self:LayoutContext(width)
        if width == nil or slotWidth == nil or slotWidth <= width
            or self._contextCut == nil or figured(self) then
            return
        end
        self:LayoutContext(slotWidth)
        if figured(self) then self:LayoutContext(width) end
    end

    -- Place the slots and the state line for the bar's width: primary at the right edge,
    -- then secondary, try press and tertiaries leftward (or on row 2 when row 1 would
    -- leave the context less than it needs), the context in what remains. The
    -- TextBlocks are told their widths, so they cut at the bar's edge.
    function frame:Layout()
        -- Held through a host's paint (HoldLayout): every setter's pass collapses into
        -- the one ReleaseLayout runs.
        if (self._layoutHold or 0) > 0 then
            self._layoutOwed = true
            return true
        end
        local width = self._w
        local panel = self.diffPanel
        if panel ~= nil then
            panel:LayoutColumns(width)
            -- A words row stacked or let back to one line at this width moves the
            -- difference's height; the reheight at the end of this pass carries it.
            if self._diffHeight > 0 and panel:BarHeight() ~= self._diffHeight then
                self._diffHeight = panel:BarHeight()
                call(panel, "SetHeight", self._diffHeight)
            end
        end
        -- THE CONTEXT LINE'S OWN ROW (the hugging form, outside a fixed pane and the snug
        -- form): where the line beside the presses is cut and a row of its own holds it
        -- whole, it takes the row over the presses, and they are laid out again with the
        -- press row to themselves. One more pass at most. A mount that asks for the row
        -- (SetContextRow) has it at once while a press stands, whatever the line would fit;
        -- with none, the line keeps the press row and no empty row stands under it.
        local up = self._contextRowAsked == true and self._hug and not self._fixed
            and not self._snug and width ~= nil and contextLive(self)
            and (self._primary ~= nil or self._secondary ~= nil or #self._tertiaries > 0)
        local presses, leftmost, downWidth, tryDown, tryWidth
        -- The figures' width while the line is split across two rows (splitNeed), else nil.
        local split = nil
        -- A line holding its name's own row (nameRowFor) is split from the first pass.
        local deciding, held = nameRowFor(self, width)
        if held ~= nil then split, up = held, true end
        self._lineSplit = nil
        for pass = 1, 2 do
            -- The secondary at its caption's width within its ceiling, from its declared
            -- width (read before the bar anchored it); it stands against the primary's
            -- slot and gives way so row 1 never runs off the bar's left edge.
            local secondaryWidth = 0
            if self._secondary ~= nil then
                secondaryWidth = fitWidth(self._secondary, self._secondaryNatural,
                    UI.ACTION_BAR_SECONDARY_MAX)
            end
            local primaryWidth = measurePrimary(self, width)
            local guided = guidedPrimary(self)
            local try = mechanismRow(self)
            local tryNeed = 0
            if try ~= nil then tryNeed = measureMechanism(try) end
            tryWidth = math.min(tryNeed, UI.ACTION_BAR_TERTIARY_MAX)
            -- The try press in the primary's slot (opts.tryAtPrimary), at the slot's own
            -- width: the surface names the try's words in the slot's family.
            local tryEdge = guided and self._tryAtPrimary and tryWidth > 0
            if tryEdge then
                tryWidth = measurePrimary(self, width, true)
                primaryWidth = tryWidth
            end
            -- Beside a primary's place held empty (HoldPrimaryPlace), a secondary that
            -- confirms nothing (SetSecondary's `mayDrop`) whose whole caption that place
            -- leaves too little room takes row 2 at its whole width, so it is neither cut
            -- nor moved into the held place.
            local secondaryDown = false
            if secondaryWidth > 0 and width ~= nil then
                local room = width - primaryWidth - (primaryWidth > 0 and gap or 0)
                local whole = (self._holdPrimary and self._primary == nil and self._secondaryDrops)
                    and fitWidth(self._secondary, self._secondaryNatural, UI.ACTION_BAR_PRESS_MAX)
                    or nil
                if whole ~= nil and whole > room then
                    secondaryDown = true
                    secondaryWidth = math.min(whole, width)
                elseif secondaryWidth > room then
                    secondaryWidth = math.max(0, room)
                end
            end
            if self.diffPanel ~= nil then
                self.diffPanel:AlignReview((not guided and primaryWidth > 0) and primaryWidth or nil)
            end
            -- Each word held inside its press, whatever width it was given (the try press's
            -- once its row is decided, below).
            if primaryWidth > 0 and self._primary ~= nil then
                boundCaption(barPressOf(self._primary), primaryWidth)
            end
            if self._secondary ~= nil then boundCaption(self._secondary, secondaryWidth) end
            local tertiaryWidth = placeTertiaries(self)

            -- Primary at the right edge. A GUIDED primary presses nothing, so its slot goes
            -- left of the secondary at its try press's width, and stays SHOWN at one pixel
            -- while the row offers no press (a hidden slot would hide the row).
            local at = (guided and not tryEdge) and "beside" or "edge"
            presses, leftmost = 0, nil
            if at == "edge" then
                if self._primaryAt ~= "edge" then
                    call(slots.primary, "ClearAllPoints")
                    call(slots.primary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                    self._primaryAt = "edge"
                end
                call(slots.primary, "SetWidth", primaryWidth > 0 and primaryWidth or 1)
                call(slots.primary, primaryWidth > 0 and "Show" or "Hide")
                if primaryWidth > 0 then presses, leftmost = primaryWidth, slots.primary end
            end

            -- Secondary, to the primary's left, or at the head of row 2.
            call(slots.secondary, "ClearAllPoints")
            if secondaryDown then
                call(slots.secondary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", 0, 0)
            elseif leftmost ~= nil then
                call(slots.secondary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
            else
                call(slots.secondary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
            end
            call(slots.secondary, "SetWidth", secondaryWidth > 0 and secondaryWidth or 1)
            call(slots.secondary, secondaryWidth > 0 and "Show" or "Hide")
            if secondaryWidth > 0 and not secondaryDown then
                presses = presses + (leftmost and gap or 0) + secondaryWidth
                leftmost = slots.secondary
            end

            -- A guided primary's slot, left of the secondary at its try press's width, or,
            -- where row 1 would leave the context less than its minimum, at the head of the
            -- quiet presses on row 2. Row 2 is bounded by the bar's width too: there the try
            -- press takes its whole caption where the row has room, else what the
            -- tertiaries leave (cut, down to UI.ACTION_BAR_TRY_MIN), else it stays on row 1.
            -- Only a line that carries the task's numbers reserves room: with no live
            -- context the presses keep row 1 for as long as they fit it.
            local reserve = (contextLive(self) and not up) and (contextMinimum(self) + gutter) or 0
            if split ~= nil then reserve = split + gutter end
            tryDown = false
            if at == "beside" and tryWidth > 0 and width ~= nil then
                local after = presses + (leftmost and gap or 0) + tryWidth
                if (width - after) < reserve then
                    local downRoom = width
                        - (tertiaryWidth > 0 and (tertiaryWidth + gap) or 0)
                    local downWant = math.min(tryNeed, UI.ACTION_BAR_PRESS_MAX)
                    if downRoom >= downWant then
                        tryDown = true
                        tryWidth = downWant
                    elseif downRoom >= UI.ACTION_BAR_TRY_MIN then
                        tryDown = true
                        tryWidth = downRoom
                    else
                        local rowRoom = width - presses - (leftmost and gap or 0)
                            - gutter - ACTION_BAR_ITEM_MIN
                        if tryWidth > rowRoom then
                            tryWidth = math.max(rowRoom, UI.ACTION_BAR_TRY_MIN)
                        end
                    end
                end
            end
            if try ~= nil then boundCaption(try.press, tryWidth) end
            self._tryRow = (at == "beside" and tryWidth > 0) and (tryDown and 2 or 1) or nil
            if tryEdge then self._tryRow = 1 end
            if at == "beside" then
                self._primaryAt = "beside"
                call(slots.primary, "ClearAllPoints")
                call(slots.primary, "SetWidth", tryWidth > 0 and tryWidth or 1)
                call(slots.primary, "Show")
                if tryDown then
                    call(slots.primary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", 0, 0)
                else
                    if leftmost ~= nil then
                        call(slots.primary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
                    else
                        call(slots.primary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                    end
                    if tryWidth > 0 then
                        presses = presses + (leftmost and gap or 0) + tryWidth
                        leftmost = slots.primary
                    end
                end
            end

            -- Tertiaries on row 1, unless that starves the context line (or the try press
            -- already went down to row 2, which they follow).
            local withTertiaries = presses + (tertiaryWidth > 0
                and ((leftmost and gap or 0) + tertiaryWidth) or 0)
            local onRow1 = not tryDown and not secondaryDown and (width == nil or tertiaryWidth == 0
                or (width - withTertiaries) >= reserve)
            -- On row 2 the tertiaries take their whole captions up to the press maximum, as
            -- the try press does there, within what the presses before them leave: never
            -- past the bar. Retail and WoW Forever; the Classic manifests draw as before.
            local version = registryAnswer("GetGameVersion")
            if not onRow1 and tertiaryWidth > 0 and width ~= nil
                and (version == "retail" or version == "forever") then
                local before = (secondaryDown and (secondaryWidth + gap) or 0)
                    + (tryDown and (tryWidth + gap) or 0)
                tertiaryWidth = placeTertiaries(self, math.max(1, width - before), true)
            end
            downWidth = 0
            if secondaryDown then downWidth = secondaryWidth end
            if tryDown then downWidth = downWidth + (downWidth > 0 and gap or 0) + tryWidth end
            if not onRow1 and tertiaryWidth > 0 then
                downWidth = downWidth + (downWidth > 0 and gap or 0) + tertiaryWidth
            end
            self._tertiaryRow = tertiaryWidth > 0 and (onRow1 and 1 or 2) or nil
            call(slots.tertiary, "ClearAllPoints")
            call(slots.tertiary, "SetWidth", tertiaryWidth > 0 and tertiaryWidth or 1)
            if onRow1 then
                if leftmost ~= nil then
                    call(slots.tertiary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
                else
                    call(slots.tertiary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                end
                if tertiaryWidth > 0 then
                    presses = withTertiaries
                    leftmost = slots.tertiary
                end
            else
                local after = (secondaryDown and (secondaryWidth + gap) or 0)
                    + (tryDown and (tryWidth + gap) or 0)
                call(slots.tertiary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", after, 0)
            end
            call(slots.tertiary, tertiaryWidth > 0 and "Show" or "Hide")

            -- The context takes row 1 up to the leftmost press, and the line inside it stops
            -- the whole gutter short of that press.
            call(context, "ClearAllPoints")
            local contextWidth, slotWidth = nil, nil
            if up then
                call(context, "SetPoint", "TOPLEFT", self.contextRow, "TOPLEFT", 0, 0)
                call(context, "SetPoint", "TOPRIGHT", self.contextRow, "TOPRIGHT", 0, 0)
                contextWidth = width
            else
                call(context, "SetPoint", "TOPLEFT", self.row1, "TOPLEFT", 0, 0)
                if leftmost ~= nil then
                    call(context, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
                else
                    call(context, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                end
                if width ~= nil then
                    contextWidth = width - presses - (leftmost and gutter or 0)
                    if contextWidth < 0 then contextWidth = 0 end
                    if leftmost ~= nil then slotWidth = width - presses - gap end
                end
            end
            if split ~= nil and width - presses - gutter >= split
                and splitLine(self, width, width - presses - gutter) ~= nil then
                break
            end
            -- A held row whose figures the press row cannot hold is given up for this line.
            if held ~= nil then
                self._nameRow.split = false
                return self:Layout()
            end
            split = nil
            self._lineSplit = nil
            layLine(self, contextWidth, slotWidth)
            -- On the row the host asked for, a line cut there splits where its figures stand
            -- whole beside the presses as they are; the bar is no taller for it.
            if up and pass == 1 and width ~= nil and presses > 0 and not self._contextWhole
                and contextLive(self)
                and not (self._figureRow and self._contextFigures) then
                if splitLine(self, width, width - presses - gutter) == nil then
                    layLine(self, contextWidth, slotWidth)
                end
                break
            end
            if pass == 2 or up or not self._hug or self._fixed or self._snug or width == nil
                or presses == 0 or self._contextWhole or not (contextLive(self) or self._noteRow) then
                break
            end
            self:LayoutContext(width)
            -- A sentence alone takes the row even where that holds only more of it.
            if contextLive(self) and not (self._contextWhole or (self._figureRow and self._contextFigures)) then
                split = splitLine(self, width, width - presses - gutter)
                if split == nil then
                    layLine(self, contextWidth, slotWidth)
                    break
                end
            end
            up = true
        end
        -- The first layout of a line with its figures decides its name's row (nameRowFor).
        if deciding and self._nameRow.split == nil then
            local item = self.contextItem
            if self._lineSplit then
                self._nameRow.split = true
            elseif item._contextKept and self._contextCut == nil then
                self._nameRow.split = false
            else
                self._nameRow.split = true
                return self:Layout()
            end
        end
        self._contextUp = up

        -- Row 1 folded away (see `collapseEmptyRow`): nothing pressed, nothing of
        -- the task's shown, and a state line to show. The state zone is then the whole
        -- band.
        local folded = false
        if self._collapseEmpty and presses == 0 and not contextLive(self)
            and self._kind ~= "idle" and self._kind ~= "ready" then
            local note = self.contextNote
            folded = note == nil or note._contextShown ~= true
        end
        self._row1Folded = folded
        -- Row 2 is there only while quiet presses stand on it.
        local down = downWidth > 0
        if self._pressesDown ~= down then
            self._pressesDown = down
            call(self.row2, down and "Show" or "Hide")
        end
        -- The whole bar, folded away while it holds nothing at all.
        refold(self)

        -- The state line: the mark, the title, the sentence. A COMPACT BAR'S STATE SHARES
        -- ROW 2 with the quiet presses moved down to it, after them, where its mark and
        -- title fit there; else, and in a roomy bar, it has a row of its own.
        local badgeWidth = self.badge and (16 + themeSpace("xs", 2)) or 0
        local stateLeft = 0
        if down and self._outer ~= nil and self._outer < UI.ACTION_BAR_ROOMY
            and (self._hug or not self._stateOnTop) then
            stateLeft = downWidth + gap
            if width ~= nil and self.title ~= nil
                and self._kind ~= "idle" and self._kind ~= "ready" then
                local need = stateLeft + badgeWidth + UI.TextWidth(self.title, 0)
                    + ((self._sepShown and self.titleSep) and UI.TextWidth(self.titleSep, 0) or 0)
                if need > width then stateLeft = 0 end
            end
        end
        self:PlaceState(stateLeft, badgeWidth)
        -- A sentence that cannot stay on its title's line beside the presses hangs under
        -- the title on a row of its own, where it has the bar's whole width.
        if stateLeft > 0 and self._sentenceShape == "under" then
            self:PlaceState(0, badgeWidth)
        end
        reheight(self)
        return true
    end

    -- The mark, the title and the sentence from `left` along the state row.
    function frame:PlaceState(left, badgeWidth)
        self._stateShares = left > 0
        if self.badge then
            call(self.badge, "ClearAllPoints")
            call(self.badge, "SetPoint", "LEFT", self.stateRow, "LEFT", left, 0)
        end
        if self.title then
            call(self.title, "ClearAllPoints")
            call(self.title, "SetPoint", "LEFT", self.stateRow, "LEFT", left + badgeWidth, 0)
        end
        if self.titleSep and self.title then
            call(self.titleSep, "ClearAllPoints")
            call(self.titleSep, "SetPoint", "LEFT", self.title, "RIGHT", 0, 0)
        end
        if self.sentence then self:LayoutSentence(self._w, left + badgeWidth, left) end
    end

    -- The sentence's anchors for a shape. Set BEFORE the sentence is measured in it:
    -- the block feeds its own width from its anchors whenever its size moves, so a
    -- block measured under the previous shape's anchors is re-fed that shape's width.
    -- `left` is where it starts: after the title, or under the title's own first letter.
    local function anchorSentence(self, shape, left, line)
        local sentence = self.sentence
        local row = self.stateRow
        call(sentence, "ClearAllPoints")
        if shape == "under" then
            -- Hung from the title's edge, its first line right under the title's.
            local titleLine = self.title and lineHeightOf(self.title, "body") or line
            local top = -(self._rowHeight + titleLine) / 2
            call(sentence, "SetPoint", "TOPLEFT", row, "TOPLEFT", left, top)
            call(sentence, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, top)
        elseif shape == "centred" then
            -- One line, centred on the state row exactly where the single line sat.
            call(sentence, "SetPoint", "LEFT", row, "LEFT", left, 0)
            call(sentence, "SetPoint", "RIGHT", row, "RIGHT", 0, 0)
        else
            -- Two lines beside the title: the first where a centred line would sit,
            -- the second below the state row in the zone's further room.
            local top = -(self._rowHeight - line) / 2
            call(sentence, "SetPoint", "TOPLEFT", row, "TOPLEFT", left, top)
            call(sentence, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, top)
        end
    end

    -- What `lines` of the sentence take of the state zone past its one row: beside the
    -- title, the lines after the first; hung under it, all of them from the title's foot
    -- and the padding a single line has in its row.
    function frame:SentenceRoom(lines, under)
        local sentence = self.sentence
        if sentence == nil or lines <= 0 then return 0 end
        local line = lineHeightOf(sentence.text, "small")
        if not under then return math.ceil((lines - 1) * line) end
        local titleLine = self.title and lineHeightOf(self.title, "body") or line
        local room = (titleLine - self._rowHeight) / 2 + lines * line
            + (self._rowHeight - line) / 2
        return math.max(0, math.ceil(room))
    end

    -- THE SENTENCE FOLDS INSIDE THE STATE ZONE, in two shapes:
    --   beside  the title on its row, folding to a second line under its own start, in a
    --           column at least UI.ACTION_BAR_BESIDE_MIN wide (or two fifths of the bar).
    --   under   the title, hung from the title's own left edge: wherever it stands whole
    --           on one line there and would fold beside the title (a fold beside leaves
    --           its last words alone on a line), and wherever two lines beside the title
    --           would still cut it; from the mark's edge where the title's would cut it
    --           too. Up to two lines; past that the sentence is cut with its whole self
    --           on the hover.
    -- The mark and the title stay centred on the state row. The zone takes the lines past
    -- its one through reheight, never more than UI.ACTION_BAR_SENTENCE_RESERVE.
    function frame:LayoutSentence(width, titleLeft, markLeft)
        local sentence = self.sentence
        local line = lineHeightOf(sentence.text, "small")
        local titleWidth = self.title and UI.TextWidth(self.title, 0) or 0
        local sepWidth = 0
        if self.titleSep then
            local sepShown = self._sepShown == true
            call(self.titleSep, sepShown and "Show" or "Hide")
            if sepShown then sepWidth = UI.TextWidth(self.titleSep, 0) end
        end
        local beside = titleLeft + titleWidth + sepWidth + gap
        local under = false
        anchorSentence(self, "beside", beside, line)
        if width ~= nil then
            local floor = UI.ACTION_BAR_BESIDE_MIN
            if width * 2 / 5 > floor then floor = width * 2 / 5 end
            local column = width - beside
            if column > 0 then sentence:SetTextWidth(column) end
            -- One line beside the title always stays; two lines stay only in a
            -- column at least the floor wide, and only where the sentence would fold
            -- under the title as well.
            local folds = math.floor(sentence:ContentHeight() / line + 0.5) > 1
            local cut = column <= 0 or sentence:IsTruncated() or (folds and column < floor)
            if cut or folds then
                anchorSentence(self, "under", titleLeft, line)
                sentence:SetTextWidth(math.max(1, width - titleLeft))
                under = cut or math.floor(sentence:ContentHeight() / line + 0.5) <= 1
                if not under then
                    anchorSentence(self, "beside", beside, line)
                    sentence:SetTextWidth(column)
                elseif markLeft ~= nil and markLeft < titleLeft and sentence:IsTruncated() then
                    -- Still cut there: from the mark's own edge it has the row's whole width.
                    anchorSentence(self, "under", markLeft, line)
                    sentence:SetTextWidth(math.max(1, width - markLeft))
                end
            end
        end
        local lines = 0
        local shownOk, shown = call(sentence, "IsShown")
        if not shownOk or shown then
            local h = sentence:ContentHeight()
            if h > 0 then lines = math.floor(h / line + 0.5) end
        end
        if not under and lines <= 1 then anchorSentence(self, "centred", beside, line) end
        local extra = self:SentenceRoom(lines, under)
        -- Never past the published reserve, which static budgets rely on.
        if extra > UI.ACTION_BAR_SENTENCE_RESERVE then
            extra = UI.ACTION_BAR_SENTENCE_RESERVE
        end
        self._sentenceShape = under and "under" or "beside"
        self._sentenceExtra = extra
        return extra
    end

    function frame:SentenceShape() return self._sentenceShape end

    -- A host that sets the presses, the context and the state in one paint lays the bar
    -- out once: Layout is owed while held and runs at the outermost release. Hold one
    -- bar around its own paint only: a host that sizes a pane from Height() mid-hold
    -- reads the height of the last layout.
    function frame:HoldLayout()
        self._layoutHold = (self._layoutHold or 0) + 1
    end

    function frame:ReleaseLayout()
        local held = (self._layoutHold or 0) - 1
        if held < 0 then held = 0 end
        self._layoutHold = held
        if held > 0 or not self._layoutOwed then return false end
        self._layoutOwed = nil
        return self:Layout()
    end

    -- THE KEPT LINE, for a hugging bar whose states come and go while its press is worked:
    -- the state zone keeps its one row whenever the bar holds a row, said or not, so a
    -- one-line state that comes or goes moves nothing (the reserved form's rule, over the
    -- presses). `snug` keeps that row in the snug form too (SetSnug). The host asked, so it is
    -- not told the height.
    function frame:SetKeepLine(on, snug)
        on = on == true
        snug = on and snug == true
        if self._keepLine == on and self._keepLineSnug == snug then return false end
        self._keepLine, self._keepLineSnug = on, snug
        local telling = self._tellingHost
        self._tellingHost = true
        reheight(self)
        self._tellingHost = telling
        return true
    end

    function frame:KeepsLine() return self._keepLine == true end

    -- Put the state zone above the presses (`on`) or back under them, for a host that
    -- reads the state first and keeps its presses at the bar's foot.
    function frame:SetStateOnTop(on)
        on = on == true
        if self._stateOnTop == on then return false end
        self._stateOnTop = on
        -- The hugging form stands its state over its presses already.
        if self._hug then return false end
        self:Layout()
        return true
    end

    -- THE SNUG FORM, for a pane of fixed height too short for the bar: no room over the
    -- first row or between the rows, and the difference's ledger as tall as its rows.
    -- Every press, figure and word stays. The host asked, so it is not told the height.
    function frame:SetSnug(on)
        on = on == true
        if self._snug == on then return false end
        self._snug = on
        local panel = self.diffPanel
        if panel ~= nil and panel:SetSnug(on) and self._diffHeight > 0 then
            self._diffHeight = panel:BarHeight()
            call(panel, "SetHeight", self._diffHeight)
        end
        local telling = self._tellingHost
        self._tellingHost = true
        -- The hugging form's context line comes off its own row with the room.
        if self._hug then self:Layout() end
        reheight(self)
        self._tellingHost = telling
        return true
    end

    -- A PANE OF FIXED HEIGHT (the legacy house's tab) holds the bar at its least in the
    -- hugging form: no foot under the press row, whose foot is the pane's own edge, and
    -- the context line beside its presses. Said by the mount, never by a state, since the
    -- foot is where the press row stands. The host asked, so it is not told the height.
    function frame:SetFixed(on)
        on = on == true
        if self._fixed == on then return false end
        self._fixed = on
        local telling = self._tellingHost
        self._tellingHost = true
        self:Layout()
        reheight(self)
        self._tellingHost = telling
        return true
    end

    -- Whether the try press takes the primary's slot (opts.tryAtPrimary), said by the mount
    -- where one mount has the room for it and another does not. The host asked, so it is not
    -- told the height. Answers whether it moved.
    function frame:SetTryAtPrimary(on)
        on = on == true
        if self._tryAtPrimary == on then return false end
        self._tryAtPrimary = on
        local telling = self._tellingHost
        self._tellingHost = true
        self:Layout()
        reheight(self)
        self._tellingHost = telling
        return true
    end

    -- THE LINE ON A ROW OF ITS OWN, asked by the mount and never by a state: in the hugging
    -- form outside a fixed pane, a bar holding its line stands it over the press row in
    -- every state, so no state draws it beside the presses because a short line fits there.
    -- `set` names every press the host stands on the bar in any state: `secondaries`, and
    -- `tertiaries` as the presses that share each tertiary place. The row is taken only where
    -- the primary's slot, the widest secondary and the widest of each tertiary place stand
    -- on one press row together at the bar's width; nil gives it up. Answers whether taken.
    -- The slot is the family's (SetPrimaryFamily) inside measurePrimary's floor and ceiling,
    -- whichever press stands now, or none: no state moves the answer. Where a `set` is named and
    -- does not stand on one row, the row its quiet presses take over the press row is kept in
    -- every state instead, while none stands on it, so the bar is no taller either way.
    function frame:SetContextRow(set)
        local width, on = self._w, false
        if type(set) == "table" and type(width) == "number" and width > 0 then
            local floor, ceiling = slotBounds(self, width, nil)
            local need = self._slotMembers ~= nil and familySlotNeed(self) or 0
            need = math.min(math.max(need, floor), ceiling)
            local widest = 0
            for _, button in ipairs(set.secondaries or {}) do
                if type(button) == "table" then
                    local w = fitWidth(button, ownWidth(button), UI.ACTION_BAR_SECONDARY_MAX)
                    if w > widest then widest = w end
                end
            end
            if widest > 0 then need = need + gap + widest end
            for _, place in ipairs(set.tertiaries or {}) do
                local most = 0
                for _, button in ipairs(place) do
                    if type(button) == "table" then
                        local w = fitWidth(button, ownWidth(button) or 100,
                            UI.ACTION_BAR_TERTIARY_MAX)
                        if w > most then most = w end
                    end
                end
                if most > 0 then need = need + gap + most end
            end
            on = need <= width
        end
        local quiet = type(set) == "table" and type(width) == "number" and width > 0 and not on
        if (self._contextRowAsked == true) == on and (self._quietKept == true) == quiet then
            return on
        end
        self._contextRowAsked = on
        self._quietKept = quiet
        self._tallSeen = nil
        local telling = self._tellingHost
        self._tellingHost = true
        self:Layout()
        reheight(self)
        self._tellingHost = telling
        return on
    end

    -- THE HOST TAKES THE BAR'S HEIGHT: `fn(bar, height)` hears every change of it after
    -- this call, in the frame of the change (never deferred, never from inside its own
    -- answer), and the bar stands in the HUGGING FORM from here on: as tall as what it
    -- shows, its press row at its foot, everything else stacked over it (measureHug). The
    -- host keeps the bar's bottom edge where it is and lays what stands above to the bar's
    -- top, so the primary press is at one place on screen in every state. A bar whose host
    -- never calls this keeps the reserved state zone under its presses, since that host
    -- budgeted the bar's most height once and hears nothing.
    function frame:OnHeight(fn)
        if type(fn) ~= "function" then return false end
        self._onHeight = fn
        if not self._hug then
            self._hug = true
            local telling = self._tellingHost
            self._tellingHost = true
            self:Layout()
            reheight(self)
            self._tellingHost = telling
        end
        return true
    end

    -- The primary press. A guided row renders in BAR MODE (its instruction on the state
    -- line under "Your move", laid out beside the secondary). The bar ATTACHES itself,
    -- so the press's states render here, and a replaced press is detached: the bar
    -- speaks for its current primary only.
    function frame:SetPrimary(button)
        local previous = self._primary
        if previous ~= nil and previous ~= button then
            if type(previous.ActionBar) == "function" and previous:ActionBar() == self then
                previous:AttachActionBar(nil)
            end
            if type(previous.SetBarMode) == "function" then previous:SetBarMode(false) end
            if movable(previous) then call(previous, "Hide") end
        end
        self._primary = type(button) == "table" and button or nil
        if self._slotMembers == nil and previous ~= button then self._slotNeed = nil end
        if self._primary == nil then
            self._primaryNatural = nil
            return self:Layout()
        end
        if type(button.SetBarMode) == "function" then button:SetBarMode(true, self) end
        local natural = mount(button, slots.primary)
        if natural ~= nil or previous ~= button then self._primaryNatural = natural end
        if type(button.AttachActionBar) == "function" then button:AttachActionBar(self) end
        return self:Layout()
    end

    -- THE PRIMARY'S FAMILY: every caption this bar's surface can put on its primary, as
    -- the presses it mounts there, the confirm caption ids of presses it builds later, and
    -- resolvers for its own words (a count at the widest it shows). Measured here and
    -- again when the fonts move; the slot is the widest of them (measurePrimary). nil
    -- declares none.
    function frame:SetPrimaryFamily(members)
        self._slotMembers = type(members) == "table" and members or nil
        self._slotNeed = nil
        return self:Layout()
    end
    -- Whether the primary's slot keeps its place and width with no press in it: a press
    -- offered beside it then never stands where the primary does.
    function frame:HoldPrimaryPlace(on)
        on = on == true or nil
        if self._holdPrimary == on then return false end
        self._holdPrimary = on
        return self:Layout()
    end

    -- The width the primary's slot stands at now, for a press beside the bar.
    function frame:PrimarySlotWidth()
        return measurePrimary(self, self._w)
    end

    -- The secondary's OWN width is read before it is anchored across its slot
    -- (`mount`, item 9a), and kept: a press still anchored from an earlier mount
    -- would otherwise answer the slot's width, 1 px after SetSecondary(nil).
    -- `how.mayDrop`: the press confirms nothing, so it may take row 2 beside a held
    -- primary place; a press a player confirms with keeps row 1 in every state.
    function frame:SetSecondary(button, how)
        local previous = self._secondary
        if previous ~= nil and previous ~= button and movable(previous) then
            call(previous, "Hide")
        end
        self._secondary = type(button) == "table" and button or nil
        self._secondaryDrops = self._secondary ~= nil and type(how) == "table"
            and how.mayDrop == true
        if self._secondary == nil then
            self._secondaryNatural = nil
        else
            local natural = mount(self._secondary, slots.secondary)
            if natural ~= nil or previous ~= button then self._secondaryNatural = natural end
        end
        return self:Layout()
    end

    -- Each tertiary at its caption's width (item 9e), from the width it declared; the
    -- bar places them (Layout), so the width it is given is the width it answers.
    function frame:SetTertiary(buttons)
        for i = 1, #self._tertiaries do
            if movable(self._tertiaries[i]) then call(self._tertiaries[i], "Hide") end
        end
        self._tertiaries = {}
        self._tertiaryWidths = {}
        self._tertiaryWhole = {}
        if type(buttons) == "table" then
            for i = 1, #buttons do
                local button = buttons[i]
                if type(button) == "table" then
                    local index = #self._tertiaries + 1
                    self._tertiaries[index] = button
                    -- Anchors off first, for the reason `mount` gives.
                    if movable(button) then call(button, "ClearAllPoints") end
                    self._tertiaryWidths[index] = fitWidth(button, ownWidth(button) or 100,
                        UI.ACTION_BAR_TERTIARY_MAX)
                    self._tertiaryWhole[index] = fitWidth(button, ownWidth(button) or 100,
                        UI.ACTION_BAR_PRESS_MAX)
                end
            end
        end
        return self:Layout()
    end
    frame._tertiaryWidths = {}
    frame._tertiaryWhole = {}

    -- The context: `{ item, qtyResolver, unit, total, noteResolver, noteShort, noteRow }`, every field
    -- optional. Numbers only the current task carries; this bar reads no price. `noteShort` answers
    -- shorter words for the note, or none (LayoutContext). `noteRow`: a note alone that the presses
    -- would cut takes the row over them, as a line with a figure does; without it, it stays (Layout).
    function frame:SetContext(ctx)
        ctx = type(ctx) == "table" and ctx or {}
        -- Another item, or another version of it, is a line of its own (nameRowFor); a context
        -- taken down and put back on the same line keeps its answer.
        if ctx.item ~= nil then
            local key = table.concat({ tostring(ctx.item), tostring(ctx.itemName),
                tostring(ctx.itemTail) }, "\1")
            if self._nameRow == nil or self._nameRow.key ~= key then self._nameRow = { key = key } end
        end
        if self.contextItem then
            -- The cell holds the client's whole name again before it is asked for it.
            wholeName(self)
            self.contextItem._contextShown = ctx.item ~= nil
            -- Whether the client has named the item: the cell answers that, and it is
            -- what lets the line measure the name rather than keep the old 180. A
            -- surface that names the exact item (a gear variant) hands its name, link
            -- and the tail that is never cut.
            if ctx.item ~= nil and type(ctx.itemName) == "string" and ctx.itemName ~= "" then
                self._contextItemNamed = self.contextItem:BindItem(ctx.item, ctx.itemName,
                    ctx.itemQuality, ctx.itemLink, ctx.itemTail) == true
            else
                self._contextItemNamed = ctx.item ~= nil
                    and self.contextItem:SetItem(ctx.item) == true
            end
            self._contextName = nil
            if self._contextItemNamed and self.contextItem._boundTail ~= nil then
                self._contextName = ctx.itemName
            elseif self._contextItemNamed then
                local ok, name = call(self.contextItem.text, "GetText")
                if ok and type(name) == "string" and name ~= "" then self._contextName = name end
            end
        end
        if self.contextQty then
            local shown = false
            local resolver = ctx.qtyResolver
            if type(resolver) == "function" then
                local ok, text = pcall(resolver)
                shown = ok and type(text) == "string" and text ~= ""
            end
            self.contextQty._contextShown = shown
            if shown then
                self.contextQty:SetResolver(function()
                    local ok, text = pcall(resolver)
                    if not ok then return nil end
                    return contextCount(text)
                end)
            end
        end
        if self.contextUnit then
            self.contextUnit._contextShown = ctx.unit ~= nil
            if ctx.unit ~= nil then self.contextUnit:SetCopper(ctx.unit) end
        end
        if self.contextTotal then
            self.contextTotal._contextShown = ctx.total ~= nil
            self._contextTotalCopper = ctx.total
            if ctx.total ~= nil then
                self.contextTotal._contextShort = nil
                self.contextTotal:SetCopper(ctx.total)
            end
        end
        if self.contextNote then
            local shown = type(ctx.noteResolver) == "function"
            self.contextNote._contextShown = shown
            self._noteCut, self._noteWords = nil, ctx.noteResolver
            self._noteShort = shown and type(ctx.noteShort) == "function" and ctx.noteShort or nil
            self._noteRow = shown and ctx.noteRow == true
            if shown then self.contextNote:SetResolver(ctx.noteResolver) end
            -- `ctx.noteTone` ("warn"): the clause in that state's hue while it stands. Without one
            -- the ink stays as it is, since a surface may give the note its own.
            local hue = shown and ctx.noteTone ~= nil and confirmKit.hue(ctx.noteTone) or nil
            if hue ~= nil then
                call(self.contextNote.text, "SetTextColor", hue.r, hue.g, hue.b, 1)
            elseif self._noteToned then
                paintText(self.contextNote.text, "text.mid")
            end
            self._noteToned = hue ~= nil
        end
        self:Layout()
        return true
    end

    function frame:ClearContext() return self:SetContext(nil) end

    -- The bar's height after what moves it outside a layout (`moved`: it did, whether or not the
    -- bar folds). Owed with the rest while a paint holds the bar (HoldLayout), so that its host is
    -- never told a height it only passes through.
    local function refit(self, moved)
        if (self._layoutHold or 0) > 0 then
            self._layoutOwed = true
        elseif refold(self) or moved then
            reheight(self)
        end
    end

    -- A run's progress: `done` of `total` as a thin strip along the state zone's rule,
    -- moved only by the surface observing each step, never by a clock. nil (or a
    -- non-progress pair) takes it down, as does the bar going idle, ready or done.
    function frame:SetProgress(done, total)
        local bar = self.progress
        if bar == nil then return false end
        local a, b = tonumber(done), tonumber(total)
        if a == nil or b == nil or b <= 0 then
            self._progressShown = false
            call(bar, "Hide")
            refit(self)
            return false
        end
        bar:SetProgress(a, b)
        self._progressShown = true
        call(bar, "Show")
        -- A strip on a bar folded away for holding nothing brings its rows back.
        refit(self)
        return true
    end

    function frame:Progress()
        local bar = self.progress
        if bar == nil or not self._progressShown then return nil end
        return bar._done, bar._total
    end

    -- The titled state line. `model.titleResolver` overrides the kind's title,
    -- `model.becauseResolver` (or `becauseKey`/`becauseFallback`) supplies the sentence
    -- (else the kind's own, ACTION_KIND_SENTENCE), and `model.tone` ("muted", "info",
    -- "warn" or "ok") overrides the state's register. The model is KEPT (`bar:Model()`,
    -- with `bar:State()`), so a host that stands a bar down can put it back exactly.
    --
    -- EACH STATE READS BY MATERIAL AND MARK, under the same words: the register lights
    -- the rule and the zone under it, a wait turns the spinner in the mark's place, and a
    -- done outcome wears the check, not the ready mark's plus. `model.failed = true` says
    -- a "disarmed" or "guided" line is about an action the game was handed and refused or
    -- failed: it wears danger, where a press that stood down before calling stays muted.
    function frame:SetState(kind, model)
        if kind ~= "idle" and kind ~= "ready" and ACTION_KIND_STATE[kind] == nil then
            return false
        end
        model = type(model) == "table" and model or nil
        self._kind = kind
        self._model = model
        local hidden = kind == "idle" or kind == "ready"
        if hidden or kind == "done" then self:SetProgress(nil) end
        if self.badge then call(self.badge, hidden and "Hide" or "Show") end
        if self.title then call(self.title, hidden and "Hide" or "Show") end
        if self.sentence then call(self.sentence, hidden and "Hide" or "Show") end
        local waiting = kind == "pending" and self.spinner ~= nil
        if self._waiting ~= waiting then
            self._waiting = waiting
            self.spinner:SetShown(waiting)
            -- The mark it stands in for steps out whole, its text fallback included.
            local badge = self.badge
            if badge ~= nil then
                if badge.glyphMark ~= nil then
                    call(badge.glyphMark, "SetAlpha", waiting and 0 or 1)
                end
                if badge.glyph ~= nil then call(badge.glyph, waiting and "Hide" or "Show") end
            end
        end
        if hidden then
            self._register = nil
            paintZone(self)
            -- THE WORDS GO WITH THE STATE (item 9d). A hidden region still carries its
            -- string, and every frame-walking fence reads the whole tree, shown or
            -- not: a bar gone idle after "Not confirmed" still said so to a walk. The
            -- resolvers go too, so no later refresh can draw them back.
            if self.title then
                self.title:SetResolver(nil)
                applyText(self.title, nil)
            end
            if self.titleSep then applyText(self.titleSep, nil) end
            self._sepShown = false
            if self.sentence then
                self.sentence:SetResolver(nil)
                self.sentence:Clear()
            end
            -- The lines a sentence took come back with it (item 9c).
            self:Layout()
            return true
        end
        do
            -- The kind's own register, unless the surface names one for a line it
            -- says in its own words (ctl.ACTION_TONES; an unknown tone is ignored).
            local tone = model and model.tone or nil
            if not ctl.ACTION_TONES[tone or ""] then tone = nil end
            local register = tone or ACTION_KIND_STATE[kind]
            if tone == nil and model ~= nil and model.failed == true
                and (kind == "disarmed" or kind == "guided") then
                register = "danger"
            end
            self._register = register
            if self.badge then
                -- `model.mark`: a surface's own mark for its word (UI.Badge's SetState).
                self.badge:SetState(register, nil, nil,
                    ((kind == "done" and register == "ok") and "done")
                        or (model and model.mark) or nil)
            end
            paintZone(self)
        end
        if self.title then
            local titleResolver = model and model.titleResolver or nil
            -- A review in a surface's own words is still titled by what changed.
            local panel = self.diffPanel
            local reason = kind == "review" and panel ~= nil and panel:Reason() or nil
            if titleResolver == nil and reason ~= nil then
                -- About the task the stopped press stands on, as the press's own review
                -- model is (confirmKit.reviewModel).
                local _, ctx = call(self._primary, "Context")
                local taskUid = type(ctx) == "table" and ctx.taskUid or nil
                titleResolver = function() return UI.DiffReasonTitle(reason, taskUid) end
            end
            self.title:SetResolver(titleResolver or ACTION_TITLES[kind])
        end
        if self.sentence then
            if model and type(model.becauseResolver) == "function" then
                self.sentence:SetResolver(model.becauseResolver)
            elseif model and model.becauseKey ~= nil then
                self.sentence:SetKey(model.becauseKey, model.becauseFallback)
            elseif kind == "guided" then
                -- The bar's own family's words where it has them (item 13).
                self.sentence:SetResolver(self._guidedSentence)
            elseif kind == "combat" and self._combatSentence ~= nil then
                self.sentence:SetResolver(self._combatSentence)
            elseif ACTION_KIND_SENTENCE[kind] ~= nil then
                self.sentence:SetResolver(ACTION_KIND_SENTENCE[kind])
            else
                self.sentence:Clear()
            end
            -- A guided bar presses nothing, so its instruction is the line to read and
            -- wears the title's colour; every other sentence explains its title.
            paintText(self.sentence.text, kind == "guided" and "text.hi" or "text.mid")
            local said = self.sentence:GetText()
            -- A title that is a sentence of its own ends on its own stop.
            local titled = self.title ~= nil and self.title:GetText() or nil
            self._sepShown = type(said) == "string" and said ~= ""
                and not (type(titled) == "string" and titled:find("[%.!?]$"))
        end
        if self.titleSep then applyText(self.titleSep, self._sepShown and ":" or nil) end
        self:Layout()
        return true
    end

    function frame:ShowDiff(diff)
        local panel = self.diffPanel
        if panel == nil or type(diff) ~= "table" then return false end
        panel:ShowDiff(diff)
        self._diffHeight = panel:BarHeight()
        call(panel, "SetHeight", self._diffHeight)
        refit(self, true)
        return true
    end

    function frame:ClearDiff()
        local panel = self.diffPanel
        if panel ~= nil then panel:Clear() end
        self._diffHeight = 0
        refit(self, true)
        return true
    end

    -- Re-lay the line when the fonts move. The measured money width is re-read, and
    -- the cache that holds it is told first: listeners hear a broadcast in no
    -- particular order.
    function frame:OnThemeChanged(kind)
        -- The zone's light is graded by hand, so a palette change repaints it here.
        if kind == nil or kind == "colour" then paintZone(self, true) end
        if kind ~= nil and kind ~= "scale" then return end
        moneyWidthListener:OnThemeChanged(kind)
        self._moneyWidth = UI.MoneyColumnWidth(self._tightMoney)
        self._reserveMoney = UI.MoneyColumnWidth(self._outer ~= nil
            and self._outer < UI.ACTION_BAR_NARROW)
        self._slotNeed = nil
        for handle in pairs(CONTEXT_WORDS) do
            if self[handle] ~= nil then self[handle]._spacedW, self[handle]._tightW = nil, nil end
        end
        -- A text size the player chose decides the name's row again (nameRowFor).
        if self._nameRow ~= nil then self._nameRow.split = nil end
        self:Layout()
    end
    -- The money form the bar's figures and its stop's ledger draw now, for figures beside
    -- the bar that spell money its way.
    function frame:MoneyTight() return self._tightMoney == true end
    -- The form the line itself asks for at the bar's width, whatever the pane holds it to.
    function frame:MoneyNeedsTight()
        if self._ownTight ~= nil then return self._ownTight end
        return self._tightMoney == true and self._moneyHold ~= true
    end
    -- Held compact by the pane the bar stands in (UI.PaneMoneyTight), or let go to its
    -- line's own need; answers whether the form it draws moved.
    function frame:HoldMoneyTight(hold)
        hold = hold == true
        if (self._moneyHold == true) == hold then return false end
        self._moneyHold = hold
        local was = self._tightMoney == true
        self:Layout()
        return (self._tightMoney == true) ~= was
    end
    -- The height of the bar's presses now, for a press beside the bar that stands level
    -- with them.
    function frame:PressHeight() return rowHeight end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- The width follows the frame: installed BEFORE the anchors, so the first layout
    -- reaches it.
    -- `_w` is the width INSIDE the band's padding: what the rows are laid out in. The
    -- padding follows the width the frame is given.
    call(frame, "SetScript", "OnSizeChanged", function(self, w)
        local outer = tonumber(w)
        if outer == nil or outer == self._outer then return end
        self._outer = outer
        -- So does a width the bar is given: the window resized, never a state it passes through.
        if self._nameRow ~= nil then self._nameRow.split = nil end
        local inset, _, row, over, between = confirmKit.barMetrics(outer)
        pad, lift, rowGap = inset, over, between
        if row ~= rowHeight then
            -- Every row and slot takes the new press height; a press mounted across its
            -- slot follows it.
            rowHeight, self._rowHeight = row, row
            for _, region in ipairs({ self.row1, self.row2, self.stateRow, self.contextRow,
                slots.primary, slots.secondary, slots.tertiary, slots.context }) do
                call(region, "SetHeight", row)
            end
            local panel = self.diffPanel
            if panel ~= nil and panel:SetPressHeight(row) and self._diffHeight > 0 then
                self._diffHeight = panel:BarHeight()
                call(panel, "SetHeight", self._diffHeight)
            end
        end
        self._reserveMoney = UI.MoneyColumnWidth(outer < UI.ACTION_BAR_NARROW)
        self._w = math.max(0, outer - 2 * pad)
        self:Layout()
    end)
    if type(opts.width) == "number" then
        frame._outer = opts.width
        frame._w = math.max(0, opts.width - 2 * pad)
        call(frame, "SetWidth", opts.width)
    end
    -- Built holding nothing, so its first height is the folded one: a host hears it
    -- take its rows when its first press or line arrives.
    refold(frame)
    reheight(frame)
    anchor(frame, opts.point)
    frame:SetState("idle")
    frame:Layout()
    return frame
end

-- ── The private state, which is what makes rule 1 mechanical ────────────────
--
-- `perform`, the stages and the guided instructions live HERE, keyed by the frame and
-- never on it: a field on the button is one any consumer can read, call or replace.
-- Weak keys, so a dropped button drops its wiring.
local confirmState = setmetatable({}, { __mode = "k" })

-- One armed button per task, across the window instance and the dock instance of
-- the same surface. Weak VALUES: a button that was collected releases its claim,
-- because a task no live button holds is a task the next one may take.
local armedByTask = setmetatable({}, { __mode = "v" })

-- The unknown latch: a task whose outcome the client never settled is review-only
-- until a fresh observation clears it. Bounded, like every table here fed by the
-- client.
local unknownLatch = {}
local unknownLatchCount = 0
local MAX_UNKNOWN_LATCH = 64

local function latchUnknown(taskUid)
    if taskUid == nil or unknownLatch[taskUid] then return end
    if unknownLatchCount >= MAX_UNKNOWN_LATCH then
        -- At the cap the whole set is dropped rather than one entry evicted: a
        -- half-remembered latch is worse than a stated forget, and a client that
        -- produced sixty-four unsettled outcomes has a bigger problem than this
        -- table.
        unknownLatch, unknownLatchCount = {}, 0
    end
    unknownLatch[taskUid] = true
    unknownLatchCount = unknownLatchCount + 1
end

-- The observation seam. A surface that has SEEN what happened to a task — a bag
-- that gained the stack, an auction that vanished from the owned list — clears the
-- latch, and the task can be armed for real again.
function UI.ClearUnknownLatch(taskUid)
    if taskUid == nil or not unknownLatch[taskUid] then return false end
    unknownLatch[taskUid] = nil
    unknownLatchCount = unknownLatchCount - 1
    return true
end

function UI.IsUnknownLatched(taskUid)
    return taskUid ~= nil and unknownLatch[taskUid] == true
end

-- ── Client reads the click path makes, each feature-detected and pcall'd ────

-- Combat. The client's own protection is the enforcement and this check only buys a
-- better message, so an unreadable InCombatLockdown FAILS OPEN.
local function inCombat()
    return BBB.ActionKit.inCombat("open")
end

-- Is one of Blizzard's own confirmations standing? READ-ONLY, each read pcall'd. Nothing
-- in this file clicks one or hides one. The client puts a dialog in the first free slot,
-- so an action's confirmation raised over another dialog stands in a later one; any
-- shown slot suspends the wait (a foreign dialog only delays the deadline). The client's
-- StaticPopup_Visible answers only a named dialog, and this file names none.
local POPUP_SLOTS = 4

local function blizzardConfirmVisible()
    for i = 1, POPUP_SLOTS do
        local popup = _G["StaticPopup" .. i]
        if type(popup) == "table" and type(popup.IsShown) == "function" then
            local ok, shown = pcall(popup.IsShown, popup)
            if ok and BBB.PlainValue(shown) then return true end
        end
    end
    local any = _G.StaticPopup_IsAnyDialogShown
    if type(any) == "function" then
        local ok, shown = pcall(any)
        if ok and BBB.PlainValue(shown) then return true end
    end
    return false
end

local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- Whether a settle begun at `at` still runs at `now`: the one arithmetic the click and the
-- drawing share, so a press drawn ready is never refused by a rounding of the same instant.
function confirmKit.settling(at, now)
    return at + UI.CONFIRM_SETTLE_SECONDS - now > 0
end

-- THE PRESS'S OWN DWELL (`st.heldAt`): a click that changed what the press shows without
-- acting (a stop drawn, a surface's review taking new numbers, a stale press's refresh)
-- holds the acting clicks after it for UI.CONFIRM_SETTLE_SECONDS, so the second click of
-- a double-click or a double-tapped key acts on no number the player has not seen. No
-- timer acts when it passes.
function confirmKit.dwell(st)
    st.heldAt = frameNow()
    if type(confirmKit.armSettleDraw) == "function" then confirmKit.armSettleDraw(st) end
end

function confirmKit.dwelling(st)
    local heldAt = st.heldAt
    if heldAt == nil then return false end
    local at = frameNow()
    return at ~= nil and confirmKit.settling(heldAt, at)
end

-- Whether a press's revalidate re-reads its whole input live, so no age of its context
-- proves anything more: the button's own `freshnessFromRevalidate`, or one context's
-- (an action over no reading at all, as a price the player typed).
function confirmKit.liveInputs(st, ctx)
    return st.freshnessFromRevalidate == true
        or (type(ctx) == "table" and ctx.freshnessFromRevalidate == true)
end

confirmKit.now = frameNow

-- A PRESS THE TRY PRESS BROUGHT BACK (`st.shown`): an arm inside
-- UI.CONFIRM_SETTLE_SECONDS of the try press moving its family up (`confirmKit.climbed`)
-- stands on the spot that click landed, and stands that long before a click acts,
-- whatever its surface notes. A repaint over the same task keeps the instant; another
-- task inside it starts it again.
function confirmKit.noteShown(st, ctx)
    local now = frameNow()
    if now == nil then
        st.shown = nil
        return
    end
    local settle = UI.CONFIRM_SETTLE_SECONDS
    local ident = confirmKit.refusalKey(ctx)
    local shown = st.shown
    local open = shown ~= nil and (now - shown.at) < settle
    if open and shown.ident == ident then return end
    local climbed = type(st.family) == "string" and confirmKit.climbed[st.family] or nil
    if open or (climbed ~= nil and (now - climbed) < settle) then
        st.shown = { at = now, ident = ident }
    else
        st.shown = nil
    end
end

function confirmKit.handedOn(st)
    local shown = st.shown
    if shown == nil then return false end
    local now = frameNow()
    return now ~= nil and confirmKit.settling(shown.at, now)
end

-- WHAT A PRESS ACTS ON STANDS BEFORE A CLICK ACTS (a press built with `opts.figuresOf`): every
-- arm holds every click until it has stood UI.CONFIRM_SETTLE_SECONDS, whatever armed it and
-- whatever the press rested in before (idle, an ended action, its stale or stopped form), save
-- two: the arm the player's own pick of the task made (`ctx.picked`) acts at once, and the same
-- figures armed again over the arm that stands keep the instant they first stood. `was` is the
-- phase the arm left.
function confirmKit.noteStood(st, was, ctx)
    local key = nil
    if type(st.figuresOf) == "function" then
        local ok, value = pcall(st.figuresOf, ctx)
        if ok and value ~= nil then key = tostring(value) end
    end
    if key == nil then
        st.stood = nil
        return
    end
    local stood = st.stood
    if ctx.picked == true then
        st.stood = { key = key, at = -math.huge }
        return
    end
    if was == "armed" and stood ~= nil and stood.key == key then return end
    st.stood = { key = key, at = frameNow() }
end

function confirmKit.standing(st)
    local stood = st.stood
    if stood == nil or st.phase ~= "armed" or stood.at == nil then return false end
    local now = frameNow()
    return now ~= nil and confirmKit.settling(stood.at, now)
end

-- Whether `family`'s try press moved it up inside the settle time. A surface's own presses
-- beside the primary ask: the row that click re-laid can stand one of them where it
-- landed, and the second click of a double-click acts on none.
function UI.ConfirmJustClimbed(family)
    local at, now = confirmKit.climbed[family], frameNow()
    return at ~= nil and now ~= nil and (now - at) < UI.CONFIRM_SETTLE_SECONDS
end

-- Is this family's kill switch off? Answers the reason id the press greys with, or
-- false. The website's switch for this addon release is read first, so the press names
-- it. D-H's registry is not on every build — it lands with the action adapters — so
-- BOTH shapes are read: a bare `false`, and a descriptor whose own `enabled()` answers
-- false. An ABSENT registry is not "off": a build without adapters has no action
-- surfaces to switch off.
local function adapterOff(family)
    if family ~= nil and type(BBB.ActionFamilyReleaseOff) == "function" then
        local ok, off = pcall(BBB.ActionFamilyReleaseOff, BBB, family)
        if ok and off == true then return "RELEASE_OFF" end
    end
    local adapters = BBB.ACTION_ADAPTERS
    if type(adapters) ~= "table" or family == nil then return false end
    local entry = adapters[family]
    if entry == false then return "ADAPTER_OFF" end
    if type(entry) ~= "table" or type(entry.enabled) ~= "function" then return false end
    local ok, value = pcall(entry.enabled)
    if not ok then return false end
    return value == false and "ADAPTER_OFF"
end

-- The newest protection refusal the shipped listener recorded, or nil, read through
-- Probe.lua's accessors: a second listener would be a second answer to "whose refusal".
-- Our own refusal of one of the press's `calls` first, from the record no other addon's
-- refusals can fill; the shared newest row only where that accessor is absent.
local function lastRefusal(since, calls)
    local own = BBB.OwnProtectionRefusal
    if type(own) == "function" then
        local ok, row = pcall(own, BBB, calls, since)
        if ok and type(row) == "table" then return row end
        if ok then return nil end
    end
    local fn = BBB.LastProtectionRefusal
    if type(fn) ~= "function" then return nil end
    local ok, row = pcall(fn, BBB, since)
    if not ok or type(row) ~= "table" then return nil end
    return row
end

-- Was that refusal OURS, and was it OUR family's call? Both halves, and the addon
-- name is the primary one: a refusal blamed on another addon inside the window
-- leaves the outcome `unknown`, never `refused_by_client`, because attributing it
-- to us would latch a working family into guided-manual on somebody else's mistake.
local function refusalIsOurs(row, calls)
    if type(row) ~= "table" or row.addon ~= ADDON_NAME then return false end
    if type(calls) ~= "table" then return false end
    -- The record keeps a call name cut to its token length, so each name is cut the same.
    local cut = BBB.ProtectionActionToken
    for i = 1, #calls do
        local name = calls[i]
        if type(cut) == "function" then
            local ok, held = pcall(cut, BBB, name)
            if ok and held ~= nil then name = held end
        end
        if name == row.action then return true end
    end
    return false
end

-- ── The surface's own bar and state view, written through rather than to ────
--
-- Every refusal, stop and Blizzard-confirm state lands on the SURFACE (its action
-- bar's state line, the state view it passed), never in the chat frame. `kind` is the
-- bar's vocabulary (ACTION_TITLES); the state view hears only the kinds a caller names
-- a `viewVariant` for, each under its own title.
local function renderState(st, kind, model, viewVariant)
    model = type(model) == "table" and model or nil
    local bar = st.actionBar
    if type(bar) == "table" and type(bar.SetState) == "function" then
        pcall(bar.SetState, bar, kind, model)
    end
    if viewVariant == nil then return true end
    local view = st.stateView
    if type(view) ~= "table" or type(view.Set) ~= "function" then return false end
    return (pcall(view.Set, view, viewVariant, {
        titleResolver = model and model.titleResolver or ACTION_TITLES[kind],
        becauseResolver = model and model.becauseResolver or ACTION_KIND_SENTENCE[kind],
        nextResolver = model and model.nextResolver or nil,
        indefinite = model and model.indefinite or nil,
    }))
end

-- Is the state view still showing the one wait this machinery leaves without a
-- deadline? Only an INDEFINITE loading view qualifies, and only this file sets one,
-- so a view the surface has re-rendered since is never taken down by us.
local function viewWaiting(st)
    local view = st.stateView
    if type(view) ~= "table" or type(view.IsIndefinite) ~= "function"
        or type(view.Variant) ~= "function" then
        return false
    end
    local ok, variant = pcall(view.Variant, view)
    if not ok or variant ~= "loading" then return false end
    local fine, indefinite = pcall(view.IsIndefinite, view)
    return fine and indefinite == true
end

-- The difference, drawn where the player will read it: the attached bar's mounted
-- panel (the bar grows and its stack reflows), else the surface's own panel. A bar's
-- OWN panel handed as `diffPanel` is routed through the bar too, so it never covers
-- rows the bar did not grow for.
local function diffBar(st)
    local bar = st.actionBar
    if type(bar) == "table" then return bar end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel._ownerBar) == "table" then
        return panel._ownerBar
    end
    return nil
end

local function showDiff(st, diff)
    local bar = diffBar(st)
    if bar ~= nil and type(bar.ShowDiff) == "function" then
        return (pcall(bar.ShowDiff, bar, diff))
    end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel.ShowDiff) == "function" then
        return (pcall(panel.ShowDiff, panel, diff))
    end
    return false
end

local function clearDiff(st)
    local bar = diffBar(st)
    if bar ~= nil and type(bar.ClearDiff) == "function" then
        pcall(bar.ClearDiff, bar)
    end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel.Clear) == "function" then
        pcall(panel.Clear, panel)
    end
end

local function emitOutcome(st, ctx, result, code, refusedBy)
    if type(st.outcome) ~= "function" then return false end
    return (pcall(st.outcome, ctx, result, code, refusedBy))
end

-- One registry sentence resolver, asked by name. Answers nil on a build whose
-- Actions.lua never loaded and on any raise, because a surface that cannot resolve
-- a sentence renders the state it already had.
local function registryWords(method, code)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, BBB, code)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return text
end

-- Is this code in the registry's closed arm-refusal set? `BBB:ActionArmRefusalText`
-- answers a GENERIC sentence for anything else, which would be wrong advice for
-- `refused_by_client` and a surface's own codes. No registry declares no set.
local function isArmRefusal(code)
    local set = BBB.ACTION_ARM_REFUSALS
    if type(set) ~= "table" then return false end
    for index = 1, #set do
        if set[index] == code then return true end
    end
    return false
end

-- The player-facing sentence for a refusal code, or nil, resolved HERE at call time
-- (Locales\enUS.lua loads after this file). The surface's own words first
-- (`opts.failureSentence`, for the codes its lane refuses with), then the arm vocabulary
-- (what `BBB:ArmAction`/`BBB:CommitAction` answered says what the player can DO), then
-- `ActionReasonText`, for the codes surfaces pass from that set.
local function failureSentence(code, st)
    if type(code) ~= "string" then return nil end
    local own = st and st.failureSentence or nil
    if type(own) == "function" then
        local ok, words = pcall(own, code)
        if ok and type(words) == "string" and words ~= "" then return words end
    end
    if isArmRefusal(code) then
        local words = registryWords("ActionArmRefusalText", code)
        if words ~= nil then return words end
    end
    return registryWords("ActionReasonText", code)
end

local function releaseTask(st)
    local uid = st.taskUid
    if uid == nil then return end
    if armedByTask[uid] == st.button then armedByTask[uid] = nil end
    st.taskUid = nil
end

-- Every timer this file arms carries the generation it was armed in and returns at
-- once when the button has moved on: a deadline that could settle the NEXT task is the
-- same defect as a timer that could perform one.
local function bumpGeneration(st)
    st.generation = (st.generation or 0) + 1
    return st.generation
end

-- Both write through `writeCaption`, not the button's own Refresh: the word comes from
-- the confirm STATE, not the build opts. A new caption is a new width, so the bar this
-- press is the primary of lays itself out again.
local function relayoutBar(button)
    local st = confirmState[button]
    local bar = st and st.actionBar or nil
    if type(bar) ~= "table" or type(bar.Layout) ~= "function" then return end
    if type(bar.Primary) == "function" and bar:Primary() ~= button then return end
    pcall(bar.Layout, bar)
end

local function setCaption(button, id)
    local text = UI.ConfirmCaption(id)
    if text == nil then return false end
    local placed = writeCaption(button, text)
    relayoutBar(button)
    return placed
end

local function restoreCaption(button, st)
    if st.captionId ~= nil then return setCaption(button, st.captionId) end
    if type(st.captionWords) == "function" then
        local ok, text = pcall(st.captionWords)
        if ok and type(text) == "string" and text ~= "" then
            local placed = writeCaption(button, text)
            relayoutBar(button)
            return placed
        end
    end
    if st.key ~= nil then
        local placed = writeCaption(button, label(st.key, st.fallback))
        relayoutBar(button)
        return placed
    end
    return false
end

-- The words the press commits under as the player read them on it ("Buy next"), from
-- the caption it was built with, or nil where it was built with none. A completing
-- stage's caption is the stage's, not the action's.
function confirmKit.ownCaptionText(st)
    if st.baseCaptionId ~= nil then return UI.ConfirmCaption(st.baseCaptionId) end
    if type(st.captionWords) == "function" then
        local ok, text = pcall(st.captionWords)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if st.key ~= nil then return label(st.key, st.fallback) end
    return nil
end


-- A PRESS HELD GREYED BY ITS OWN STATE: a stop a second press cannot clear, or an
-- outcome nobody observed. The hover says why, and the hold is re-applied wherever
-- the press would otherwise come back on its own (the end of a fight); a new task, a
-- Disarm or an observation lets it go.
function confirmKit.holdPress(button, st, key, text)
    st.hold = { key = key, text = text }
    if type(button.SetReason) == "function" then button:SetReason(key, text) end
end

-- STOPS A SECOND PRESS CANNOT CLEAR: its next click could only stop on the same
-- difference, so the press greys with the reason on its hover and the state line
-- names the way out. A short purse is NOT one (the gold can come back for the same
-- task), so its press stays offered: a second press re-checks, harmlessly.
confirmKit.REVIEW_DEAD_ENDS = {
    cap_exceeded = true, listing_gone = true, item_changed = true,
    identity_unprovable = true,
}

-- What a press stopped on a moved price does on its next click, in its own family's
-- words: it acts at the figure the difference shows, after its own fresh re-check.
confirmKit.NEW_PRICE_CAPTIONS = { BUY_NEXT = "BUY_NEW_PRICE", POST_NEXT = "POST_NEW_PRICE" }
-- Every caption the confirm machinery can write on a press built with caption `id`: its
-- own, the stale press's and, where a moved price renames it, that one.
function confirmKit.captionFamily(id, visit)
    visit(UI.ConfirmCaption(id))
    visit(UI.ConfirmCaption("REFRESH"))
    local priced = confirmKit.NEW_PRICE_CAPTIONS[id]
    if priced ~= nil then visit(UI.ConfirmCaption(priced)) end
end
-- The families whose settled outcome is money moved.
confirmKit.COIN = { buy = true, post = true }
confirmKit.PRICE_REASONS = { price_changed = true, quote_changed = true }

-- The caption of a stopped press says what its NEXT click does: "Buy at new price"
-- where the price moved (enterReview greys it where no second press could pass).
function confirmKit.reviewCaption(button, st, diff)
    local reason = type(diff) == "table" and diff.reason or nil
    local priced = confirmKit.PRICE_REASONS[reason]
        and confirmKit.NEW_PRICE_CAPTIONS[st.baseCaptionId] or nil
    if priced ~= nil then return setCaption(button, priced) end
    return restoreCaption(button, st)
end

-- The next-click caption belongs to an OFFERED press: a price stop greyed for a
-- surface's own reason wears the press's own words, and says what its next click does
-- once offered again. Other stops wear the press's own caption either way. Called on
-- every enable and disable.
function confirmKit.syncStopCaption(button, st, enabled)
    if st.phase ~= "review" or type(st.reviewDiff) ~= "table" then return false end
    if st.stages ~= nil and st.stageIndex > 1 then return false end
    if type(st.onReview) == "function" then return false end
    local priced = confirmKit.PRICE_REASONS[st.reviewDiff.reason]
        and confirmKit.NEW_PRICE_CAPTIONS[st.baseCaptionId] or nil
    if priced == nil then return false end
    local want = enabled and priced or st.baseCaptionId
    local text = UI.ConfirmCaption(want)
    if text == nil then return false end
    local ok, shown = call(button, "GetText")
    if ok and shown == text then return false end
    return setCaption(button, want)
end

-- Hold a stopped press on a dead end, its reason on the hover: the surface's own words
-- for it where the difference carries them (`diff.hold`, a locale key and its fallback).
function confirmKit.holdDeadEnd(button, st, reason, diff)
    if not confirmKit.REVIEW_DEAD_ENDS[reason] then return false end
    local own = type(diff) == "table" and diff.hold or nil
    if type(own) == "table" and type(own.key) == "string" then
        confirmKit.holdPress(button, st, own.key, own.fallback)
        return true
    end
    confirmKit.holdPress(button, st, "UI_DIFF_REASON_" .. reason:upper(),
        UI.DiffReasonText(reason))
    return true
end

-- THE UNKNOWN LATCH HOLDS THE PRESS under the action's own caption, greyed, with the
-- latch's sentence on its hover and the state line, until an observation clears the
-- latch and the surface arms it again: a press that does nothing must not look live.
function confirmKit.holdUnknown(button, st)
    restoreCaption(button, st)
    local own = st.unknownHold
    if own ~= nil then
        local ok, key, text = pcall(own)
        if ok and type(key) == "string" then
            confirmKit.holdPress(button, st, key, text)
            return
        end
    end
    confirmKit.holdPress(button, st, "UI_CONFIRM_UNKNOWN_LATCH", UI.UnknownLatchText())
end

-- The caption a stop puts on a press whose surface reviews the stop itself
-- (`opts.onReview`): the diff panel's words. A stop about a listing that has left says
-- what its click does instead, since the press it hands on to commits.
local function surfaceReviewCaption(button, diff)
    local gone = type(diff) == "table" and diff.reason == "listing_gone"
    local placed = writeCaption(button,
        gone and UI.DiffNextListingCaption() or UI.DiffReviewCaption())
    relayoutBar(button)
    return placed
end

local function armTimer(seconds, fn)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, seconds, fn))
end

-- ── A press drawn not ready ─────────────────────────────────────────────────
--
-- A press that would do nothing on a click is drawn greyed, so no click is ever taken by a
-- press that looks ready: one its surface holds (frame:SetNotReady), and, for a press built
-- with `opts.drawSettle`, one inside a settle of its own (the shown instant its context
-- carries, its own dwell, a press the try press brought back). A repaint-only timer draws
-- it ready when the settle ends; nothing acts.
confirmKit.NOT_READY_KEY = "UI_CONFIRM_NOT_READY"

-- What a press of `family` waits for while the game holds every request for our own market scan,
-- half a minute at times: nil for one that sends the auction house nothing. Post says it in the
-- bar's own words (UI/Auctioning.lua).
function confirmKit.scanWait(family)
    if family == "buy" or family == "cancel" then return BBB:AHReadyText("throttled") end
    if family ~= "post" then return nil end
    return label("AUC_STATE_SWEEP_RUNNING",
        "A market scan is running; posting waits until it finishes.")
end

-- What the hover of a press drawn not ready says, for the press's family; read as the pointer
-- comes, since the house may answer meanwhile.
function UI.NotReadyText(family)
    local holds = type(BBB.AHScanHoldsHouse) == "function" and BBB:AHScanHoldsHouse()
    return holds and confirmKit.scanWait(family)
        or label("UI_CONFIRM_NOT_READY", "ready in a moment.")
end

function confirmKit.drawsSettle(st)
    local own = st.drawSettle
    if type(own) == "function" then
        local ok, on = pcall(own)
        return ok and on == true
    end
    return own == true
end

-- Seconds left of the longest settle this press stands inside, 0 for none.
function confirmKit.settleLeft(st)
    local now = frameNow()
    if now == nil then return 0 end
    local settle = UI.CONFIRM_SETTLE_SECONDS
    local left = 0
    local function from(at)
        at = tonumber(at)
        if at ~= nil and at + settle - now > left then left = at + settle - now end
    end
    if type(st.ctx) == "table" then from(st.ctx.shownAt) end
    from(st.heldAt)
    if st.shown ~= nil then from(st.shown.at) end
    if st.stood ~= nil and st.phase == "armed" then from(st.stood.at) end
    return left
end

-- Whether the press is drawn not ready now: its surface's hold, or a drawn settle whose
-- timer stands (without a timer the click's own checks hold it, as on every press).
function confirmKit.notReady(st)
    if st.notReady then return true end
    return st.settleToken ~= nil and confirmKit.settleLeft(st) > 0
end

-- Draw the press as it now is: what it was last asked for, unless it is not ready.
function confirmKit.applyReady(button, st)
    if st.wantEnabled ~= false then
        button:SetUIEnabled(true)
    elseif confirmKit.notReady(st) and button:Reason() == nil then
        button._reasonKey, button._reasonFallback = confirmKit.NOT_READY_KEY, st.notReadyText
    end
end

function confirmKit.armSettleDraw(st)
    if not confirmKit.drawsSettle(st) then return end
    local left = confirmKit.settleLeft(st)
    if left <= 0 then
        -- An arm that stands no settle lets go of the one an earlier arm drew.
        if st.settleToken ~= nil then
            st.settleToken = nil
            confirmKit.applyReady(st.button, st)
        end
        return
    end
    local token = {}
    st.settleToken = token
    if not armTimer(left, function()
        if st.settleToken ~= token then return end
        st.settleToken = nil
        if confirmKit.settleLeft(st) > 0 then return confirmKit.armSettleDraw(st) end
        confirmKit.applyReady(st.button, st)
    end) then
        st.settleToken = nil
        return
    end
    confirmKit.applyReady(st.button, st)
end

-- The age past which this press's context is stale: its own bound where it passes one
-- (`opts.freshnessMax`), else UI.CONFIRM_FRESHNESS_MAX.
function confirmKit.freshnessMax(st)
    local own = st.freshnessMax
    if type(own) == "function" then
        local ok, seconds = pcall(own)
        own = ok and seconds or nil
    end
    own = tonumber(own)
    if own ~= nil and own == own and own > 0 then return own end
    return UI.CONFIRM_FRESHNESS_MAX
end

-- ── Press timings (Retail and WoW Forever) ──────────────────────────────────
--
-- What the player's own client says about Post, Buy next and Cancel next this session, kept
-- in memory alone (never the saved file, an export, an upload or the strip; a /reload starts
-- it over) and read through UI.PressTimings. Per family: the clicks the kit acted on; the
-- seconds from each to the next press of the family drawn ready in view, the last PRESS_RING
-- of them; the mouse-downs on a greyed press; and the clicks the game refused or its shut
-- gate turned away. A wait the house's close, the surface leaving view, a refusal or the
-- player's pick of another row ends measures nothing of the game and is let go.
confirmKit.TIMED = { post = true, buy = true, cancel = true }
confirmKit.TIMED_ORDER = { "post", "buy", "cancel" }
confirmKit.PRESS_RING = 200
confirmKit.GATE_SHUT = { client_busy = true, throttle_not_ready = true }
confirmKit.timings = {}
-- By family while its wait stands: the instant of the click that opened it, and its task.
confirmKit.waitingSince, confirmKit.waitTask = {}, {}

--- Whether this client keeps press timings: Retail and WoW Forever, read at the call.
function UI.PressTimingsOn()
    local fn = BBB.AHVisitUncounted
    if type(fn) ~= "function" then return false end
    local ok, on = pcall(fn, BBB)
    return ok and on == true
end

function confirmKit.tally(family)
    local row = confirmKit.timings[family]
    if row == nil then
        row = { presses = 0, greyed = 0, refused = 0, waits = {}, nextWait = 1 }
        confirmKit.timings[family] = row
    end
    return row
end

-- The row a wait was opened on: the refusal's identity, and the listing where a surface's rows
-- share one task (the Undercuts tab's sweep).
function confirmKit.waitKey(ctx)
    local key = confirmKit.refusalKey(ctx)
    if type(ctx) == "table" and ctx.index ~= nil then
        return tostring(key) .. "\1" .. tostring(ctx.index)
    end
    return key
end

-- A click whose call reached the game, met its shut gate or waits on it: counted, a shut
-- gate's refusal of it too, and its wait opened. A click the call refused before the game
-- (funds, a changed quote, a locked slot) measures nothing of the game. The house's close
-- ends a wait wherever the press stands, so the press hears it from its first counted click.
function confirmKit.notePress(st, ctx, performed, code, waits)
    local family = st.family
    if not confirmKit.TIMED[family] or not UI.PressTimingsOn() then return end
    local gate = performed == false and confirmKit.GATE_SHUT[code]
    if performed == false and not gate and waits ~= true then return end
    local row = confirmKit.tally(family)
    row.presses = row.presses + 1
    if gate then row.refused = row.refused + 1 end
    confirmKit.waitingSince[family] = frameNow()
    confirmKit.waitTask[family] = confirmKit.waitKey(ctx)
    local button = st.button
    if not st.hearsClose and type(button.RegisterEvent) == "function" then
        st.hearsClose = true
        local seen, held = call(button, "IsEventRegistered", "AUCTION_HOUSE_CLOSED")
        if not (seen and held) then pcall(button.RegisterEvent, button, "AUCTION_HOUSE_CLOSED") end
    end
end

function confirmKit.dropWait(family)
    if family ~= nil then confirmKit.waitingSince[family] = nil end
end

-- The game refused a click of this family: counted, and the press comes back only on the
-- player's own move, so its wait is let go.
function confirmKit.noteRefused(st)
    if not confirmKit.TIMED[st.family] or not UI.PressTimingsOn() then return end
    local row = confirmKit.tally(st.family)
    row.refused = row.refused + 1
    confirmKit.dropWait(st.family)
end

-- A press of a family whose wait stands, drawn ready (enabled, armed, in view): the wait ends
-- here. Not inside one of the kit's own re-arms (`st.arming`), whose last step decides how
-- the press is drawn.
function confirmKit.noteDrawn(button, st)
    local family = st.family
    local since = family ~= nil and confirmKit.waitingSince[family] or nil
    if since == nil or st.arming or st.phase ~= "armed" or not button:IsUIEnabled() then return end
    local seen, visible = call(button, "IsVisible")
    if not (seen and visible == true) then return end
    confirmKit.waitingSince[family] = nil
    local now = frameNow()
    if now == nil or not UI.PressTimingsOn() then return end
    local row = confirmKit.tally(family)
    row.waits[row.nextWait] = now - since
    row.nextWait = row.nextWait % confirmKit.PRESS_RING + 1
end

-- A mouse-down the client delivered to a greyed press of a timed family.
function confirmKit.onPressDown(button)
    local st = confirmState[button]
    if st == nil or not confirmKit.TIMED[st.family] or button:IsUIEnabled() then return end
    if not UI.PressTimingsOn() then return end
    local row = confirmKit.tally(st.family)
    row.greyed = row.greyed + 1
end

-- A press hidden while the frame it stands in is out of view: its surface left the screen.
-- One hidden while that frame stands is another press taking its place there.
function confirmKit.onPressHidden(button)
    local st = confirmState[button]
    if st == nil or st.family == nil or confirmKit.waitingSince[st.family] == nil then return end
    local _, parent = call(button, "GetParent")
    local seen, visible = call(parent, "IsVisible")
    if seen and visible == true then return end
    confirmKit.dropWait(st.family)
end

--- This session's presses by family (`post`, `buy`, `cancel`), as plain numbers: the
--- presses, the clicks while greyed, the refused clicks, how many waits are kept and their
--- median and worst in seconds (nil with none). Empty where no timings are kept.
function UI.PressTimings()
    local out = {}
    if not UI.PressTimingsOn() then return out end
    for _, family in ipairs(confirmKit.TIMED_ORDER) do
        local row = confirmKit.timings[family]
        if row ~= nil then
            local waits = {}
            for i = 1, #row.waits do waits[i] = row.waits[i] end
            table.sort(waits)
            local count, median = #waits, nil
            if count > 0 then
                local middle = math.floor((count + 1) / 2)
                median = count % 2 == 1 and waits[middle]
                    or (waits[middle] + waits[middle + 1]) / 2
            end
            out[family] = { presses = row.presses, greyed = row.greyed, refused = row.refused,
                waits = count, median = median, worst = waits[count] }
        end
    end
    return out
end

--- Clears this session's press timings and any wait standing.
function UI.ResetPressTimings()
    confirmKit.timings, confirmKit.waitingSince, confirmKit.waitTask = {}, {}, {}
    return true
end

-- Which kind a failure renders as: a refusal the client attributed to us is
-- `refused`; a call that was MADE and then raised is `unknown` (nobody knows whether
-- the client acted, and "stood down" would invite a second press); everything else
-- stood down before anything was spent.
local FAILURE_KINDS = {
    refused_by_client = "refused", commit_failed = "unknown", perform_raised = "unknown",
}

-- ── The outcome, which is where an action ENDS ──────────────────────────────
--
-- One exit for every path (a synchronous refusal, an attributed refusal, the surface's
-- observation, an expired quote, a passed deadline): it disables the button, releases
-- the task, latches an unknown, moves the mechanism record and emits exactly one
-- outcome. `model` is a render the caller already built.
local function settle(button, st, result, code, model)
    if st.phase == "done" or st.phase == "idle" then return false end
    local ctx = st.ctx
    st.finishing, st.finished = nil, nil
    -- The client's own refusal event the probe attributed, handed to the surface beside it.
    local refusedBy = st.refusedBy
    st.refusedBy = nil
    -- The game was handed this action: a failure now is its outcome, not a stand-down.
    local handed = st.phase == "pending" or st.phase == "blizzard_confirm"
    bumpGeneration(st)
    st.phase = "done"
    st.stageIndex = 1
    if st.reviewDiff ~= nil then
        st.reviewDiff = nil
        clearDiff(st)
    end
    st.hold = nil
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(false) end
    if result == "unknown" then
        latchUnknown(st.taskUid)
        renderState(st, "unknown", model, "error")
    end
    local mechanismMoved = false
    if code == "refused_by_client" then
        confirmKit.noteRefused(st)
        -- The family degrades and STAYS degraded: the player asks for the button
        -- back through the try affordance, and never by clicking the same refusal
        -- again.
        mechanismMoved = UI.DegradeMechanism(st.family, code, confirmKit.refusalKey(ctx))
        -- A refusal a surface settled from its own observation names the press the
        -- game blocked, as the probe's own does.
        if model == nil then
            local caption = confirmKit.ownCaptionText(st)
            model = {
                becauseResolver = function() return UI.RefusedBecauseText(caption) end,
                nextResolver = UI.RefusedNext,
            }
        end
    elseif result == "confirmed" and st.mechanism ~= MECHANISM_GUIDED then
        UI.UpgradeMechanism(st.family, st.mechanism)
    end
    -- The player's own move went through: the refusal that sent them to it is said.
    if result == "confirmed" and type(st.family) == "string" then
        confirmKit.refusals[st.family] = nil
    end
    -- A failure the registry has words for is said; only codes it can name reach the
    -- state view. The bar always states the KIND, under its own title and sentence.
    if result == "failed" then
        local kind = FAILURE_KINDS[code] or "disarmed"
        if model == nil and failureSentence(code, st) ~= nil then
            model = { becauseResolver = function()
                return failureSentence(code, st) or UI.DisarmedText()
            end }
        end
        local variant = nil
        if model ~= nil then variant = kind == "refused" and "refused" or "error" end
        if handed and kind == "disarmed" then
            -- The bar's line wears the outcome's register; the caller's model is not
            -- written to.
            local said = { failed = true }
            if model ~= nil then
                said.titleResolver, said.becauseResolver = model.titleResolver, model.becauseResolver
                said.nextResolver, said.indefinite = model.nextResolver, model.indefinite
            end
            model = said
        end
        renderState(st, kind, model, variant)
    elseif result == "confirmed" then
        renderState(st, "done", model)
        -- MONEY MOVED, AND THE LANE SAW IT: the coin, only for a buy or a post this
        -- press itself handed the game. The player's own move in the game's frame has
        -- the game's own sound.
        if handed and st.mechanism == MECHANISM_INSECURE and confirmKit.COIN[st.family or ""] then
            confirmKit.sound("coin")
        end
    elseif result == "cancelled" then
        renderState(st, "idle")
    end
    -- THE WAIT COMES DOWN WITH THE OUTCOME. An indefinite view has no deadline of its
    -- own to take it down, so an outcome that renders nothing there (a confirmed
    -- purchase, a cancelled quote) clears it rather than leave "answer the game's
    -- window" standing over an action that already ended.
    if viewWaiting(st) then pcall(st.stateView.Set, st.stateView, "empty", nil) end
    releaseTask(st)
    st.ctx = nil
    emitOutcome(st, ctx, result, code, refusedBy)
    -- THE DEGRADE REACHES THE SURFACE, LAST: this control read its mechanism at build,
    -- so the surface remounts its confirm control from here, after the record and the
    -- receipt are written (the remount replaces the frame this call stands on).
    if mechanismMoved and type(st.onMechanismChanged) == "function" then
        pcall(st.onMechanismChanged, st.family, UI.ConfirmMechanism(st.family))
    end
    return true
end

-- The THIRD state between pending and the outcome: one of Blizzard's own
-- confirmations is standing and the player is reading it. INDEFINITE on purpose, and
-- titled by what the game is asking, never by a refusal.
local function enterAsk(st)
    if st.phase == "blizzard_confirm" then return false end
    st.phase = "blizzard_confirm"
    renderState(st, "blizzard_confirm", { indefinite = true }, "loading")
    return true
end

-- The refusal probe: ONCE per attempt, a second after the click, and it only
-- CLASSIFIES; a refusal it cannot attribute changes nothing. A confirmation the client
-- raised after the call is named here at once.
local function probeRefusal(button, st, generation)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    local row = lastRefusal(st.attemptedAt, st.calls)
    local ours = refusalIsOurs(row, st.calls)
    if ours then
        local at = tonumber(row.at)
        local since = tonumber(st.attemptedAt)
        if at ~= nil and since ~= nil and (at - since) > UI.CONFIRM_REFUSAL_WINDOW then
            ours = false
        end
    end
    -- A refusal the press's own lane does not take (`opts.refusalStands(ctx)` false) is not
    -- the press's either: both take one reading of it.
    if ours and type(st.refusalStands) == "function" then
        local ok, stands = pcall(st.refusalStands, st.ctx)
        if ok and stands == false then ours = false end
    end
    if not ours then
        if st.phase == "pending" and blizzardConfirmVisible() then enterAsk(st) end
        return false
    end
    st.refusedBy = row.event
    -- A refusal of the press's own finish is about finishing outside a click, never about the
    -- press: its surface hears it, and the family keeps its button.
    if st.finished then
        settle(button, st, "failed", "finish_refused")
        return true
    end
    -- The press the game blocked, by the words the player read on it.
    local caption = confirmKit.ownCaptionText(st)
    settle(button, st, "failed", "refused_by_client", {
        becauseResolver = function() return UI.RefusedBecauseText(caption) end,
        nextResolver = UI.RefusedNext,
    })
    return true
end

-- The pending deadline. A visible StaticPopup is the player reading Blizzard's own
-- warning, so the clock is SUSPENDED (the popup is looked at every
-- CONFIRM_PENDING_TIMEOUT) and RESUMES with a full window once a look finds it gone.
-- We never click or hide that popup.
local function pendingDeadline(button, st, generation)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    if blizzardConfirmVisible() then
        enterAsk(st)
        armTimer(UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    if st.phase == "blizzard_confirm" then
        st.phase = "pending"
        -- The state view leaves "answer the game's window" once the window is gone;
        -- the resumed deadline, not the view, bounds this wait.
        renderState(st, "pending", { indefinite = true },
            viewWaiting(st) and "loading" or nil)
        armTimer(st.deadline or UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    -- The action's own lane still follows what the click handed the game, and ends that by
    -- itself: the wait is the lane's, looked at again a full window later.
    if confirmKit.stillWatching(st) then
        armTimer(UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    -- One more look before giving up: a refusal delivered late is still a refusal,
    -- and "unknown" is the answer only when nothing named us.
    if probeRefusal(button, st, generation) then return true end
    -- A stage that was never completed is CANCELLED, not unknown: the quote expired
    -- or the player walked away, and the client offers a call that says so. A stage
    -- that names its own `abandon` hands back through it, so a lane that tracks whose
    -- purchase the client holds cancels only its own.
    if st.stages and st.stageIndex < #st.stages then
        local stage = st.stages[st.stageIndex]
        local house = _G.C_AuctionHouse
        if type(stage) == "table" and type(stage.abandon) == "function" then
            pcall(stage.abandon)
        elseif type(house) == "table"
            and type(house.CancelCommoditiesPurchase) == "function" then
            pcall(house.CancelCommoditiesPurchase)
        end
        settle(button, st, "cancelled", "quote_expired")
        return true
    end
    settle(button, st, "unknown", "no_outcome_observed")
    return true
end

-- The pending state: disabled, waiting, with the CLIENT's deadline where it offers one
-- (`deadlineFn`, e.g. GetQuoteDurationRemaining), else the flat timeout. A review the
-- click resolved comes down.
local function enterPending(button, st, stage)
    local generation = bumpGeneration(st)
    st.phase = "pending"
    st.attemptedAt = frameNow()
    if st.reviewDiff ~= nil then
        st.reviewDiff = nil
        clearDiff(st)
    end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(false) end
    local deadline = nil
    if stage ~= nil and type(stage.deadlineFn) == "function" then
        local ok, seconds = pcall(stage.deadlineFn)
        if ok then deadline = tonumber(seconds) end
    end
    if deadline == nil or deadline <= 0 then deadline = UI.CONFIRM_PENDING_TIMEOUT end
    st.deadline = deadline
    armTimer(UI.CONFIRM_REFUSAL_WINDOW, function()
        probeRefusal(button, st, generation)
    end)
    armTimer(deadline, function()
        pendingDeadline(button, st, generation)
    end)
    -- A confirmation the client raised INSIDE the call is already standing: the
    -- wait is the player's from this instant, not from the deadline's first look.
    if blizzardConfirmVisible() then
        enterAsk(st)
        return
    end
    local quiet = confirmKit.quietWait(st)
    if quiet == nil then
        renderState(st, "pending")
        return
    end
    -- A QUIET WAIT: the press shows it, the bar says nothing over it, and once it has lasted
    -- `quiet` seconds the bar names it by its title alone, on one line.
    renderState(st, "ready")
    armTimer(quiet, function()
        if st.generation ~= generation or st.phase ~= "pending" then return end
        renderState(st, "pending", confirmKit.QUIET_NAMED)
    end)
end

-- The words a quiet wait is named in once it has lasted: the pending title, no sentence.
confirmKit.QUIET_NAMED = { becauseResolver = function() return "" end }

-- Whether this press's lane still follows what its click handed the game (`opts.stillWatching`).
function confirmKit.stillWatching(st)
    if type(st.stillWatching) ~= "function" then return false end
    local ok, watching = pcall(st.stillWatching, st.ctx)
    return ok and watching == true
end

-- The seconds this press's waits stand quiet (`opts.quietWait`), or nil for none.
function confirmKit.quietWait(st)
    local wait = st.quietWait
    if type(wait) == "function" then
        local ok, seconds = pcall(wait)
        wait = ok and seconds or nil
    end
    wait = tonumber(wait)
    if wait ~= nil and wait == wait and wait >= 0 then return wait end
    return nil
end

-- The reasons whose title says all their sentence would: the stop draws the title over the
-- figures that moved and no sentence (for listing_gone and item_changed a held press's
-- hover keeps it, holdDeadEnd).
confirmKit.TITLE_SAYS_IT = {
    price_changed = true, qty_changed = true, listing_gone = true, bid_changed = true,
    time_left_changed = true, realm_changed = true, item_changed = true,
}

-- The review state's model: the title names what changed, the sentence says why where the
-- title does not. `taskUid` (optional) is the task the stop is about.
function confirmKit.reviewModel(diff, taskUid)
    local reason = type(diff) == "table" and diff.reason or nil
    local because = nil
    if not confirmKit.TITLE_SAYS_IT[reason] then because = DIFF_REASONS[reason] end
    if reason == "plan_stale" then
        because = function() return UI.DiffReasonText(reason, taskUid) end
    end
    return {
        titleResolver = function() return UI.DiffReasonTitle(reason, taskUid) end,
        becauseResolver = because,
    }
end

-- A revalidation that said no, THE ONLY EXIT that is not an outcome the player asked
-- for: the difference is DRAWN, the state line names what changed and why, the caption
-- becomes what the next click does, the context is replaced by the revalidated one, and
-- a task_blocked outcome reaches the receipt lane. `perform` is not called; a SECOND,
-- SEPARATE click re-runs the whole path after its own fresh re-check.
--
-- A stop a second click could only meet again greys the press (confirmKit.
-- REVIEW_DEAD_ENDS; a short purse stays offered), until a new task (SetContext) or a
-- Disarm. Past a staged action's first stage the caption stays the completing one. A
-- surface that reviews its own stops (`opts.onReview`) captions the press with the diff
-- panel's words, and its next click takes the shown numbers (onConfirmClick step 2).
local function enterReview(button, st, diff)
    if type(diff) ~= "table" then diff = { reason = "revalidation_raised" } end
    local ctx = st.ctx
    if type(diff.context) == "table" then st.ctx = diff.context end
    st.phase = "review"
    st.reviewDiff = diff
    st.hold = nil
    showDiff(st, diff)
    renderState(st, "review", confirmKit.reviewModel(diff, ctx and ctx.taskUid), "error")
    local staged = st.stages ~= nil and st.stageIndex > 1
    -- A STOP ACTS ONLY ONCE IT HAS STOOD ON SCREEN (onConfirmClick step 2c), staged or
    -- not, so the second click of a double-click acts on no number it drew. A surface's
    -- review click (step 2) is not held: it calls nothing, and the click that acts after
    -- it waits out the dwell again over the numbers the review took.
    confirmKit.dwell(st)
    local ownReview = type(st.onReview) == "function"
    if staged then
        setCaption(button, "COMPLETE_PURCHASE")
    elseif ownReview then
        surfaceReviewCaption(button, diff)
    else
        confirmKit.reviewCaption(button, st, diff)
    end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(true) end
    if not staged and not ownReview then
        confirmKit.holdDeadEnd(button, st, diff.reason, diff)
    end
    emitOutcome(st, ctx, "blocked", diff.reason)
    return true
end

-- The bar a press is attached to hears the press's CURRENT state at once, so a bar
-- mounted mid-review shows the review rather than an empty line.
local PHASE_KINDS = {
    idle = "idle", armed = "ready", pending = "pending",
    blizzard_confirm = "blizzard_confirm", stale = "stale", done = "done",
}

local function syncBar(st)
    if st.phase == "review" then
        if st.reviewDiff ~= nil then
            showDiff(st, st.reviewDiff)
            return renderState(st, "review", confirmKit.reviewModel(st.reviewDiff,
                st.ctx and st.ctx.taskUid))
        end
        return renderState(st, "unknown")
    end
    return renderState(st, PHASE_KINDS[st.phase] or "idle")
end

-- Whether THIS stage asked for this event. Registration is per BUTTON — the build
-- loop registers every stage's await and fail events on the one frame — so every
-- stage's events reach the handler in every stage, and the stage's own list is the
-- only thing that says which of them is an answer to it.
local function stageAwaits(stage, event)
    local await = stage.awaitEvents
    if await == nil then return false end
    for i = 1, #await do
        if await[i] == event then return true end
    end
    return false
end

-- A staged action's client answer. Stage 1's outcome RE-ARMS THE SAME BUTTON with
-- the completing caption and re-runs the diff over the quote the server returned:
-- a changed unit or total price routes through UI.DiffPanel exactly as invariant 1
-- requires, and click 2 is required either way.
local function onStageEvent(button, st, generation, event, ...)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    if stage == nil then return false end
    if stage.failEvents ~= nil then
        for i = 1, #stage.failEvents do
            if stage.failEvents[i] == event then
                -- The code the stage names for this event (`stage.failCodes`), else this one.
                local code = type(stage.failCodes) == "table" and stage.failCodes[event] or nil
                if type(code) ~= "string" then code = "quote_unavailable" end
                settle(button, st, "cancelled", code)
                return true
            end
        end
    end
    -- ONLY THIS STAGE'S OWN AWAIT EVENT ADVANCES IT, and nothing advances past the
    -- last stage: a client re-publishing stage one's event mid-stage-two must not void
    -- the observation window (deadline and refusal probe) of the money call in flight.
    -- The last stage is settled by the surface that OBSERVES the action.
    if st.stageIndex >= #st.stages then return false end
    local answers = stageAwaits(stage, event)
    if not answers and st.finishing == nil then return false end
    if answers then st.finishing = nil end
    local verdict, diff = confirmKit.finish(button, st, stage, event, ...)
    if verdict == "done" then return true end
    if verdict == "wait" then
        if answers then confirmKit.offerLater(button, st, stage, event, ...) end
        return true
    end
    local held = st.finishing
    if held ~= nil then
        return confirmKit.stand(button, st, stage, diff, unpack(held, 1, held.n))
    end
    return confirmKit.stand(button, st, stage, diff, event, ...)
end

-- The completing press offered over the game's answer to the first: the same button re-armed
-- where the click that asked for it landed (2b), unless the stage says it shows exactly the
-- figures that click acted on (`stage.stands`). `diff` stops it on that difference.
function confirmKit.stand(button, st, stage, diff, event, ...)
    local stood = false
    if diff == nil and type(stage.stands) == "function" then
        local okStood, same = pcall(stage.stands, st.ctx, event, ...)
        stood = okStood and same == true
    end
    bumpGeneration(st)
    st.finishing = nil
    st.stageIndex = st.stageIndex + 1
    st.phase = "armed"
    st.arming = true
    if type(st.ctx) == "table" and not stood then st.ctx.shownAt = frameNow() end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(true) end
    confirmKit.armSettleDraw(st)
    setCaption(button, "COMPLETE_PURCHASE")
    st.captionId = "COMPLETE_PURCHASE"
    renderState(st, "ready")
    if type(st.quote) == "function" then
        local safe, verdict, changed = pcall(st.quote, st.ctx, event, ...)
        if not safe then verdict, changed = false, { reason = "revalidation_raised" } end
        if verdict == false and st.phase == "armed" then
            -- The caption stays the completing one (enterReview, past stage one).
            diff = type(changed) == "table" and changed or { reason = "quote_changed" }
        end
    end
    if diff ~= nil and st.phase == "armed" then enterReview(button, st, diff) end
    st.arming = nil
    confirmKit.noteDrawn(button, st)
    return true
end

-- The answer waits on the game's gate (or on rows it reads again): the finish is asked again at
-- each of the stage's `finishEvents`, and past UI.CONFIRM_FINISH_SECONDS the completing press
-- is offered instead. The timer offers; it finishes nothing.
function confirmKit.offerLater(button, st, stage, ...)
    st.finishing = { n = select("#", ...), ... }
    local generation, now = st.generation, frameNow()
    local left = now ~= nil and st.attemptedAt ~= nil
        and math.max(0, st.attemptedAt + UI.CONFIRM_FINISH_SECONDS - now) or 0
    armTimer(left, function()
        local held = st.finishing
        if st.generation ~= generation or st.phase ~= "pending" or held == nil then return end
        confirmKit.stand(button, st, stage, nil, unpack(held, 1, held.n))
    end)
end

-- A PRESS FINISHES WHAT ITS OWN CLICK BEGAN, reached from that press's stage events alone.
-- `stage.finishes(ctx, event, ...)` answers true, "wait", "end" and a code where the surface
-- ended it, or nil and a difference for the completing press to stand on. The click's own checks
-- (steps 1, 3 and 5) run again, then `stage.finish(ctx)` acts: true, or false and why. Answers
-- "done" where the press moved on or settled, "wait", or nil for the completing press.
function confirmKit.finish(button, st, stage, event, ...)
    local ctx = st.ctx
    if type(stage.finish) ~= "function" or type(stage.finishes) ~= "function"
        or st.mechanism ~= MECHANISM_INSECURE or st.phase ~= "pending" or st.byWheel
        or type(ctx) ~= "table" or adapterOff(st.family) or inCombat() then
        return nil
    end
    local at, now = st.attemptedAt, frameNow()
    if at == nil or now == nil or now - at > UI.CONFIRM_FINISH_SECONDS then return nil end
    local safe, verdict, detail = pcall(stage.finishes, ctx, event, ...)
    if not safe then return nil end
    if verdict == "wait" then return "wait" end
    if verdict == "end" then
        settle(button, st, "failed", detail)
        return "done"
    end
    if verdict ~= true then return nil, type(detail) == "table" and detail or nil end
    local proven, holds, moved = pcall(st.revalidate, ctx)
    if not proven then holds, moved = false, { reason = "revalidation_raised" } end
    if holds == false or holds == nil then
        return nil, type(moved) == "table" and moved or { reason = "quote_changed" }
    end
    emitOutcome(st, ctx, "attempted", nil)
    st.finishing, st.finished = nil, true
    local ran, done, code, changed = pcall(stage.finish, ctx)
    if not ran then
        st.faultMessage = tostring(done)
        settle(button, st, "failed", "perform_raised")
        return "done"
    end
    if done == true then
        st.stageIndex = #st.stages
        enterPending(button, st, st.stages[st.stageIndex])
        return "done"
    end
    st.finished = nil
    if code == "quote_changed" then
        return nil, type(changed) == "table" and changed or { reason = "quote_changed" }
    end
    settle(button, st, "failed", code or "perform_refused")
    return "done"
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE ONE PLACE `perform` IS NAMED. Everything above prepares this call and
-- everything below installs it; nothing else in this addon can reach it.
--
-- The whole click path runs INSIDE this one call frame (no timer, coroutine yield or
-- event round trip), because the client's hardware event exists only for the handler
-- it delivered. A raise from the family's call is contained by the outer pcall at the
-- single installation site, not by a closure here, so the handler the client invokes
-- is the function that calls.
-- ════════════════════════════════════════════════════════════════════════════
local function onConfirmClick(button)
    local st = confirmState[button]
    if st == nil then return false end
    if st.phase == "pending" or st.phase == "blizzard_confirm" or st.phase == "done" then
        return false
    end
    local ctx = st.ctx
    if type(ctx) ~= "table" then return false end

    -- 1. The family's kill switch. No call, and the button says which state it is in.
    local off = adapterOff(st.family)
    if off then
        button:Disarm(off)
        return false
    end

    -- 2a. A LISTING WATCH FOUND (WoW Forever) stands its own dwell (`ctx.watchDwell`, the
    --    surface's table): it acts only once it has stood `seconds` since its first paint,
    --    or a commodity's quote's, and a click inside that does NOTHING and starts the
    --    dwell again, so a repeating key or a wheel never reaches it. Every click is
    --    stamped for Watch, which reads a press as the player answering its listing.
    local watchDwell = ctx.watchDwell
    if type(watchDwell) == "table" then
        local at = frameNow()
        watchDwell.pressedAt = at
        local since = math.max(tonumber(watchDwell.at) or -math.huge,
            tonumber(ctx.shownAt) or -math.huge)
        if at == nil or since == -math.huge or (at - since) < (tonumber(watchDwell.seconds) or 1) then
            watchDwell.at = at
            return false
        end
    end

    -- 2. A stop the SURFACE reviews (`opts.onReview`): the click takes the numbers the
    --    difference shows through the surface's non-committing review and calls
    --    nothing; the player's NEXT click acts, proven again from step 3, once the
    --    numbers it took have stood on screen (step 2c). A review that finds the numbers
    --    moved AGAIN stops on them (still calling nothing), so a bid that landed under the
    --    stop is never taken unseen. A stop with no difference (the unknown latch) is not
    --    this.
    if st.phase == "review" and st.reviewDiff ~= nil and type(st.onReview) == "function" then
        confirmKit.sound("press")
        local reviewed, again = pcall(st.onReview, ctx, st.reviewDiff)
        if reviewed and type(again) == "table" and st.phase == "review" then
            enterReview(button, st, again)
        end
        confirmKit.dwell(st)
        return false
    end

    -- 2b. AN ACTION THE PLAYER HAS NOT BEEN SHOWN: a context that says when it was put
    --    on screen (`ctx.shownAt`) acts only once it has stood there
    --    UI.CONFIRM_SETTLE_SECONDS; a click before that does NOTHING and no timer acts
    --    later.
    local shownAt = tonumber(ctx.shownAt)
    if shownAt ~= nil then
        local at = frameNow()
        if at ~= nil and confirmKit.settling(shownAt, at) then return false end
    end
    --    The kit's own reading of the same rule, for a press the try press brought back
    --    whatever the surface noted (confirmKit.noteShown).
    if confirmKit.handedOn(st) then return false end

    -- 2c. THE PRESS'S OWN DWELL (confirmKit.dwell): after a stop it drew or numbers a
    --    surface's review took, the next click acts only once they have stood on screen
    --    UI.CONFIRM_SETTLE_SECONDS, staged or not. A click before that does NOTHING, and
    --    no timer acts later.
    if confirmKit.dwelling(st) then return false end
    --    And the kit's own: what an armed press acts on has stood (confirmKit.noteStood).
    if confirmKit.standing(st) then return false end

    -- 3. Combat. Fail-OPEN: the client's own protection is the enforcement and this
    --    only buys a better message.
    if inCombat() then
        st.fight = true
        button:SetReason("IN_COMBAT")
        renderState(st, "combat")
        return false
    end

    -- 4. Freshness, VISIBLE rather than assumed: past the bound the click belongs to
    --    the surface's own (asynchronous) refresh phase. A context that declares no
    --    reading (`ctx.asOf`) is aged from its arm; both are nil only on a client with no
    --    frame clock. A press whose revalidate re-reads its whole input live
    --    (`freshnessFromRevalidate`, on the press or on this context) is proven fresh by
    --    step 5 itself.
    local asOf = tonumber(ctx.asOf) or st.armedAt
    local now = frameNow()
    if not confirmKit.liveInputs(st, ctx) and asOf ~= nil and now ~= nil
        and (now - asOf) > confirmKit.freshnessMax(st) then
        confirmKit.sound("press")
        button:SetStale()
        -- A refresh that re-arms inside this click changed what the press shows (2c).
        confirmKit.dwell(st)
        if type(st.onRefresh) == "function" then pcall(st.onRefresh, ctx) end
        return false
    end

    -- An unsettled outcome on THIS task arms review only. A later observation clears
    -- the latch; until then the call is unreachable, because an unknown that
    -- silently re-arms is how a double purchase happens.
    if UI.IsUnknownLatched(ctx.taskUid) then
        st.phase = "review"
        st.reviewDiff = nil
        confirmKit.holdUnknown(button, st)
        renderState(st, "unknown", nil, "error")
        return false
    end

    -- 5. The revalidation. Cache-only by contract and by source guard; a raise counts
    --    as a refusal carrying its own reason rather than as a pass.
    local safe, verdict, diff = pcall(st.revalidate, ctx)
    if not safe then verdict, diff = false, { reason = "revalidation_raised" } end

    -- 6. Anything moved => STOP. perform is not called.
    if verdict == false or verdict == nil then
        enterReview(button, st, diff)
        return false
    end

    -- 7. The mechanism acts. Only insecure-call reaches a Lua call at all: a guided
    --    family has no button to click.
    if st.mechanism ~= MECHANISM_INSECURE then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    local perform = (stage ~= nil and stage.perform) or st.perform
    if type(perform) ~= "function" then
        settle(button, st, "failed", "no_perform")
        return false
    end
    -- The session's ONE refusal listener, armed HERE rather than at build: a client
    -- that reports a refusal reports it after the call, so the channel has to be
    -- open before this line and not one frame earlier. Arming at build would put a
    -- frame on every surface that merely SHOWS an action button.
    if type(BBB.ArmProtectionListener) == "function" then
        pcall(BBB.ArmProtectionListener, BBB)
    end
    st.attemptedAt = frameNow()
    st.finishing, st.finished = nil, nil
    st.byWheel = st.keyIsWheels
    emitOutcome(st, ctx, "attempted", nil)
    local performed, code, quoteDiff, waits = perform(ctx)
    confirmKit.notePress(st, ctx, performed, code, waits)
    if performed == false then
        -- A PERFORM THAT WAITS ON THE GAME (its fourth answer): nothing was spent, the
        -- action stands at its stage, and the press is drawn not ready until its surface
        -- lets it go.
        if waits == true then
            button:SetNotReady(true)
            return false
        end
        -- THE ONE REFUSAL THAT LEAVES THE ACTION STANDING: `quote_changed` refused
        -- BEFORE the money call because the price moved, so the press HOLDS its stage
        -- and shows the difference (the lane's own, as the third value); the next press
        -- at the new figure is the player's yes. Every other refusal ends the action.
        if code == "quote_changed" then
            if type(quoteDiff) ~= "table" then quoteDiff = { reason = "quote_changed" } end
            enterReview(button, st, quoteDiff)
            return false
        end
        settle(button, st, "failed", code or "perform_refused")
        return false
    end
    -- The press was taken: its one sound, for the stage it armed or the action it made.
    confirmKit.sound("press")
    enterPending(button, st, stage)
    return true
end


-- ── UI.ConfirmButton ────────────────────────────────────────────────────────
--
-- Returns nil, with a locale-keyed reason on the surface's own state view, when the
-- shape cannot be honoured: no revalidate, no mechanism, or a mechanism missing its
-- own required field. A button that cannot satisfy invariant 1 does not exist.
local CONFIRM_EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

-- Titled "Stood down", not "refused": the addon's own shape check declined to offer
-- the action, and the sentence says which part was missing.
local function refuseBuild(opts, id)
    renderState({ actionBar = opts.actionBar, stateView = opts.stateView }, "disarmed",
        { becauseResolver = BUILD_REASONS[id] }, "error")
    return nil
end

-- The guided-manual arm. NO BUTTON: a checklist row carrying the instruction, the
-- surface's own highlight over the target, and an outcome that arrives from
-- OBSERVATION rather than from a call. `perform` is never read here and is not even
-- accepted, which is what makes "this family is not called by us" a property of the
-- object rather than a claim in a comment.
local function buildGuidedRow(parent, opts)
    local guided = opts.guided
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("nav", 24),
        point = opts.point,
    })
    if not frame then return nil end
    frame._mechanism = MECHANISM_GUIDED
    frame.glyph = UI.Label(frame, {
        font = "body", point = { "LEFT", frame, "LEFT", themeSpace("xs", 2), 0 },
    })
    if frame.glyph then applyText(frame.glyph, stateGlyph("warn")) end
    frame.instruction = UI.Label(frame, {
        font = "body", color = "text.hi", wrap = true, maxLines = 2,
        point = { { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT",
            themeSpace("sm", 4), 0 },
            { "RIGHT", frame, "RIGHT", 0, 0 } },
    })

    local st = {
        button = frame, family = opts.family, mechanism = MECHANISM_GUIDED,
        stateView = opts.stateView, outcome = opts.outcome, calls = opts.calls,
        actionBar = type(opts.actionBar) == "table" and opts.actionBar or nil,
        onMechanismChanged = opts.onMechanismChanged,
        failureSentence = type(opts.failureSentence) == "function" and opts.failureSentence
            or nil,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st

    -- THE TRY-AGAIN PRESS, mounted here because a guided row IS the state the ladder
    -- degrades to: every guided family gets the way back. It hides once the family is
    -- no longer guided, and names the press it would bring back.
    frame.tryMechanism = UI.TryMechanismRow(frame, {
        family = opts.family,
        width = opts.width,
        refused = opts.tryRefused,
        tip = opts.tryTip,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -themeSpace("xs", 2) },
        captionFn = function()
            -- A press whose own words are not the family's (Auctioning's "Post the
            -- difference") names the press the upgrade brings back by its caption id.
            if opts.tryCaption ~= nil then return UI.ConfirmCaption(opts.tryCaption) end
            if opts.caption ~= nil then return UI.ConfirmCaption(opts.caption) end
            if opts.key ~= nil then return label(opts.key, opts.fallback) end
            return nil
        end,
        onUpgrade = function(mechanism)
            if type(opts.onMechanismChanged) ~= "function" then return end
            pcall(opts.onMechanismChanged, opts.family, mechanism)
        end,
        -- Over a listing Watch found, the press is the player's answer to it, as a click on
        -- the action is (onConfirmClick's step 2a), and it buys nothing.
        onPress = function()
            local dwell = type(st.ctx) == "table" and st.ctx.watchDwell or nil
            if type(dwell) == "table" then dwell.pressedAt = frameNow() end
        end,
    })

    -- THE FAMILY'S OWN WORDS OVER THE GENERIC ONES (item 13). A surface declares
    -- GENERIC at build, because its family is a runtime answer and it may not spell a
    -- key of its own; the widget knows the family, so an auction family's row says
    -- what to do and in which tab rather than that the game will not do it.
    function frame:Instruction()
        -- `guided.tryInstruction`: the surface's own move while the try press stands
        -- offered, so the bar never names a second way beside that press.
        local try = self.tryMechanism
        if type(guided.tryInstruction) == "function" and try ~= nil and try:Offered() then
            local ok, text = pcall(guided.tryInstruction)
            if ok and type(text) == "string" and text ~= "" then return text end
        end
        local id = guided.instructionId
        if id == "GENERIC" or (id == nil and guided.instructionKey == nil) then
            local own = UI.GuidedTextFor(opts.family)
            if own ~= nil then return own end
        end
        if type(id) == "string" then return UI.GuidedText(id) end
        if guided.instructionKey ~= nil then
            return label(guided.instructionKey, guided.instructionFallback)
        end
        return UI.GuidedText("GENERIC")
    end

    function frame:Refresh()
        -- The affordance is refreshed BEFORE the early return: a row whose
        -- instruction label never built is still a row the player must be able to
        -- press their way off.
        call(self.tryMechanism, "Refresh")
        if not self.instruction then return false end
        return applyText(self.instruction, self:Instruction())
    end

    function frame:SetContext(ctx)
        if type(ctx) ~= "table" then return false end
        local uid = ctx.taskUid
        if uid ~= nil then
            local holder = armedByTask[uid]
            if holder ~= nil and holder ~= self then return false, "task_held" end
        end
        releaseTask(st)
        if uid ~= nil then
            armedByTask[uid] = self
            st.taskUid = uid
        end
        st.ctx = ctx
        st.phase = "armed"
        if inCombat() then st.fight = true end
        self:Refresh()
        self:RenderGuided()
        if type(guided.highlight) == "function" then pcall(guided.highlight, ctx) end
        -- The checklist row IS the attempt: the addon has identified, valued and
        -- ordered the action and handed it to the player. What happens next arrives
        -- as an observation, never as a return value.
        emitOutcome(st, ctx, "attempted", nil)
        return true
    end

    function frame:Settle(result, code) return settle(self, st, result, code) end

    function frame:Disarm(reasonKey)
        releaseTask(st)
        st.ctx, st.phase = nil, "idle"
        if self.instruction then applyText(self.instruction, nil) end
        if reasonKey == "IN_COMBAT" then
            -- The window stands an idle row down for a fight: the line says that,
            -- under its own title, not "something moved".
            renderState(st, "combat")
        elseif reasonKey ~= nil then
            renderState(st, "disarmed", nil, "error")
        else
            renderState(st, "idle")
        end
        return true
    end

    function frame:SetStale()
        st.phase = "stale"
        renderState(st, "stale")
        return true
    end
    function frame:Phase() return st.phase end
    function frame:Mechanism() return MECHANISM_GUIDED end
    function frame:Context() return st.ctx end

    -- On a bar: "Your move", and the family's own instruction as the sentence. Right
    -- after the game refused this family's press in this session, the title says so
    -- over the same instruction, so the player reads why their press became their move.
    function frame:RenderGuided()
        if st.fight then return renderState(st, "combat") end
        -- Over the task the game refused, not over every later one (R7).
        local refused = confirmKit.refusalSays(opts.family, confirmKit.refusalKey(st.ctx))
        return renderState(st, "guided", {
            titleResolver = refused and UI.RefusedTitle or nil,
            becauseResolver = function() return frame:Instruction() end,
            failed = refused or nil,
        })

    end

    function frame:AttachActionBar(bar)
        st.actionBar = type(bar) == "table" and bar or nil
        if st.actionBar == nil then return true end
        if st.phase == "armed" then return self:RenderGuided() end
        return syncBar(st)
    end
    function frame:ActionBar() return st.actionBar end

    -- BAR MODE: the bar's state line carries the instruction, so the row holds its try
    -- press alone, laid out as a quiet press beside the surface's others (never the
    -- accent slot), and the warning moves into the press's hover.
    function frame:SetBarMode(on, bar)
        on = on and true or false
        local try = self.tryMechanism
        if try ~= nil then try._bar = on and type(bar) == "table" and bar or nil end
        if self._barMode == on then return true end
        self._barMode = on
        if self.glyph then call(self.glyph, on and "Hide" or "Show") end
        if self.instruction then call(self.instruction, on and "Hide" or "Show") end
        if try == nil then return true end
        -- On a bar the press FILLS the row, which the bar sized to the press's own
        -- caption (Layout); off a bar the row hangs under this one, its press at its
        -- own width with the warning beside it.
        call(try, "ClearAllPoints")
        if on then
            call(try, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            call(try, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
        else
            call(try, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -themeSpace("xs", 2))
        end
        local press = try.press
        try._onBar = on
        if press ~= nil then
            call(press, "ClearAllPoints")
            if on then
                call(press, "SetPoint", "TOPLEFT", try, "TOPLEFT", 0, 0)
                call(press, "SetPoint", "BOTTOMRIGHT", try, "BOTTOMRIGHT", 0, 0)
            else
                call(press, "SetPoint", "LEFT", try, "LEFT", 0, 0)
                -- Off the bar the press sizes itself again.
                call(try, "Refresh")
            end
        end
        if try.warning then call(try.warning, on and "Hide" or "Show") end
        if on and press and not self._warningHover then
            -- The warning (or the surface's own tip) is what a click may meet: the hover's
            -- body, in white. This hover replaces the press's own reason-only one (its
            -- SetOwner wipes those lines), so it carries the press's reason itself, and drops
            -- the warning while that reason stands: a greyed press takes no click.
            local function greyedReason()
                if type(press.IsUIEnabled) ~= "function" or press:IsUIEnabled() then
                    return nil
                end
                if type(press.Reason) ~= "function" then return nil end
                return press:Reason()
            end
            self._warningHover = UI.AttachTooltip(press, {
                captionFn = function() return try:Words() end,
                bodyFn = function()
                    if greyedReason() ~= nil then return nil end
                    return try:TipText()
                end,
                reasonFn = greyedReason,
            })
        end
        return true
    end

    -- The press that speaks for this row on a bar: the try press.
    function frame:BarPress()
        return self.tryMechanism and self.tryMechanism.press or nil
    end

    -- What the try press needs: its caption plus its padding (item 9e). nil while the
    -- row offers no try press. The bar measures the press itself for its mechanism
    -- slot; this answers for a caller that asks the row.
    function frame:BarPressWidth()
        local try = self.tryMechanism
        local press = try and try.press
        if press == nil then return nil end
        local ok, shown = call(try, "IsShown")
        if ok and shown == false then return nil end
        local need = captionNeed(press)
        if need > 0 then return need end
        return ownWidth(press)
    end

    -- A ROW HOLDING A TASK SAYS THE FIGHT ON ITS BAR, as a press does, and gives its
    -- instruction back after over the task it holds then; the fight never takes it.
    if type(frame.RegisterEvent) == "function" then
        for i = 1, #CONFIRM_EVENTS do
            pcall(frame.RegisterEvent, frame, CONFIRM_EVENTS[i])
        end
    end
    call(frame, "SetScript", "OnEvent", function(self, event)
        if event == "PLAYER_REGEN_DISABLED" then
            st.fight = true
        elseif event == "PLAYER_REGEN_ENABLED" then
            st.fight = nil
        else
            return
        end
        if st.phase == "armed" then self:RenderGuided() end
    end)

    frame:Refresh()
    return frame
end

function UI.ConfirmButton(parent, opts)
    opts = options(opts) or {}
    if type(opts.revalidate) ~= "function" then
        return refuseBuild(opts, "NO_REVALIDATE")
    end
    local mechanism = opts.mechanism
    if not MECHANISMS[mechanism] then return refuseBuild(opts, "NO_MECHANISM") end
    if mechanism == MECHANISM_INSECURE and type(opts.perform) ~= "function"
        and type(opts.stages) ~= "table" then
        return refuseBuild(opts, "NO_PERFORM")
    end
    if mechanism == MECHANISM_GUIDED then
        if type(opts.guided) ~= "table" then return refuseBuild(opts, "NO_GUIDED") end
        return buildGuidedRow(parent, opts)
    end

    local frame = UI.Button(parent, {
        kind = opts.kind or "primary", width = opts.width, height = opts.height,
        point = opts.point, key = opts.key, fallback = opts.fallback,
        template = opts.template,
        -- The press sounds where the confirm path takes the click, once.
        sound = false,
    })
    if not frame then return nil end

    local st = {
        button = frame, family = opts.family, calls = opts.calls,
        notReadyText = function() return UI.NotReadyText(opts.family) end,
        mechanism = mechanism, revalidate = opts.revalidate, perform = opts.perform,
        stages = opts.stages, quote = opts.quote,
        describe = opts.describe, outcome = opts.outcome, onRefresh = opts.onRefresh,
        onReview = opts.onReview,
        diffPanel = opts.diffPanel, stateView = opts.stateView,
        actionBar = type(opts.actionBar) == "table" and opts.actionBar or nil,
        onMechanismChanged = opts.onMechanismChanged,
        captionId = opts.caption, key = opts.key, fallback = opts.fallback,
        -- The caption the press was built with, which a completing stage replaces
        -- for a while: the words the player knows this action by.
        baseCaptionId = opts.caption,
        -- `opts.failureSentence(code)`: the surface's own sentence for a code its lane
        -- refuses with, asked before the registry's (failureSentence).
        failureSentence = type(opts.failureSentence) == "function" and opts.failureSentence
            or nil,
        -- `opts.freshnessFromRevalidate`: this press's revalidate re-reads its WHOLE input
        -- live and stops on any change, so the age of the context it was armed with
        -- proves nothing more: no stale presentation at the arm or the click.
        freshnessFromRevalidate = opts.freshnessFromRevalidate == true,
        -- `opts.freshnessMax`: this press's own freshness bound, seconds or a function
        -- answering them (nil for the kit's), read at the arm and the click.
        freshnessMax = opts.freshnessMax,
        -- `opts.drawSettle`: true, or a function answering it, for a press drawn not ready
        -- while a settle of its own stands (confirmKit.armSettleDraw).
        drawSettle = opts.drawSettle,
        -- `opts.quietWait`: seconds, or a function answering them (nil for none), a wait on
        -- the game stands drawn on the press alone before its bar names it (enterPending).
        quietWait = opts.quietWait,
        -- `opts.unknownHold()`: the surface's own hover for a press held on an unconfirmed
        -- outcome, as a locale key and its text, or nil for the kit's (holdUnknown).
        unknownHold = type(opts.unknownHold) == "function" and opts.unknownHold or nil,
        -- `opts.figuresOf(ctx)`: what a click on this context acts on, as one value, or nil
        -- for none to hold (confirmKit.noteStood).
        figuresOf = type(opts.figuresOf) == "function" and opts.figuresOf or nil,
        -- `opts.stillWatching(ctx)`: true while the action's own lane still follows what a
        -- click on this context handed the game; the pending deadline settles nothing then.
        stillWatching = type(opts.stillWatching) == "function" and opts.stillWatching or nil,
        -- `opts.refusalStands(ctx)`: false where the action's own lane does not take a refusal
        -- of this press's calls as its own; unset, every attributed refusal stands.
        refusalStands = type(opts.refusalStands) == "function" and opts.refusalStands or nil,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st
    -- Press timings: a greyed press's mouse-down and its surface leaving view, on the two
    -- clients that keep them.
    if confirmKit.TIMED[opts.family] and UI.PressTimingsOn()
        and type(frame.HookScript) == "function" then
        pcall(frame.HookScript, frame, "OnMouseDown", confirmKit.onPressDown)
        pcall(frame.HookScript, frame, "OnHide", confirmKit.onPressHidden)
    end

    -- ENABLING GOES THROUGH THE CONFIRM STATE. A press greyed for a fight stays greyed
    -- until the fight ends (PLAYER_REGEN_ENABLED clears `st.fight`), whoever asks; a
    -- client whose lockdown already lifted lets it through, so a missed event strands
    -- nothing. A reason the request cleared is put back: a greyed press always says
    -- why. A stopped press's caption follows whether it is offered (syncStopCaption).
    local plainSetUIEnabled = frame.SetUIEnabled
    function frame:SetUIEnabled(enabled)
        -- What was last asked, which a press drawn not ready gets back when it is ready.
        st.wantEnabled = enabled and true or false
        if enabled and st.fight and inCombat() then
            -- No client call on a press that is already greyed.
            if self:IsUIEnabled() then plainSetUIEnabled(self, false) end
            if self:Reason() == nil then self._reasonId = "IN_COMBAT" end
            confirmKit.syncStopCaption(self, st, false)
            return false
        end
        if enabled and confirmKit.notReady(st) then
            if self:IsUIEnabled() then plainSetUIEnabled(self, false) end
            if self:Reason() == nil then
                self._reasonKey, self._reasonFallback = confirmKit.NOT_READY_KEY,
                    st.notReadyText
            end
            confirmKit.syncStopCaption(self, st, false)
            return false
        end
        if not enabled and self._reasonKey == confirmKit.NOT_READY_KEY then
            self._reasonKey, self._reasonFallback = nil, nil
        end
        local result = plainSetUIEnabled(self, enabled)
        confirmKit.syncStopCaption(self, st, enabled and true or false)
        if enabled then confirmKit.noteDrawn(self, st) end
        return result
    end

    -- DRAWN NOT READY BY ITS SURFACE: while `on`, an enable this press is asked for greys
    -- it under its own caption, saying so on its hover, and letting go gives back whatever
    -- was last asked. Only the drawing moves; no click is taken or made.
    function frame:SetNotReady(on)
        on = on and true or nil
        if st.notReady == on then return false end
        st.notReady = on
        confirmKit.applyReady(self, st)
        return true
    end

    if opts.caption ~= nil then setCaption(frame, opts.caption) end

    -- THE SINGLE OnClick INSTALLATION, and the outer pcall is the containment
    -- section 9.4 step 7 names: a raise inside a protected call must not propagate
    -- into the client's own frame dispatch, where the player sees a Lua error
    -- instead of a sentence.
    call(frame, "SetScript", "OnClick", function(self)
        if not self:IsUIEnabled() then return end
        local ok, err = pcall(onConfirmClick, self)
        if ok then return end
        st.faultMessage = tostring(err)
        settle(self, st, "failed", "perform_raised")
    end)

    -- Combat is watched rather than polled, so a button armed before a pull is
    -- disabled the moment it starts and re-armed when it ends. Each registration is
    -- its own pcall: RegisterEvent RAISES on an event this client does not publish.
    if type(frame.RegisterEvent) == "function" then
        for i = 1, #CONFIRM_EVENTS do
            pcall(frame.RegisterEvent, frame, CONFIRM_EVENTS[i])
        end
        if st.stages ~= nil then
            for i = 1, #st.stages do
                local await = st.stages[i].awaitEvents
                for j = 1, (await and #await or 0) do
                    pcall(frame.RegisterEvent, frame, await[j])
                end
                local fail = st.stages[i].failEvents
                for j = 1, (fail and #fail or 0) do
                    pcall(frame.RegisterEvent, frame, fail[j])
                end
                local finish = st.stages[i].finishEvents
                for j = 1, (finish and #finish or 0) do
                    pcall(frame.RegisterEvent, frame, finish[j])
                end
            end
        end
    end
    call(frame, "SetScript", "OnEvent", function(self, event, ...)
        if event == "PLAYER_REGEN_DISABLED" then
            st.fight = true
            -- A press the game has, or whose action already ended, is greyed by that
            -- and keeps its own line: no fight reason the fight's end could not take
            -- back without offering it.
            if st.phase == "armed" or st.phase == "review" or st.phase == "stale"
                or st.phase == "idle" then
                self:SetReason("IN_COMBAT")
            end
            -- The line says why the press greyed.
            if st.phase == "armed" or st.phase == "review" or st.phase == "stale" then
                renderState(st, "combat")
            end
            return
        end
        if event == "PLAYER_REGEN_ENABLED" then
            st.fight = nil
            if st.ctx ~= nil and st.phase ~= "done" and st.phase ~= "pending"
                and st.phase ~= "blizzard_confirm" then
                st.arming = true
                self:SetReason(nil)
                -- A press held by its own state stays held after the fight.
                if st.hold ~= nil then self:SetReason(st.hold.key, st.hold.text) end
                -- A stop keeps the words its next click acts on.
                if st.phase == "review" and st.reviewDiff ~= nil
                    and type(st.onReview) == "function" then
                    surfaceReviewCaption(self, st.reviewDiff)
                elseif st.phase == "review" and st.reviewDiff ~= nil
                    and not (st.stages ~= nil and st.stageIndex > 1) then
                    confirmKit.reviewCaption(self, st, st.reviewDiff)
                elseif st.phase == "stale" then
                    setCaption(self, "REFRESH")
                else
                    restoreCaption(self, st)
                end
                st.arming = nil
                confirmKit.noteDrawn(self, st)
            end
            -- The combat line comes down with the fight, where this press put it.
            local bar = st.actionBar
            if type(bar) == "table" and type(bar.State) == "function"
                and bar:State() == "combat" and bar:Primary() == self then
                syncBar(st)
            end
            return
        end
        -- The house closed: no wait of this press's family measures the game any more.
        if event == "AUCTION_HOUSE_CLOSED" then confirmKit.dropWait(st.family) end
        onStageEvent(self, st, st.generation, event, ...)
    end)

    -- Arms the button. NEVER triggers a click, and REFUSES a task another live button
    -- holds (the window and the dock instance of one surface: two armed buttons is two
    -- hardware events aimed at one purchase).
    --
    -- REFUSES WHILE AN ACTION IS IN FLIGHT (`false, "in_flight"`: pending, or waiting on
    -- the game's window), with no generation bump, so a repaint cannot void the call's
    -- observation window or offer a second press inside it. A review of the SAME task
    -- answers `false, "review"` and keeps its difference; another task clears it. A
    -- stale button accepts (a fresh reading is the way out); a surface abandoning a
    -- review calls Disarm first.
    function frame:SetContext(ctx)
        if type(ctx) ~= "table" then return false end
        if st.phase == "pending" or st.phase == "blizzard_confirm" then
            return false, "in_flight"
        end
        local was = st.phase
        local uid = ctx.taskUid
        if st.phase == "review" and st.reviewDiff ~= nil and uid ~= nil
            and uid == st.taskUid then
            return false, "review"
        end
        if uid ~= nil then
            local holder = armedByTask[uid]
            if holder ~= nil and holder ~= self then
                self:SetReason("UI_CONFIRM_TASK_HELD", UI.TaskHeldText())
                return false, "task_held"
            end
        end
        releaseTask(st)
        bumpGeneration(st)
        st.finishing, st.finished, st.byWheel = nil, nil, nil
        st.ctx, st.taskUid = ctx, uid
        st.stageIndex = 1
        st.faultMessage = nil
        st.reviewDiff = nil
        -- When this arm happened, which is what step 4 falls back to for a context
        -- that declares no reading of its own.
        st.armedAt = frameNow()
        confirmKit.noteShown(st, ctx)
        -- Back to the caller's own caption. A two-stage purchase left the completing
        -- caption standing, and the NEXT task must not open reading "Complete
        -- purchase" over an action nobody has started.
        st.captionId = opts.caption
        if uid ~= nil then armedByTask[uid] = self end
        clearDiff(st)
        st.hold = nil
        -- The player's pick of another row ends the wait the last click opened: `ctx.picked`,
        -- or `ctx.playerPick` from a surface whose pick still stands the dwell.
        if (ctx.picked == true or ctx.playerPick == true)
            and confirmKit.waitKey(ctx) ~= confirmKit.waitTask[st.family] then
            confirmKit.dropWait(st.family)
        end
        st.arming = true
        self:SetReason(nil)
        if UI.IsUnknownLatched(uid) then
            st.arming = nil
            st.phase = "review"
            confirmKit.holdUnknown(self, st)
            renderState(st, "unknown")
            return true, "review_only"
        end
        local asOf = tonumber(ctx.asOf)
        local now = frameNow()
        if not confirmKit.liveInputs(st, ctx) and asOf ~= nil and now ~= nil
            and (now - asOf) > confirmKit.freshnessMax(st) then
            st.arming = nil
            self:SetStale()
            return true, "stale"
        end
        st.phase = "armed"
        confirmKit.noteStood(st, was, ctx)
        restoreCaption(self, st)
        renderState(st, "ready")
        confirmKit.armSettleDraw(st)
        -- An arm in a fight stays greyed under the combat line; the fight's end gives
        -- it back as ever.
        if inCombat() then
            st.fight = true
            self:SetReason("IN_COMBAT")
            renderState(st, "combat")
        end
        st.arming = nil
        confirmKit.noteDrawn(self, st)
        if type(st.describe) == "function" then pcall(st.describe, ctx) end
        return true
    end

    -- The stale presentation: the sentence goes on the STATE LINE, never through
    -- SetReason, which would grey the press the player must use to refresh. The click
    -- routes to the surface's refresh phase; the press says "Refresh", and a difference
    -- drawn from the old reading goes.
    function frame:SetStale()
        st.phase = "stale"
        st.hold = nil
        if st.reviewDiff ~= nil then
            st.reviewDiff = nil
            clearDiff(st)
        end
        setCaption(self, "REFRESH")
        renderState(st, "stale", nil, "error")
        self:SetUIEnabled(true)
        return true
    end

    -- Stands the press down, and a difference it showed goes too (its Review press
    -- would click a disarmed button). A held press is let go.
    function frame:Disarm(reasonKey)
        bumpGeneration(st)
        releaseTask(st)
        st.finishing, st.finished, st.byWheel = nil, nil, nil
        st.ctx, st.phase = nil, "idle"
        st.reviewDiff = nil
        clearDiff(st)
        -- The context opened the stages: a press left past the first with none would read
        -- the completing caption over a click with nothing to complete.
        if st.stageIndex ~= 1 then
            st.stageIndex = 1
            st.captionId = opts.caption
            restoreCaption(self, st)
        end
        local held = st.hold ~= nil
        st.hold = nil
        if reasonKey == "IN_COMBAT" then
            -- The window stands an idle press down for a fight (Window.lua
            -- OnUIWindowCombatStart): the line says so under its own title.
            st.fight = true
            self:SetReason(reasonKey)
            renderState(st, "combat")
        elseif reasonKey ~= nil then
            self:SetReason(reasonKey)
            renderState(st, "disarmed", {
                becauseResolver = function() return self:Reason() or UI.DisarmedText() end,
            })
        else
            if held then self:SetReason(nil) end
            renderState(st, "idle")
        end
        return true
    end

    -- The action bar this press renders through (spec section 2.4, item 1): its
    -- state line and its mounted diff panel, in preference to the state view — which
    -- keeps hearing what it always heard, for a surface that passes one. The bar's
    -- own SetPrimary attaches; nil detaches.
    function frame:AttachActionBar(bar)
        st.actionBar = type(bar) == "table" and bar or nil
        if st.actionBar ~= nil then syncBar(st) end
        return true
    end
    function frame:ActionBar() return st.actionBar end

    -- The observation seam. A surface that has SEEN what happened settles the
    -- outcome here; nothing else in this file can, and no timer ever does anything
    -- but classify.
    function frame:Settle(result, code) return settle(self, st, result, code) end

    -- A keyed press's words for what its next click lists (`fn` answers them, nil goes
    -- back to the key): rewritten now unless a state of the press's own holds the caption.
    function frame:SetCaptionWords(fn)
        if type(fn) ~= "function" then fn = nil end
        if st.captionWords == fn then return false end
        st.captionWords = fn
        if st.phase == "idle" or st.phase == "armed" then restoreCaption(self, st) end
        return true
    end

    -- Every caption this press can wear, for the bar that holds its slot at one width.
    function frame:CaptionFamily(visit)
        if st.baseCaptionId ~= nil then
            confirmKit.captionFamily(st.baseCaptionId, visit)
        else
            visit(confirmKit.ownCaptionText(st))
            if st.key ~= nil then visit(label(st.key, st.fallback)) end
            visit(UI.ConfirmCaption("REFRESH"))
        end
        if st.stages ~= nil and #st.stages > 1 then
            visit(UI.ConfirmCaption("COMPLETE_PURCHASE"))
        end
        if type(st.onReview) == "function" then
            visit(UI.DiffReviewCaption())
            visit(UI.DiffNextListingCaption())
        end
    end

    -- Its surface moved it on screen: from any state a click acts from, the next click acts only
    -- once it has stood where it now stands (confirmKit.dwell), its context and words kept.
    -- Answers whether it was held.
    function frame:Dwell()
        if st.phase ~= "armed" and st.phase ~= "review" and st.phase ~= "stale" then return false end
        confirmKit.dwell(st)
        return true
    end

    function frame:Phase() return st.phase end
    function frame:Mechanism() return st.mechanism end
    function frame:Context() return st.ctx end
    function frame:Stage() return st.stageIndex end

    function frame:PendingDeadline() return st.deadline end
    function frame:FaultMessage() return st.faultMessage end

    frame:SetUIEnabled(true)
    return frame
end

-- ── The auction bar key ─────────────────────────────────────────────────────
--
-- The key the player may bind to the auction bar (Bindings.xml, unbound by default)
-- presses the bar's primary through the handler its single OnClick installation put
-- there, inside the key's own hardware event: every step of onConfirmClick (the dwell,
-- combat, freshness, the unknown latch, the final revalidation) runs exactly as for the
-- mouse. It presses only the PLAIN press of an auction family, armed, offered and on
-- screen. A stop of any kind (the difference's own press, a review, "Buy at new
-- price"), a stale or greyed press, a guided row and its try press, a purchase's second
-- stage, and two such presses on screen at once leave the key doing nothing: whatever
-- stopped is the mouse's to decide.
confirmKit.KEY_CAPTIONS = { buy = "BUY_NEXT", post = "POST_NEXT", cancel = "CANCEL_NEXT" }

function confirmKit.keyPressable(button, st, notReady)
    local caption = confirmKit.KEY_CAPTIONS[st.family]
    if caption == nil or st.captionId ~= caption or st.mechanism ~= MECHANISM_INSECURE then
        return false
    end
    if st.phase ~= "armed" or st.hold ~= nil or st.reviewDiff ~= nil or st.fight then
        return false
    end
    local bar = st.actionBar
    if type(bar) ~= "table" or type(bar.Primary) ~= "function" or bar:Primary() ~= button then
        return false
    end
    local panel = bar.diffPanel
    if type(panel) == "table" and type(panel.Diff) == "function" and panel:Diff() ~= nil then
        return false
    end
    if type(button.IsUIEnabled) ~= "function" then return false end
    -- `notReady`: a press its surface draws not ready, and nothing else greys, counts too.
    if not button:IsUIEnabled() and not (notReady and st.notReady and st.wantEnabled ~= false) then
        return false
    end
    local seen, visible = call(button, "IsVisible")
    if not (seen and visible == true) then return false end
    local read, text = call(button, "GetText")
    return read and text == UI.ConfirmCaption(caption)
end

-- Whether any key the client names for the auction bar binding is the mouse wheel, with
-- or without a modifier. The binding's body cannot tell which of its keys fired it.
function confirmKit.wheelBound()
    local bound = rawget(_G, "GetBindingKey")
    if type(bound) ~= "function" then return false end
    local function wheel(read, ...)
        if not read then return false end
        for index = 1, select("#", ...) do
            local key = select(index, ...)
            if type(key) == "string" and key:upper():find("MOUSEWHEEL", 1, true) then
                return true
            end
        end
        return false
    end
    return wheel(pcall(bound, "BBB_PRESS_AUCTION_BAR", true))
end

-- A listing Watch found is never bought through a key the wheel shares, and the player is
-- told why once for the listing. Answers whether the wheel shares the key.
function confirmKit.wheelRule(dwell)
    if not confirmKit.wheelBound() then return false end
    if type(dwell) == "table" and not dwell.wheelSaid and type(BBB.Print) == "function" then
        dwell.wheelSaid = true
        pcall(BBB.Print, BBB, label("SHOP_WATCH_WHEEL_KEY",
            "Keys bound with the mouse wheel won't buy, so a scroll can't. Click Buy next."))
    end
    return true
end

-- Over a listing Watch found whose press its surface draws not ready (its dwell, a shut
-- gate), the key buys nothing and moves no dwell: it is the player answering the listing,
-- unless the wheel shares the key.
function confirmKit.keyOverHeldWatch()
    local held = nil
    for button, st in pairs(confirmState) do
        if confirmKit.keyPressable(button, st, true) and type(st.ctx) == "table"
            and type(st.ctx.watchDwell) == "table" then
            if held ~= nil then return end
            held = st.ctx.watchDwell
        end
    end
    if held ~= nil and not confirmKit.wheelRule(held) then held.pressedAt = frameNow() end
end

-- Press the one plain auction press on screen; answers whether one was pressed.
-- `watchOnly` presses it only over a listing Watch found.
function UI.PressAuctionBar(watchOnly)
    local found = nil
    for button, st in pairs(confirmState) do
        if confirmKit.keyPressable(button, st) then
            if found ~= nil then return false end
            found = button
        end
    end
    if found == nil then
        confirmKit.keyOverHeldWatch()
        -- Over a Cancel next that waits, the check behind it gives way (UI/CancelScan.lua).
        if type(BBB.CancelScanDeadPress) == "function" then pcall(BBB.CancelScanDeadPress, BBB) end
        return false
    end
    local foundState = confirmState[found]
    local ctx = type(foundState.ctx) == "table" and foundState.ctx or {}
    local dwell = ctx.watchDwell
    if watchOnly and dwell == nil then return false end
    if dwell ~= nil and confirmKit.wheelRule(dwell) then return false end
    -- Nor does a scroll answer an item the surface picked by itself (`ctx.unasked`, its test).
    if type(ctx.unasked) == "function" and confirmKit.wheelBound() then
        local asked, unasked = pcall(ctx.unasked, ctx)
        if not asked or unasked == true then return false end
    end
    local ok, handler = call(found, "GetScript", "OnClick")
    if not ok or type(handler) ~= "function" then return false end
    -- A key the wheel shares begins a purchase and never finishes one, so a scroll buys no
    -- stack: Complete purchase waits for a click (confirmKit.finish).
    foundState.keyIsWheels = confirmKit.wheelBound() or nil
    handler(found, "LeftButton", false)
    foundState.keyIsWheels = nil
    return true
end

-- The phases in which a press stands offered, or acts.
confirmKit.OFFERED_PHASES = { armed = true, stale = true, review = true, pending = true,
    blizzard_confirm = true }

--- Whether a press of a family `families` names (`{ buy = true, ... }`) stands offered
--- or acting on screen anywhere the addon draws one, the guided row included: an armed
--- press holds its task in `armedByTask`, one a task.
function UI.ConfirmPressOnOffer(families)
    if type(families) ~= "table" then return false end
    for _, button in pairs(armedByTask) do
        local st = confirmState[button]
        if st ~= nil and families[st.family] == true and confirmKit.OFFERED_PHASES[st.phase] then
            local seen, visible = call(button, "IsVisible")
            if seen and BBB.PlainValue(visible) == true then return true end
        end
    end
    return false
end
