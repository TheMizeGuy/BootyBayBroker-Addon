-- The confirmation widgets: `UI.ConfirmButton` and its mechanism ladder, `UI.TryMechanismRow`,
-- `UI.DiffPanel` and `UI.ActionBar`. Loads right after `UI/Widgets.lua`, whose private kit
-- (`UI._kit`) it takes.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- The auction bar's key (`BBB_PRESS_AUCTION_BAR` in Bindings.xml). Defined before the kit check,
-- because the client loads the XML whatever this file reached. A `/run` macro or another addon can
-- call it too, and a call the client refuses there would count against the whole action family. So
-- it presses nothing without `down` and a key bound to it. Where the binding's first key is empty,
-- a later one counts only over a listing Watch found.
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

local label = BBB.LocaleLabel

-- Taken off `UI` so that no other file or addon reaches the raw text sink through it.
local kit = UI._kit
UI._kit = nil
if type(kit) ~= "table" then return end
local ctl, call, options, anchor = kit.ctl, kit.call, kit.options, kit.anchor
local createFrame, applyText, paintText = kit.createFrame, kit.applyText, kit.paintText
local themeSpace, themeRow, stateGlyph = kit.themeSpace, kit.themeRow, kit.stateGlyph
local lineHeightOf, moneyWidthListener = kit.lineHeightOf, kit.moneyWidthListener

-- ── The confirmation half ───────────────────────────────────────────────────
--
-- Every action needs the player's own click, after a last re-check that stops and shows what
-- changed. `perform` is called only in `onConfirmClick` and never kept on a frame, so no timer or
-- event can reach it. `revalidate` reads caches only, because the auction house answers after the
-- click. The game's own confirmation is never hidden or clicked.

-- Seconds. Past this age the press reads stale and its click refreshes the list instead of acting.
UI.CONFIRM_FRESHNESS_MAX = 30

-- Seconds a press must stand armed before a click acts on it, so the second click of a double-click
-- cannot act on a listing the player has not seen.
UI.CONFIRM_SETTLE_SECONDS = 0.4

-- Seconds without an answer before an outcome is recorded as `unknown`. A deadline the client
-- itself gives (the modern commodity quote) wins.
UI.CONFIRM_PENDING_TIMEOUT = 10

-- Seconds. A refusal is ours only when the client names this addon and a call the family makes;
-- this keeps an old one from being read as this click's.
UI.CONFIRM_REFUSAL_WINDOW = 1.0

-- Seconds after a click in which the game's answer may still finish the purchase that click began.
-- Later, only another click on the completing press pays.
UI.CONFIRM_FINISH_SECONDS = 3

-- ── The confirmation vocabularies ───────────────────────────────────────────
--
-- Functions, so that a word is looked up when it is drawn; test_locales reads each key beside its
-- literal fallback.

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
    -- After a stop on a moved price: the next click acts at the price the difference shows, after
    -- its own re-check.
    BUY_NEW_PRICE = function() return label("UI_CONFIRM_BUY_NEW_PRICE", "Buy at new price") end,
    POST_NEW_PRICE = function()
        return label("UI_CONFIRM_POST_NEW_PRICE", "Post at new price")
    end,
    IN_COMBAT = function()
        return label("UI_CONFIRM_IN_COMBAT", "not while you are in combat.")
    end,
    -- The caption of a stale press, whose click only re-reads the list. `STALE` is the state line's
    -- sentence, never a caption.
    REFRESH = function() return label("UI_CONFIRM_REFRESH", "Refresh") end,
    STALE = function()
        return label("UI_CONFIRM_STALE", "refresh the list, then press again.")
    end,
    -- Only records the player's own sale, so it is no action verb.
    MARK_SOLD = function() return label("UI_CONFIRM_MARK_SOLD", "Mark as sold") end,
}

-- nil for an unknown id, so a mistyped id never reaches the player as text.
function UI.ConfirmCaption(id)
    local entry = type(id) == "string" and CONFIRM_CAPTIONS[id] or nil
    if not entry then return nil end
    return entry()
end

-- Every reason a revalidation may give. Add a new one here with its locale key; never pass a
-- sentence.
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
    -- From the cancel scan (`IDENTITY_REASONS` in `AHCancel.lua`). `time_left_changed` is the
    -- listing's own clock moving to a shorter band.
    bid_changed = function()
        return label("UI_DIFF_REASON_BID_CHANGED",
            "a bid landed on that listing before this could be confirmed.")
    end,
    time_left_changed = function()
        return label("UI_DIFF_REASON_TIME_LEFT_CHANGED",
            "the time left on that listing changed before this could be confirmed.")
    end,
    price_unreadable = function()
        return label("UI_DIFF_REASON_PRICE_UNREADABLE",
            "the price in the box could not be read, so nothing was posted.")
    end,
}

-- Whether this one task expired while its list is still current: the arm check answers `plan_stale`
-- for both. `WorkflowTasks` answers nothing for an expired list.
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

function UI.DiffReasonText(reason, taskUid)
    if reason == "plan_stale" and taskExpired(taskUid) then
        return label("UI_DIFF_REASON_TASK_EXPIRED",
            "this task's time ran out; a new task list replaces it.")
    end
    local entry = type(reason) == "string" and DIFF_REASONS[reason] or nil
    if not entry then return nil end
    return entry()
end

-- Titles say what changed; `UI.DiffReasonText` says what it means. A reason with no title here
-- takes `UI.DiffTitle`.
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
        -- No sentence of its own: the title and the difference row both name the auction price.
        auction_price_changed = function()
            return label("UI_DIFF_TITLE_AUCTION_PRICE", "Auction price changed")
        end,
    }

    function UI.DiffReasonTitle(reason, taskUid)
        if reason == "plan_stale" and taskExpired(taskUid) then
            return label("UI_DIFF_TITLE_TASK_EXPIRED", "This task expired")
        end
        local entry = type(reason) == "string" and DIFF_REASON_TITLES[reason] or nil
        if entry == nil then return UI.DiffTitle() end
        return entry()
    end
end

-- The only keys a difference row may carry; a field without a label is not drawn.
local DIFF_FIELD_LABELS = {
    unitPrice = function() return label("DIFF_FIELD_UNIT_PRICE", "Unit price") end,
    totalPrice = function() return label("DIFF_FIELD_TOTAL_PRICE", "Total price") end,
    qty = function() return label("DIFF_FIELD_QTY", "Quantity") end,
    item = function() return label("DIFF_FIELD_ITEM", "Item") end,
    variant = function() return label("DIFF_FIELD_VARIANT", "Variant") end,
    realm = function() return label("DIFF_FIELD_REALM", "Realm") end,
    slot = function() return label("DIFF_FIELD_SLOT", "Listing") end,
    funds = function() return label("DIFF_FIELD_FUNDS", "Your money") end,
    cap = function() return label("DIFF_FIELD_CAP", "Max price") end,
    planFreshness = function() return label("DIFF_FIELD_PLAN_FRESHNESS", "Task list age") end,
    bid = function() return label("DIFF_FIELD_BID", "Bid") end,
    recipient = function() return label("UI_COL_FOR", "For") end,
    subject = function() return label("DIFF_FIELD_SUBJECT", "Subject") end,
    message = function() return label("DIFF_FIELD_MESSAGE", "Message") end,
    -- What one unit lists for at auction, never what the vendor pays.
    auctionUnit = function() return label("DIFF_FIELD_AUCTION_UNIT", "Auction price, each") end,
}

-- How a field renders when the caller gives no `kind`.
UI.DIFF_FIELD_KINDS = {
    unitPrice = "money", totalPrice = "money", funds = "money", cap = "money",
    bid = "money", auctionUnit = "money", qty = "count", planFreshness = "count",
    item = "text", variant = "text", realm = "text", slot = "text",
    recipient = "text", subject = "text", message = "text",
}

-- What a guided row tells the player to do. `GENERIC` serves a family with no text of its own.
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
    -- Each names the tab in that house's own frame, short enough for the dock's compact column. The
    -- buy texts promise no update: a purchase made in the house's frame is not always visible to
    -- this list (a commodity's event names neither item nor quantity).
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
    -- Shown to a player already standing at the merchant.
    VENDOR_SELL = function()
        return label("VENDOR_GUIDED_SALE", "right-click it in your bags to sell it.")
    end,
}

function UI.GuidedText(id)
    local entry = type(id) == "string" and GUIDED_TEXTS[id] or nil
    if not entry then return nil end
    return entry()
end

-- Why a confirmation button was not built, shown where the button would stand.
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

function UI.DiffTitle()
    return label("UI_DIFF_TITLE", "Something changed")
end

function UI.DiffReviewCaption()
    return label("UI_DIFF_REVIEW", "Check the new numbers")
end

-- For a stop on a listing that is gone: the click only shows the next listing and never acts on it.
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

-- `UI.RefusedNext` follows a title and a colon on the bar; this one stands alone, so it starts with
-- a capital.
function UI.RefusedNextStep()
    return label("UI_REFUSED_NEXT_STEP",
        "You can still do it yourself, and this list updates.")
end

-- Names the blocked press by its caption, never by the family token or the client's event name.
function UI.RefusedBecauseText(caption)
    if type(caption) == "string" and caption ~= "" then
        return BBB.FormatLabel("UI_REFUSED_BECAUSE", "the game blocked the addon's %s press.",
            caption)
    end
    return label("UI_REFUSED_BECAUSE_PRESS", "the game blocked the addon's press.")
end

-- Short enough to stand beside its title in the dock's compact column.
function UI.BlizzardConfirmText()
    return label("UI_STATE_BLIZZARD_CONFIRM", "nothing goes ahead until you answer it.")
end

-- The click only moves the family up one rung; the named action is still a separate press.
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

-- `unknown` must never read as refused: that would invite the player to buy again by hand. `idle`
-- and `ready` have no title.
local ACTION_TITLES = {
    pending = function() return label("UI_ACTION_TITLE_PENDING", "Waiting for the game") end,
    blizzard_confirm = function()
        return label("UI_ACTION_TITLE_ASK", "Answer the game's window")
    end,
    review = UI.DiffTitle,
    stale = function()
        -- Short enough to stand beside the dock's presses.
        return label("UI_ACTION_TITLE_STALE", "Numbers out of date")
    end,
    unknown = function() return label("UI_ACTION_TITLE_UNKNOWN", "Not confirmed") end,
    refused = UI.RefusedTitle,
    -- Heads permanent limits, instructions and passing stops alike, so it must not promise a resume
    -- ("Paused") or a limit ("Not available").
    disarmed = function() return label("UI_ACTION_TITLE_DISARMED", "Not done") end,
    blocked = function() return UI.StatusWord("blocked") end,
    guided = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end,
    done = function() return label("UI_ACTION_TITLE_DONE", "Done") end,
    combat = function() return label("UI_ACTION_TITLE_COMBAT", "In combat") end,
}

function UI.ActionTitle(kind)
    local entry = type(kind) == "string" and ACTION_TITLES[kind] or nil
    if entry == nil then return nil end
    return entry()
end

function UI.PendingText()
    return label("UI_ACTION_PENDING_BECAUSE",
        "the game has not answered yet; nothing else will be pressed.")
end

-- True because `PLAYER_REGEN_ENABLED` hands every greyed press back. Nothing acts on its own then.
function UI.CombatText()
    return label("UI_ACTION_COMBAT_BECAUSE", "this works again when the fight ends.")
end

-- ── The mechanism registry (per family, flavor and house generation) ────────
--
-- What the client lets a click call: `SendMail` is protected, the modern house's buy and cancel are
-- since 9.1.5, and `PickupContainerItem` runs only untainted (`docs/addon/tasks.md`). A family
-- missing here is guided, because a guessed plain call raises ADDON_ACTION_FORBIDDEN on the first
-- click.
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

-- Clients on which these plain calls are known to work or cost nothing to try, although their house
-- generation starts guided. A refusal still brings the guided row.
local CLIENT_MECHANISM_DEFAULTS = {
    forever = { buy = MECHANISM_INSECURE, post = MECHANISM_INSECURE,
        cancel = MECHANISM_INSECURE, mail = MECHANISM_INSECURE },
    retail = { cancel = MECHANISM_INSECURE },
}

-- The record of what a client allowed is the registry's (`Actions.lua`); only the defaults are
-- here. A default must never be more permissive than the registry's, or a surface builds a button
-- the arm gate refuses.
local function currentGeneration()
    if type(BBB.AuctionGeneration) ~= "function" then return "unknown" end
    local ok, value = pcall(BBB.AuctionGeneration, BBB)
    if ok and type(value) == "string" then return value end
    return "unknown"
end

-- nil when `Actions.lua` never loaded; the caller then uses this file's stricter defaults.
local function registryAnswer(method, ...)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end

-- nil for a house the addon cannot identify, which gets the generic sentence.
local FAMILY_GUIDED = {
    buy = { legacy = "BUY_LEGACY", modern = "BUY_MODERN" },
    post = { legacy = "POST_LEGACY", modern = "POST_MODERN" },
    cancel = { legacy = "CANCEL", modern = "CANCEL", unknown = "CANCEL" },
    vendor_sell = { legacy = "VENDOR_SELL", modern = "VENDOR_SELL", unknown = "VENDOR_SELL" },
}

function UI.GuidedTextFor(family)
    local row = type(family) == "string" and FAMILY_GUIDED[family] or nil
    if row == nil then return nil end
    local id = row[currentGeneration()]
    if id == nil then return nil end
    return UI.GuidedText(id)
end

function UI.MechanismDefault(family, generation)
    local running = currentGeneration()
    if generation == nil then generation = running end
    local row = type(family) == "string" and MECHANISM_DEFAULTS[family] or nil
    local byGeneration = row and row[generation] or nil
    if byGeneration == nil then return MECHANISM_GUIDED end
    -- A client's own entry speaks for the house it runs, never for another.
    if generation ~= running then return byGeneration end
    local client = CLIENT_MECHANISM_DEFAULTS[registryAnswer("GetGameVersion") or ""]
    return client and client[family] or byGeneration
end

local function declaredTry(family)
    local families = type(BBB.ACTION_FAMILIES) == "table" and BBB.ACTION_FAMILIES or nil
    local declared = families and families[family] or nil
    return declared and declared.tryMechanism or nil
end

-- The recorded mechanism where the player's client has answered, else the default.
function UI.ConfirmMechanism(family)
    local stored = registryAnswer("StoredActionMechanism", family)
    if MECHANISMS[stored] then return stored end
    return UI.MechanismDefault(family)
end

-- What the try press would attempt, or nil when the family is not guided.
function UI.MechanismCandidate(family)
    local current = UI.ConfirmMechanism(family)
    if current ~= MECHANISM_GUIDED then return nil end
    local candidate = declaredTry(family) or MECHANISM_INSECURE
    if not MECHANISMS[candidate] or candidate == MECHANISM_GUIDED then return nil end
    return candidate
end

-- A table, because the main chunk is at Lua's limit of 200 locals. `refusals`: per family, this
-- session's refusal and the task it was met on. `climbed`: per family, when the try press last
-- moved it up (`confirmKit.noteShown`).
local confirmKit = { refusals = {}, climbed = {} }

-- The task's uid, else the key of a surface's own row, else nil.
function confirmKit.refusalKey(ctx)
    if type(ctx) ~= "table" then return nil end
    if ctx.taskUid ~= nil then return ctx.taskUid end
    return ctx.localKey
end

-- Whether the guided row over `key` says "The game refused that": only over the task it was refused
-- on, or over any for a refusal with no identity.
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

function UI.MechanismRefused(family)
    return type(family) == "string" and confirmKit.refusals[family] ~= nil
end

-- The auction surfaces call this when the house closes, so the next visit offers the try press
-- again.
function UI.ForgetMechanismRefusal(family)
    if not UI.MechanismRefused(family) then return false end
    confirmKit.refusals[family] = nil
    return true
end

-- A refused family stays guided until the player asks again. The registry's own degrade also drops
-- the family's standing arm.
function UI.DegradeMechanism(family, reason, taskUid)
    if type(reason) ~= "string" then reason = "refused_by_client" end
    -- On Retail and WoW Forever the refused call may already have degraded the family: count that
    -- as done, so the surface still rebuilds.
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
-- Each helper answers nil where the client or the kit cannot make the piece, and its caller keeps
-- the flat look.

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

-- nil for the muted register too, which lights nothing.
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

-- `token` is the colour where the register has none.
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

-- Two colour objects for the whole file: `SetGradient` reads them at the call and keeps neither.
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

-- The light a state throws from its rule, fading out before the band's round corners. nil on a
-- client with no texture gradients.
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

-- A wash behind a changed figure that flares once and settles. No press reads it or waits for it.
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
-- 280 holds the widest primary caption in a translation 40% wider, and still leaves the context
-- line its minimum in a 688-unit pane.
UI.ACTION_BAR_PRESS_MAX = 280
local ACTION_BAR_PRESS_PAD = 12

-- The width `SetWidth` gave the press, not the one its anchors stretch it to. Older clients ignore
-- `ignoreRect`, so clear the press's anchors before asking.
local function ownWidth(button)
    local ok, w = call(button, "GetWidth", true)
    if ok and type(w) == "number" and w > 0 then return w end
    return nil
end

-- nil for a press whose word hangs on a child label (Shopping's "Load page N").
local function captionRegion(button)
    if type(button) ~= "table" then return nil end
    if type(button.caption) == "table" then return button.caption end
    local ok, region = call(button, "GetFontString")
    if ok and type(region) == "table" then return region end
    return nil
end

local function captionNeed(button)
    local region = captionRegion(button)
    if region == nil then return 0 end
    local w = UI.TextWidth(region, 0)
    if w <= 0 then return 0 end
    return math.ceil(w + 2 * ACTION_BAR_PRESS_PAD)
end

local function fitWidth(button, floor, ceiling)
    local width = captionNeed(button)
    if floor ~= nil and width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

-- A font string has no width of its own, so a caption wider than its press would draw across the
-- neighbours; with a width the client cuts it with an ellipsis.
local function boundCaption(button, width)
    local region = captionRegion(button)
    if region == nil or type(width) ~= "number" then return false end
    local inner = width - 2 * themeSpace("xs", 2)
    if inner < 1 then inner = 1 end
    return (call(region, "SetWidth", inner))
end

local function fitPress(button, floor, ceiling)
    if type(button) ~= "table" then return nil end
    local width = fitWidth(button, floor, ceiling)
    call(button, "SetWidth", width)
    boundCaption(button, width)
    return width
end

-- ── UI.TryMechanismRow ──────────────────────────────────────────────────────
--
-- The way back from a guided row: a degrade is stored, and one ADDON_ACTION_FORBIDDEN caused by
-- another addon's taint must not leave a family guided for good. The press only records which call
-- the next attempt may make; that attempt is a separate press with its own re-check.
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
    -- `{ key, fallback }`: with it, a refused family's press stays visible, greyed, with this
    -- reason; without it the row hides.
    local refusedWords = type(opts.refused) == "table" and opts.refused or nil
    -- `{ key, fallback }`, said instead of the shared warning.
    local tipWords = type(opts.tip) == "table" and opts.tip or nil
    -- Answers the caption of the press this would bring back ("Buy next"), or nil.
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
    -- Ghost, never the accent: it is a choice beside the player's own move, not the action.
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

    function frame:Candidate() return UI.MechanismCandidate(family) end

    function frame:Refresh()
        -- Not offered over a standing refusal, because the same press would meet the same answer.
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
            -- Take off only this row's own reason; a surface may have set a later one.
            self._refusalShown = nil
            local _, said = call(self.press, "Reason")
            if said == label(refusedWords.key, refusedWords.fallback) then
                call(self.press, "SetReason", nil)
            end
        end
        call(self.press, "Refresh")
        fitPress(self.press, pressFloor, UI.ACTION_BAR_TERTIARY_MAX)
        if self.warning ~= nil then applyText(self.warning, self:TipText()) end
        call(self, "Show")
        self:RelayoutBar()
        return true
    end

    function frame:Words() return words() end

    function frame:Offered()
        return self:Candidate() ~= nil and confirmKit.refusals[family] == nil
    end

    function frame:TipText()
        if tipWords ~= nil then return label(tipWords.key, tipWords.fallback) end
        return UI.TryWarningText()
    end

    function frame:RelayoutBar()
        local bar = self._bar
        if type(bar) == "table" and type(bar.Layout) == "function" then
            pcall(bar.Layout, bar)
        end
    end

    --- Both are written: `UpgradeActionMechanism` also clears the degraded level and probes again,
    --- and `UI.UpgradeMechanism` covers a family the registry does not declare.
    function frame:Try()
        local candidate = self:Candidate()
        if candidate == nil then return false end
        -- Stamped before the record moves, so a press that a listener arms during it still waits
        -- out its dwell (`confirmKit.noteShown`).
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
-- Rows are pooled and never freed, because a difference is drawn inside the player's click.
local DIFF_ROW_HEIGHT = 16

-- For a `UI.Button` built without words: it has no caption region until asked, and some clients
-- have no `SetFontString`.
local function writeCaption(button, text)
    if type(button) ~= "table" then return false end
    call(button, "EnsureCaption")
    local placed = applyText(button, text)
    if button._ownCaption ~= nil then return applyText(button._ownCaption, text) end
    return placed
end

-- The most the bar layout takes: four fields over its row of presses.
local DIFF_BAR_MAX = 104

-- `foot` is the press row's height (0: no press), `pad` the ledger's own padding (nil: the
-- default).
function confirmKit.diffHeight(fields, foot, gap, pad)
    pad = pad or themeSpace("sm", 4)
    local h = fields > 0 and (2 * pad + DIFF_ROW_HEIGHT * fields) or 0
    if foot > 0 then h = h + (h > 0 and gap or 0) + foot end
    if h > DIFF_BAR_MAX then h = DIFF_BAR_MAX end
    return h
end
-- Least widths; the captions may widen them.
local DIFF_REVIEW_WIDTH = 160
local DIFF_SKIP_WIDTH = 120

-- `_line` counts ledger lines, since a stacked row above takes two.
function confirmKit.placeBarDiffRow(panel, row, index)
    local pad = themeSpace("md", 8)
    local ledger = panel.ledger or panel
    local top = -(panel._ledgerPad + (row._line or (index - 1)) * DIFF_ROW_HEIGHT)
    call(row, "ClearAllPoints")
    call(row, "SetPoint", "TOPLEFT", ledger, "TOPLEFT", pad, top)
    call(row, "SetPoint", "TOPRIGHT", ledger, "TOPRIGHT", -pad, top)
end

-- Field name, old value, the word "to" (`row.arrow`), new value. A word and not an arrow, which the
-- client's fonts may not draw.
local function barDiffRow(panel, index)
    local row = UI.Frame(panel.ledger or panel, { height = DIFF_ROW_HEIGHT })
    if not row then return nil end
    confirmKit.placeBarDiffRow(panel, row, index)
    row.flash = confirmKit.flash(row)
    -- `layoutDiffColumns` places the cells.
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

-- `outset` widens the mark on each side; `line` is the 0-based line of a stacked row, nil for a
-- one-line row.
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

-- Flares only for a new difference; drawing the same one again flares nothing.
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

-- The name column is measured: at least DIFF_NAME_MIN, at most two fifths of the row. Both value
-- columns take the widest value's width, so the "to" cells line up.
local DIFF_NAME_MIN = 60

local function shownDiffCell(row, side)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local ok, shown = call(money, "IsShown")
    if ok and shown then return money end
    return side == "was" and row.wasValue or row.nowValue
end

function confirmKit.diffLinesFit(panel)
    local foot = panel._barFoot > 0 and (panel._barFoot + panel._footGap) or 0
    return math.floor((DIFF_BAR_MAX - foot - 2 * panel._ledgerPad) / DIFF_ROW_HEIGHT)
end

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

-- Shows the money or the plain cell and hides the other. `bytes` raises the text length limit for a
-- field that may be longer.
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
    -- Figures end on the column's right edge so they line up; words start on its left.
    call(plain, "SetJustifyH", kind == "count" and "RIGHT" or "LEFT")
    if kind == "count" then return plain:SetNumber(value) end
    -- Through the sanitizer: an item name in a website task comes from a file on disk.
    return plain:SetRaw(value, bytes)
end

-- How a text row with a `changed` sentence is drawn when its sides are too long for the columns:
-- "split" (its own shares of the line), "stack" (two lines), or "changed" (only the sentence), used
-- where a cut would make the two sides read alike.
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
        -- Through `SetRaw`, so the cell's text is written again when the side comes back.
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
    -- Wider than the gaps between the values, so the name reads as the row's label.
    local nameGap = themeSpace("lg", 12)
    local nameW, valueW, arrowW = 0, 0, 0
    for i = 1, count do
        local row = panel.rows[i]
        -- Back to its two sides first, so that each is measured.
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
    -- Stacked rows past what the ledger holds say their sentence instead, last row first.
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
            -- Keep the shared arrow column where the old value fits it.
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
    -- A money and a plain cell on each side: `UI.MoneyText` is the only money formatter here.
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

-- Named `ShowDiff` because `Show` is the client's own frame method, and Blizzard's code would then
-- call ours. Two layouts: a standalone card with title, reason and presses, and `layout = "bar"`,
-- which holds only field rows and presses because the bar's state line says the rest. The review
-- press exists only with `opts.onReview`; without it the bar's primary is the review.
function UI.DiffPanel(parent, opts)
    opts = options(opts) or {}
    local bar = opts.layout == "bar"
    -- Without the material module the panel stays flat, with its own ground and edge.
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
    frame._tight = opts.tight == true
    local pad = frame.padding or themeSpace("md", 8)
    local hasReview = type(opts.onReview) == "function"
    local hasSkip = type(opts.onSkip) == "function"
    -- Follows the bar's row height (`SetPressHeight`).
    local pressHeight = bar and (tonumber(opts.pressHeight) or themeRow("bar", 24)) or nil
    frame._barFoot = (bar and (hasReview or hasSkip)) and pressHeight or 0
    frame._footGap = themeSpace("sm", 4)
    frame._ledgerPad = themeSpace("sm", 4)
    frame._reviewCaption = type(opts.reviewCaption) == "function" and opts.reviewCaption
        or UI.DiffReviewCaption

    if bar then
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
    -- On a bar the review is secondary: the one accent press is the one that commits.
    frame.skip = UI.Button(frame, {
        kind = "ghost", width = DIFF_SKIP_WIDTH, height = pressHeight,
        point = bar and { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 }
            or { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function()
            if type(opts.onSkip) == "function" then pcall(opts.onSkip, frame._diff) end
        end,
    })
    -- No Skip where nobody handles it: a press that does nothing only confuses.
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

    function frame:LedgerHeight()
        local rows = self._rowCount or 0
        if rows <= 0 then return 0 end
        return 2 * self._ledgerPad + DIFF_ROW_HEIGHT * (rows + (self._extraLines or 0))
    end

    -- 0 also for a difference with no field and no press, so no empty strip is drawn. `snug` asks
    -- for that form's height (nil: the current form).
    function frame:BarHeight(snug)
        if self._diff == nil then return 0 end
        local ledgerPad = self._ledgerPad
        if snug ~= nil then ledgerPad = snug and 0 or themeSpace("sm", 4) end
        return confirmKit.diffHeight((self._fieldCount or 0) + (self._extraLines or 0),
            self._barFoot, self._footGap, ledgerPad)
    end

    -- The snug form drops the ledger's padding. Answers whether it changed.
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


    -- Drawn again on demand: this file loads before the locale table exists.
    function frame:Refresh()
        if self.heading then self.heading:Refresh() end
        -- Never narrower than the width `AlignReview` set.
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

    function frame:ShowDiff(diff)
        if type(diff) ~= "table" then return false end
        self._diff = diff
        local reason = UI.DiffReasonText(diff.reason)
        if self.reason then
            -- An unknown reason shows the muted glyph, never the raw token.
            applyText(self.reason, reason or stateGlyph("muted"))
        end
        local fields = type(diff.fields) == "table" and diff.fields or {}
        local drawn, named = 0, 0
        -- Fields that do not fit under the cap are still counted in `_fieldCount`.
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
        -- Hide the pooled rows this difference does not use, or the last stop's numbers would stand
        -- beside this one's.
        for i = drawn + 1, #self.rows do call(self.rows[i], "Hide") end
        self._rowCount, self._extraLines = drawn, 0
        layoutDiffColumns(self)
        local ledger = self.ledger
        if ledger ~= nil then
            call(ledger, "SetHeight", math.max(self:LedgerHeight(), 1))
            call(ledger, drawn > 0 and "Show" or "Hide")
            if ledger.surface ~= nil then ledger.surface:Recut() end
        end
        -- Nothing to draw, but the difference is still recorded: the stop stands.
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
            -- A hidden cell keeps its text, and an expired price must not stay in the frame tree.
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

    function frame:LayoutColumns(width)
        local w = tonumber(width)
        self._rowWidth = w and (w - 2 * pad) or nil
        local laid = layoutDiffColumns(self)
        -- Stacking a row changes the ledger's height; the owning bar reads `BarHeight` again.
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

    function frame:SetPressHeight(height)
        height = tonumber(height)
        if not bar or height == nil or height == pressHeight then return false end
        pressHeight = height
        if self._barFoot > 0 then self._barFoot = height end
        if self.review then call(self.review, "SetHeight", height) end
        if self.skip then call(self.skip, "SetHeight", height) end
        return true
    end

    -- `width` is the primary slot's, so the review stands in one column with the primary under it.
    -- nil: there is no primary.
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

-- ── UI.ActionBar ────────────────────────────────────────────────────────────
--
-- It renders, decides nothing and reads no price. Reserved form: the state zone under the presses
-- keeps one line even when empty, so a state moves nothing above the bar. Hugging form
-- (`bar:OnHeight`): as tall as what it shows, with the press row at its foot, so the primary press
-- stays in one place in every state.
UI.ACTION_BAR_PRIMARY_WIDTH = 150
UI.ACTION_BAR_SECONDARY_MAX = 200
UI.ACTION_BAR_TERTIARY_MAX = 200
-- Narrower than this on row 2 a translated caption is unreadable, so the try press stays on row 1.
UI.ACTION_BAR_TRY_MIN = 100
-- The most a long state sentence adds to the state zone's one line: two lines of the small face.
UI.ACTION_BAR_SENTENCE_RESERVE = 32
-- The narrowest column for a sentence beside its title (or two fifths of the bar, if more);
-- narrower, it hangs under the title.
UI.ACTION_BAR_BESIDE_MIN = 200
-- Under this width a bar has less side padding and reserves its context line in the compact money
-- form.
UI.ACTION_BAR_NARROW = 480
-- Under this width (every dock, and the window at its smallest) a bar has the dock's 22-unit rows.
UI.ACTION_BAR_ROOMY = 680
local ACTION_BAR_ITEM_WIDTH = 180
local ACTION_BAR_ITEM_MIN = 60
local ACTION_BAR_QTY_WIDTH = 60
local ACTION_BAR_NOTE_MIN = 40
-- A folded bar keeps this frame height, because the client gives a frame of no height no rectangle.
local ACTION_BAR_FOLDED_FRAME = 0.001

-- Side padding, gap between presses, row height, room over the first row, gap between rows. Between
-- ACTION_BAR_NARROW and ACTION_BAR_ROOMY there is no room over the first row: it would cost a pane
-- one list row.
function confirmKit.barMetrics(width)
    local gap = themeSpace("sm", 4)
    local narrow = type(width) == "number" and width < UI.ACTION_BAR_NARROW
    local pad = narrow and gap or themeSpace("md", 8)
    if type(width) ~= "number" or width >= UI.ACTION_BAR_ROOMY then
        return pad, gap, themeRow("bar", 24), pad, gap
    end
    return pad, gap, themeRow("header", 22), narrow and pad or 0, gap
end

-- Height with no difference shown and a state sentence of one line at most.
function UI.ActionBarRestHeight(width, pressRows)
    local _, _, row, lift, rowGap = confirmKit.barMetrics(tonumber(width))
    local rows = math.max(1, math.floor(tonumber(pressRows) or 1))
    return lift + rows * (row + rowGap) + row
end

-- The tallest the bar can become, for a host that budgets its pane once. `diffPresses`: the bar was
-- built with a review or a skip.
function UI.ActionBarMostHeight(width, pressRows, diffFields, diffPresses)
    local _, gap, row, _, rowGap = confirmKit.barMetrics(tonumber(width))
    local most = UI.ActionBarRestHeight(width, pressRows) + UI.ACTION_BAR_SENTENCE_RESERVE
    local diff = confirmKit.diffHeight(tonumber(diffFields) or 0,
        diffPresses and row or 0, gap)
    if diff > 0 then most = most + diff + rowGap end
    return most
end

function UI.ActionBarInset(width)
    return (confirmKit.barMetrics(tonumber(width)))
end

function UI.ActionBarRowHeight(width)
    local _, _, row = confirmKit.barMetrics(tonumber(width))
    return row
end

-- Danger is for a refusal or a failure only; `unknown` is a warning, as on its list row.
local ACTION_KIND_STATE = {
    pending = "info", blizzard_confirm = "warn", review = "warn", stale = "warn",
    unknown = "warn", refused = "danger", disarmed = "muted", guided = "warn",
    done = "ok", combat = "warn", blocked = "warn",
}

-- The tones a surface may give a state line in its own words (`model.tone`); danger is not one.
ctl.ACTION_TONES = { muted = true, info = true, warn = true, ok = true }

-- `review` and `done` have none: the difference's reason, or the surface, says it.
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

local CONTEXT_ORDER = { "contextItem", "contextQty", "contextUnit", "contextTotal" }
local ELLIPSIS = "..."

-- "23g 80s" for 23g 80s 0c. nil where copper is not zero or there is no higher coin, so the figure
-- stays exact.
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

-- In combat, moving, showing or hiding a protected press raises a blocked-action message, so it
-- keeps its place until combat ends.
local function movable(button)
    local ok, protected = call(button, "IsProtected")
    if not (ok and protected) then return true end
    return not BBB.ActionKit.inCombat("open")
end

-- Answers the press's own width, read before the anchors change. nil when it cannot move (combat)
-- or declared no width.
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
    local CONTEXT_WORDS = { contextUnit = "contextUnitWord", contextTotal = "contextTotalWord" }
    -- Bare digits are a count ("×20"); any other text is the surface's own words.
    local function contextCount(text)
        if type(text) ~= "string" then return text end
        if text:find("^%d[%d,%.' ]*$") then return "×" .. text end
        return text
    end

    local frame = createFrame("Frame", parent)
    if not frame then return nil end
    local pad, gap, rowHeight, lift, rowGap = confirmKit.barMetrics(tonumber(opts.width))
    -- Space between the context line and the first press, so no figure crowds it.
    local gutter = themeSpace("md", 8)
    frame._family = opts.family
    frame._rowHeight = rowHeight
    frame._kind = "idle"
    frame._guidedSentence = function()
        return UI.GuidedTextFor(frame._family) or UI.GuidedText("GENERIC")
    end
    frame._diffHeight = 0
    frame._snug = false
    -- `_hug`: the hugging form (`OnHeight`). `_fixed`: its press row has no room under it
    -- (`SetFixed`). `_contextUp`: the context line has a row of its own.
    frame._hug = false
    frame._fixed = false
    frame._keepLine = false
    frame._keepLineSnug = false
    frame._contextUp = false
    frame._tertiaries = {}
    -- Compact money drops the space after each coin; `LayoutContext` turns it on where the spaces
    -- would cost the line a part.
    frame._tightMoney = false
    frame._moneyWidth = UI.MoneyColumnWidth(false)
    -- By the bar's width alone, so the presses do not move when the line's money form changes.
    frame._reserveMoney = UI.MoneyColumnWidth(type(opts.width) == "number"
        and opts.width < UI.ACTION_BAR_NARROW)
    frame._contextYields = opts.contextYields == true
    -- `opts.figureRow`: give the line its own row wherever that saves its count and figure, even
    -- with the name cut.
    frame._figureRow = opts.figureRow == true
    -- `opts.splitName` (Retail and WoW Forever): a name that no row holds whole beside its figures
    -- takes a row alone, and the figures go to the press row.
    frame._splitName = opts.splitName == true
    -- `opts.labelFigures`: a total in whole silver may drop its zero copper where that alone keeps
    -- the word "total".
    frame._labelFigures = opts.labelFigures == true
    -- `opts.tryAtPrimary`: the try press stands in the primary's slot at the width of the press it
    -- enables, so the two swap in one place. The surface names the try's words through
    -- `SetPrimaryFamily`.
    frame._tryAtPrimary = opts.tryAtPrimary == true
    frame._combatSentence = type(opts.combatSentence) == "function" and opts.combatSentence
        or nil
    frame._onHeightChanged = type(opts.onHeightChanged) == "function"
        and opts.onHeightChanged or nil

    -- The band has no drop shadow: it would fall past the pane's foot.
    frame.band = confirmKit.surface(frame, "band")
    frame.rule = ctl.rule(frame, "BORDER", "line.soft", "h", 1)
    frame.glow = confirmKit.glow(frame)
    if frame.rule ~= nil then call(frame.rule, "Hide") end

    frame.diffPanel = UI.DiffPanel(frame, {
        layout = "bar", pressHeight = rowHeight,
        point = { { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
            { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } },
        -- Without a review of its own the surface's primary is the review press.
        -- `UI.ConfirmButton`'s `onReview` puts such a review on the primary instead.
        onReview = type(opts.onReview) == "function"
            and function(diff) pcall(opts.onReview, diff) end or nil,
        onSkip = type(opts.onSkip) == "function"
            and function(diff) pcall(opts.onSkip, diff) end or nil,
        reviewCaption = opts.reviewCaption,
        tight = frame._tightMoney,
    })
    if frame.diffPanel then frame.diffPanel._ownerBar = frame end

    -- All parts are children of the bar, because a press can move between rows.
    frame.row1 = createFrame("Frame", frame)
    frame.row2 = createFrame("Frame", frame)
    frame.stateRow = createFrame("Frame", frame)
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
    frame._pressesDown = false
    -- For a host that keeps its presses at the bar's foot (`SetStateOnTop`).
    frame._stateOnTop = false

    -- Anchor parents for the surface's presses; the bar places them and builds none itself.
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
    -- `_slotMembers`: the captions named by `SetPrimaryFamily`. `_slotNeed`: the width they need.
    -- `_slotOne`: the reused list for a bar that named none.
    frame._slotMembers, frame._slotNeed, frame._slotOne = nil, nil, {}
    call(slots.primary, "Hide")
    call(slots.secondary, "Hide")
    call(slots.tertiary, "Hide")

    local context = slots.context
    -- "fit": an item with no icon starts its name at the line's edge.
    frame.contextItem = UI.ItemCell(context, { width = ACTION_BAR_ITEM_WIDTH,
        size = themeRow("bar", 24) - 4, iconSlot = "fit" })
    frame.contextQty = UI.Label(context, { font = "num", color = "text.hi",
        justify = "LEFT", width = ACTION_BAR_QTY_WIDTH })
    -- The same money form as the listing tables above the bar ("11s 00c").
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
    local function totalWord() return label("UI_ACTION_CONTEXT_TOTAL", "total") end
    if frame.contextTotalWord then frame.contextTotalWord:SetResolver(totalWord) end
    frame.contextNote = UI.TextBlock(context, { maxLines = 1, font = "small",
        color = "text.mid" })
    -- A hidden label in the name's face, to measure a cut name while `_contextName` keeps the whole
    -- one.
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

    -- Children of the bar, because the sentence can reach below the state row.
    frame.badge = UI.Badge(frame, { width = 16, state = "muted" })
    frame.title = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.titleSep = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.sentence = UI.TextBlock(frame, { maxLines = 2, font = "small",
        color = "text.mid" })
    frame._sentenceExtra = 0
    frame._waiting = false
    -- The wait's spinner takes the mark's place; a client that cannot animate keeps the mark.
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

    -- Moved only by the surface that sees each step finish, never by a timer.
    frame.progress = UI.ProgressBar(frame, { height = 2,
        width = 1, color = "accent" })
    if frame.progress then
        ctl.pixelSize(frame.progress, 2, "h")
        call(frame.progress, "Hide")
    end

    -- Row 1 folds away while it is empty and a state is shown (unless `collapseEmptyRow = false`).
    -- A bar that holds nothing at all folds whole, and gives its room to the list's state view.
    frame._collapseEmpty = opts.collapseEmptyRow ~= false
    frame._row1Folded = false
    frame._emptyFolded = false
    -- Read by `UI.Stack`: anchor this bar even while it folds to no height, so its rows have a
    -- place to come back to.
    frame._stackAnchorEmpty = true

    -- The bar's height and where each row starts; the rule's place is nil where the state zone is
    -- the whole band. `snug` asks for that form's figures (nil: the current form). In the hugging
    -- form, from the foot up: press row, quiet presses, context row, difference, state zone. The
    -- press row's distance from the bar's bottom edge must stay the same in every state; only
    -- `SetFixed` changes it.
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
        -- `SetKeepLine`: the zone keeps its row while the bar holds one, and in the snug form only
        -- when asked.
        local kept = self._keepLine == true and (not snug or self._keepLineSnug == true) and rows
            and not shares
        -- `SetContextRow`: keep the quiet presses' row while it is empty. With the context line on
        -- its own row, only once the bar has stood three rows tall, so a bar that never needs the
        -- third row stays shorter.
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
    -- Above the presses, the state's light falls from the rule under it.
    local function stateAbove(self)
        return self._hug or self._stateOnTop
    end

    function frame:Height()
        return (measure(self))
    end
    function frame:IsSnug() return self._snug end
    function frame:SnugSaves()
        return (measure(self, false)) - (measure(self, true))
    end
    function frame:IsRowFolded() return self._row1Folded end
    function frame:IsEmptyFolded() return self._emptyFolded end
    function frame:ContentHeight() return self:Height() end
    function frame:State() return self._kind end
    -- nil for a state set without a model.
    function frame:Model() return self._model end
    function frame:Primary() return self._primary end
    function frame:Secondary() return self._secondary end
    function frame:Tertiaries() return self._tertiaries end
    function frame:TertiaryRow() return self._tertiaryRow end
    -- 1: beside the secondary. 2: at the head of the quiet presses. nil: none.
    function frame:TryPressRow() return self._tryRow end
    -- 2: under row 1, or beside the quiet presses there. 3: under row 2. 0: above row 1.
    function frame:StateRow()
        if self._hug then return (self._stateShares and self._pressesDown) and 2 or 0 end
        if self._stateOnTop then return 0 end
        return (self._pressesDown and not self._stateShares) and 3 or 2
    end
    function frame:IsHugging() return self._hug end
    function frame:IsContextUp() return self._contextUp end
    function frame:IsFixed() return self._fixed end
    -- How far the press row stands above the bar's bottom edge, for a press beside the bar.
    function frame:Foot()
        if not self._hug or self._fixed then return 0 end
        return lift
    end
    function frame:StateShares() return self._stateShares == true end
    function frame:IsStateOnTop() return self._stateOnTop end

    -- A zone that says nothing keeps its room but draws no rule. `_zonePaint` skips a repaint of
    -- the same state.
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

    -- Across the band, inside its padding, `top` below its top.
    local function span(region, top)
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", frame, "TOPLEFT", pad, -top)
        call(region, "SetPoint", "TOPRIGHT", frame, "TOPRIGHT", -pad, -top)
    end

    -- Sets the height and the rows' places, reflows the stack and tells the host. The host is not
    -- told of the first height, nor from inside its own answer; a height its answer changed is told
    -- after it returns, at most twice more.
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
        -- Never 0: the client gives a frame of no height on one vertical anchor no rectangle, and
        -- nothing can be placed on it.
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

    -- A region the client cannot measure keeps the width it was built with.
    local function shownWidth(region, fallback)
        local w = UI.TextWidth(region, 0)
        if w <= 0 then return fallback end
        return math.ceil(w)
    end

    -- On Retail and WoW Forever a client may draw the game's own wider face, so a figure's word
    -- gets extra room in the gap after it. The line is measured without that room.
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

    local function contextMinimum(self)
        return ACTION_BAR_ITEM_MIN + gap + self._reserveMoney
    end

    -- Whether the line shows any of the task's own numbers. A note alone reserves no room: it takes
    -- what the presses leave, is hidden, or moves to a row of its own where its surface asks for
    -- one (`noteRow`).
    local function contextLive(self)
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil and element._contextShown then return true end
        end
        return false
    end

    -- Folds the whole bar when it is idle and holds nothing. Answers whether that changed; the
    -- caller then sets the height.
    local function refold(self)
        local note = self.contextNote
        local empty = self._collapseEmpty and self._kind == "idle"
            and self._primary == nil and self._secondary == nil
            and #self._tertiaries == 0 and self._diffHeight == 0
            and not self._progressShown and not contextLive(self)
            and (note == nil or note._contextShown ~= true)
        -- Row 1 folded on its own hides its context slot too, so nothing hangs past the band.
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

    local function nameInset(cell)
        if type(cell.NameInset) == "function" then return cell:NameInset() end
        return (tonumber(cell._iconSize) or (themeRow("bar", 24) - 4)) + themeSpace("sm", 4)
    end

    -- In the item name's face; nil without the probe.
    local function nameWidth(self, words)
        local probe = self._contextProbe
        if probe == nil then return nil end
        self._probeWords = words
        probe:Refresh()
        return UI.TextWidth(probe, 0)
    end

    -- Icon, gap and the whole name; `capped` stops at the cell's 180. An item the client has not
    -- named yet keeps 180, because the id shown meanwhile is narrower.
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

    -- The longest start of `name` that fits `room` with an ellipsis, never cut inside a UTF-8
    -- character. The client's own cut would leave a space before the ellipsis.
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

    -- Puts back the client's whole name after a cut.
    local function wholeName(self)
        if self._contextCut == nil then return end
        self._contextCut = nil
        local cell = self.contextItem
        if cell == nil then return end
        if cell.text ~= nil then cell.text:Clear() end
        if type(cell.Invalidate) == "function" then cell:Invalidate() end
    end

    -- Answers the cell's width; a cut name answers its drawn width, so the count follows it at the
    -- normal gap.
    local function fitName(self, cell, cellWidth, whole)
        local name = self._contextName
        if cell._boundTail ~= nil then
            -- A gear variant keeps its tail whole: the cell itself cuts the head.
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

    -- Measured in either form whatever the line draws now, so a resize does not flip between the
    -- forms at the boundary.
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

    -- Whether the whole line fits `width` with spaced money. A note that would fit only with
    -- compact money counts whole; one that is cut in either form counts at its floor.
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

    -- The order in which the line gives way: the spaces in its money, the unit price with its
    -- "each", the end of the item name, the word after the figure, then the figure (the total, or
    -- the unit where there is no total). The count stays as long as the figure does: a stack's
    -- total without its count reads as the price of one.
    function frame:LayoutContext(width)
        if self._noteCut then
            self._noteCut = nil
            self.contextNote:SetResolver(self._noteWords)
        end
        -- Measure the total whole again; the last pass may have shortened it.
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
        -- A variant's tail is part of the least the name may shrink to.
        if item ~= nil and item._boundTail ~= nil and item.tailText ~= nil then
            local kept = math.ceil(nameInset(item)
                + (item._tailNatural or UI.TextWidth(item.tailText, 0))
                + (nameWidth(self, ELLIPSIS) or 0))
            floor = math.min(whole, math.max(floor, kept))
        end
        local keepPair, keepLabel, keepSpare = pair > 0, word ~= nil, spare > 0
        local keepCount = counted
        if width ~= nil then
            -- Without an item there is no gap after the last part.
            local room = itemShown and width or (width + gap)
            local least = itemShown and floor or 0
            if weighed + pair + worded + spare > room then keepSpare = false end
            if not keepSpare and least + pair + worded > room then
                keepLabel = false
                -- Drop the zero copper where that alone keeps the word "total".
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
            -- A figure its word leads is never said bare: where the two do not stand together the
            -- line is laid without them, on the unit price, which goes with its "each" too, since
            -- alone it would read as that figure.
            if self._totalLeads and not keepLabel then
                if figure == "contextTotal" then
                    total._contextShown = false
                    local drawn = self:LayoutContext(width)
                    total._contextShown = true
                    self._contextFigures, self._contextWhole = false, false
                    return drawn
                end
                keepPair = false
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
            item._contextKept = itemShown and itemWidth >= floor
            -- A note that would be cut takes room from the item name, down to the name's floor. A
            -- bar with `contextYields` keeps the name.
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
        -- Each part's x on the line, for `splitLine`.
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
        local function placeWord(handle)
            local wordHandle = CONTEXT_WORDS[handle]
            local region = wordHandle and self[wordHandle] or nil
            if region == nil then return end
            if region._contextKept then
                local w = shownWidth(region, 0)
                place(region, w)
                local room = faceRoom(region)
                if room > 0 then call(region, "SetWidth", w + room) end
            else
                call(region, "Hide")
            end
        end
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            local leads = handle == "contextTotal" and self._totalLeads
            if element ~= nil then
                if leads then placeWord(handle) end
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
                if not leads then placeWord(handle) end
            end
        end
        -- Whole: the name uncut, with the count, the figure and its word. The unit price beside a
        -- total does not count.
        local figuresWhole = (not counted or keepCount) and (figure == nil or keepPair)
            and (word == nil or keepLabel)
            and not (total ~= nil and total._contextShort == true)
        self._contextFigures = figuresWhole
        local entire = (not itemShown or (item._contextKept == true and self._contextCut == nil))
            and figuresWhole
        if note ~= nil then
            local rest = width ~= nil and (width - x) or nil
            local stands = note._contextShown and (rest == nil or rest >= ACTION_BAR_NOTE_MIN)
            -- `ctx.noteShort` replaces a note that does not fit. If that does not fit either, no
            -- note is shown; it is never cut.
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

    local function barPressOf(button)
        if type(button) == "table" and type(button.BarPress) == "function" then
            return button:BarPress()
        end
        return button
    end

    -- A guided row takes no primary width.
    local function guidedPrimary(self)
        local button = self._primary
        return type(button) == "table" and type(button.BarPress) == "function"
    end

    local function mechanismRow(self)
        if not guidedPrimary(self) then return nil end
        local try = self._primary.tryMechanism
        if type(try) ~= "table" or try.press == nil then return nil end
        local ok, shown = call(try, "IsShown")
        if ok and shown == false then return nil end
        return try
    end

    -- Width of the widest caption, padded. A member is a press, a caption id or a function that
    -- answers words.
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

    -- `natural` is the press's declared width, or nil.
    local function slotBounds(self, width, natural)
        local floor = UI.ACTION_BAR_PRIMARY_WIDTH
        if natural ~= nil and natural > floor then floor = natural end
        -- A narrow bar's padding comes out of the primary's floor, not out of the context line.
        if self._outer ~= nil and self._outer < UI.ACTION_BAR_NARROW then
            floor = floor - 2 * pad
        end
        -- The review press of a stop stands over the primary in one column, as wide as the wider
        -- word.
        local review = self.diffPanel ~= nil and self.diffPanel:ReviewNeed() or 0
        if review > floor then floor = review end
        local ceiling = UI.ACTION_BAR_PRESS_MAX
        -- Where the context line can take its own row, the slot leaves it no room beside the
        -- presses.
        if width ~= nil and not (self._hug and not self._fixed) then
            local room = width - gutter
                - (self._contextYields and ACTION_BAR_ITEM_MIN or contextMinimum(self))
            if room >= floor and room < ceiling then ceiling = room end
        end
        if width ~= nil and width < ceiling then ceiling = width end
        if ceiling < floor then ceiling = floor end
        return floor, ceiling
    end

    local function familySlotNeed(self)
        if self._slotNeed == nil then self._slotNeed = familyNeed(self, self._slotMembers) end
        return self._slotNeed
    end

    -- The primary slot has one width in every state of its bar, so the press never moves: the
    -- widest caption of its family, within `slotBounds`. It must not depend on the bar's state or
    -- context. 0 for a guided row, unless `asPlain` asks for the width of the press it would become
    -- (`opts.tryAtPrimary`).
    local function measurePrimary(self, width, asPlain)
        local button = self._primary
        -- `HoldPrimaryPlace`: keep the empty slot while another press stands beside it, so that
        -- press never moves to where the primary was.
        if button == nil and not (self._holdPrimary and self._slotMembers ~= nil
            and (self._secondary ~= nil or #self._tertiaries > 0)) then
            return 0
        end
        if button ~= nil and guidedPrimary(self) and not asPlain then return 0 end
        if self._places ~= nil then return self._places.primary end
        local floor, ceiling = slotBounds(self, width, self._primaryNatural)
        local need
        if self._slotMembers ~= nil then
            need = familySlotNeed(self)
        else
            -- Its word hangs on a child label, so it says its own width.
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

    -- The width for the try press's whole caption; Layout decides how much of it each row gives.
    local function measureMechanism(try)
        local need = captionNeed(try.press)
        if need <= 0 then need = ownWidth(try.press) or 0 end
        return need
    end

    -- `whole`: at their whole captions, up to the press maximum. `room` bounds the row. In combat a
    -- protected press keeps its place.
    local function placeTertiaries(self, room, whole)
        local x, places = 0, self._places
        for i = 1, #self._tertiaries do
            local button = self._tertiaries[i]
            local w = (whole and self._tertiaryWhole[i]) or self._tertiaryWidths[i]
                or ownWidth(button) or 100
            if places ~= nil and places.at[button] ~= nil then
                x, w = places.at[button], places.wide[button]
            end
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

    local function figured(self)
        local total, unit = self.contextTotal, self.contextUnit
        return (total ~= nil and total._contextKept == true)
            or (unit ~= nil and unit._contextKept == true)
    end
    -- `opts.splitName` on Retail and WoW Forever: the name alone on the context row, its figures on
    -- the press row in `room`. Answers the figures' width, or nil where the name or the figures
    -- would still be cut.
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
        -- The slot spans both rows, so each part stands inside it.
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

    -- Whether this line's name has a row of its own. The first layout with figures decides, and the
    -- answer holds until the item, the bar's width or the text size changes, so no state moves the
    -- name. Also answers the figures' width where it does.
    local function nameRowFor(self, width)
        local item, unit, total = self.contextItem, self.contextUnit, self.contextTotal
        local version = registryAnswer("GetGameVersion")
        if not self._splitName or self._places ~= nil or self._nameRow == nil or width == nil
            or not self._hug or self._fixed or self._snug
            or (version ~= "retail" and version ~= "forever")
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

    function frame:Layout()
        -- Held by `HoldLayout`; `ReleaseLayout` runs the one pass that is owed.
        if (self._layoutHold or 0) > 0 then
            self._layoutOwed = true
            return true
        end
        local width = self._w
        local panel = self.diffPanel
        if panel ~= nil then
            panel:LayoutColumns(width)
            -- A row that stacks or unstacks at this width changes the difference's height.
            if self._diffHeight > 0 and panel:BarHeight() ~= self._diffHeight then
                self._diffHeight = panel:BarHeight()
                call(panel, "SetHeight", self._diffHeight)
            end
        end
        -- In the hugging form the context line takes a row of its own where it is cut beside the
        -- presses and whole alone; the presses are then laid out once more. A mount that asked for
        -- the row (`SetContextRow`) has it whenever a press stands.
        local up = self._contextRowAsked == true and self._hug
            and (self._places ~= nil or not self._fixed and not self._snug)
            and width ~= nil and contextLive(self)
            and (self._primary ~= nil or self._secondary ~= nil or #self._tertiaries > 0)
        local presses, leftmost, downWidth, tryDown, tryWidth
        -- The figures' width while the line is split across two rows, else nil.
        local split = nil
        local deciding, held = nameRowFor(self, width)
        if held ~= nil then split, up = held, true end
        self._lineSplit = nil
        for pass = 1, 2 do
            -- The secondary gives way so that row 1 never runs past the bar's left edge.
            local secondaryWidth = 0
            local places = self._places
            -- One that the host gave no place (a question's yes) has no room beside those that have one.
            local loose = places ~= nil and places.wide[self._secondary] == nil
            if self._secondary ~= nil then
                secondaryWidth = not loose and places ~= nil and places.secondary
                    or fitWidth(self._secondary, self._secondaryNatural, UI.ACTION_BAR_SECONDARY_MAX)
            end
            local primaryWidth = measurePrimary(self, width)
            local guided = guidedPrimary(self)
            local try = mechanismRow(self)
            local tryNeed = 0
            if try ~= nil then tryNeed = measureMechanism(try) end
            tryWidth = math.min(tryNeed, UI.ACTION_BAR_TERTIARY_MAX)
            -- `opts.tryAtPrimary`: the try press takes the primary slot and its width.
            local tryEdge = guided and self._tryAtPrimary and tryWidth > 0
            if tryEdge then
                tryWidth = measurePrimary(self, width, true)
                primaryWidth = tryWidth
            end
            -- Beside a primary's place held empty (HoldPrimaryPlace), a secondary that
            -- confirms nothing (SetSecondary's `mayDrop`) whose whole caption that place
            -- leaves too little room takes row 2 at its whole width, so it is neither cut
            -- nor moved into the held place. A loose one stands there in any case.
            local secondaryDown = false
            if secondaryWidth > 0 and width ~= nil then
                local room = width - primaryWidth - (primaryWidth > 0 and gap or 0)
                local whole = (loose or self._holdPrimary and self._primary == nil and self._secondaryDrops)
                    and fitWidth(self._secondary, self._secondaryNatural, UI.ACTION_BAR_PRESS_MAX)
                    or nil
                if whole ~= nil and (loose or whole > room) then
                    secondaryDown = true
                    secondaryWidth = math.min(whole, width)
                elseif secondaryWidth > room then
                    secondaryWidth = math.max(0, room)
                end
            end
            if self.diffPanel ~= nil then
                self.diffPanel:AlignReview((not guided and primaryWidth > 0) and primaryWidth or nil)
            end
            if primaryWidth > 0 and self._primary ~= nil then
                boundCaption(barPressOf(self._primary), primaryWidth)
            end
            if self._secondary ~= nil then boundCaption(self._secondary, secondaryWidth) end
            local tertiaryWidth = placeTertiaries(self)

            -- A guided primary's slot goes left of the secondary. It stays shown, one unit wide,
            -- without a try press: hiding the slot would hide the guided row.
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

            call(slots.secondary, "ClearAllPoints")
            if secondaryDown then
                call(slots.secondary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", 0, 0)
            elseif places ~= nil then
                call(slots.secondary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT",
                    -(places.primary + gap), 0)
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

            -- The try press moves to row 2 where row 1 would leave the context line less than its
            -- minimum and row 2 has room for at least UI.ACTION_BAR_TRY_MIN. With no context to
            -- protect it stays on row 1.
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

            -- Tertiaries follow the try press or the secondary down to row 2, and go there
            -- themselves where they would starve the context line.
            local withTertiaries = presses + (tertiaryWidth > 0
                and ((leftmost and gap or 0) + tertiaryWidth) or 0)
            local onRow1 = places ~= nil or not tryDown and not secondaryDown
                and (width == nil or tertiaryWidth == 0 or (width - withTertiaries) >= reserve)
            -- On row 2 they take their whole captions, within the bar. Only Retail and WoW Forever;
            -- the Classic clients keep the older layout.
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
                if places ~= nil then
                    call(slots.tertiary, "SetPoint", "TOPLEFT", self.row1, "TOPLEFT", 0, 0)
                elseif leftmost ~= nil then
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

            -- The slot ends at the leftmost press; the line inside it stops a gutter short.
            call(context, "ClearAllPoints")
            local contextWidth, slotWidth = nil, nil
            if up then
                call(context, "SetPoint", "TOPLEFT", self.contextRow, "TOPLEFT", 0, 0)
                call(context, "SetPoint", "TOPRIGHT", self.contextRow, "TOPRIGHT", 0, 0)
                -- Over presses that keep their places the last word's room (faceRoom) stands on the row.
                contextWidth = places ~= nil and width - gap or width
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
            -- The press row cannot hold the figures, so this line gives up its split.
            if held ~= nil then
                self._nameRow.split = false
                return self:Layout()
            end
            split = nil
            self._lineSplit = nil
            layLine(self, contextWidth, slotWidth)
            -- The row is there already, so splitting a cut line makes the bar no taller.
            if up and pass == 1 and width ~= nil and presses > 0 and not self._contextWhole
                and contextLive(self) and self._places == nil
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
            -- A note alone takes the row even where it is still cut there, because more of it
            -- shows.
            if contextLive(self) and not (self._contextWhole or (self._figureRow and self._contextFigures)) then
                split = splitLine(self, width, width - presses - gutter)
                if split == nil then
                    layLine(self, contextWidth, slotWidth)
                    break
                end
            end
            up = true
        end
        -- Decides the name's row for this line (`nameRowFor`).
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

        -- With no press and no context but a state to show, the state zone is the whole band
        -- (`collapseEmptyRow`).
        local folded = false
        if self._collapseEmpty and presses == 0 and not contextLive(self)
            and self._kind ~= "idle" and self._kind ~= "ready" then
            local note = self.contextNote
            folded = note == nil or note._contextShown ~= true
        end
        self._row1Folded = folded
        local down = downWidth > 0
        if self._pressesDown ~= down then
            self._pressesDown = down
            call(self.row2, down and "Show" or "Hide")
        end
        refold(self)

        -- In a compact bar the state shares row 2, after the quiet presses, where its mark and
        -- title fit there.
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
        -- A sentence that does not fit beside the presses gets a row of its own with the bar's
        -- whole width.
        if stateLeft > 0 and self._sentenceShape == "under" then
            self:PlaceState(0, badgeWidth)
        end
        reheight(self)
        return true
    end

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

    -- Set the anchors before measuring: the block takes its width from them, so it would otherwise
    -- be measured in the previous shape.
    local function anchorSentence(self, shape, left, line)
        local sentence = self.sentence
        local row = self.stateRow
        call(sentence, "ClearAllPoints")
        if shape == "under" then
            local titleLine = self.title and lineHeightOf(self.title, "body") or line
            local top = -(self._rowHeight + titleLine) / 2
            call(sentence, "SetPoint", "TOPLEFT", row, "TOPLEFT", left, top)
            call(sentence, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, top)
        elseif shape == "centred" then
            call(sentence, "SetPoint", "LEFT", row, "LEFT", left, 0)
            call(sentence, "SetPoint", "RIGHT", row, "RIGHT", 0, 0)
        else
            -- Two lines: the first where a single line would sit, the second in the zone's extra
            -- room.
            local top = -(self._rowHeight - line) / 2
            call(sentence, "SetPoint", "TOPLEFT", row, "TOPLEFT", left, top)
            call(sentence, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, top)
        end
    end

    -- What `lines` lines need beyond the zone's one row. `under`: they hang below the title.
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

    -- The sentence stands beside the title on up to two lines, or hangs under it ("under") where
    -- that keeps it on one line or keeps it whole. What still does not fit is cut, and the hover
    -- says it whole.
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
            -- Two lines beside the title need a column at least `floor` wide, and are kept only if
            -- the sentence would fold under the title too.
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
                    -- Still cut: from the mark's edge it has the row's whole width.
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
        -- Hosts budget their panes from this limit.
        if extra > UI.ACTION_BAR_SENTENCE_RESERVE then
            extra = UI.ACTION_BAR_SENTENCE_RESERVE
        end
        self._sentenceShape = under and "under" or "beside"
        self._sentenceExtra = extra
        return extra
    end

    function frame:SentenceShape() return self._sentenceShape end

    -- For a host that sets presses, context and state in one paint: one layout, at the outermost
    -- release. Do not read `Height()` while held; it is the last layout's.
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

    -- Keeps the state zone's row in the hugging form even when empty, so a one-line state moves
    -- nothing. `snug` keeps it in the snug form too. The host asked, so `_tellingHost` keeps it
    -- from being told the height.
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

    -- For a host that keeps its presses at the bar's foot.
    function frame:SetStateOnTop(on)
        on = on == true
        if self._stateOnTop == on then return false end
        self._stateOnTop = on
        -- The hugging form already has its state on top.
        if self._hug then return false end
        self:Layout()
        return true
    end

    -- For a pane of fixed height that is too short: no room over the first row or between rows, and
    -- no padding in the difference. Every press, figure and word stays. The host is not told the
    -- height.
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
        -- The snug form takes the context line off its own row.
        if self._hug then self:Layout() end
        reheight(self)
        self._tellingHost = telling
        return true
    end

    -- For a pane of fixed height (the legacy house's tab): no room under the press row, and the
    -- context line stays beside the presses. Set it by the mount, never by a state, because it
    -- moves the press row.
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

    -- Set by the mount: only some have room for it. Answers whether it changed.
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

    -- The widest of `presses` at its whole caption, never under the width it declared.
    local function widestPress(presses, declared, most)
        local widest = 0
        for _, button in ipairs(presses or {}) do
            if type(button) == "table" then
                widest = math.max(widest, fitWidth(button, ownWidth(button) or declared, most))
            end
        end
        return widest
    end

    -- What the primary's slot takes in every state, by its family and the bar's bounds.
    local function primaryNeed(self, width)
        local floor, ceiling = slotBounds(self, width, nil)
        local need = self._slotMembers ~= nil and familySlotNeed(self) or 0
        return math.min(math.max(need, floor), ceiling)
    end

    -- THE PRESSES' PLACES (`set.places`), for a player who goes between two of them while the states change
    -- under the pointer: each tertiary place from the row's left end, the primary's slot at its right end and
    -- the secondary's against that, all of one width in every state, so that no press ever stands where
    -- another did. Where they have no room together the primary gives width first. A secondary the set does not
    -- name stands on the row over them.
    local function pressPlaces(self, set, width)
        local places, x = { at = {}, wide = {} }, 0
        for _, presses in ipairs(set.tertiaries or {}) do
            local wide = widestPress(presses, 100, UI.ACTION_BAR_TERTIARY_MAX)
            for _, button in ipairs(presses) do
                if type(button) == "table" then places.at[button], places.wide[button] = x, wide end
            end
            if wide > 0 then x = x + wide + gap end
        end
        places.secondary = widestPress(set.secondaries, nil, UI.ACTION_BAR_SECONDARY_MAX)
        for _, button in ipairs(set.secondaries or {}) do
            if type(button) == "table" then places.wide[button] = places.secondary end
        end
        local beside = x + (places.secondary > 0 and places.secondary + gap or 0)
        places.primary = math.max(1, math.min(primaryNeed(self, width), width - beside))
        places.key = beside .. ":" .. places.secondary .. ":" .. places.primary
        return places
    end

    -- How wide a bar has to be for the presses of `set` to have their places at whole captions.
    function frame:PlacesNeed(set)
        local need = 2 * pad + (self._slotMembers ~= nil and familySlotNeed(self) or 0)
        for _, presses in ipairs(set.tertiaries or {}) do
            need = need + widestPress(presses, 100, UI.ACTION_BAR_TERTIARY_MAX) + gap
        end
        return need + widestPress(set.secondaries, nil, UI.ACTION_BAR_SECONDARY_MAX) + gap
    end

    -- Asks for the context line on a row of its own in every state (hugging form only). `set` names
    -- every press the host may ever show: `secondaries`, and `tertiaries` as lists of presses that
    -- share a place. The row is taken only if the widest of each fit one press row together,
    -- whatever state the bar is in. Where they do not, the quiet presses' row is kept in every
    -- state instead. With `set.places` it is taken in any case and form, and each press has a place
    -- of its own under it (pressPlaces). nil gives the row up. Answers whether it was taken.
    function frame:SetContextRow(set)
        local width, on, places = self._w, false, nil
        local asked = type(set) == "table" and type(width) == "number" and width > 0
        if asked and set.places == true then
            on, places = true, pressPlaces(self, set, width)
        elseif asked then
            local need = primaryNeed(self, width)
            local widest = widestPress(set.secondaries, nil, UI.ACTION_BAR_SECONDARY_MAX)
            if widest > 0 then need = need + gap + widest end
            for _, place in ipairs(set.tertiaries or {}) do
                local most = widestPress(place, 100, UI.ACTION_BAR_TERTIARY_MAX)
                if most > 0 then need = need + gap + most end
            end
            on = need <= width
        end
        local quiet = asked and not on
        if (self._contextRowAsked == true) == on and (self._quietKept == true) == quiet
            and (places and places.key) == (self._places and self._places.key) then
            return on
        end
        self._contextRowAsked, self._places = on, places
        self._quietKept = quiet
        self._tallSeen = nil
        local telling = self._tellingHost
        self._tellingHost = true
        self:Layout()
        reheight(self)
        self._tellingHost = telling
        return on
    end

    -- `fn(bar, height)` hears every later change of height in the same frame, and the bar takes the
    -- hugging form. The host must keep the bar's bottom edge fixed and lay out what stands above to
    -- its top, so the primary press never moves. Without this call the bar keeps the reserved form.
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

    -- Attaches the bar to the press and detaches the previous one, so the bar shows only its
    -- current primary's states.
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

    -- `members`: every caption this surface may put on its primary, as presses, confirm caption ids
    -- or functions that answer words. The slot is as wide as the widest. nil: none declared.
    function frame:SetPrimaryFamily(members)
        self._slotMembers = type(members) == "table" and members or nil
        self._slotNeed = nil
        return self:Layout()
    end
    -- Keeps the empty slot, so a press offered beside it never stands where the primary does.
    function frame:HoldPrimaryPlace(on)
        on = on == true or nil
        if self._holdPrimary == on then return false end
        self._holdPrimary = on
        return self:Layout()
    end

    function frame:PrimarySlotWidth()
        return measurePrimary(self, self._w)
    end

    -- `how.mayDrop`: the press confirms nothing, so it may move to row 2; one the player confirms
    -- with stays on row 1.
    function frame:SetSecondary(button, how)
        local previous = self._secondary
        if previous ~= nil and previous ~= button and movable(previous) then
            call(previous, "Hide")
            -- Off the slot, so that its own width reads as that and not as the next one's.
            call(previous, "ClearAllPoints")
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
                    -- Anchors off first, or the width read is the slot's (`ownWidth`).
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

    -- The context: `{ item, qtyResolver, unit, total, totalWord, noteResolver, noteShort, noteRow }`,
    -- every field optional. Numbers only the current task carries; this bar reads no price.
    -- `totalWord`: the surface's own words for the total, said before it ("you get"). `noteShort`
    -- answers shorter words for the note, or none (LayoutContext). `noteRow`: a note alone that the
    -- presses would cut takes the row over them, as a line with a figure does; without it, it stays
    -- (Layout).
    function frame:SetContext(ctx)
        ctx = type(ctx) == "table" and ctx or {}
        -- A new line for another item or version; the same line put back keeps its answer
        -- (`nameRowFor`).
        if ctx.item ~= nil then
            local key = table.concat({ tostring(ctx.item), tostring(ctx.itemName),
                tostring(ctx.itemTail) }, "\1")
            if self._nameRow == nil or self._nameRow.key ~= key then self._nameRow = { key = key } end
        end
        if self.contextItem then
            wholeName(self)
            self.contextItem._contextShown = ctx.item ~= nil
            -- `SetItem` and `BindItem` answer whether the client has named the item; only then can
            -- its name be measured.
            if ctx.item ~= nil and type(ctx.itemName) == "string" and ctx.itemName ~= "" then
                self._contextItemNamed = self.contextItem:BindItem(ctx.item, ctx.itemName,
                    ctx.itemQuality, ctx.itemLink, ctx.itemTail) == true
            else
                self._contextItemNamed = ctx.item ~= nil
                    and self.contextItem:SetItem(ctx.item, ctx.itemQuality) == true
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
            self._totalLeads = type(ctx.totalWord) == "function"
            if self.contextTotalWord then
                self.contextTotalWord:SetResolver(self._totalLeads and ctx.totalWord or totalWord)
            end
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
            -- Without a `noteTone` the colour stays, since a surface may have set its own.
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

    -- Sets the bar's height again after a change made outside a layout. `moved`: the height changed
    -- even if the bar did not fold. While HoldLayout holds the bar this waits, so that the host is
    -- never told a height the bar only passes through.
    local function refit(self, moved)
        if (self._layoutHold or 0) > 0 then
            self._layoutOwed = true
        elseif refold(self) or moved then
            reheight(self)
        end
    end

    -- Moved only by the surface that sees each step finish. nil, or going idle, ready or done,
    -- takes it down.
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
        refit(self)
        return true
    end

    function frame:Progress()
        local bar = self.progress
        if bar == nil or not self._progressShown then return nil end
        return bar._done, bar._total
    end

    -- `model` may override the title (`titleResolver`), the sentence (`becauseResolver`, or
    -- `becauseKey` with `becauseFallback`), the register (`tone`) and the mark (`mark`). It is
    -- kept, so a host can put a state back exactly. `failed = true`: the game was handed the action
    -- and refused or failed it, so a "disarmed" or "guided" line shows danger.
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
            -- Hides the mark's text fallback too.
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
            -- Clear the words, not only the regions: a hidden region keeps its text, and the
            -- resolvers would draw it back at the next refresh.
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
            self:Layout()
            return true
        end
        do
            local tone = model and model.tone or nil
            if not ctl.ACTION_TONES[tone or ""] then tone = nil end
            local register = tone or ACTION_KIND_STATE[kind]
            if tone == nil and model ~= nil and model.failed == true
                and (kind == "disarmed" or kind == "guided") then
                register = "danger"
            end
            self._register = register
            if self.badge then
                self.badge:SetState(register, nil, nil,
                    ((kind == "done" and register == "ok") and "done")
                        or (model and model.mark) or nil)
            end
            paintZone(self)
        end
        if self.title then
            local titleResolver = model and model.titleResolver or nil
            local panel = self.diffPanel
            local reason = kind == "review" and panel ~= nil and panel:Reason() or nil
            if titleResolver == nil and reason ~= nil then
                -- The stop is about the primary's task, as in `confirmKit.reviewModel`.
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
                self.sentence:SetResolver(self._guidedSentence)
            elseif kind == "combat" and self._combatSentence ~= nil then
                self.sentence:SetResolver(self._combatSentence)
            elseif ACTION_KIND_SENTENCE[kind] ~= nil then
                self.sentence:SetResolver(ACTION_KIND_SENTENCE[kind])
            else
                self.sentence:Clear()
            end
            -- A guided bar presses nothing, so its instruction is the line to read.
            paintText(self.sentence.text, kind == "guided" and "text.hi" or "text.mid")
            local said = self.sentence:GetText()
            -- No colon after a title that ends its own sentence.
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

    -- `moneyWidthListener` is told first, because theme listeners are called in no fixed order.
    function frame:OnThemeChanged(kind)
        -- The light is graded by hand, so a palette change must repaint it.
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
        -- A new text size decides the name's row again.
        if self._nameRow ~= nil then self._nameRow.split = nil end
        self:Layout()
    end
    -- For figures beside the bar that must match its money form.
    function frame:MoneyTight() return self._tightMoney == true end
    -- What the line needs by itself, even while the pane holds it compact.
    function frame:MoneyNeedsTight()
        if self._ownTight ~= nil then return self._ownTight end
        return self._tightMoney == true and self._moneyHold ~= true
    end
    -- The pane may hold the bar compact (`UI.PaneMoneyTight`). Answers whether the form changed.
    function frame:HoldMoneyTight(hold)
        hold = hold == true
        if (self._moneyHold == true) == hold then return false end
        self._moneyHold = hold
        local was = self._tightMoney == true
        self:Layout()
        return (self._tightMoney == true) ~= was
    end
    -- For a press beside the bar.
    function frame:PressHeight() return rowHeight end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- Installed before the anchors, so the first layout reaches it. `_w` is the width inside the
    -- band's padding, `_outer` the frame's.
    call(frame, "SetScript", "OnSizeChanged", function(self, w)
        local outer = tonumber(w)
        if outer == nil or outer == self._outer then return end
        self._outer = outer
        -- A new width decides the name's row again; a state never does.
        if self._nameRow ~= nil then self._nameRow.split = nil end
        local inset, _, row, over, between = confirmKit.barMetrics(outer)
        pad, lift, rowGap = inset, over, between
        if row ~= rowHeight then
            -- A press mounted across its slot follows the slot's height.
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
    -- Starts folded, so the host hears it grow when the first press or line arrives.
    refold(frame)
    reheight(frame)
    anchor(frame, opts.point)
    frame:SetState("idle")
    frame:Layout()
    return frame
end

-- ── Private state ───────────────────────────────────────────────────────────
--
-- `perform`, the stages and the instructions are kept here and never on the frame, where any code
-- could read, call or replace them. Weak keys, so a dropped button drops its wiring.
local confirmState = setmetatable({}, { __mode = "k" })

-- One armed press for each task, across the window and the dock. Weak values, so a collected button
-- frees its task.
local armedByTask = setmetatable({}, { __mode = "v" })

-- Tasks whose outcome the game never stated; they cannot be armed again until something seen in the
-- game clears them.
local unknownLatch = {}
local unknownLatchCount = 0
local MAX_UNKNOWN_LATCH = 64

local function latchUnknown(taskUid)
    if taskUid == nil or unknownLatch[taskUid] then return end
    if unknownLatchCount >= MAX_UNKNOWN_LATCH then
        -- At the cap the whole set is dropped, because a half-remembered set is worse than none.
        unknownLatch, unknownLatchCount = {}, 0
    end
    unknownLatch[taskUid] = true
    unknownLatchCount = unknownLatchCount + 1
end

-- For a surface that has seen what happened to the task, such as the stack arriving in the bags.
function UI.ClearUnknownLatch(taskUid)
    if taskUid == nil or not unknownLatch[taskUid] then return false end
    unknownLatch[taskUid] = nil
    unknownLatchCount = unknownLatchCount - 1
    return true
end

function UI.IsUnknownLatched(taskUid)
    return taskUid ~= nil and unknownLatch[taskUid] == true
end

-- ── Client reads on the click path ──────────────────────────────────────────

-- An unreadable answer counts as not in combat: the client enforces its own protection, and this
-- only gives a better message.
local function inCombat()
    return BBB.ActionKit.inCombat("open")
end

-- Whether one of the game's own confirmations is standing. Read only: never click or hide one. The
-- client puts a dialog in the first free slot, so any shown slot counts; another dialog only delays
-- our deadline. `StaticPopup_Visible` answers only for a named dialog.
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

-- Used by the click and the drawing alike, so rounding never refuses a press that is drawn ready.
function confirmKit.settling(at, now)
    return at + UI.CONFIRM_SETTLE_SECONDS - now > 0
end

-- Starts the press's settle after a click that changed what it shows without acting (a stop, a
-- review, a refresh), so the second half of a double-click acts on nothing the player has not seen.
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

-- `revalidate` reads its whole input live, so the context's age proves nothing: set for the press,
-- or for one context (a price the player typed).
function confirmKit.liveInputs(st, ctx)
    return st.freshnessFromRevalidate == true
        or (type(ctx) == "table" and ctx.freshnessFromRevalidate == true)
end

confirmKit.now = frameNow

-- A press armed just after the try press moved its family up stands where that click landed, so it
-- settles first. A repaint of the same task keeps the instant; another task starts it again.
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

-- For a press built with `opts.figuresOf`: every arm must stand UI.CONFIRM_SETTLE_SECONDS before a
-- click acts. Two exceptions: the player picked the task (`ctx.picked`), or the same figures are
-- armed again over a standing arm (`was` is the phase before it).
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

-- For a surface's other presses: that click may have moved one of them to where it landed.
function UI.ConfirmJustClimbed(family)
    local at, now = confirmKit.climbed[family], frameNow()
    return at ~= nil and now ~= nil and (now - at) < UI.CONFIRM_SETTLE_SECONDS
end

-- Whether the family is switched off: the reason id, or false. The website's switch for this
-- release is read first. An adapter says it with a bare `false` or an `enabled()` that answers
-- false; a missing registry means nothing is off.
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

-- Through Probe.lua's accessors only: a second listener could disagree about whose refusal it was.
-- `OwnProtectionRefusal` holds ours alone, so other addons' refusals cannot push it out.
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

-- Must name this addon and one of the family's calls. Another addon's refusal taken for ours would
-- move a working family to the guided row.
local function refusalIsOurs(row, calls)
    if type(row) ~= "table" or row.addon ~= ADDON_NAME then return false end
    if type(calls) ~= "table" then return false end
    -- The record stores names cut to its token length, so cut ours the same way.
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

-- ── The surface's bar and state view ────────────────────────────────────────
--
-- States go to the surface, never to chat. `kind` is a key of `ACTION_TITLES`; the state view hears
-- only calls that name a `viewVariant`.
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

-- Only this file sets an indefinite loading view, so a view the surface has drawn over since is
-- left alone.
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

-- A bar's own panel is reached through the bar, so that the bar grows for it.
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

-- nil on any fault or without `Actions.lua`; the surface then keeps the state it shows.
local function registryWords(method, code)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, BBB, code)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return text
end

-- `BBB:ActionArmRefusalText` gives a generic sentence for any other code, which would be wrong
-- advice.
local function isArmRefusal(code)
    local set = BBB.ACTION_ARM_REFUSALS
    if type(set) ~= "table" then return false end
    for index = 1, #set do
        if set[index] == code then return true end
    end
    return false
end

-- The surface's own words first, then the arm refusals (they say what the player can do), then the
-- registry's reasons.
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

-- Every timer carries the generation it was armed in and does nothing once the button has moved on,
-- so it never settles the next task.
local function bumpGeneration(st)
    st.generation = (st.generation or 0) + 1
    return st.generation
end

-- Through `writeCaption`, because the word comes from the confirm state and not from the build
-- options. A new word changes the width, so the bar lays out again.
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

-- The action's own caption, never the completing stage's.
function confirmKit.ownCaptionText(st)
    if st.baseCaptionId ~= nil then return UI.ConfirmCaption(st.baseCaptionId) end
    if type(st.captionWords) == "function" then
        local ok, text = pcall(st.captionWords)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    if st.key ~= nil then return label(st.key, st.fallback) end
    return nil
end


-- Greys the press with a reason until a new task, a Disarm or an observation; it is put back after
-- a fight.
function confirmKit.holdPress(button, st, key, text)
    st.hold = { key = key, text = text }
    if type(button.SetReason) == "function" then button:SetReason(key, text) end
end

-- Stops that the next click could only meet again, so the press greys. A short purse is not one:
-- the gold can come back.
confirmKit.REVIEW_DEAD_ENDS = {
    cap_exceeded = true, listing_gone = true, item_changed = true,
    identity_unprovable = true,
}

-- The next click acts at the price the difference shows, after its own re-check.
confirmKit.NEW_PRICE_CAPTIONS = { BUY_NEXT = "BUY_NEW_PRICE", POST_NEXT = "POST_NEW_PRICE" }
-- Every caption that a press built with caption `id` can wear.
function confirmKit.captionFamily(id, visit)
    visit(UI.ConfirmCaption(id))
    visit(UI.ConfirmCaption("REFRESH"))
    local priced = confirmKit.NEW_PRICE_CAPTIONS[id]
    if priced ~= nil then visit(UI.ConfirmCaption(priced)) end
end
-- Families that play the coin sound when their outcome is confirmed.
confirmKit.COIN = { buy = true, post = true }
confirmKit.PRICE_REASONS = { price_changed = true, quote_changed = true }

function confirmKit.reviewCaption(button, st, diff)
    local reason = type(diff) == "table" and diff.reason or nil
    local priced = confirmKit.PRICE_REASONS[reason]
        and confirmKit.NEW_PRICE_CAPTIONS[st.baseCaptionId] or nil
    if priced ~= nil then return setCaption(button, priced) end
    return restoreCaption(button, st)
end

-- A price stop says "at new price" only while the press is offered; greyed for another reason it
-- wears its own caption.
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
-- `diff.again` says the next click acts on what `diff.context` holds now, so no reason is one.
function confirmKit.holdDeadEnd(button, st, reason, diff)
    if not confirmKit.REVIEW_DEAD_ENDS[reason] then return false end
    if type(diff) == "table" and diff.again == true then return false end
    local own = type(diff) == "table" and diff.hold or nil
    if type(own) == "table" and type(own.key) == "string" then
        confirmKit.holdPress(button, st, own.key, own.fallback)
        return true
    end
    confirmKit.holdPress(button, st, "UI_DIFF_REASON_" .. reason:upper(),
        UI.DiffReasonText(reason))
    return true
end

-- Greys the press until an observation clears the latch: a press that does nothing must not look
-- live.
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

-- For a surface that reviews its own stops (`opts.onReview`). A stop on a listing that is gone says
-- that the click shows the next one, because the press after it commits.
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
-- A press that would ignore a click is drawn greyed: while its surface holds it (`SetNotReady`)
-- and, with `opts.drawSettle`, while it settles. The timer only repaints.
confirmKit.NOT_READY_KEY = "UI_CONFIRM_NOT_READY"

-- The game can hold every request for half a minute while our own market scan runs. nil for a
-- family that sends the auction house nothing.
function confirmKit.scanWait(family)
    if family == "buy" or family == "cancel" then return BBB:AHReadyText("throttled") end
    if family ~= "post" then return nil end
    return label("AUC_STATE_SWEEP_RUNNING",
        "A market scan is running; posting waits until it finishes.")
end

-- Read when the pointer arrives, since the house may have answered by then.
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

-- Seconds left of the longest settle, or 0.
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

-- Without a timer a settle is not drawn; the click's own checks still hold it.
function confirmKit.notReady(st)
    if st.notReady then return true end
    return st.settleToken ~= nil and confirmKit.settleLeft(st) > 0
end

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
        -- This arm needs no settle: drop the one an earlier arm drew.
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

-- The press's own limit (`opts.freshnessMax`) or the shared one.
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
-- How long the game makes the player wait between presses, by family: clicks, clicks on a greyed
-- press, refusals, and the seconds until the next press is ready. Kept in memory only, never saved,
-- exported or uploaded. A wait that ends for another reason (house closed, surface hidden, refusal,
-- another row picked) is dropped.
confirmKit.TIMED = { post = true, buy = true, cancel = true }
confirmKit.TIMED_ORDER = { "post", "buy", "cancel" }
confirmKit.PRESS_RING = 200
confirmKit.GATE_SHUT = { client_busy = true, throttle_not_ready = true }
confirmKit.timings = {}
-- By family, while its wait stands: when the click came, and the row it was on.
confirmKit.waitingSince, confirmKit.waitTask = {}, {}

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

-- The listing index too, because the Undercuts rows share one task.
function confirmKit.waitKey(ctx)
    local key = confirmKit.refusalKey(ctx)
    if type(ctx) == "table" and ctx.index ~= nil then
        return tostring(key) .. "\1" .. tostring(ctx.index)
    end
    return key
end

-- Counts only clicks that reached the game or its shut gate. One refused before that (funds, a
-- changed quote, a locked slot) says nothing about the game's speed.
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

-- The press comes back only on the player's own move, so the wait is dropped.
function confirmKit.noteRefused(st)
    if not confirmKit.TIMED[st.family] or not UI.PressTimingsOn() then return end
    local row = confirmKit.tally(st.family)
    row.refused = row.refused + 1
    confirmKit.dropWait(st.family)
end

-- Ends the family's wait. Not while the kit re-arms (`st.arming`), whose last step decides how the
-- press is drawn.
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

function confirmKit.onPressDown(button)
    local st = confirmState[button]
    if st == nil or not confirmKit.TIMED[st.family] or button:IsUIEnabled() then return end
    if not UI.PressTimingsOn() then return end
    local row = confirmKit.tally(st.family)
    row.greyed = row.greyed + 1
end

-- Hidden while its parent still shows means another press took its place, so the wait stands.
function confirmKit.onPressHidden(button)
    local st = confirmState[button]
    if st == nil or st.family == nil or confirmKit.waitingSince[st.family] == nil then return end
    local _, parent = call(button, "GetParent")
    local seen, visible = call(parent, "IsVisible")
    if seen and visible == true then return end
    confirmKit.dropWait(st.family)
end

--- `waits` is how many are kept; `median` and `worst` are in seconds, nil with none. Empty where no
--- timings are kept.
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

function UI.ResetPressTimings()
    confirmKit.timings, confirmKit.waitingSince, confirmKit.waitTask = {}, {}, {}
    return true
end

-- A call that was made and then raised is `unknown`: nobody knows whether the game acted, and "Not
-- done" would invite a second press. Any other code means nothing was spent.
local FAILURE_KINDS = {
    refused_by_client = "refused", commit_failed = "unknown", perform_raised = "unknown",
}

-- ── The outcome ─────────────────────────────────────────────────────────────
--
-- The one exit for every path: greys the button, frees the task, latches an unknown, records the
-- mechanism and emits exactly one outcome. `model` is what the caller already wants shown.
local function settle(button, st, result, code, model)
    if st.phase == "done" or st.phase == "idle" then return false end
    local ctx = st.ctx
    st.finishing, st.finished = nil, nil
    -- The client's refusal event, passed on to the surface.
    local refusedBy = st.refusedBy
    st.refusedBy = nil
    -- The game was handed this action, so a failure now is its outcome and not a stand-down.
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
        -- The player gets the button back only through the try press, never by clicking into the
        -- same refusal.
        mechanismMoved = UI.DegradeMechanism(st.family, code, confirmKit.refusalKey(ctx))
        -- A refusal the surface observed itself also names the blocked press.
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
    -- The action went through, so the earlier refusal no longer needs saying.
    if result == "confirmed" and type(st.family) == "string" then
        confirmKit.refusals[st.family] = nil
    end
    -- The bar always states the kind; the state view hears only codes that have words.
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
            -- A copy: the caller's model is never written to.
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
        -- The coin sounds only for a buy or post this press handed to the game; the player's own
        -- move has the game's sound.
        if handed and st.mechanism == MECHANISM_INSECURE and confirmKit.COIN[st.family or ""] then
            confirmKit.sound("coin")
        end
    elseif result == "cancelled" then
        renderState(st, "idle")
    end
    -- An indefinite view has no deadline, so an outcome that draws nothing there must clear it, or
    -- "answer the game's window" would stay up.
    if viewWaiting(st) then pcall(st.stateView.Set, st.stateView, "empty", nil) end
    releaseTask(st)
    st.ctx = nil
    emitOutcome(st, ctx, result, code, refusedBy)
    -- Last, because the surface's remount replaces the frame this call stands on.
    if mechanismMoved and type(st.onMechanismChanged) == "function" then
        pcall(st.onMechanismChanged, st.family, UI.ConfirmMechanism(st.family))
    end
    return true
end

-- The game's own confirmation is standing; there is no deadline while the player reads it.
local function enterAsk(st)
    if st.phase == "blizzard_confirm" then return false end
    st.phase = "blizzard_confirm"
    renderState(st, "blizzard_confirm", { indefinite = true }, "loading")
    return true
end

-- Once per attempt, UI.CONFIRM_REFUSAL_WINDOW after the click. A refusal it cannot attribute
-- changes nothing.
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
    -- `opts.refusalStands(ctx)` false: the surface's own lane does not take this refusal, so
    -- neither does the press.
    if ours and type(st.refusalStands) == "function" then
        local ok, stands = pcall(st.refusalStands, st.ctx)
        if ok and stands == false then ours = false end
    end
    if not ours then
        if st.phase == "pending" and blizzardConfirmVisible() then enterAsk(st) end
        return false
    end
    st.refusedBy = row.event
    -- Refused while finishing outside a click: that says nothing about the press, so the family
    -- keeps its button.
    if st.finished then
        settle(button, st, "failed", "finish_refused")
        return true
    end
    local caption = confirmKit.ownCaptionText(st)
    settle(button, st, "failed", "refused_by_client", {
        becauseResolver = function() return UI.RefusedBecauseText(caption) end,
        nextResolver = UI.RefusedNext,
    })
    return true
end

-- While one of the game's popups stands, the clock is suspended; once it is gone a full window
-- starts again.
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
        -- Take "answer the game's window" down with the popup; the new deadline bounds this wait.
        renderState(st, "pending", { indefinite = true },
            viewWaiting(st) and "loading" or nil)
        armTimer(st.deadline or UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    -- The surface's lane still follows the action and will end it itself, so look again a window
    -- later.
    if confirmKit.stillWatching(st) then
        armTimer(UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    -- A refusal can come late: look once more before calling it unknown.
    if probeRefusal(button, st, generation) then return true end
    -- An uncompleted stage is cancelled, not unknown: nothing was bought. A stage with its own
    -- `abandon` cancels only the purchase it started.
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

-- Waits by the client's own deadline where the stage has one (`deadlineFn`), else
-- UI.CONFIRM_PENDING_TIMEOUT.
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
    -- The client can raise its confirmation inside the call, before any timer looks.
    if blizzardConfirmVisible() then
        enterAsk(st)
        return
    end
    local quiet = confirmKit.quietWait(st)
    if quiet == nil then
        renderState(st, "pending")
        return
    end
    -- `opts.quietWait`: only the press shows the wait until it has lasted this many seconds; then
    -- the bar names it by its title alone.
    renderState(st, "ready")
    armTimer(quiet, function()
        if st.generation ~= generation or st.phase ~= "pending" then return end
        renderState(st, "pending", confirmKit.QUIET_NAMED)
    end)
end

confirmKit.QUIET_NAMED = { becauseResolver = function() return "" end }

function confirmKit.stillWatching(st)
    if type(st.stillWatching) ~= "function" then return false end
    local ok, watching = pcall(st.stillWatching, st.ctx)
    return ok and watching == true
end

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

-- Stops whose title says all that their sentence would.
confirmKit.TITLE_SAYS_IT = {
    price_changed = true, qty_changed = true, listing_gone = true, bid_changed = true,
    time_left_changed = true, realm_changed = true, item_changed = true,
}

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

-- A re-check said no: draw the difference, take the re-checked context and emit "blocked". Nothing
-- is performed; a separate click runs the whole path again.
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
    -- The next acting click waits out the dwell, so the second half of a double-click accepts
    -- nothing it has not shown.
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

-- A bar mounted during a review must show the review, not an empty line.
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

-- Events are registered per button, so every stage's events reach the handler in every stage; only
-- the stage's own list says which one answers it.
local function stageAwaits(stage, event)
    local await = stage.awaitEvents
    if await == nil then return false end
    for i = 1, #await do
        if await[i] == event then return true end
    end
    return false
end

-- The client's answer to a stage: the same button is armed again to complete the purchase, and a
-- changed quote stops on the difference.
local function onStageEvent(button, st, generation, event, ...)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    if stage == nil then return false end
    if stage.failEvents ~= nil then
        for i = 1, #stage.failEvents do
            if stage.failEvents[i] == event then
                local code = type(stage.failCodes) == "table" and stage.failCodes[event] or nil
                if type(code) ~= "string" then code = "quote_unavailable" end
                settle(button, st, "cancelled", code)
                return true
            end
        end
    end
    -- Only this stage's own event advances it, and never past the last stage: a repeat of stage
    -- one's event must not void the deadline and refusal check of the money call in flight. The
    -- surface that observes the action settles the last stage.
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

-- Offers the completing press. It settles first, because it stands where the last click landed,
-- unless the stage says it shows the same figures (`stage.stands`). `diff` stops it on that
-- difference.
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
            diff = type(changed) == "table" and changed or { reason = "quote_changed" }
        end
    end
    if diff ~= nil and st.phase == "armed" then enterReview(button, st, diff) end
    st.arming = nil
    confirmKit.noteDrawn(button, st)
    return true
end

-- The answer waits on the game's gate, so each of the stage's `finishEvents` asks again. After
-- UI.CONFIRM_FINISH_SECONDS the completing press is offered; the timer finishes nothing.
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

-- Completes the purchase that the player's click began, only from that press's own stage events and
-- only after the click's checks 1, 3 and 5 have run again. `stage.finishes(ctx, event, ...)`
-- answers true, "wait", "end" with a code, or nil with a difference. This answers "done", "wait",
-- or nil for the completing press.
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

-- The one place `perform` is called; test_ui_confirm holds it to that. The whole path must run
-- inside this call, with no timer, yield or event between: the client's hardware event lasts only
-- for the handler it was delivered to.
local function onConfirmClick(button)
    local st = confirmState[button]
    if st == nil then return false end
    if st.phase == "pending" or st.phase == "blizzard_confirm" or st.phase == "done" then
        return false
    end
    local ctx = st.ctx
    if type(ctx) ~= "table" then return false end

    -- 1. The family's switch.
    local off = adapterOff(st.family)
    if off then
        button:Disarm(off)
        return false
    end

    -- 2a. A listing Watch found acts only once it has stood `watchDwell.seconds`. A click before
    -- that does nothing and starts the dwell again, so a repeating key or a wheel never gets
    -- through. `pressedAt` tells Watch that the player answered.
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

    -- 2. A stop the surface reviews (`opts.onReview`): this click only takes the numbers shown; the
    --    next one acts. If they moved again the review stops on them, so nothing is accepted
    --    unseen.
    if st.phase == "review" and st.reviewDiff ~= nil and type(st.onReview) == "function" then
        confirmKit.sound("press")
        local reviewed, again = pcall(st.onReview, ctx, st.reviewDiff)
        if reviewed and type(again) == "table" and st.phase == "review" then
            enterReview(button, st, again)
        end
        confirmKit.dwell(st)
        return false
    end

    -- 2b. A context with `shownAt` must have stood on screen for UI.CONFIRM_SETTLE_SECONDS.
    local shownAt = tonumber(ctx.shownAt)
    if shownAt ~= nil then
        local at = frameNow()
        if at ~= nil and confirmKit.settling(shownAt, at) then return false end
    end
    -- The same for a press the try press just brought back.
    if confirmKit.handedOn(st) then return false end

    -- 2c. The press's own dwell after a stop or a review.
    if confirmKit.dwelling(st) then return false end
    -- And the figures it is armed over must have stood (`confirmKit.noteStood`).
    if confirmKit.standing(st) then return false end

    -- 3. Combat.
    if inCombat() then
        st.fight = true
        button:SetReason("IN_COMBAT")
        renderState(st, "combat")
        return false
    end

    -- 4. Freshness: an old context goes to the surface's refresh instead. Without `ctx.asOf` its
    --    age counts from the arm.
    local asOf = tonumber(ctx.asOf) or st.armedAt
    local now = frameNow()
    if not confirmKit.liveInputs(st, ctx) and asOf ~= nil and now ~= nil
        and (now - asOf) > confirmKit.freshnessMax(st) then
        confirmKit.sound("press")
        button:SetStale()
        -- The refresh may arm again inside this click, so the dwell starts first.
        confirmKit.dwell(st)
        if type(st.onRefresh) == "function" then pcall(st.onRefresh, ctx) end
        return false
    end

    -- An unsettled outcome locks its task: arming it again is how a player pays twice.
    if UI.IsUnknownLatched(ctx.taskUid) then
        st.phase = "review"
        st.reviewDiff = nil
        confirmKit.holdUnknown(button, st)
        renderState(st, "unknown", nil, "error")
        return false
    end

    -- 5. The re-check. Raising counts as a no.
    local safe, verdict, diff = pcall(st.revalidate, ctx)
    if not safe then verdict, diff = false, { reason = "revalidation_raised" } end

    -- 6. Anything moved: stop.
    if verdict == false or verdict == nil then
        enterReview(button, st, diff)
        return false
    end

    -- 7. Only the plain call acts; a guided family has no button.
    if st.mechanism ~= MECHANISM_INSECURE then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    local perform = (stage ~= nil and stage.perform) or st.perform
    if type(perform) ~= "function" then
        settle(button, st, "failed", "no_perform")
        return false
    end
    -- Before the call, because the client reports a refusal after it; here and not at build, so
    -- that showing a press costs no listener.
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
        -- `waits`: nothing was spent and the action stands at its stage, so the press is held until
        -- its surface lets it go.
        if waits == true then
            button:SetNotReady(true)
            return false
        end
        -- The price moved before the money call, so the press stays at its stage and shows the
        -- difference. Every other refusal ends the action.
        if code == "quote_changed" then
            if type(quoteDiff) ~= "table" then quoteDiff = { reason = "quote_changed" } end
            enterReview(button, st, quoteDiff)
            return false
        end
        settle(button, st, "failed", code or "perform_refused")
        return false
    end
    confirmKit.sound("press")
    enterPending(button, st, stage)
    return true
end


-- ── UI.ConfirmButton ────────────────────────────────────────────────────────
--
-- Answers nil, with the reason on the surface's state view, when `opts` lacks `revalidate`, a
-- mechanism or what the mechanism needs.
local CONFIRM_EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

local function refuseBuild(opts, id)
    renderState({ actionBar = opts.actionBar, stateView = opts.stateView }, "disarmed",
        { becauseResolver = BUILD_REASONS[id] }, "error")
    return nil
end

-- A guided row: instructions instead of a button, and an outcome that is observed. It never reads
-- `opts.perform`.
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

    -- Every guided row carries the way back to the plain press.
    frame.tryMechanism = UI.TryMechanismRow(frame, {
        family = opts.family,
        width = opts.width,
        refused = opts.tryRefused,
        tip = opts.tryTip,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -themeSpace("xs", 2) },
        captionFn = function()
            -- For a surface whose press has words of its own, not the family's.
            if opts.tryCaption ~= nil then return UI.ConfirmCaption(opts.tryCaption) end
            if opts.caption ~= nil then return UI.ConfirmCaption(opts.caption) end
            if opts.key ~= nil then return label(opts.key, opts.fallback) end
            return nil
        end,
        onUpgrade = function(mechanism)
            if type(opts.onMechanismChanged) ~= "function" then return end
            pcall(opts.onMechanismChanged, opts.family, mechanism)
        end,
        -- Over a listing Watch found this counts as the player's answer, as a click on the action
        -- would.
        onPress = function()
            local dwell = type(st.ctx) == "table" and st.ctx.watchDwell or nil
            if type(dwell) == "table" then dwell.pressedAt = frameNow() end
        end,
    })

    -- `GENERIC` gives way to the family's own words, because a surface cannot know at build which
    -- house it stands at.
    function frame:Instruction()
        -- `guided.tryInstruction`: the words while the try press is offered, so the bar names one
        -- way and not two.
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
        -- Before the early return: the try press must work even if the label was never built.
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
        -- Showing the instruction is the attempt; the outcome comes from an observation.
        emitOutcome(st, ctx, "attempted", nil)
        return true
    end

    function frame:Settle(result, code) return settle(self, st, result, code) end

    function frame:Disarm(reasonKey)
        releaseTask(st)
        st.ctx, st.phase = nil, "idle"
        if self.instruction then applyText(self.instruction, nil) end
        if reasonKey == "IN_COMBAT" then
            -- Stood down for a fight, so say that and not "something changed".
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

    function frame:RenderGuided()
        if st.fight then return renderState(st, "combat") end
        -- Only over the task the game refused, not over later ones.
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

    -- On a bar the state line carries the instruction, so the row holds only its try press, and the
    -- warning moves to that press's hover.
    function frame:SetBarMode(on, bar)
        on = on and true or false
        local try = self.tryMechanism
        if try ~= nil then try._bar = on and type(bar) == "table" and bar or nil end
        if self._barMode == on then return true end
        self._barMode = on
        if self.glyph then call(self.glyph, on and "Hide" or "Show") end
        if self.instruction then call(self.instruction, on and "Hide" or "Show") end
        if try == nil then return true end
        -- The bar sized the row to the press, so the press fills it.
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
                call(try, "Refresh")
            end
        end
        if try.warning then call(try.warning, on and "Hide" or "Show") end
        if on and press and not self._warningHover then
            -- This hover replaces the press's own, whose lines its `SetOwner` wipes, so it says the
            -- greyed reason itself. A greyed press takes no click and needs no warning.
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

    function frame:BarPress()
        return self.tryMechanism and self.tryMechanism.press or nil
    end

    -- nil while the row offers no try press.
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

    -- The fight changes only the bar's line; the row keeps its task.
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
        -- The confirm path plays the sound, once per click it takes.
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
        -- `captionId` changes for a completing stage; this one does not.
        baseCaptionId = opts.caption,
        -- `opts.failureSentence(code)`: the surface's own words, asked before the registry's.
        failureSentence = type(opts.failureSentence) == "function" and opts.failureSentence
            or nil,
        -- This press's `revalidate` reads its whole input live and stops on any change, so it never
        -- goes stale.
        freshnessFromRevalidate = opts.freshnessFromRevalidate == true,
        -- Seconds, or a function answering them.
        freshnessMax = opts.freshnessMax,
        -- true, or a function answering it: draw the press greyed while it settles.
        drawSettle = opts.drawSettle,
        -- Seconds, or a function answering them: how long only the press shows a wait before the
        -- bar names it.
        quietWait = opts.quietWait,
        -- Answers a locale key and its text for the hover of a press locked on an unknown outcome.
        unknownHold = type(opts.unknownHold) == "function" and opts.unknownHold or nil,
        -- `opts.figuresOf(ctx)`: one value for what a click would act on, or nil
        -- (`confirmKit.noteStood`).
        figuresOf = type(opts.figuresOf) == "function" and opts.figuresOf or nil,
        -- `opts.stillWatching(ctx)`: true while the surface still follows the action, so the
        -- deadline settles nothing.
        stillWatching = type(opts.stillWatching) == "function" and opts.stillWatching or nil,
        -- `opts.refusalStands(ctx)`: false where the surface does not take the refusal as its own.
        refusalStands = type(opts.refusalStands) == "function" and opts.refusalStands or nil,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st
    if confirmKit.TIMED[opts.family] and UI.PressTimingsOn()
        and type(frame.HookScript) == "function" then
        pcall(frame.HookScript, frame, "OnMouseDown", confirmKit.onPressDown)
        pcall(frame.HookScript, frame, "OnHide", confirmKit.onPressHidden)
    end

    -- A press greyed for a fight stays greyed until it ends, whoever enables it. A client whose
    -- lockdown has already lifted lets it through, so a missed event strands nothing.
    local plainSetUIEnabled = frame.SetUIEnabled
    function frame:SetUIEnabled(enabled)
        -- Given back when the press is drawn ready again.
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

    -- While `on`, enabling the press draws it greyed with a "ready in a moment" hover; letting go
    -- gives back what was last asked. No click is taken or made.
    function frame:SetNotReady(on)
        on = on and true or nil
        if st.notReady == on then return false end
        st.notReady = on
        confirmKit.applyReady(self, st)
        return true
    end

    if opts.caption ~= nil then setCaption(frame, opts.caption) end

    -- The only OnClick. The pcall keeps a raise out of the client's own dispatch, where the player
    -- would see a Lua error.
    call(frame, "SetScript", "OnClick", function(self)
        if not self:IsUIEnabled() then return end
        local ok, err = pcall(onConfirmClick, self)
        if ok then return end
        st.faultMessage = tostring(err)
        settle(self, st, "failed", "perform_raised")
    end)

    -- Each in its own pcall: `RegisterEvent` raises on an event this client does not have.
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
            -- Not while the game has the action or it has ended: the fight's end would then offer a
            -- press that must stay greyed.
            if st.phase == "armed" or st.phase == "review" or st.phase == "stale"
                or st.phase == "idle" then
                self:SetReason("IN_COMBAT")
            end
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
                -- A stop keeps the caption of its next click.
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
            -- Only where this press put the combat line up.
            local bar = st.actionBar
            if type(bar) == "table" and type(bar.State) == "function"
                and bar:State() == "combat" and bar:Primary() == self then
                syncBar(st)
            end
            return
        end
        if event == "AUCTION_HOUSE_CLOSED" then confirmKit.dropWait(st.family) end
        onStageEvent(self, st, st.generation, event, ...)
    end)

    -- Arms the button and never clicks it. Refuses a task that another live button holds
    -- ("task_held"): two armed presses could buy it twice. Refuses while an action is in flight
    -- ("in_flight"), so a repaint cannot void its refusal check or offer a second press. A review
    -- of the same task keeps its difference and answers "review"; call `Disarm` first to drop it.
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
        -- Step 4 of the click counts age from here when the context has no `asOf`.
        st.armedAt = frameNow()
        confirmKit.noteShown(st, ctx)
        -- A finished purchase left "Complete purchase" standing.
        st.captionId = opts.caption
        if uid ~= nil then armedByTask[uid] = self end
        clearDiff(st)
        st.hold = nil
        -- Another row picked by the player ends the last click's wait. `playerPick`: a pick that
        -- still has to settle.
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

    -- The sentence goes on the state line and not through `SetReason`, which would grey the press
    -- the player needs for the refresh.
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

    -- A difference goes too, or its review press would click a disarmed button.
    function frame:Disarm(reasonKey)
        bumpGeneration(st)
        releaseTask(st)
        st.finishing, st.finished, st.byWheel = nil, nil, nil
        st.ctx, st.phase = nil, "idle"
        st.reviewDiff = nil
        clearDiff(st)
        -- Back to the first stage, or the press would read "Complete purchase" with nothing to
        -- complete.
        if st.stageIndex ~= 1 then
            st.stageIndex = 1
            st.captionId = opts.caption
            restoreCaption(self, st)
        end
        local held = st.hold ~= nil
        st.hold = nil
        if reasonKey == "IN_COMBAT" then
            -- The window stands idle presses down for a fight.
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

    -- nil detaches. The bar's own `SetPrimary` calls this.
    function frame:AttachActionBar(bar)
        st.actionBar = type(bar) == "table" and bar or nil
        if st.actionBar ~= nil then syncBar(st) end
        return true
    end
    function frame:ActionBar() return st.actionBar end

    -- For the surface that has seen what happened to the action.
    function frame:Settle(result, code) return settle(self, st, result, code) end

    -- An action another press of the surface sent (the game's own second press over a post it held) is
    -- waited on here as one this press's click sent, until the surface settles it. Calls nothing.
    -- Answers whether it waits.
    function frame:Await(ctx)
        if self:SetContext(ctx) ~= true or st.phase ~= "armed" then return false end
        enterPending(self, st)
        return true
    end

    -- `fn` answers the caption; nil goes back to the key. A caption set by the press's state stays
    -- until that state ends.
    function frame:SetCaptionWords(fn)
        if type(fn) ~= "function" then fn = nil end
        if st.captionWords == fn then return false end
        st.captionWords = fn
        if st.phase == "idle" or st.phase == "armed" then restoreCaption(self, st) end
        return true
    end

    -- Every caption this press can wear, so the bar can keep its slot at one width.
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

    -- For a surface that moved the press on screen: the next click acts only once it has stood
    -- there. Answers whether it was held.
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
-- The player's key (unbound by default) runs the bar's own OnClick inside the key's hardware event,
-- so every check runs as for the mouse. It presses only an armed, ready Buy next, Post or Cancel
-- next. Any stop, stale or greyed press, guided row or second stage is left to the mouse, and so
-- are two such presses on screen at once.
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
    -- `notReady`: also count a press greyed only because its surface holds it.
    if not button:IsUIEnabled() and not (notReady and st.notReady and st.wantEnabled ~= false) then
        return false
    end
    local seen, visible = call(button, "IsVisible")
    if not (seen and visible == true) then return false end
    local read, text = call(button, "GetText")
    return read and text == UI.ConfirmCaption(caption)
end

-- The binding cannot tell which of its keys fired, so any wheel key counts.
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

-- A scroll must never buy a listing Watch found; the player is told why once per listing. Answers
-- whether the wheel shares the key.
function confirmKit.wheelRule(dwell)
    if not confirmKit.wheelBound() then return false end
    if type(dwell) == "table" and not dwell.wheelSaid and type(BBB.Print) == "function" then
        dwell.wheelSaid = true
        pcall(BBB.Print, BBB, label("SHOP_WATCH_WHEEL_KEY",
            "Keys bound with the mouse wheel won't buy, so a scroll can't. Click Buy next."))
    end
    return true
end

-- Over a held listing from Watch the key buys nothing but counts as the player's answer, unless the
-- wheel shares the key.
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

-- Presses nothing where two presses qualify. `watchOnly`: only over a listing Watch found.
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
        -- A waiting Cancel next goes before the check behind it (UI/CancelScan.lua).
        if type(BBB.CancelScanDeadPress) == "function" then pcall(BBB.CancelScanDeadPress, BBB) end
        return false
    end
    local foundState = confirmState[found]
    local ctx = type(foundState.ctx) == "table" and foundState.ctx or {}
    local dwell = ctx.watchDwell
    if watchOnly and dwell == nil then return false end
    if dwell ~= nil and confirmKit.wheelRule(dwell) then return false end
    -- `ctx.unasked`: the surface picked this item by itself, so a scroll must not answer it.
    if type(ctx.unasked) == "function" and confirmKit.wheelBound() then
        local asked, unasked = pcall(ctx.unasked, ctx)
        if not asked or unasked == true then return false end
    end
    local ok, handler = call(found, "GetScript", "OnClick")
    if not ok or type(handler) ~= "function" then return false end
    -- A key the wheel shares may begin a purchase but never finish one: Complete purchase then
    -- waits for a click.
    foundState.keyIsWheels = confirmKit.wheelBound() or nil
    handler(found, "LeftButton", false)
    foundState.keyIsWheels = nil
    return true
end

confirmKit.OFFERED_PHASES = { armed = true, stale = true, review = true, pending = true,
    blizzard_confirm = true }

--- `families` is a set (`{ buy = true }`). Guided rows count; an armed press holds its task in
--- `armedByTask`.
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
