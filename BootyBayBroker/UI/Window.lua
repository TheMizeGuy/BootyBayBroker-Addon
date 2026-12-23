-- UI/Window.lua — the shell: one window, its chrome, sidebar nav and geometry, the ways
-- a player opens it, and the section registry the other UI files mount into. It renders
-- no market number. Rules: one named frame (BootyBayBrokerWindow, for UISpecialFrames)
-- plus the file-scope `BBB_ToggleWindow` global; `db.profile.ui` lives OUTSIDE
-- DB_DEFAULTS, bounded on read and created on the first player write; every client call
-- feature-detected and pcall'd; no timer and no idle OnUpdate; combat disarms the confirm
-- buttons and leaves the window open; a section is a registration (order-tolerant,
-- last-wins), built on first selection and kept.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped file already uses.
local label = BBB.LocaleLabel

-- ── Constants ───────────────────────────────────────────────────────────────
--
-- The one NAMED frame, the key UISpecialFrames matches and run.lua's `^BootyBayBroker`
-- leak pattern reports: one spelling.
UI.WINDOW_FRAME_NAME = "BootyBayBrokerWindow"

-- `db.profile.ui`'s own schema version. A stored `v` HIGHER than this was written by a
-- newer build: this build reads shipped defaults and writes nothing back until the player
-- changes something.
UI.UI_STATE_VERSION = 1

-- 880 x 720 against the smallest supported client (a 1024 x 768 UIParent at scale 1:
-- 86% x 94%), so the screen clamp never fires on a default install. The height is a
-- CONTENT budget: the window clips nothing, and the Dashboard's status column needs ~560
-- units empty. A full Dashboard on a small client still exceeds it (the section scrolls).
UI.WINDOW_DEFAULT_WIDTH = 880
UI.WINDOW_DEFAULT_HEIGHT = 720
UI.WINDOW_MIN_WIDTH = 720
UI.WINDOW_MIN_HEIGHT = 440

-- Where a window nobody has moved opens, as both its own point and UIParent's: the
-- middle of the screen's left edge, away from the minimap and the launcher on its
-- ring in the top-right corner.
UI.WINDOW_DEFAULT_POINT = "LEFT"

-- How much of UIParent the window may never occupy. The clamp is the MAXIMUM and
-- it wins over the minimum on purpose: a window wider than the screen cannot be
-- dragged back onto it, so "too small" is recoverable and "off screen" is not.
UI.WINDOW_SCREEN_MARGIN = 40

-- Offsets are clamped to a square far larger than any supported resolution: the
-- point of the bound is to refuse a nan or a hand-edited 1e9, not to second-guess a
-- multi-monitor player's own drag.
UI.WINDOW_MAX_OFFSET = 4096

UI.WINDOW_TITLE_BAR_HEIGHT = 28
UI.WINDOW_STATUS_BAR_HEIGHT = 22
UI.WINDOW_SIDEBAR_WIDTH = 168
UI.WINDOW_SIDEBAR_COLLAPSED_WIDTH = 44
UI.WINDOW_CONTENT_PADDING = 12

-- A nav row is the sidebar less its `sm` inset on both sides, in either state
-- (spec 2026-09-22 section 2.7): 160 beside the labels, 36 around the icon alone.
-- Derived rather than typed, so a sidebar width that moves takes its rows with it.
UI.WINDOW_NAV_ROW_WIDTH = UI.WINDOW_SIDEBAR_WIDTH - 8
UI.WINDOW_NAV_ROW_COLLAPSED_WIDTH = UI.WINDOW_SIDEBAR_COLLAPSED_WIDTH - 8

-- The smallest control the shell draws, in either axis. A 16-px close button and a
-- 16-px resize grip are controls a player misses; the layout census and the render
-- harness both flag anything under it.
UI.WINDOW_HIT_TARGET = 20

-- The Settings slider's range and its step. Held HERE rather than inside
-- Theme.uiScale, which clamps the same range for a different reason: the theme
-- answers "is this readable", this answers "is this offered".
UI.WINDOW_MIN_SCALE = 0.70
UI.WINDOW_MAX_SCALE = 1.40
UI.WINDOW_SCALE_STEP = 0.05

-- The nine anchor points SetPoint accepts. A saved point outside the set is a
-- hand-edited or newer-build cell and yields the shipped default for that field
-- alone.
local ANCHOR_POINTS = {
    CENTER = true, TOP = true, BOTTOM = true, LEFT = true, RIGHT = true,
    TOPLEFT = true, TOPRIGHT = true, BOTTOMLEFT = true, BOTTOMRIGHT = true,
}

local DENSITIES = { regular = true, compact = true }
local COLOR_VISION = { off = true, deuter = true, protan = true, tritan = true }
-- "embedded" is deliberately NOT a member: where the dock embeds is decided by the
-- auction house generation, never by a stored preference (spec 01 section 9.6).
local DOCK_MOUNTS = { auto = true, companion = true }

-- ── The sidebar nav ─────────────────────────────────────────────────────────
--
-- Sixteen sections, My auctions', Leveling's and Farm routes' optional, in five groups (headers not selectable). The
-- ORDER is the contract, in one array the builder, the walker and the tests read. Every
-- label is a resolver holding its literal key and fallback (the shape test_locales reads).
-- An `optional` row is a section only once a file registers it (UI.RegisterSection): on a
-- client where none does it has no row, no id and no stored place.
local NAV = {
    { id = "dashboard", icon = "dashboard",
      text = function() return label("UI_NAV_DASHBOARD", "Dashboard") end },
    { id = "market", icon = "market",
      text = function() return label("UI_NAV_MARKET", "Market") end },
    { id = "tasks", icon = "task",
      text = function() return label("UI_NAV_TASKS", "Tasks") end },
    { group = "ah",
      text = function() return label("UI_GROUP_AH", "Auction house") end },
    { id = "shopping", icon = "shopping",
      text = function() return label("UI_NAV_SHOPPING", "Shopping") end },
    { id = "auctioning", icon = "auctioning",
      text = function() return label("UI_NAV_AUCTIONING", "Auctioning") end },
    { id = "cancel", icon = "cancel",
      text = function() return label("UI_NAV_CANCEL", "Cancel scan") end },
    { id = "myauctions", icon = "myauctions", optional = true,
      text = function() return label("UI_NAV_MY_AUCTIONS", "My auctions") end },
    { group = "production",
      text = function() return label("UI_GROUP_PRODUCTION", "Production") end },
    { id = "crafting", icon = "crafting",
      text = function() return label("UI_NAV_CRAFTING", "Crafting") end },
    { id = "leveling", icon = "leveling", optional = true,
      text = function() return label("UI_NAV_LEVELING", "Leveling") end },
    { id = "routes", icon = "routes", optional = true,
      text = function() return label("UI_NAV_FARM_ROUTES", "Farm routes") end },
    { group = "logistics",
      text = function() return label("UI_GROUP_LOGISTICS", "Logistics") end },
    { id = "mail", icon = "mail",
      text = function() return label("UI_NAV_MAIL", "Mail") end },
    { id = "vendor", icon = "vendor",
      text = function() return label("UI_NAV_VENDOR", "Vendor") end },
    { id = "warehouse", icon = "warehouse",
      text = function() return label("UI_NAV_WAREHOUSE", "Warehouse") end },
    { id = "destroy", icon = "destroy",
      text = function() return label("UI_NAV_DESTROY", "Destroy") end },
    { group = "records",
      text = function() return label("UI_GROUP_RECORDS", "Records") end },
    { id = "ledger", icon = "ledger",
      text = function() return label("UI_NAV_LEDGER", "Ledger") end },
    { id = "settings", icon = "settings",
      text = function() return label("UI_NAV_SETTINGS", "Settings") end },
}

-- WHAT EACH SECTION IS FOR, one sentence a row's hover says under its word, so a player
-- learns the map without opening thirteen sections. Where a section works is part of the
-- sentence; Tasks names the desktop app only where one has written to this install.
local NAV_HINT = {
    dashboard = function()
        return label("UI_NAV_HINT_DASHBOARD",
            "Your gold across characters, your daily net and your own auctions.")
    end,
    tasks = function()
        local ok, standalone = pcall(BBB.IsStandalone, BBB)
        if ok and standalone == true then
            return label("UI_NAV_HINT_TASKS_STANDALONE",
                "Task lists come with the desktop app; your own lists are in Shopping,"
                .. " Auctioning and Crafting.")
        end
        return label("UI_NAV_HINT_TASKS",
            "Your task list from the desktop app, one confirmed step at a time.")
    end,
    shopping = function()
        return label("UI_NAV_HINT_SHOPPING",
            "Buy your shopping list at the auction house, one confirmed purchase at a time.")
    end,
    auctioning = function()
        return label("UI_NAV_HINT_AUCTIONING",
            "Post from your bags at the auction house, priced by your posting rules.")
    end,
    cancel = function()
        return label("UI_NAV_HINT_CANCEL",
            "Checks your own auctions for undercuts while the auction house is open.")
    end,
    myauctions = function()
        return label("UI_NAV_HINT_MY_AUCTIONS",
            "Your listings as the auction house last showed them, and sale gold on its way.")
    end,
    market = function()
        return label("UI_NAV_HINT_MARKET",
            "Prices for every item at your auction house, to search, sort and compare from"
            .. " anywhere.")
    end,
    crafting = function()
        -- Only the clients whose page lists recipes to learn load the file that answers this.
        if type(BBB.CraftLearnOffered) == "function" and BBB:CraftLearnOffered() == true then
            return label("UI_NAV_HINT_CRAFTING_LEARN", "Recipes to make or learn, and your queue.")
        end
        return label("UI_NAV_HINT_CRAFTING", "Your craft queue and the materials it needs.")
    end,
    leveling = function()
        return label("UI_NAV_HINT_LEVELING",
            "The cheapest route to the skill you choose, counting your crafting time, at your prices.")
    end,
    routes = function()
        return label("UI_NAV_HINT_FARM_ROUTES",
            "Farms and mining routes, ranked by gold an active hour.")
    end,
    mail = function()
        return label("UI_NAV_HINT_MAIL",
            "The mail you opened and sent, and items to send to your other characters at a"
                .. " mailbox.")
    end,
    vendor = function()
        return label("UI_NAV_HINT_VENDOR",
            "What you sold to merchants, and what to sell or buy while one is open.")
    end,
    warehouse = function()
        return label("UI_NAV_HINT_WAREHOUSE",
            "Rules for what stays in your bags and what goes to the bank; Move all works at"
            .. " the bank.")
    end,
    -- By hand: the game offers no button that breaks an item down, so the section shows
    -- each one and the player does it (UI/Confirm.lua's destroy mechanism).
    destroy = function()
        return label("UI_NAV_HINT_DESTROY",
            "Items to break down into materials, one at a time, by hand.")
    end,
    ledger = function()
        return label("UI_NAV_HINT_LEDGER",
            "The sales, purchases and fees this character has recorded.")
    end,
    settings = function()
        return label("UI_NAV_HINT_SETTINGS",
            "What the addon shows in its window and in the game, scanning and sharing, and help.")
    end,
}

-- The key bound to one of Bindings.xml's bindings (BBB_TOGGLE_WINDOW,
-- BBB_PRESS_AUCTION_BAR), another addon's override binding included, in the client's own
-- words, or nil while none is.
local function boundKey(binding)
    local get = rawget(_G, "GetBindingKey")
    if type(get) ~= "function" then return nil end
    local ok, key = pcall(get, binding, true)
    if not ok or type(key) ~= "string" or key == "" then return nil end
    local spell = rawget(_G, "GetBindingText")
    if type(spell) == "function" then
        local okText, text = pcall(spell, key)
        if okText and type(text) == "string" and text ~= "" then key = text end
    end
    return BBB.SafeEcho(key, 40)
end

-- ── The chrome's own strings ────────────────────────────────────────────────
--
-- One resolver per string, holding its literal key and fallback (the shape test_locales
-- reads); every widget below is fed a RESOLVER, never a (key, fallback) pair.
local TEXT = {
    title = function() return label("UI_WINDOW_TITLE", "BootyBayBroker") end,
    -- The title bar's close glyph says its word on hover (the kit's own Close caption).
    close = function() return label("UI_BTN_CLOSE", "Close") end,
    -- The footer's right-hand fact: the build a player names when they report a
    -- problem, shown nowhere else in the window.
    version = function()
        return BBB.FormatLabel("UI_WINDOW_VERSION", "Version %s", tostring(BBB.version or "?"))
    end,
    -- The footer's link and the popup it opens. The address reads the same in every
    -- language, so it is Constants.lua's BBB.WEBSITE_HOST rather than a locale key.
    websiteHost = function() return tostring(BBB.WEBSITE_HOST or "") end,
    websiteTitle = function()
        return label("UI_WINDOW_WEBSITE_TITLE", "BootyBayBroker website")
    end,
    websiteHint = function()
        return label("UI_WINDOW_WEBSITE_HINT",
            "Press Ctrl+C (Cmd+C on a Mac) to copy the address, then paste it into your"
            .. " browser.")
    end,
    -- The Help tab's row for reporting a problem; its press reads the address it opens,
    -- which is the same in every language.
    report = function() return label("UI_SETTINGS_REPORT", "Report a problem") end,
    feedbackAddress = function()
        return (tostring(BBB.FEEDBACK_URL or ""):gsub("^%a+://", ""))
    end,
    settingsWindow = function() return label("UI_SETTINGS_WINDOW", "Window") end,
    settingsDisplay = function() return label("UI_SETTINGS_DISPLAY", "Display") end,
    scale = function() return label("UI_SETTINGS_SCALE", "Scale") end,
    -- The read-out between the stepper's two presses: the scale as a percentage of
    -- the shipped size, unit and all, in the locale's own spelling of a percentage.
    scaleValue = function(value)
        return BBB.FormatLabel("UI_SETTINGS_SCALE_VALUE", "%d%%", value)
    end,
    reset = function() return label("UI_SETTINGS_RESET", "Reset size and position") end,
    density = function() return label("UI_SETTINGS_DENSITY", "Row height") end,
    densityRegular = function() return label("UI_SETTINGS_DENSITY_REGULAR", "Regular") end,
    densityCompact = function() return label("UI_SETTINGS_DENSITY_COMPACT", "Compact") end,
    sidebarLabel = function() return label("UI_SETTINGS_SIDEBAR_LABEL", "Sidebar") end,
    sidebar = function() return label("UI_SETTINGS_SIDEBAR", "Keep it expanded") end,
    colour = function() return label("UI_SETTINGS_COLOUR", "Color vision") end,
    colourOff = function() return label("UI_SETTINGS_COLOUR_OFF", "Standard") end,
    colourDeuter = function() return label("UI_SETTINGS_COLOUR_DEUTER", "Deuteranopia") end,
    colourProtan = function() return label("UI_SETTINGS_COLOUR_PROTAN", "Protanopia") end,
    colourTritan = function() return label("UI_SETTINGS_COLOUR_TRITAN", "Tritanopia") end,
    access = function()
        return label("UI_SETTINGS_ACCESS",
            "Status marks always show a symbol as well as a color.")
    end,
    minimapLabel = function() return label("UI_SETTINGS_MINIMAP_LABEL", "Minimap") end,
    minimap = function() return label("UI_SETTINGS_MINIMAP", "Show the button") end,
    minimapLock = function() return label("UI_SETTINGS_MINIMAP_LOCK", "Lock the button") end,
    dock = function() return label("UI_SETTINGS_DOCK", "Place") end,
    dockAuto = function()
        return label("UI_SETTINGS_DOCK_AUTO", "Dock into the auction house")
    end,
    dockCompanion = function()
        return label("UI_SETTINGS_DOCK_COMPANION", "Keep a separate window")
    end,
    -- The press on the same row: it puts that separate window back beside the house
    -- after the player dragged it somewhere else.
    dockReset = function()
        return label("UI_SETTINGS_DOCK_PUT_BACK", "Put the separate window back")
    end,
    help = function() return label("UI_SETTINGS_HELP", "Help") end,
    diagnostics = function()
        return label("UI_SETTINGS_DIAG", "What this version of WoW does without")
    end,
    -- The help list's right-hand column: what each way in does. The left-hand column
    -- is the command itself, which is typed the same in every language, or the
    -- binding's own label.
    slash = function() return label("UI_SETTINGS_SLASH", "Open or close this window") end,
    slashHelp = function() return label("UI_SETTINGS_SLASH_HELP", "List the commands") end,
    status = function()
        return label("UI_SETTINGS_STATUS",
            "Whether this realm has prices yet, and anything switched off")
    end,
    -- The help rows of the commands that also have a control on the page.
    tooltip = function()
        return label("UI_SETTINGS_TOOLTIP", "Show or hide the BootyBayBroker line on item tooltips")
    end,
    bags = function() return label("UI_SETTINGS_BAGS", "Show or hide the bag value line") end,
    peers = function()
        return label("UI_SETTINGS_PEERS", "Share auction scans with your guild and group")
    end,
    -- When the whole-house scan starts, never whether a scan is shared: `on` and `off`
    -- set this install's automatic scan, and nothing here stops what is uploaded.
    autoscan = function()
        return label("UI_SETTINGS_AUTOSCAN",
            "Set on to scan the auction house when it opens, or off to scan only when you ask")
    end,
    keybindingLabel = function()
        return label("UI_SETTINGS_KEYBINDING_LABEL", "Key bindings")
    end,
    -- Both bindings by the names the game's Key Bindings menu gives them, each with the
    -- key bound to it now or "not bound".
    binding = function()
        local function keyOf(binding)
            return boundKey(binding) or label("UI_SETTINGS_KEYBINDING_NONE", "not bound")
        end
        return BBB.FormatLabel("UI_SETTINGS_KEYBINDINGS",
            "Toggle the BootyBayBroker window: %s · Press the auction bar's button: %s",
            keyOf("BBB_TOGGLE_WINDOW"), keyOf("BBB_PRESS_AUCTION_BAR"))
    end,
    bindingSet = function() return label("UI_SETTINGS_KEYBINDING_SET", "Set keys") end,
    -- Where both are filed (the AddOns category, BINDING_HEADER_BOOTYBAYBROKER), so the
    -- player finds them without searching a panel of hundreds of bindings: said where the
    -- press above cannot open that panel (grid.keys).
    bindingWhere = function()
        return label("UI_SETTINGS_KEYBINDING_WHERE",
            "Set them in the game menu: Key Bindings, then AddOns, then BootyBayBroker")
    end,
    noEscape = function()
        return label("UI_SETTINGS_NO_ESC",
            "This version of WoW has no Escape list, so the Close button is the only"
            .. " way out.")
    end,
    -- The Auctioning panel: the posting rules live on the Auctioning section, and
    -- this is the Settings door to them (UI/Auctioning.lua `AuctioningToggleRules`).
    auctioning = function() return label("UI_NAV_AUCTIONING", "Auctioning") end,
    auctioningNote = function()
        return label("AUC_SETTINGS_NOTE",
            "How your items are posted: the undercut, the limits you accept and the"
            .. " duration.")
    end,
    auctioningRules = function() return label("AUC_RULES_OPEN", "Posting rules") end,
    -- The items hidden from the Auctioning tab's bags list (AHPost.lua `AHPostHidden`).
    hidden = function() return label("UI_SETTINGS_HIDDEN", "Hidden items") end,
    hiddenShow = function() return label("UI_SETTINGS_HIDDEN_SHOW", "Show again") end,
    hiddenNone = function() return label("UI_SETTINGS_HIDDEN_NONE", "None") end,
    -- The carried stacks the player locked (ItemLock.lua), Retail and WoW Forever. How a lock
    -- is made, one sentence for everyone: the tab's own press (grid.lock.modePress), then an item.
    lockNone = function()
        return label("UI_SETTINGS_ITEM_LOCK_HOW",
            "Press Lock items above, then click an item in your bags.")
    end,
    lockRelease = function() return label("UI_SETTINGS_ITEM_LOCK_RELEASE", "Unlock") end,
    lockReleaseAll = function() return label("UI_SETTINGS_ITEM_LOCK_RELEASE_ALL", "Unlock all") end,
    lockReleaseAway = function(count)
        return BBB.FormatLabel("UI_SETTINGS_ITEM_LOCK_RELEASE_AWAY", "Unlock %d not in bags", count)
    end,
    -- Each asking press's question, with the count its second press unlocks.
    lockAgainAll = function(count)
        return BBB.FormatLabel("UI_SETTINGS_ITEM_LOCK_AGAIN_ALL", "Press again to unlock %d", count)
    end,
    lockAgainAway = function(count)
        return BBB.FormatLabel("UI_SETTINGS_ITEM_LOCK_AGAIN_AWAY",
            "Press again to unlock %d not in bags", count)
    end,
    -- Where a locked stack is: carried, or anywhere else.
    lockBags = function() return label("UI_SETTINGS_ITEM_LOCK_PLACE_BAGS", "Bags") end,
    lockAway = function() return label("UI_SETTINGS_ITEM_LOCK_PLACE_AWAY", "Not in bags") end,
    -- The Vendor panel: the least profit the panel beside a vendor asks of a carried item
    -- (VendorHistory.lua's setting), typed as money.
    vendor = function() return label("UI_NAV_VENDOR", "Vendor") end,
    vendorGain = function() return label("UI_SETTINGS_VENDOR_GAIN", "Minimum profit") end,
    vendorNote = function()
        return label("UI_SETTINGS_VENDOR_NOTE", "The panel beside a vendor names a carried"
            .. " item only when the auction house would pay at least this much more for it,"
            .. " after its cut.")
    end,
    -- The Watch deals group (WoW Forever): the least a vendor must pay over a listing's price
    -- for Watch's Deals mode to show it (AHWatchDeals.lua's setting), typed as money.
    dealsHeading = function() return label("UI_SETTINGS_DEALS_HEADING", "Watch deals") end,
    dealGain = function() return label("UI_SETTINGS_DEALS_GAIN", "Minimum profit") end,
    dealNote = function()
        return label("UI_SETTINGS_DEALS_NOTE",
            "A listing is a deal if a vendor pays at least this much more than it costs.")
    end,
    -- The Bag highlight group: the player's profiles for the marks on carried items
    -- (BagHighlight.lua), each a name and two amounts typed as money.
    highlight = function() return label("UI_SETTINGS_HIGHLIGHT", "Bag highlight") end,
    highlightProfile = function() return label("UI_SETTINGS_HIGHLIGHT_PROFILE", "Profile") end,
    highlightNew = function() return label("UI_SETTINGS_HIGHLIGHT_NEW", "New") end,
    highlightDelete = function() return label("UI_SETTINGS_HIGHLIGHT_DELETE", "Delete") end,
    highlightName = function() return label("UI_SETTINGS_HIGHLIGHT_NAME", "Name") end,
    highlightPrice = function()
        return label("UI_SETTINGS_HIGHLIGHT_PRICE", "Minimum price")
    end,
    highlightPriceNote = function()
        return label("UI_SETTINGS_HIGHLIGHT_PRICE_NOTE",
            "Items are marked only if the ones in your bags would sell for at least this much"
                .. " at auction, all together.")
    end,
    highlightGain = function()
        return label("UI_SETTINGS_HIGHLIGHT_GAIN", "Minimum profit")
    end,
    highlightGainNote = function()
        return label("UI_SETTINGS_HIGHLIGHT_GAIN_NOTE", "Items are marked only if selling the ones"
            .. " in your bags at auction earns at least this much more than selling them to a"
            .. " vendor, after the auction house's cut.")
    end,
    -- The item tooltip's word follows the rule whatever the tickbox says, so while that
    -- word shows the line says the rule is still at work.
    highlightOff = function()
        if type(BBB.TooltipSellShown) == "function" then
            local ok, shown = pcall(BBB.TooltipSellShown, BBB)
            if ok and shown == true then
                return label("UI_SETTINGS_HIGHLIGHT_OFF_WORD", "The highlight is off, so only"
                    .. " the tooltip's \"Auction it\" follows this rule. The highlight's"
                    .. " switch is under Bags, on the In game tab.")
            end
        end
        return label("UI_SETTINGS_HIGHLIGHT_OFF", "The highlight is off, so nothing is"
            .. " marked. Its switch is under Bags, on the In game tab.")
    end,
    -- Why New and Delete are greyed, in the words BagHighlight.lua refuses with.
    highlightFull = function()
        return BBB.FormatLabel("BAG_HIGHLIGHT_FULL",
            "You can keep %d profiles. Delete one to add another.",
            BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_PROFILES, 8))
    end,
    highlightLast = function()
        return label("BAG_HIGHLIGHT_LAST",
            "This is your only profile, so it cannot be deleted.")
    end,
    -- The press at the tab row's end and the lines a registry control's hover adds
    -- (BBB:PreferenceInfo's `needs` and `command`).
    restore = function() return label("UI_SETTINGS_RESTORE", "Restore defaults") end,
    restoreAgain = function() return label("UI_SETTINGS_RESTORE_AGAIN", "Press again") end,
    restoreNone = function()
        return label("UI_SETTINGS_RESTORE_NONE",
            "Everything on this page is already at its default.")
    end,
    needs = function(parent)
        return BBB.FormatLabel("UI_SETTINGS_NEEDS", "Turn this on first: %s", parent)
    end,
    also = function(command)
        return BBB.FormatLabel("UI_SETTINGS_ALSO", "The same switch as %s.", command)
    end,
    account = function()
        return label("UI_SETTINGS_ACCOUNT",
            "Restoring defaults leaves this switch as you set it.")
    end,
    house = function() return label("PREF_GROUP_HOUSE", "Auction house window") end,
    -- The game's own options list holds a door to this page, never a second copy of it.
    gameOptions = function()
        return label("UI_SETTINGS_GAME_OPTIONS",
            "BootyBayBroker's settings are in its own window. Type /bbb settings, or"
            .. " right-click the minimap button.")
    end,
    gameOptionsOpen = function()
        return label("UI_SETTINGS_GAME_OPTIONS_OPEN", "Open the settings")
    end,
    -- The press under a section's error state: the one in-game step that reads
    -- everything again (house style: a press, never "/reload" as an instruction).
    reload = function() return label("UI_STATE_RELOAD", "Reload") end,
    -- Under that press while a fight greys it: the action bar's own combat line, so
    -- the reason is on screen rather than only on hover.
    combatNote = function()
        local title = type(UI.ActionTitle) == "function" and UI.ActionTitle("combat") or nil
        local because = type(UI.CombatText) == "function" and UI.CombatText() or nil
        if type(title) == "string" and type(because) == "string" then
            return title .. ": " .. because
        end
        return UI.OpenOnCapital(UI.ReasonText("IN_COMBAT"))
    end,
    -- The press under the dock hand-off on the modern house: it brings the window
    -- beside the auction house, open on this list, to the front.
    heldShow = function() return label("UI_STATE_HELD_SHOW", "Show the list") end,
    -- And on the legacy house, where the list sits in our tab of the auction house
    -- the window covers: the press puts the window away so the house is in view.
    heldShowHouse = function()
        return label("UI_STATE_HELD_SHOW_AH", "Show the auction house")
    end,
    -- The Sections tab (Retail and WoW Forever): where the window opens, and the sidebar's rows.
    navOpen = function() return label("UI_SETTINGS_NAV_OPEN", "Opens on") end,
    navOpenLast = function() return label("UI_SETTINGS_NAV_OPEN_LAST", "Where you left it") end,
    navShown = function() return label("UI_SETTINGS_NAV_SHOWN", "In the sidebar") end,
    navKeep = function()
        return label("UI_SETTINGS_NAV_KEEP", "One section besides Settings stays in the sidebar.")
    end,
}

-- The help list's commands. Typed the same in every language: the slash command is
-- the client's own, so it is not a locale string. A row named in `gate` is offered only
-- where its command answers, on the condition the command's own arm reads (Core.lua).
local HELP_COMMANDS = {
    slash = function() return "/bbb" end,
    slashHelp = function() return "/bbb help" end,
    status = function() return "/bbb status" end,
    tooltip = function() return "/bbb tooltip" end,
    bags = function() return "/bbb bags" end,
    peers = function() return "/bbb peers" end,
    -- The bare command only reports; the row's text names the two forms that set it. The
    -- label stays short because every locale's meaning column starts after the widest label.
    autoscan = function() return "/bbb autoscan" end,
    gate = {},
    -- Whether BBB answers `method` with exactly true; a missing or raising one is no.
    answers = function(method, ...)
        local fn = BBB[method]
        if type(fn) ~= "function" then return false end
        local ok, answer = pcall(fn, BBB, ...)
        return ok and answer == true
    end,
}

-- A display switch: a client a price line can draw on, and a readable preference. The
-- line draws where a delivery can reach or the own sweep prices the market, the
-- condition `/bbb tooltip` and `/bbb bags` answer on (Core.lua priceLinesReachable).
local function displayOffered(name)
    if not (HELP_COMMANDS.answers("CanReceivePriceDelivery")
        or (BBB.IN_GAME_PRICE_DELIVERY_ENABLED and type(BBB.StartScan) == "function"
            and HELP_COMMANDS.answers("LocalSweepOnlyMarket"))) then
        return false
    end
    if type(BBB.ProfileTable) ~= "function" then return false end
    local ok, pref = pcall(BBB.ProfileTable, BBB, name)
    return ok and type(pref) == "table"
end

HELP_COMMANDS.gate.tooltip = function() return displayOffered("tooltip") end
HELP_COMMANDS.gate.bags = function() return displayOffered("bags") end
HELP_COMMANDS.gate.peers = function() return HELP_COMMANDS.answers("PeerLaneAvailable") end
-- Offered exactly where Core.lua's `slash.arms.autoscan` answers: a scanner, a sweep
-- lane for this market and a readable scanner preference.
HELP_COMMANDS.gate.autoscan = function()
    if not (type(BBB.StartScan) == "function"
        and HELP_COMMANDS.answers("HasSweepLane")) then
        return false
    end
    if type(BBB.ProfileTable) ~= "function" then return false end
    local ok, pref = pcall(BBB.ProfileTable, BBB, "scanner")
    return ok and type(pref) == "table"
end

-- The ids in nav order, and the closed set a stored `section` is checked against.
-- Derived from NAV rather than typed twice: a section added to one and not the other is
-- a nav row that cannot be selected, or a selection with no row. An optional row joins
-- them when its section registers (UI.RegisterSection).
local SECTIONS, SECTION_SET, NAV_BY_ID = {}, {}, {}
for i = 1, #NAV do
    local entry = NAV[i]
    if entry.id and not entry.optional then
        SECTIONS[#SECTIONS + 1] = entry.id
        SECTION_SET[entry.id] = true
        NAV_BY_ID[entry.id] = entry
    end
end

UI.WINDOW_SECTIONS = SECTIONS

-- A section's own word — its nav row's label — resolved now, or nil for an id the
-- shell does not ship. Published so a surface that names a section (the Tasks list's
-- kind column, its "Go to" press) says the word the sidebar says, rather than a
-- second spelling that could drift from it.
function UI.SectionLabel(id)
    local entry = type(id) == "string" and NAV_BY_ID[id] or nil
    if entry == nil then return nil end
    local ok, text = pcall(entry.text)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

-- A section id the build does not know falls back to this one, so a downgrade after
-- a future section is added lands somewhere real rather than on a blank host.
local DEFAULT_SECTION = "dashboard"

-- ── The persisted table ─────────────────────────────────────────────────────
--
-- Read through BBB:ProfileTable (Bridge.lua), which is the whole "is this cell
-- readable" test and answers nil for a corrupt scalar. It follows the established
-- per-sub-table rule that a corrupt scalar in one must not close another.
local function uiTable()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    if ok and type(section) == "table" then return section end
    return nil
end

local function storedField(name)
    local section = uiTable()
    if section == nil then return nil end
    return section[name]
end

-- The stored schema version. ABSENT IS 1, and that arm is reachable: a `ui` table
-- written by a build that predates the field carries no `v` at all.
local function storedVersion()
    local raw = storedField("v")
    local v = BBB.StoredBound(raw, UI.UI_STATE_VERSION)
    v = math.floor(v)
    if v < 1 then return 1 end
    return v
end

-- Was this table written by a NEWER build? While it was, the shell reads shipped
-- defaults and writes NOTHING back, so the promise "byte-unchanged until the player
-- changes something" is observable rather than merely intended.
local function fromFutureBuild()
    return storedVersion() > UI.UI_STATE_VERSION
end

-- One readable numeric field, bounded and integral. A nan, an inf, a string or a
-- table yields the shipped default for THAT FIELD ALONE — never a raise, never a
-- wholesale reset.
local function boundedInt(raw, shipped)
    local value = BBB.StoredBound(raw, shipped)
    if value ~= value then return shipped end
    return math.floor(value + 0.5)
end

local function boundedNumber(raw, shipped)
    local value = BBB.StoredBound(raw, shipped)
    if value ~= value then return shipped end
    return value
end

local function enumField(raw, set, shipped)
    if type(raw) == "string" and set[raw] then return raw end
    return shipped
end

local function boolField(raw, shipped)
    if raw == true or raw == false then return raw end
    return shipped
end

-- The shipped default for the docks' open fields, the one default that differs by client:
-- OPEN where the auction dock carries the client's only scan surface (WoW Forever, and a
-- MoP realm on the modern house, asked through `BBB:ReplicateLaneSupported`), `false`
-- everywhere else (there it is a second surface beside the legacy panel). Only the default
-- moves: a stored `false` stays false (`boolField`). Asked at CALL time, never latched (the
-- interface number may not be answered while this file loads). `auction` asks for the
-- auction house's dock, the one a Retail install without the desktop app opens.
local function dockOpenDefault(auction)
    if type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        if ok and version == "forever" then return true end
        -- Retail's docks start closed, but for the auction house's where no desktop app
        -- delivers prices: its Scan now press is that install's way to them.
        if ok and version == "retail" then
            return auction == true and HELP_COMMANDS.answers("IsStandalone")
                and HELP_COMMANDS.answers("RetailOwnScanMarket")
        end
    end
    if type(BBB.ReplicateLaneSupported) == "function" then
        local ok, supported = pcall(BBB.ReplicateLaneSupported, BBB)
        if ok and supported == true then return true end
    end
    return false
end

-- UIParent's own size, in UI units, or nil where the client will not answer. Two
-- rungs: the frame's own getter, then FrameXML's screen globals — which is the
-- order that matters, because the frame is what the window is anchored to.
local function parentSize()
    local parent = _G.UIParent
    local width, height
    if type(parent) == "table" then
        if type(parent.GetWidth) == "function" then
            local ok, value = pcall(parent.GetWidth, parent)
            if ok then width = BBB.StoredBound(value, nil) end
        end
        if type(parent.GetHeight) == "function" then
            local ok, value = pcall(parent.GetHeight, parent)
            if ok then height = BBB.StoredBound(value, nil) end
        end
    end
    if width == nil and type(_G.GetScreenWidth) == "function" then
        local ok, value = pcall(_G.GetScreenWidth)
        if ok then width = BBB.StoredBound(value, nil) end
    end
    if height == nil and type(_G.GetScreenHeight) == "function" then
        local ok, value = pcall(_G.GetScreenHeight)
        if ok then height = BBB.StoredBound(value, nil) end
    end
    if width ~= nil and (width ~= width or width <= 0) then width = nil end
    if height ~= nil and (height ~= height or height <= 0) then height = nil end
    return width, height
end

-- The size ceiling at a given scale. A window is laid out in its OWN units and
-- rendered at `scale`, so the screen bound has to be divided by the scale or a
-- player who scales up walks the frame off the display — which is the one failure
-- a window cannot recover from, because the drag handle goes with it.
local function sizeCeiling(scale)
    local width, height = parentSize()
    local factor = (type(scale) == "number" and scale > 0) and scale or 1
    local maxW = width and ((width - UI.WINDOW_SCREEN_MARGIN) / factor) or nil
    local maxH = height and ((height - UI.WINDOW_SCREEN_MARGIN) / factor) or nil
    return maxW, maxH
end

-- MINIMUM FIRST, MAXIMUM SECOND, and the order is the whole rule: where a client is
-- too small to carry the shell's own floor the ceiling wins, because a window that
-- does not fit cannot be moved and a window that is small can be read.
local function clampSize(value, floor, ceiling)
    local out = value
    if out < floor then out = floor end
    if ceiling and out > ceiling then out = math.floor(ceiling) end
    return out
end

-- How many steps make one unit of scale. DERIVED from the step rather than typed,
-- and used as a DIVISOR rather than the step as a multiplier, because binary
-- doubles hold 23/20 exactly and 23 * 0.05 as 1.1500000000000001 — a snap that
-- multiplies would store a value the same snap then refuses to reproduce, and the
-- round trip a player's saved scale depends on would fail by one ulp.
local SCALE_STEPS_PER_UNIT = math.floor(1 / UI.WINDOW_SCALE_STEP + 0.5)

local function clampScale(raw)
    local value = boundedNumber(raw, 1.0)
    -- Snapped to the offered step so a hand-edited 0.9137 renders at a size the
    -- Settings control can also produce; the player can always see the number the
    -- surface is actually using.
    value = math.floor(value * SCALE_STEPS_PER_UNIT + 0.5) / SCALE_STEPS_PER_UNIT
    if value < UI.WINDOW_MIN_SCALE then return UI.WINDOW_MIN_SCALE end
    if value > UI.WINDOW_MAX_SCALE then return UI.WINDOW_MAX_SCALE end
    return value
end

local function clampOffset(raw)
    local value = boundedInt(raw, 0)
    if value < -UI.WINDOW_MAX_OFFSET then return -UI.WINDOW_MAX_OFFSET end
    if value > UI.WINDOW_MAX_OFFSET then return UI.WINDOW_MAX_OFFSET end
    return value
end

-- A stored place for the auction-house dock, as the offset of its top-left from the
-- house's top-right, or nil, nil where none is stored. Nothing writes the pair: a drag on
-- the dock is kept in `dockPlaces` (UI/AHDock.lua PANE.keepPlace), so a pair here is one an
-- older install stored, which this bounds and UI.ResetDockPosition clears. (0, 0) is a
-- place, so absent is not zero, and both cells or neither are used.
local function storedDockOffset()
    local x = BBB.StoredBound(storedField("dockX"), nil)
    local y = BBB.StoredBound(storedField("dockY"), nil)
    if x == nil or y == nil then return nil, nil end
    return clampOffset(x), clampOffset(y)
end

-- WHETHER EACH DOCK IS OPEN, one stored field per dock (UI/AHDock.lua's `Dock:Toggle` writes
-- its own, `mount` reads its own): closing the vendor's panel is not an answer about the
-- auction house's, whose dock is WoW Forever's only scan surface. `dockOpen` is the
-- auction house's, and the one field every earlier build wrote for all its docks
-- (`sharedDockOpen` reads such a table).
UI.DOCK_OPEN_FIELD = {
    auction = "dockOpen", merchant = "merchantDockOpen", bank = "bankDockOpen",
}

-- `mailDockOpen` names no dock; a table holding it was written with one field per dock,
-- so its `dockOpen` is the auction house's alone.
local LOGISTICS_DOCK_FIELDS = { "mailDockOpen", "merchantDockOpen", "bankDockOpen" }

-- A table written by a build with ONE open answer for every dock: `dockOpen` stored open
-- and none of the three later fields. On a legacy house the auction dock has no toggle,
-- so that open was given beside a vendor or the bank, and it seeds both; a stored close
-- stays the auction dock's alone (both start from the shipped default).
local function logisticsStored(section)
    for i = 1, #LOGISTICS_DOCK_FIELDS do
        if section[LOGISTICS_DOCK_FIELDS[i]] ~= nil then return true end
    end
    return false
end

local function sharedDockOpen(section)
    return type(section) == "table" and section.dockOpen == true
        and not logisticsStored(section)
end

-- The stored pane answer, or nil where none was stored (or the table is a newer build's).
local function storedPaneOpen(future)
    if future then return nil end
    local raw = storedField("dockPaneOpen")
    if type(raw) ~= "boolean" then return nil end
    return raw
end

-- The whole persisted table, resolved. NEVER nil: a client with no readable
-- profile still opens a window, at the shipped numbers, which is the difference
-- between a degraded surface and an absent one.
function UI.WindowState()
    local future = fromFutureBuild()
    local openDefault = dockOpenDefault()
    local logisticsDefault = sharedDockOpen(uiTable()) or openDefault
    local scale = future and 1.0 or clampScale(storedField("scale"))
    local maxW, maxH = sizeCeiling(scale)
    local function pick(name, resolver, shipped)
        if future then return shipped end
        return resolver(storedField(name), shipped)
    end
    -- What the player ASKED (the stored size, bounded below only) and what fits the screen
    -- at this scale: a scale too large for the ask shrinks the window, never the ask.
    local askWidth = clampSize(pick("width", boundedInt, UI.WINDOW_DEFAULT_WIDTH),
        UI.WINDOW_MIN_WIDTH, nil)
    local askHeight = clampSize(pick("height", boundedInt, UI.WINDOW_DEFAULT_HEIGHT),
        UI.WINDOW_MIN_HEIGHT, nil)
    local width = clampSize(askWidth, UI.WINDOW_MIN_WIDTH, maxW)
    local height = clampSize(askHeight, UI.WINDOW_MIN_HEIGHT, maxH)
    -- Written plainly rather than as `future and nil or ...`: that idiom cannot answer
    -- nil, and nil is this pair's shipped default.
    local dockX, dockY = nil, nil
    if not future then dockX, dockY = storedDockOffset() end
    return {
        v = storedVersion(),
        future = future,
        section = future and DEFAULT_SECTION
            or enumField(storedField("section"), SECTION_SET, DEFAULT_SECTION),
        width = width,
        height = height,
        askWidth = askWidth,
        askHeight = askHeight,
        point = future and UI.WINDOW_DEFAULT_POINT
            or enumField(storedField("point"), ANCHOR_POINTS, UI.WINDOW_DEFAULT_POINT),
        relPoint = future and UI.WINDOW_DEFAULT_POINT
            or enumField(storedField("relPoint"), ANCHOR_POINTS, UI.WINDOW_DEFAULT_POINT),
        x = future and 0 or clampOffset(storedField("x")),
        y = future and 0 or clampOffset(storedField("y")),
        scale = scale,
        sidebar = future and true or boolField(storedField("sidebar"), true),
        density = future and "regular"
            or enumField(storedField("density"), DENSITIES, "regular"),
        colorblind = future and "off"
            or enumField(storedField("colorblind"), COLOR_VISION, "off"),
        dockMount = future and "auto"
            or enumField(storedField("dockMount"), DOCK_MOUNTS, "auto"),
        -- Whether the auction-house visit stands (or last ended) on the dock's pane inside
        -- the house (UI/AHDock.lua writes it); nil until the first visit under the pane,
        -- which opens there.
        dockPaneOpen = storedPaneOpen(future),
        -- No `future and ... or ...` prefix: inert for a `false` default and wrong for a
        -- `true` one, so the fields are read plainly (see `dockOpenDefault`).
        dockOpen = boolField(storedField("dockOpen"), dockOpenDefault(true)),
        merchantDockOpen = boolField(storedField("merchantDockOpen"), logisticsDefault),
        bankDockOpen = boolField(storedField("bankDockOpen"), logisticsDefault),
        dockX = dockX,
        dockY = dockY,
        minimapHide = future and false or boolField(storedField("minimapHide"), false),
        minimapLock = future and false or boolField(storedField("minimapLock"), false),
        minimapAngle = future and UI.LauncherDefaultAngle() or (function()
            local angle = boundedNumber(storedField("minimapAngle"), UI.LauncherDefaultAngle())
            angle = angle % 360
            if angle < 0 then angle = angle + 360 end
            return angle
        end)(),
    }
end

-- The lazy creation rule: the only function that may put a table at `db.profile.ui`,
-- refusing while the stored table came from a newer build. `player` is the whole gate:
-- restoring a stored section on open is not a change the player made.
function UI.SaveWindowState(fields, player)
    if type(fields) ~= "table" then return false end
    if fromFutureBuild() and player ~= true then return false end
    local section = uiTable()
    if section == nil then
        local db = BBB.db
        if type(db) ~= "table" then return false end
        local ok = pcall(function() db.profile.ui = {} end)
        if not ok then return false end
        section = uiTable()
        if section == nil then return false end
    end
    -- A write answering for any dock first stores what the logistics docks read now (a
    -- shared open, else the shipped default), so the table never again reads as an
    -- earlier build's and this build's own auction open seeds nothing.
    local answersDock = false
    for _, name in pairs(UI.DOCK_OPEN_FIELD) do
        if fields[name] ~= nil then answersDock = true end
    end
    if answersDock and not logisticsStored(section) then
        local open = sharedDockOpen(section) or dockOpenDefault()
        section.merchantDockOpen, section.bankDockOpen = open, open
    end
    local wrote = false
    for key, value in pairs(fields) do
        section[key] = value
        wrote = true
    end
    if not wrote then return false end
    -- Stamped on every write, which is what carries a `v`-less table forward and
    -- what re-stamps a future table the player has now edited. Nothing else in the
    -- addon touches this table, so the stamp is the only claim about who wrote it.
    section.v = UI.UI_STATE_VERSION
    return true
end

-- PUT THE AUCTION-HOUSE DOCK BACK WHERE ITS LADDER PLACES IT: delete the stored pair (a
-- nil in UI.SaveWindowState's field table is no field at all), and a dock on screen lets
-- go of its dragged place and is placed again now. Always the player's press; nothing is
-- created to clear a pair never stored. The dock's half goes through
-- `Dock:ResetPosition`, else its `moved` field is let go and `Dock:Refit` places it.
-- Answers whether anything was put back.
function UI.ResetDockPosition()
    local changed = false
    local section = uiTable()
    if section ~= nil and (section.dockX ~= nil or section.dockY ~= nil) then
        section.dockX, section.dockY = nil, nil
        section.v = UI.UI_STATE_VERSION
        changed = true
    end
    local byId = UI.DockById
    if type(byId) ~= "function" then return changed end
    local ok, dock = pcall(byId, "auction")
    if not ok or type(dock) ~= "table" then return changed end
    if type(dock.ResetPosition) == "function" then
        local okReset, moved = pcall(dock.ResetPosition, dock)
        return changed or (okReset and moved == true)
    end
    if dock.moved ~= nil then
        dock.moved = nil
        changed = true
    end
    if type(dock.Refit) == "function" then pcall(dock.Refit, dock) end
    return changed
end

-- ── Theme reads, each guarded ───────────────────────────────────────────────
--
-- Resolved at CALL time, never captured: the theme's answers depend on the player's
-- own density and colour-vision cells, and a value cached at build would make the
-- Settings switches visible only at the next /reload.
local function theme()
    local t = UI.Theme
    if type(t) == "table" then return t end
    return nil
end

local function themeSpace(token, fallback)
    local t = theme()
    if t and type(t.space) == "function" then
        local ok, value = pcall(t.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function themeRow(token, fallback)
    local t = theme()
    if t and type(t.row) == "function" then
        local ok, value = pcall(t.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function themeIcon(id)
    local t = theme()
    if t and type(t.icon) == "function" then
        local ok, path = pcall(t.icon, id)
        if ok and type(path) == "string" then return path end
    end
    return nil
end

-- One guarded method call, the shape every widget in this toolkit uses: a client
-- that publishes a method which then refuses costs the call, not the build.
-- Preserve arity: RegisterForDrag/RegisterForClicks reject trailing nil arguments.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- A flat colour cue drawn as a TEXTURE ON the frame, never a child frame: a child frame's
-- regions draw above every region of its parent (frame level beats draw layer), so a
-- child "fill" paints out the row's own icon and label. On BACKGROUND the label survives.
-- Hidden on creation: `paintNav` is the one thing that shows it.
local function cueTexture(frame, token, points)
    if type(frame) ~= "table" or type(frame.CreateTexture) ~= "function" then
        return nil
    end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, "BACKGROUND")
    if not ok or type(texture) ~= "table" then return nil end
    local t = theme()
    local r, g, b, a
    if t and type(t.color) == "function" then
        local okColor, cr, cg, cb, ca = pcall(t.color, token)
        if okColor and type(cr) == "number" then r, g, b, a = cr, cg, cb, ca end
    end
    if r ~= nil then
        if type(texture.SetColorTexture) == "function" then
            pcall(texture.SetColorTexture, texture, r, g, b, a)
        else
            -- The older route, and BOTH halves belong to it: a texture with no file
            -- renders nothing whatever its vertex colour says.
            pcall(texture.SetTexture, texture, "Interface\\Buttons\\WHITE8X8")
            pcall(texture.SetVertexColor, texture, r, g, b, a)
        end
    end
    for i = 1, #points do
        local one = points[i]
        pcall(texture.SetPoint, texture, one[1], one[2], one[3], one[4], one[5])
    end
    pcall(texture.Hide, texture)
    return texture
end

-- A FontString repainted with a palette token. The shell's own labels take their
-- colour once at build; the nav's two that follow the selection (a row's word and,
-- under the pointer, its lift) come through here.
local function paintWord(region, token)
    local t = theme()
    if region == nil or not (t and type(t.color) == "function") then return false end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return false end
    return call(region, "SetTextColor", r, g, b, a) and true or false
end

-- ── The pixel grid ──────────────────────────────────────────────────────────
--
-- SNAPPED ON APPLY, NEVER ON STORE: `db.profile.ui` keeps whole units, and the live frame
-- shows them moved to the nearest physical pixel at the window's own effective scale, so
-- its outer edges sit on pixel boundaries. What was asked for rides on the frame (`_geom`),
-- so a re-snap after a scale or display change starts from the asked place, never from a
-- value already rounded once, and a store after a move the player did not make writes back
-- exactly what was read. No timer: the edges are the scale broadcast and the two display
-- events. One table because the chunk is near Lua 5.1's local ceiling.
local grid = {}

-- Theme.snap, or the value itself where the theme cannot answer. A value already on the
-- grid keeps its exact spelling, so a whole unit that is a whole pixel reads back as typed.
function grid.snap(frame, units)
    local v = tonumber(units) or 0
    local t = theme()
    if not (t and type(t.snap) == "function") then return v end
    local ok, snapped = pcall(t.snap, frame, v)
    if not ok or type(snapped) ~= "number" or snapped ~= snapped then return v end
    if math.abs(snapped - v) < 1e-6 then return v end
    return snapped
end

-- An EVEN number of pixels: a length centred on its anchor keeps both its edges on whole
-- pixels only when half of it is a whole number of them.
function grid.even(frame, units)
    return 2 * grid.snap(frame, (tonumber(units) or 0) / 2)
end

-- An OFFSET on the grid. Theme.snap never answers 0 for a nonzero length (a hairline that
-- rounded away would be a missing edge), which for a place would jump a whole pixel; an
-- offset under half a pixel is the anchor itself.
function grid.offset(frame, units)
    local v = tonumber(units) or 0
    if math.abs(v * grid.ratio(frame)) < 0.5 then return 0 end
    return grid.snap(frame, v)
end

-- The axes a point centres its frame on (LEFT holds the vertical middle, TOP the
-- horizontal one), where the size along that axis is snapped even.
grid.CENTRED_W = { CENTER = true, TOP = true, BOTTOM = true }
grid.CENTRED_H = { CENTER = true, LEFT = true, RIGHT = true }

-- Physical pixels per unit of `frame`, or 1 where the theme cannot say.
function grid.ratio(frame)
    local t = theme()
    if t and type(t.pixelRatio) == "function" then
        local ok, ratio = pcall(t.pixelRatio, frame)
        if ok and type(ratio) == "number" then return ratio end
    end
    return 1
end

function grid.resnap()
    local t = theme()
    if t and type(t.ResnapHairlines) == "function" then pcall(t.ResnapHairlines) end
end

-- A hairline from the theme (opts as Theme.hairline's), or nil where the theme cannot
-- draw one: a missing rule is a missing line, never a raise.
function grid.rule(parent, opts)
    local t = theme()
    if not (t and type(t.hairline) == "function") then return nil end
    local ok, texture = pcall(t.hairline, parent, opts)
    if ok and type(texture) == "table" then return texture end
    return nil
end

-- A palette token as a region's ink: a glyph (a file texture) is tinted, a colour texture
-- repainted. `alpha` overrides the token's own.
function grid.ink(region, token, tinted, alpha)
    local t = theme()
    if region == nil or not (t and type(t.color) == "function") then return false end
    local ok, r, g, b, a = pcall(t.color, token)
    if not ok or type(r) ~= "number" then return false end
    if alpha ~= nil then a = alpha end
    return call(region, tinted and "SetVertexColor" or "SetColorTexture", r, g, b, a)
        and true or false
end

-- One glyph of the theme's atlas on a press, `units` square and centred unless `point`
-- ({ point, relativePoint, x, y }) says where, tinted text.mid, or nil where the theme
-- names no such glyph or the texture is refused (the caller keeps its word).
grid.GLYPH_UNITS = 12

function grid.glyph(press, name, units, point)
    local t = theme()
    if not (t and type(t.glyph) == "function") then return nil end
    local ok, spec = pcall(t.glyph, name)
    if not ok or type(spec) ~= "table" or type(press.CreateTexture) ~= "function" then
        return nil
    end
    local made, texture = pcall(press.CreateTexture, press, nil, "ARTWORK")
    if not made or type(texture) ~= "table" then return nil end
    texture._units, texture._glyphCell = units or grid.GLYPH_UNITS, name
    if not grid.cutGlyph(press, texture) then return nil end
    if point ~= nil then
        call(texture, "SetPoint", point[1], press, point[2], point[3], point[4])
    else
        call(texture, "SetPoint", "CENTER", press, "CENTER", 0, 0)
    end
    grid.ink(texture, "text.mid", true)
    return texture
end

-- A grid glyph's square in whole pixels, drawn from the sheet for those pixels
-- (Theme.glyph); the file is loaded again only when the sheet changes. False where the
-- client refused it.
function grid.cutGlyph(press, texture)
    local size = grid.snap(press, texture._units or grid.GLYPH_UNITS)
    call(texture, "SetSize", size, size)
    local t = theme()
    if not (t and type(t.glyph) == "function") then return false end
    local pixels = type(t.glyphPixels) == "function" and t.glyphPixels(press, size) or nil
    local ok, spec = pcall(t.glyph, texture._glyphCell, pixels)
    if not ok or type(spec) ~= "table" then return false end
    if texture._glyphFile ~= spec.path then
        local loaded
        if type(t.loadGlyph) == "function" then
            loaded = t.loadGlyph(texture, spec.path)
        else
            loaded = call(texture, "SetTexture", spec.path) ~= false
        end
        if not loaded then return false end
        texture._glyphFile = spec.path
    end
    call(texture, "SetTexCoord", spec.left, spec.right, spec.top, spec.bottom)
    return true
end

-- ── The section marks ───────────────────────────────────────────────────────
--
-- A section's picture wherever the window names a section by one: the atlas's own nav
-- glyph where the atlas has it, else the client's icon behind Theme.icon. One texture
-- holds either arm, so a pooled row pointed at another section keeps its region.
grid.MARK_ICONS, grid.MARK_GLYPHS = {}, {}
for i = 1, #NAV do
    local id = NAV[i].id
    if id ~= nil then
        grid.MARK_ICONS[id] = NAV[i].icon
        grid.MARK_GLYPHS[id] = "nav" .. id:sub(1, 1):upper() .. id:sub(2)
    end
end

-- The tint a mark was last given, again: a pointing that changed its arm re-inks it.
function grid.retintMark(texture)
    if not texture._markTintSet then return end
    texture._markTintSet = nil
    UI.TintSectionMark(texture, texture._markToken, texture._markNatural)
end

-- Point `texture` at section `id`'s mark, or hide it where neither arm draws one. Latched
-- on the id. Answers whether a mark shows.
function UI.SetSectionMark(texture, id)
    if type(texture) ~= "table" then return false end
    if texture._markSet and texture._markId == id then return texture._markShown == true end
    texture._markSet, texture._markId = true, id
    local t, spec = theme(), nil
    local name = id ~= nil and grid.MARK_GLYPHS[id] or nil
    if name ~= nil and t and type(t.glyph) == "function" then
        local ok, found = pcall(t.glyph, name)
        if ok and type(found) == "table" and type(found.path) == "string" then spec = found end
    end
    local shown, glyph = false, false
    -- The kit points the glyph, on the sheet for the pixels the mark's cut spans.
    local drawn = false
    if spec ~= nil and type(UI.SetGlyph) == "function" then
        drawn = UI.SetGlyph(texture, name)
    elseif spec ~= nil and call(texture, "SetTexture", spec.path) ~= false then
        drawn = call(texture, "SetTexCoord", spec.left, spec.right, spec.top, spec.bottom) and true
    end
    if drawn then
        shown, glyph = true, true
    else
        -- The client refused the atlas the theme named: the icon arm, recorded once.
        if spec ~= nil and type(t.note) == "function" then pcall(t.note, "shell.sectionMark") end
        if type(UI.ForgetGlyph) == "function" then UI.ForgetGlyph(texture) end
        local path = id ~= nil and themeIcon(grid.MARK_ICONS[id]) or nil
        if path ~= nil and call(texture, "SetTexture", path) ~= false then
            call(texture, "SetTexCoord", 0, 1, 0, 1)
            shown = true
        end
    end
    if texture._markGlyph ~= glyph then
        texture._markGlyph = glyph
        grid.retintMark(texture)
    end
    texture._markShown = shown
    call(texture, shown and "Show" or "Hide")
    return shown
end

-- A mark's ink, latched: the glyph tinted in `token`; the client's icon desaturated into
-- it, or in its own colours where `natural`. A tint joins the kit's paint registry, so a
-- live host theme repaints it.
function UI.TintSectionMark(texture, token, natural)
    if type(texture) ~= "table" then return false end
    natural = natural == true
    if texture._markTintSet and texture._markToken == token
        and texture._markNatural == natural then
        return true
    end
    texture._markTintSet, texture._markToken, texture._markNatural = true, token, natural
    local plain = natural and not texture._markGlyph
    if texture._markGlyph then
        -- TintIcon's latch goes, so a return to the icon arm desaturates it again.
        texture._tintToken = nil
        call(texture, "SetDesaturated", false)
        grid.ink(texture, token, true)
    elseif type(UI.TintIcon) == "function" then
        pcall(UI.TintIcon, texture, (not plain) and token or nil)
    end
    local paints = UI._paints
    if type(paints) == "table" then
        if plain or token == nil then
            paints[texture] = nil
        else
            local entry = paints[texture] or {}
            paints[texture] = entry
            entry.token, entry.alpha, entry.vertex, entry.state = token, nil, true, nil
        end
    end
    return true
end

-- A section's mark on `parent`, `opts.size` units square at whole pixels (kept so on a
-- scale change where the kit cuts it), on `opts.layer`, at `opts.point`, tinted
-- `opts.token`. Answers the texture and whether a mark shows (nil where no texture can be
-- made); a nil `id` builds it hidden for a caller that points it later.
function UI.SectionMark(parent, id, opts)
    opts = type(opts) == "table" and opts or {}
    local units = tonumber(opts.size) or grid.GLYPH_UNITS
    local texture = nil
    if type(UI.Glyph) == "function" then
        local ok, made = pcall(UI.Glyph, parent, nil, { size = units, layer = opts.layer })
        if ok and type(made) == "table" then texture = made end
    end
    if texture == nil then
        if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function" then return nil end
        local ok, made = pcall(parent.CreateTexture, parent, nil, opts.layer or "ARTWORK")
        if not ok or type(made) ~= "table" then return nil end
        texture = made
        local size = grid.snap(parent, units)
        call(texture, "SetSize", size, size)
    end
    local point = opts.point
    if type(point) == "table" then
        call(texture, "SetPoint", point[1], point[2], point[3], point[4], point[5])
    end
    local shown = UI.SetSectionMark(texture, id)
    if opts.token ~= nil then UI.TintSectionMark(texture, opts.token) end
    return texture, shown
end

-- ── The window's material (UI/Material.lua, Theme.material) ────────────────

-- The material module and `name`'s recipe, or nil: the caller then grounds its frame flat.
function grid.material(name)
    local material, t = UI.Material, theme()
    if type(material) ~= "table" or type(material.surface) ~= "function" then return nil end
    if not (t and type(t.material) == "function") then return nil end
    local ok, recipe = pcall(t.material, name)
    if not ok or type(recipe) ~= "table" then return nil end
    return material, recipe
end

function grid.surface(frame, name, opts)
    local material = grid.material(name)
    if frame == nil or material == nil then return nil end
    local ok, surface = pcall(material.surface, frame, name, opts)
    if ok and type(surface) == "table" then return surface end
    return nil
end

function grid.sound(key)
    if type(UI.Sound) == "function" then pcall(UI.Sound, key) end
end

-- The one height of a press in the window's own pages and popups: the action bar's.
function grid.controlHeight()
    local t = theme()
    if t and type(t.control) == "function" then
        local ok, value = pcall(t.control, "lg")
        if ok and type(value) == "number" then return value end
    end
    return 24
end

-- Above every band and press of the chrome, none of which reaches the window's own edge.
grid.RIM_LEVEL = 10

-- The window's recipe, every part Material.surface would draw from it: ground, grain,
-- shade and shadow on the window; its edge, rim, bevel and lights on a scenery frame over
-- the chrome bands, whose grounds would otherwise cover them.
function grid.dress(win)
    local material, recipe = grid.material("window")
    if material == nil then return false end
    local made = {}
    if recipe.shadow then made.shadow = material.shadow(win, { token = recipe.shadow }) end
    made.ground = material.fill(win, { token = recipe.ground, radius = recipe.radius,
        lit = recipe.lit })
    if recipe.grain then made.grain = material.grain(win, { token = recipe.grain }) end
    if recipe.shade then
        made.shade = material.shade(win, { token = recipe.shade, radius = recipe.radius })
    end
    local rim = UI.Frame(win, { point = { { "TOPLEFT", win, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", win, "BOTTOMRIGHT", 0, 0 } } })
    if rim ~= nil then
        rim._decoration = true
        call(rim, "EnableMouse", false)
        local level = tonumber(call(win, "GetFrameLevel"))
        if level ~= nil then call(rim, "SetFrameLevel", level + grid.RIM_LEVEL) end
        if recipe.edge then made.edge = material.ring(rim, { token = recipe.edge }) end
        local inset = made.edge and 1 or 0
        if recipe.rim then
            made.rim = material.lip(rim, { token = recipe.rim, blend = "BLEND", offset = inset })
        end
        if recipe.bevel and type(material.bevel) == "function" then
            made.bevel = material.bevel(rim, { token = recipe.bevel, foot = recipe.bevelFoot,
                units = recipe.bevelUnits, inset = inset })
        end
        if recipe.lip then
            made.lip = material.lip(rim, { token = recipe.lip, radius = recipe.radius,
                offset = inset + (made.rim and 1 or 0) })
        end
        if recipe.foot then
            made.foot = material.lip(rim, { token = recipe.foot, radius = recipe.radius,
                edge = "bottom", offset = inset })
        end
        made.frame = rim
    end
    win.material = made
    return true
end

-- ── The chrome's own presses ────────────────────────────────────────────────
--
-- A plain Button on the quiet ghost plate, not a kit press, whose own hover ground would
-- draw a second shape under the plate: a mark at rest, a plate under the pointer. Square,
-- filling the title bar less an inset, as a window's close does.
grid.CHROME_PRESS, grid.CHROME_INSET = 24, 2
grid.LINK_GLYPH_UNITS = 10

function grid.pressState(press, state)
    if press._state == state and press._painted then return end
    press._state, press._painted = state, true
    local token = state and "text.hi" or "text.mid"
    local plate = press.plate
    if plate ~= nil then
        plate:SetState(state)
        token = plate:Ink() or token
    end
    local marks = press.marks
    for i = 1, #marks do grid.ink(marks[i], token, press._tinted) end
end

function grid.pressEnter(press)
    press._over = true
    grid.pressState(press, press._held and "press" or "hover")
end

function grid.pressLeave(press)
    press._over, press._held = nil, nil
    grid.pressState(press, nil)
end

function grid.pressDown(press, button)
    if button ~= nil and button ~= "LeftButton" then return end
    press._held = true
    grid.pressState(press, "press")
end

function grid.pressUp(press)
    press._held = nil
    grid.pressState(press, press._over and "hover" or nil)
end

-- opts: point, onClick, tinted (the marks are file textures: tinted, not repainted).
function grid.press(parent, opts)
    local size = grid.CHROME_PRESS
    local press = UI.Frame(parent, { kind = "Button", width = size, height = size,
        point = opts.point })
    if press == nil then return nil end
    call(press, "EnableMouse", true)
    call(press, "RegisterForClicks", "LeftButtonUp")
    press.plate = grid.surface(press, "plate.ghost", { quiet = true })
    press.marks, press._tinted = {}, opts.tinted == true
    call(press, "SetScript", "OnClick", opts.onClick)
    local wire = type(press.HookScript) == "function" and "HookScript" or "SetScript"
    call(press, wire, "OnEnter", grid.pressEnter)
    call(press, wire, "OnLeave", grid.pressLeave)
    call(press, wire, "OnMouseDown", grid.pressDown)
    call(press, wire, "OnMouseUp", grid.pressUp)
    return press
end

-- ── The nav row's ground ────────────────────────────────────────────────────

-- One ground for hover and selection, so the selection's tone wins it under the pointer;
-- square on its leading side, which is the selection bar's.
grid.NAV_RADIUS = 3
grid.BADGE_WIDTH, grid.KNOCK_UNITS = 14, 12

function grid.navPlate(row)
    local material = UI.Material
    if type(material) == "table" and type(material.fill) == "function" then
        local plate = material.fill(row, { token = "bg.hover", radius = grid.NAV_RADIUS,
            corners = "right" })
        plate:Hide()
        return plate
    end
    return cueTexture(row, "bg.active", {
        { "TOPLEFT", row, "TOPLEFT", 0, 0 },
        { "BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0 },
    })
end

function grid.navGround(row, active, hovered)
    local fill = row.fill
    if fill == nil then return end
    local token = active and "bg.active" or "bg.hover"
    local shown = (active or hovered) and true or false
    if type(fill.Paint) == "function" then
        if fill.token ~= token then fill:Paint(token) end
        fill:SetShown(shown)
    else
        if fill._navToken ~= token then
            fill._navToken = token
            grid.ink(fill, token)
        end
        call(fill, shown and "Show" or "Hide")
    end
    -- A collapsed row's badge stands on a disc of the ground it is on, clear of the icon.
    local knock = row.badge and row.badge.knock
    if knock ~= nil then
        local under = shown and token or "bg.chrome"
        if knock.token ~= under then knock:Paint(under) end
    end
end

-- ── The resize grip's mark ──────────────────────────────────────────────────

-- Six dots stepping down to the corner, in the drag handle's tones; columns and rows
-- count out from the corner.
grid.GRIP_DOTS = { { 0, 0 }, { 1, 0 }, { 2, 0 }, { 0, 1 }, { 1, 1 }, { 0, 2 } }
grid.GRIP_DOT, grid.GRIP_PITCH, grid.GRIP_INSET = 2, 4, 5

function grid.gripMark(grip)
    local material = UI.Material
    if type(material) ~= "table" or type(material.dot) ~= "function" then return nil end
    local dots = {}
    for i = 1, #grid.GRIP_DOTS do
        dots[i] = material.dot(grip, { token = "thumb", size = grid.GRIP_DOT })
    end
    return dots
end

function grid.gripTone(grip)
    local dots = grip.dots
    if dots == nil then return end
    local token = grip._held and "thumb.drag" or (grip._over and "thumb.hover" or "thumb")
    for i = 1, #dots do
        if dots[i].token ~= token then dots[i]:Paint(token) end
    end
end

-- Measured from the window's corner, which the grid keeps on a whole pixel.
function grid.placeGrip(win)
    local grip = win.grip
    local dots = grip and grip.dots
    local corner = win.statusBar or win
    if dots == nil then return end
    for i = 1, #dots do
        local cell = grid.GRIP_DOTS[i]
        local mark = dots[i].regions[1]
        if mark ~= nil then
            call(mark, "ClearAllPoints")
            call(mark, "SetPoint", "CENTER", corner, "BOTTOMRIGHT",
                -grid.snap(grip, grid.GRIP_INSET + cell[1] * grid.GRIP_PITCH),
                grid.snap(grip, grid.GRIP_INSET + cell[2] * grid.GRIP_PITCH))
        end
    end
end

-- The move cursor while the window is dragged, as the client's own drag bars show it.
function grid.beginMove(win)
    win._dragCursor = true
    local set = _G.SetCursor
    if type(set) == "function" then pcall(set, "UI_MOVE_CURSOR") end
end

function grid.endMove(win)
    if not win._dragCursor then return end
    win._dragCursor = nil
    local reset = _G.ResetCursor
    if type(reset) == "function" then pcall(reset) end
end

-- The menu bars' length and pitch, in units, before the grid moves them to whole pixels.
grid.BAR_LENGTH, grid.BAR_PITCH = 10, 4

-- The chrome measured in whole pixels beyond a hairline's thickness (which
-- Theme.ResnapHairlines keeps): the close and link glyphs' squares, the grip's dots, the
-- menu bars' length and their pitch, so the three bars share one phase and their gaps
-- match.
function grid.sizeGlyph(press)
    local glyph = press and press.glyph
    if glyph == nil then return end
    if glyph._glyphCell ~= nil then
        grid.cutGlyph(press, glyph)
        return
    end
    local size = grid.snap(press, glyph._units or grid.GLYPH_UNITS)
    call(glyph, "SetSize", size, size)
end

function grid.chrome(win)
    grid.sizeGlyph(win.close)
    grid.sizeGlyph(win.website)
    grid.placeGrip(win)
    local toggle = win.sidebarToggle
    if toggle == nil or type(toggle.bars) ~= "table" then return end
    local pitch = grid.snap(toggle, grid.BAR_PITCH)
    local length = grid.snap(toggle, grid.BAR_LENGTH)
    for i = 1, 3 do
        local bar = toggle.bars[i]
        if bar ~= nil then
            call(bar, "ClearAllPoints")
            call(bar, "SetPoint", "CENTER", toggle, "CENTER", 0, (2 - i) * pitch)
            call(bar, "SetWidth", length)
        end
    end
end

-- A dark groove, so a band reads as a surface of the window, not an outlined box.
grid.RULE = "edge.window"

-- The shell's own marks take the palette again on a colour broadcast (a colour-vision
-- choice, a host theme's accent or ground): the kit's paint registry repaints the kit's
-- grounds, and these are drawn here, outside it.
function grid.repaint(win)
    grid.ink(win.titleBar and win.titleBar.rule, grid.RULE)
    grid.ink(win.statusBar and win.statusBar.rule, grid.RULE)
    grid.ink(win.sidebar and win.sidebar.rule, grid.RULE)
    local link = win.website
    if link ~= nil then grid.ink(link.glyph, link._over and "text.hi" or "text.low", true) end
    for _, press in pairs({ win.close, win.sidebarToggle }) do
        if press.marks ~= nil then
            press._painted = false
            grid.pressState(press, press._state)
        end
    end
    if type(win.navRows) == "table" then
        for _, row in pairs(win.navRows) do
            grid.ink(row.accent, "select.mark")
            if row.fill ~= nil and row.fill._navToken ~= nil then
                grid.ink(row.fill, row.fill._navToken)
            end
        end
    end
end

-- Put the window where `_geom` asks (plus a slide off the house), on the grid. Answers
-- true when its pixel ratio moved since the last apply, so the caller re-snaps hairlines.
-- The size is the ask bounded to the screen at the frame's own scale: a scale that would
-- push the frame past the bound cannot strand it (the drag handle goes with it), and the
-- ask itself is kept for the next apply.
function grid.apply(win)
    local g = win._geom
    if g == nil then return false end
    local maxW, maxH = sizeCeiling(tonumber(call(win, "GetScale")))
    local x = grid.offset(win, g.x + (tonumber(win._slidDx) or 0))
    local y = grid.offset(win, g.y)
    local w = (grid.CENTRED_W[g.point] and grid.even or grid.snap)(win,
        clampSize(tonumber(g.width) or UI.WINDOW_DEFAULT_WIDTH, UI.WINDOW_MIN_WIDTH, maxW))
    local h = (grid.CENTRED_H[g.point] and grid.even or grid.snap)(win,
        clampSize(tonumber(g.height) or UI.WINDOW_DEFAULT_HEIGHT, UI.WINDOW_MIN_HEIGHT, maxH))
    call(win, "ClearAllPoints")
    call(win, "SetPoint", g.point, _G.UIParent, g.relPoint, x, y)
    call(win, "SetSize", w, h)
    g.setX, g.setY, g.setW, g.setH = x, y, w, h
    grid.chrome(win)
    local ratio = grid.ratio(win)
    local moved = win._gridRatio ~= ratio
    win._gridRatio = ratio
    return moved
end

-- A move or a size the client made (a drag, a resize) becomes what is asked for; a value
-- still where grid.apply put it keeps the asked one. The slide is never part of the ask.
function grid.adopt(win)
    local g = win._geom
    if g == nil then return nil end
    local near = 1e-4
    local w = tonumber(call(win, "GetWidth"))
    local h = tonumber(call(win, "GetHeight"))
    if w ~= nil and math.abs(w - (g.setW or w)) > near then g.width = w end
    if h ~= nil and math.abs(h - (g.setH or h)) > near then g.height = h end
    if type(win.GetPoint) ~= "function" or (tonumber(call(win, "GetNumPoints")) or 0) < 1 then
        return g
    end
    local ok, point, _, relPoint, x, y = pcall(win.GetPoint, win, 1)
    if not ok or not ANCHOR_POINTS[point] then return g end
    x, y = tonumber(x) or 0, tonumber(y) or 0
    local slid = tonumber(win._slidDx) or 0
    relPoint = ANCHOR_POINTS[relPoint] and relPoint or point
    if point ~= g.point or relPoint ~= g.relPoint then
        g.point, g.relPoint, g.x, g.y = point, relPoint, x - slid, y
        return g
    end
    if math.abs(x - (g.setX or x)) > near then g.x = x - slid end
    if math.abs(y - (g.setY or y)) > near then g.y = y end
    return g
end

-- ── The window ──────────────────────────────────────────────────────────────

local window = nil
-- Escape's list is appended to ONCE per session, behind a latch, and only for the
-- name we published. A second insertion would leave the client walking two copies
-- of one name.
local escapeState = nil
local diagnosticsNoEscape = false

local function widgets()
    local ok = type(UI.Frame) == "function" and type(UI.Label) == "function"
        and type(UI.Button) == "function"
    return ok
end

-- Escape. `UISpecialFrames` is a plain list the client walks, so an absent table is
-- a client shape rather than a fault: the title bar's close button is then the only
-- way out, and the Settings section says so instead of leaving it a silent
-- difference.
local function registerEscape()
    if escapeState ~= nil then return escapeState end
    local list = _G.UISpecialFrames
    if type(list) ~= "table" then
        diagnosticsNoEscape = true
        return nil
    end
    for i = 1, #list do
        if list[i] == UI.WINDOW_FRAME_NAME then
            escapeState = "already"
            return escapeState
        end
    end
    local ok = pcall(table.insert, list, UI.WINDOW_FRAME_NAME)
    if not ok then
        diagnosticsNoEscape = true
        return nil
    end
    escapeState = "inserted"
    return escapeState
end

function UI.EscapeUnavailable() return diagnosticsNoEscape end

-- Every UI.ConfirmButton under a frame, found by the SHAPE the confirmation contract
-- publishes, never a registry a section could forget to join (and stay armed in a fight).
-- The walk follows the addon's own handles (never into Blizzard's frames), skips
-- underscore keys and descends plain tables.
local function collectConfirmButtons(frame, out, seen)
    if type(frame) ~= "table" or seen[frame] then return out end
    seen[frame] = true
    if type(frame.Disarm) == "function" and type(frame.SetContext) == "function"
        and type(frame.Phase) == "function" then
        out[#out + 1] = frame
    end
    for key, value in pairs(frame) do
        if type(key) == "string" and not key:match("^_") and type(value) == "table" then
            collectConfirmButtons(value, out, seen)
        end
    end
    return out
end

-- ── Section selection ───────────────────────────────────────────────────────

-- One row's paint. The selected row carries four cues (the gold leading bar, the gold wash
-- fading from it over the lifted bg.active ground, its word in text.hi and its mark in the
-- accent, or a client icon in its own colours); idle rows draw word and mark in text.mid;
-- under the pointer an idle row lifts to the hover ground at once and its word and mark to
-- text.hi. Tasks on a standalone install rests a step lower, in text.low: its lists come
-- only with the desktop app, and its hover says where the player's own are. It keeps its
-- place and opens like any row.
local function paintNavRow(row, active)
    if row.accent then call(row.accent, active and "Show" or "Hide") end
    if row.wash then row.wash:SetShown(active) end
    grid.navGround(row, active, row._navHovered)
    local rest = "text.mid"
    if row._navId == "tasks" then
        local ok, standalone = pcall(BBB.IsStandalone, BBB)
        if ok and standalone == true then rest = "text.low" end
    end
    local token = (active or row._navHovered) and "text.hi" or rest
    if row.text then paintWord(row.text, token) end
    if row.iconTexture then
        UI.TintSectionMark(row.iconTexture, active and "accent" or token, active)
    end
end

local function paintNav(win)
    if not win or type(win.navRows) ~= "table" then return end
    for id, row in pairs(win.navRows) do
        paintNavRow(row, id == win._section)
    end
end

-- ── The state vocabulary the thirteen sections share ────────────────────────
--
-- UI.StateView (UI/Widgets.lua) owns the rendering and the variant names; this file owns
-- the sentences. `unsupported` has no next step (the client cannot do it at all).
-- `refused` uses the confirmation half's own title and next step, as SENTENCES (the
-- action bar splices fragments after a title; a section's state draws each on its row).
UI.SECTION_STATE_VARIANTS = { "empty", "loading", "error", "unsupported", "refused" }

local function refusedTitle()
    local fn = UI.RefusedTitle
    if type(fn) == "function" then
        local ok, text = pcall(fn)
        if ok and type(text) == "string" then return text end
    end
    return label("UI_STATE_ERROR_TITLE", "This section could not be read")
end

-- WHY, when the section that pinned the state names no reason: the game blocked the
-- press. A section's own `becauseResolver` wins (`showState`).
local function refusedBecause()
    return label("UI_STATE_REFUSED_BECAUSE", "The game blocked the addon's press.")
end

-- The kit's standalone next step (UI.RefusedNextStep), never the bar's fragment
-- (UI.RefusedNext, which stays the bar's).
local function refusedNext()
    local fn = UI.RefusedNextStep
    if type(fn) == "function" then
        local ok, text = pcall(fn)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- Whether the client is in a fight, read as Core.lua's RequestSync reads it (by type,
-- pcall'd; no answer is not "in combat"). `combat.fighting` is the shell's own edge (set by
-- BBB:OnUIWindowCombatStart, cleared by its End): PLAYER_REGEN_DISABLED fires BEFORE
-- InCombatLockdown answers true.
local combat = { fighting = false }

local function inCombat()
    if combat.fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- THE RELOAD PRESS: C_UI.Reload and ReloadUI are restricted to a hardware event, so this
-- runs synchronously from the player's own click (as Core.lua's RequestSync does). In a
-- fight it is refused: greyed with its reason, and the click re-checks. Where FirstOpen.lua
-- loaded it is RequestSync itself, so a running scan is warned of.
local function reloadFromClick()
    if inCombat() then return false end
    if BBB.FIRST_OPEN == true and type(BBB.RequestSync) == "function" then
        return (pcall(BBB.RequestSync, BBB))
    end
    local c = _G.C_UI
    if type(c) == "table" and type(c.Reload) == "function" then return (pcall(c.Reload)) end
    if type(_G.ReloadUI) == "function" then return (pcall(_G.ReloadUI)) end
    return false
end

local RELOAD_ACTION = { captionResolver = TEXT.reload, onClick = reloadFromClick }

local function reloadNext()
    return label("UI_STATE_ERROR_NEXT_STANDALONE", "Reload to read it again.")
end

-- The sections whose reads are all this install's own: a sync would bring them nothing,
-- so their error state's next step is the reload alone, standalone or not.
local LOCAL_READS = { dashboard = true, ledger = true, shopping = true, settings = true,
    market = true, routes = true }

-- `empty` HAS NO SHARED NEXT STEP: no menu sends the player to the site to build
-- something; a section with an in-game next step passes its own.
local STATE_TEXT = {
    empty = {
        title = function() return label("UI_STATE_EMPTY_TITLE", "Nothing here yet") end,
        because = function()
            return label("UI_STATE_EMPTY_BECAUSE", "There is nothing on this list.")
        end,
    },
    -- No next step: the wait carries its own deadline, and a view that outlives it is
    -- re-titled and says so (UI.TimedOutTitle).
    loading = {
        title = function() return label("UI_STATE_LOADING_TITLE", "Reading") end,
        because = function()
            return label("UI_STATE_LOADING_BECAUSE", "This takes a moment.")
        end,
    },
    error = {
        title = function() return label("UI_STATE_ERROR_TITLE", "This section could not be read") end,
        because = function()
            return label("UI_STATE_ERROR_BECAUSE", "The addon could not read what it needed.")
        end,
        next = function()
            -- A standalone install (Bridge.lua `BBB:IsStandalone`) has no app to sync from.
            local fn = BBB.IsStandalone
            if type(fn) == "function" then
                local ok, standalone = pcall(fn, BBB)
                if ok and standalone == true then return reloadNext() end
            end
            return label("UI_STATE_ERROR_NEXT", "Sync with the desktop app, then reload.")
        end,
        action = RELOAD_ACTION,
    },
    unsupported = {
        title = function()
            return label("UI_STATE_UNSUPPORTED_TITLE", "Not available in this version of WoW")
        end,
        because = function()
            return label("UI_STATE_UNSUPPORTED_BECAUSE",
                "The addon does not offer this on this version of WoW.")
        end,
    },
    refused = { title = refusedTitle, because = refusedBecause, next = refusedNext },
}

-- WHERE THE SECTION'S CONTENT WENT, in each section's own words (an empty Cancel scan and
-- an empty Crafting queue are two different facts). Resolvers, the shape test_locales
-- reads.
local SECTION_EMPTY = {
    dashboard = function()
        return label("UI_SECTION_EMPTY_DASHBOARD",
            "Nothing has been recorded for this character yet.")
    end,
    tasks = function()
        return label("UI_SECTION_EMPTY_TASKS", "No tasks are waiting.")
    end,
    shopping = function()
        return label("UI_SECTION_EMPTY_SHOPPING", "Nothing is on your shopping list yet.")
    end,
    auctioning = function()
        return label("UI_SECTION_EMPTY_AUCTIONING", "Nothing is queued to post.")
    end,
    cancel = function()
        return label("UI_SECTION_EMPTY_CANCEL", "You have nothing posted on this realm.")
    end,
    market = function()
        return label("UI_SECTION_EMPTY_MARKET", "No item has a price at this auction house yet.")
    end,
    crafting = function()
        return label("UI_SECTION_EMPTY_CRAFTING", "Nothing is in the craft queue.")
    end,
    mail = function()
        return label("UI_SECTION_EMPTY_MAIL",
            "Your task list has no mail to send.")
    end,
    vendor = function()
        return label("UI_SECTION_EMPTY_VENDOR", "Nothing is queued for a vendor.")
    end,
    warehouse = function()
        return label("UI_SECTION_EMPTY_WAREHOUSE",
            "Nothing needs moving between your bags and banks.")
    end,
    destroy = function()
        return label("UI_SECTION_EMPTY_DESTROY", "Nothing is queued to be destroyed.")
    end,
    ledger = function()
        return label("UI_SECTION_EMPTY_LEDGER",
            "Nothing has been recorded on this character yet.")
    end,
    settings = function()
        return label("UI_SECTION_EMPTY_SETTINGS", "There is nothing to set here yet.")
    end,
}

-- AND ONE TITLE PER SECTION, over that sentence. A shared "Nothing here yet" stood
-- over every empty list in the window, so the title said nothing the sentence under
-- it did not, and two empty sections looked identical at a glance. Each names what
-- there is none of, in the section's own terms.
local SECTION_EMPTY_TITLE = {
    dashboard = function() return label("UI_SECTION_EMPTY_TITLE_DASHBOARD", "No history yet") end,
    tasks = function() return label("UI_SECTION_EMPTY_TITLE_TASKS", "All clear") end,
    shopping = function() return label("UI_SECTION_EMPTY_TITLE_SHOPPING", "Nothing to buy") end,
    auctioning = function()
        return label("UI_SECTION_EMPTY_TITLE_AUCTIONING", "Nothing to post")
    end,
    cancel = function() return label("UI_SECTION_EMPTY_TITLE_CANCEL", "Nothing to cancel") end,
    market = function() return label("UI_SECTION_EMPTY_TITLE_MARKET", "No prices yet") end,
    crafting = function() return label("UI_SECTION_EMPTY_TITLE_CRAFTING", "Nothing to craft") end,
    mail = function() return label("UI_SECTION_EMPTY_TITLE_MAIL", "Nothing to send") end,
    vendor = function() return label("UI_SECTION_EMPTY_TITLE_VENDOR", "Nothing to trade") end,
    warehouse = function() return label("UI_SECTION_EMPTY_TITLE_WAREHOUSE", "Nothing to move") end,
    destroy = function() return label("UI_SECTION_EMPTY_TITLE_DESTROY", "Nothing to destroy") end,
    ledger = function() return label("UI_SECTION_EMPTY_TITLE_LEDGER", "No records yet") end,
    settings = function() return label("UI_SECTION_EMPTY_TITLE_SETTINGS", "Nothing to set") end,
}

-- How the auction house dock is mounted right now: "embedded" in our tab of the
-- legacy AuctionFrame, "pane" inside the modern house behind our tab in its row,
-- "companion" as its own window beside the house, or nil where
-- no dock answers. Read off the dock at call time, never remembered here, because the
-- mount is re-decided on every visit (the player's Settings choice, the house's
-- generation).
local function heldMount()
    local byId = UI.DockById
    if type(byId) ~= "function" then return nil end
    local ok, dock = pcall(byId, "auction")
    if not ok or type(dock) ~= "table" or type(dock.Mode) ~= "function" then return nil end
    local okMode, mode = pcall(dock.Mode, dock)
    if not okMode then return nil end
    return mode
end

-- The words on the dock's tab for one of the lists it holds, in the order the
-- dock itself resolves them (UI/AHDock.lua `captionPair`): the pair the surface
-- registered through UI.RegisterDockSurface, which wins on the tab, then the dock's
-- own caption, then the sidebar row's word. Read at call time, so the sentence below
-- names the tab by what is written on it, whichever file wrote it.
local function heldTabCaption(sectionId)
    local surface = type(UI.DockSurface) == "function" and UI.DockSurface(sectionId) or nil
    if type(surface) == "table" and type(surface.tabKey) == "string"
        and type(surface.tabFallback) == "string" then
        local text = label(surface.tabKey, surface.tabFallback)
        if type(text) == "string" and text ~= "" then return text end
    end
    local caption = UI.DockTabCaption
    if type(caption) == "function" then
        local ok, text = pcall(caption, sectionId)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return UI.SectionLabel(sectionId)
end

-- The hand-off sentence: says WHERE the list is, in the words on the thing the player
-- clicks to reach it (our tab's caption on the legacy house, the list's own dock tab on
-- the modern one).
local function heldByDockText(sectionId)
    local mount = heldMount()
    -- Our tab in the house's own row either way, so the same sentence is true of both.
    if mount == "embedded" or mount == "pane" then
        -- The pane's tab carries the dock's own toggle word.
        local tab = mount == "pane" and type(UI.DockTabCaption) == "function"
            and UI.DockTabCaption("toggle") or nil
        return BBB.FormatLabel("UI_STATE_HELD_TAB",
            "This list is open on the %s tab of the auction house.",
            tab or label("AH_TAB_LABEL", "BootyBayBroker"))
    elseif mount == "companion" then
        -- Named by the TAB it is on, beside the house, and never by the dock's title:
        -- the window the player is reading is titled BootyBayBroker too, so "the
        -- BootyBayBroker window" named the one on screen, and "the window beside the
        -- auction house" left them to find the list among its tabs. The press under
        -- it (heldShowAction) goes there.
        local tab = heldTabCaption(sectionId)
        if type(tab) == "string" and tab ~= "" then
            return BBB.FormatLabel("UI_STATE_HELD_WINDOW",
                "This list is open on the %s tab beside the auction house.", tab)
        end
    end
    return label("UI_STATE_EMPTY_IN_AH", "This list is open at the auction house.")
end

-- One resolver per section, built once: the model is rebuilt on every paint and a
-- state row takes a resolver with no arguments.
local heldSentences = {}

local function heldSentence(sectionId)
    local resolver = heldSentences[sectionId]
    if resolver == nil then
        resolver = function() return heldByDockText(sectionId) end
        heldSentences[sectionId] = resolver
    end
    return resolver
end

-- THE PRESS THAT GOES THERE. On the modern house's companion mount the window covers
-- the dock beside the house (both sit over the house's own frame), so the press opens
-- the dock on this section's tab, brings it to the front and puts this window away.
-- Show and Select, never the dock's Toggle: the toggle is the player's own and writes
-- the stored open preference.
local function showHeldList(sectionId)
    local byId = UI.DockById
    if type(byId) ~= "function" then return false end
    local ok, dock = pcall(byId, "auction")
    if not ok or type(dock) ~= "table" then return false end
    if type(dock.IsOpen) == "function" and type(dock.Show) == "function" then
        local okOpen, open = pcall(dock.IsOpen, dock)
        if okOpen and open ~= true then pcall(dock.Show, dock) end
    end
    if type(dock.Select) == "function" then pcall(dock.Select, dock, sectionId) end
    if type(dock.Panel) == "function" then
        local okPanel, panel = pcall(dock.Panel, dock)
        if okPanel and panel ~= nil then
            call(panel, "Show")
            call(panel, "Raise")
        end
    end
    if type(BBB.HideUIWindow) == "function" then pcall(BBB.HideUIWindow, BBB) end
    return true
end

-- On the legacy house the list sits in our tab of Blizzard's AuctionFrame, which the
-- window covers. The press touches only frames of ours: it selects this section's
-- sub-tab in our dock and puts the window away, so the house comes into view with the
-- list waiting on our tab. It never clicks Blizzard's tab: the sentence names the tab
-- and the player clicks it.
local function showHeldTab(sectionId)
    local byId = UI.DockById
    if type(byId) == "function" then
        local ok, dock = pcall(byId, "auction")
        if ok and type(dock) == "table" and type(dock.Select) == "function" then
            pcall(dock.Select, dock, sectionId)
        end
    end
    if type(BBB.HideUIWindow) == "function" then pcall(BBB.HideUIWindow, BBB) end
    return true
end

-- Inside the modern house: the press brings the dock's pane up on this section's tab
-- (`Dock:Show(section)`, never the dock's Toggle) and puts the window away. A pane that
-- did not come up (the house busy with Blizzard's own purchase or post) leaves the window
-- as it is.
local function showHeldPane(sectionId)
    local byId = UI.DockById
    if type(byId) ~= "function" then return false end
    local ok, dock = pcall(byId, "auction")
    if not ok or type(dock) ~= "table" or type(dock.Show) ~= "function" then return false end
    local okShow, shown = pcall(dock.Show, dock, sectionId)
    if not okShow or shown ~= true then return false end
    if type(BBB.HideUIWindow) == "function" then pcall(BBB.HideUIWindow, BBB) end
    return true
end

-- One action per mount and section, built once: the model is rebuilt on every paint
-- and the state view keeps the press it was handed.
local HELD_PRESS = {
    companion = { caption = TEXT.heldShow, go = showHeldList },
    embedded = { caption = TEXT.heldShowHouse, go = showHeldTab },
    pane = { caption = TEXT.heldShowHouse, go = showHeldPane },
}
local heldShowActions = {}

local function heldShowAction(sectionId)
    local mount = heldMount()
    local press = HELD_PRESS[mount]
    if press == nil then return nil end
    local cacheKey = mount .. ":" .. tostring(sectionId)
    local action = heldShowActions[cacheKey]
    if action == nil then
        action = {
            captionResolver = press.caption,
            onClick = function() return press.go(sectionId) end,
        }
        heldShowActions[cacheKey] = action
    end
    return action
end

-- ── The registration seam ───────────────────────────────────────────────────
--
-- A REGISTRY, because the sections are written by files that load AFTER this one:
--   * order-tolerant both ways: a registration before the host builds is held and applied
--     on first open; one after is applied at once;
--   * idempotent, LAST-WINS on a repeat (first-wins would depend on load order);
--   * `nil` under the kill switch (not `false`, a different fact);
--   * an unregistered section is not an error: its row renders `unsupported`, muted.
local sectionEntries = {}
local dockEntries = {}
local dockHeld = {}

-- The sections the auction house dock takes over while it is open. They exist ONCE, not
-- twice: two instances of a task surface would mean two UI.ConfirmButtons able to hold
-- the same taskUid, which is a double-execution path through the one component the
-- player-confirmation invariant rests on.
local AH_SECTION = { shopping = true, auctioning = true, cancel = true }

-- The shared model for one variant on one section, with the section-specific
-- sentences folded in. Published so a sibling surface builds its own StateView from
-- the same words the shell uses rather than from a second vocabulary.
function UI.StateModel(variant, sectionId)
    local text = STATE_TEXT[variant]
    if text == nil then return nil end
    local model = {
        titleResolver = text.title,
        becauseResolver = text.because,
        nextResolver = text.next,
        action = text.action,
    }
    if variant == "empty" then
        if dockHeld[sectionId] then
            -- The list is not empty, it is somewhere else: the section's own word as
            -- the title, rather than "Nothing here yet" over a sentence saying the
            -- list is open, and the press that goes there where one can.
            if NAV_BY_ID[sectionId] then model.titleResolver = NAV_BY_ID[sectionId].text end
            model.becauseResolver = heldSentence(sectionId)
            model.action = heldShowAction(sectionId)
        elseif SECTION_EMPTY[sectionId] then
            model.titleResolver = SECTION_EMPTY_TITLE[sectionId] or model.titleResolver
            model.becauseResolver = SECTION_EMPTY[sectionId]
        end
    elseif variant == "unsupported" and NAV_BY_ID[sectionId] then
        -- The nav row's own word for the feature, rather than a thirteenth key
        -- saying the same thing in a second place.
        model.titleResolver = NAV_BY_ID[sectionId].text
    elseif variant == "error" and LOCAL_READS[sectionId] then
        model.nextResolver = reloadNext
    end
    return model
end

function UI.Section(id) return sectionEntries[id] end
function UI.DockSurface(id) return dockEntries[id] end

-- ── Section records ─────────────────────────────────────────────────────────
--
-- One record per section opened. `host` is the section's frame in the content well,
-- `container` the frame the registered entry owns: two, because a REPLACED registration
-- cannot inherit frames its predecessor filled (frames cannot be destroyed). THE HANDLE IS
-- KEPT ON THE CONTENT WELL under `section:<id>` too: every price fence is a frame walk over
-- non-underscore handles, and the prefix cannot collide with a frame method.
local SECTION_HANDLE_PREFIX = "section:"

local function sectionRecord(win, id, create)
    if type(win) ~= "table" or type(win._sectionRecords) ~= "table" then return nil end
    local record = win._sectionRecords[id]
    if record ~= nil or not create then return record end
    if not SECTION_SET[id] or type(win.content) ~= "table" then return nil end
    local host = UI.Frame(win.content, {
        point = {
            { "TOPLEFT", win.content, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", win.content, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if not host then return nil end
    call(host, "Hide")
    record = { id = id, host = host }
    win._sectionRecords[id] = record
    win.content[SECTION_HANDLE_PREFIX .. id] = host
    return record
end

local function stateView(record)
    if record.view ~= nil then return record.view end
    if type(UI.StateView) ~= "function" then return nil end
    -- The section keeps its name over its state: the state hides the section's own
    -- header, so the kit's section band names it at the well's top whenever the state's
    -- title is not already that name.
    local nav = NAV_BY_ID[record.id]
    if type(UI.SectionHeader) == "function" and nav ~= nil then
        record.stateHeader = UI.SectionHeader(record.host, {
            titleResolver = nav.text,
            point = {
                { "TOPLEFT", record.host, "TOPLEFT", 0, 0 },
                { "TOPRIGHT", record.host, "TOPRIGHT", 0, 0 },
            },
        })
        if record.stateHeader ~= nil then
            call(record.stateHeader, "Hide")
            record.host.stateHeader = record.stateHeader
        end
    end
    -- CENTRED ON THE WELL: a section's state stands in for the whole section, so it sits
    -- on the sunk surface a list would fill, about two fifths down it, rather than as
    -- one line in its top-left corner over 600 units of nothing.
    record.view = UI.StateView(record.host, {
        placement = "center", well = true, control = "lg",
        point = {
            { "TOPLEFT", record.host, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", record.host, "BOTTOMRIGHT", 0, 0 },
        },
    })
    -- On the host as a handle too, for the frame-walk reason the host itself is
    -- kept on the content well.
    record.host.state = record.view
    return record.view
end

-- The state's place: under the section's name, or across the whole well where the
-- state's own title IS that name (a section this version does not offer, a list the
-- auction house's dock holds), which is not said twice.
local function placeStateView(record, titled)
    local view, header = record.view, record.stateHeader
    if view == nil then return end
    record.stateTitled = (titled and header ~= nil) or nil
    -- Both of the view's anchors stay on the host, the band's height and an md gap
    -- down from its top, so the view's own height resolves as it always did and a
    -- centred block still centres in what is left of the well.
    local top = 0
    if record.stateTitled then
        call(header, "Show")
        local height = tonumber(call(header, "Layout"))
        if height == nil or height <= 1 then height = UI.SECTION_TITLE_ROW or 24 end
        top = height + themeSpace("md", 8)
    elseif header ~= nil then
        call(header, "Hide")
    end
    if (record.stateTop or 0) == top then return false end
    record.stateTop = top
    call(view, "ClearAllPoints")
    call(view, "SetPoint", "TOPLEFT", record.host, "TOPLEFT", 0, -top)
    call(view, "SetPoint", "BOTTOMRIGHT", record.host, "BOTTOMRIGHT", 0, 0)
    return true
end

-- The variant on screen, read off the VIEW rather than off a field of our own: a
-- `loading` view converts itself to `error` on its own deadline, and a second
-- record of what is showing would be wrong from that moment on.
local function shownVariant(record)
    if record == nil or record.view == nil then return nil end
    if call(record.view, "IsShown") ~= true then return nil end
    local ok, variant = pcall(record.view.Variant, record.view)
    if not ok then return nil end
    return variant
end

-- The Reload press greys for a fight with its reason, and only a press WE greyed is
-- handed back: StateView reuses one press for every action a view shows, so a grey
-- left on it would carry over to the next variant's press.
local function syncReloadPress(view, reload)
    view._shellReload = reload or nil
    local press = view.action
    if press == nil or type(press.SetReason) ~= "function" then return end
    if reload and inCombat() then
        press:SetReason("IN_COMBAT")
        view._shellGreyed = true
        if type(view.SetActionNote) == "function" then view:SetActionNote(TEXT.combatNote) end
    elseif view._shellGreyed then
        press:SetReason(nil)
        view._shellGreyed = nil
        if type(view.SetActionNote) == "function" then view:SetActionNote(nil) end
    end
end

local function showState(record, variant, model)
    local base = UI.StateModel(variant, record.id)
    if base == nil then return false end
    local view = stateView(record)
    if view == nil then return false end
    if type(model) == "table" then
        -- A CALLER'S OWN KEY BEATS THE SHARED RESOLVER. UI.StateView fills each row
        -- from a resolver first and a (key, fallback) pair second, so a caller who
        -- passed `becauseKey` and got the shared sentence anyway would have no way
        -- to say what actually happened in their section. Merging alone would leave
        -- exactly that, silently.
        if model.titleKey ~= nil and model.titleResolver == nil then
            base.titleResolver = nil
        end
        if model.becauseKey ~= nil and model.becauseResolver == nil then
            base.becauseResolver = nil
        end
        if model.nextKey ~= nil and model.nextResolver == nil then
            base.nextResolver = nil
        end
        for key, value in pairs(model) do base[key] = value end
    end
    if not view:Set(variant, base) then return false end
    -- The shell's own Reload press, or a section's that reloads too and says so with
    -- `reload = true` (a sync from the player's click, which a fight refuses): both
    -- grey for the fight on the shell's own combat edge (syncReloadPresses).
    local action = base.action
    syncReloadPress(view, action == RELOAD_ACTION
        or (type(action) == "table" and action.reload == true))
    if record.container then call(record.container, "Hide") end
    -- Under the section's name, re-laid in the room that leaves it when it moved.
    local nav = NAV_BY_ID[record.id]
    if placeStateView(record, nav == nil or base.titleResolver ~= nav.text) then
        call(view, "Layout")
    end
    call(view, "Show")
    return true
end

local function hideState(record)
    if record.view then call(record.view, "Hide") end
    if record.stateHeader then call(record.stateHeader, "Hide") end
end

local function activateSection(record)
    local entry = sectionEntries[record.id]
    if entry == nil or record.activated == entry then return false end
    record.activated = entry
    if type(entry.activate) ~= "function" then return false end
    -- Under pcall, like every other callback here: `activate` is written by another
    -- spec, and a raise in it must cost that section rather than the selection.
    return (pcall(entry.activate))
end

local function deactivateSection(record, entry)
    entry = entry or record.activated
    if entry == nil or record.activated ~= entry then return false end
    record.activated = nil
    if type(entry.deactivate) ~= "function" then return false end
    return (pcall(entry.deactivate))
end

-- An active section told its data changed while the player stays on it: its own
-- `refresh` where it registered one, else `activate` again. Never `deactivate`, which
-- is where a section drops the selection, scroll and pane the player is still using.
local function refreshSection(record)
    local entry = record.activated
    if entry == nil then return false end
    local edge = entry.refresh
    if type(edge) ~= "function" then edge = entry.activate end
    if type(edge) ~= "function" then return false end
    return (pcall(edge))
end

local function buildSection(win, record)
    local entry = sectionEntries[record.id]
    if entry == nil then return false end
    if record.built == entry then return true end
    if record.container then call(record.container, "Hide") end
    -- PINNED ONCE THE BUILD IS DONE, as UI.List orders its own frame: a size script the
    -- section installs while it builds is in place before the container has a size, so the
    -- first layout reaches it.
    local container = UI.Frame(record.host, {})
    if container == nil then return false end
    -- Marked built BEFORE the call, so a consumer that raises is not rebuilt on
    -- every selection for the rest of the session.
    record.container, record.built, record.pinned, record.failed = container, entry, nil, nil
    record.host.container = container
    local built = pcall(entry.build, container, win)
    call(container, "SetPoint", "TOPLEFT", record.host, "TOPLEFT", 0, 0)
    call(container, "SetPoint", "BOTTOMRIGHT", record.host, "BOTTOMRIGHT", 0, 0)
    if not built then
        record.failed = true
        showState(record, "error")
        return false
    end
    hideState(record)
    call(container, "Show")
    return true
end

-- What a section shows right now, decided in one place so the dock hand-off, the
-- unregistered gap, a consumer's own pinned state and its content cannot disagree.
local function paintSection(win, record)
    if dockHeld[record.id] then return showState(record, "empty") end
    if record.pinned and record.view ~= nil then
        if record.container then call(record.container, "Hide") end
        if record.stateTitled then call(record.stateHeader, "Show") end
        return (call(record.view, "Show")) and true or false
    end
    local entry = sectionEntries[record.id]
    if entry == nil then
        if record.container then call(record.container, "Hide") end
        return showState(record, "unsupported")
    end
    if record.built ~= entry then return buildSection(win, record) end
    if record.failed then return showState(record, "error") end
    hideState(record)
    if record.container then call(record.container, "Show") end
    return true
end

-- ── Nav badges ──────────────────────────────────────────────────────────────
--
-- Built on the first answer, not before (thirteen dashes would be noise). An `unsupported`
-- section badges NOTHING: a call for attention the player could not act on.

-- Whether the sidebar is showing its labels, read off the window (what is on screen).
local function sidebarExpanded(win)
    return type(win) ~= "table" or win._sidebarExpanded ~= false
end

-- Where a row's badge sits (spec 2026-09-22 section 2.7): at the row's right edge beside
-- the label, or, collapsed, its mark alone in the row's top-right corner on a disc of the
-- row's ground; the count shows only while expanded. One badge, the mark first then the
-- count ("! 2"). A counted badge stands on its pill, NAV_BADGE_SLOT wide for three digits
-- and the pill's padding, its edge that far in from the row's inset; every mark sits the
-- pill's lead in from that edge, so counted and uncounted marks form one column.
local NAV_BADGE_SLOT = 41
local NAV_INSET = 4

-- The label's right edge: before the badge's column while a badge is up beside it,
-- else the row's inset, so a long localized word is cut with the client's ellipsis and
-- never drawn under the mark. The left anchor is re-laid as it was.
local function boundNavLabel(row, beforeBadge)
    local text = row.text
    if type(text) ~= "table" or type(text.GetPoint) ~= "function" then return end
    local ok, point, relativeTo, relativePoint, x, y = pcall(text.GetPoint, text, 1)
    if not ok or point == nil then return end
    call(text, "ClearAllPoints")
    call(text, "SetPoint", point, relativeTo, relativePoint, x, y)
    if beforeBadge and row.badge ~= nil then
        call(text, "SetPoint", "RIGHT", row.badge, "LEFT", -NAV_INSET, 0)
    else
        call(text, "SetPoint", "RIGHT", row, "RIGHT", -NAV_INSET, 0)
    end
end

local function placeBadge(row)
    local badge = row.badge
    if badge == nil then return end
    local expanded = sidebarExpanded(row._window)
    local counted = expanded and row._badgeCount ~= nil
    if type(badge.SetCount) == "function" then
        badge:SetCount(counted and row._badgeCount or nil)
    end
    if type(badge.ShowMark) == "function" then badge:ShowMark(true) end
    -- On its pill the badge is as wide as the pill's padding needs, and the kit stands
    -- the mark that padding in; a badge with no pill stands the same distance further in.
    local pad = themeSpace("sm", 4)
    local lead = 0
    if counted and type(badge.PaddedWidth) == "function" then
        call(badge, "SetWidth", badge:PaddedWidth())
        if type(badge.MarkLead) == "function" then lead = badge:MarkLead() end
    end
    call(badge, "ClearAllPoints")
    if expanded then
        local x = -(NAV_INSET + NAV_BADGE_SLOT) + pad - lead
        -- Where that column would cut the row's word, the pill stands at the row's inset and the
        -- word takes the room its figure leaves; where that is too little still, the figure stands
        -- without its mark.
        local ends = themeRow("nav", 24) + UI.TextWidth(row.text, 0) + NAV_INSET - UI.WINDOW_NAV_ROW_WIDTH
        local own = counted and type(badge.PaddedWidth) == "function" and -(NAV_INSET + badge:PaddedWidth()) or x
        if own > x and ends > x then x = own end
        if counted and x == own and ends > x and type(badge.ShowMark) == "function" then
            badge:ShowMark(false)
            call(badge, "SetWidth", badge:PaddedWidth())
            badge:MarkLead()
            x = -(NAV_INSET + badge:PaddedWidth())
        end
        call(badge, "SetPoint", "LEFT", row, "RIGHT", x, 0)
    else
        -- The mark alone, as far from the centred icon as the rail allows.
        call(badge, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, 0)
    end
    if badge.knock ~= nil then badge.knock:SetShown(not expanded) end
    boundNavLabel(row, expanded)
    -- The badge's count region, published as the row's own handle (win:BadgeCount):
    -- hidden as well as emptied while it says nothing, so a reader of the region
    -- cannot mistake a collapsed row's count for one on screen.
    row.badgeCount = badge.count
    if badge.count ~= nil then call(badge.count, counted and "Show" or "Hide") end
end

local function ensureBadge(row)
    if row.badge ~= nil then return row.badge end
    row.badge = UI.Badge(row, { width = grid.BADGE_WIDTH })
    local badge, material = row.badge, UI.Material
    if badge ~= nil and type(material) == "table" and type(material.dot) == "function" then
        badge.knock = material.dot(badge, { token = "bg.chrome", size = grid.KNOCK_UNITS,
            layer = "BACKGROUND",
            point = { "CENTER", badge.glyph or badge, "CENTER", 0, 0 } })
        grid.navGround(row, row._window ~= nil and row._window._section == row._navId,
            row._navHovered)
    end
    placeBadge(row)
    return row.badge
end

local function refreshBadge(win, id)
    local row = (type(win.navRows) == "table") and win.navRows[id] or nil
    if row == nil then return nil end
    local entry = sectionEntries[id]
    local state, count
    if entry ~= nil and type(entry.badge) == "function"
        and shownVariant(sectionRecord(win, id, false)) ~= "unsupported" then
        local ok, answered, number = pcall(entry.badge)
        if ok and type(answered) == "string" then
            state, count = answered, tonumber(number)
        end
    end
    -- A count is a whole, finite number or it is not drawn.
    if count ~= nil and (count ~= count or count == math.huge or count == -math.huge) then
        count = nil
    end
    if count ~= nil then count = math.floor(count) end
    local was, wasCount = row._badgeState, row._badgeCount
    row._badgeState, row._badgeCount = state, (state ~= nil) and count or nil
    -- THE DASHBOARD'S TO DO CARD reads these same answers (UI.SectionBadgeState), but
    -- only when it paints, so a badge that moved under the open page (a profession
    -- window or the mailbox opening) left the card a step behind the sidebar. It is
    -- told on a real change only, and never about the two rows the card leaves out.
    if id ~= "dashboard" and id ~= "settings"
        and (was ~= row._badgeState or wasCount ~= row._badgeCount) then
        local notify = BBB.NotifyDashboardTodo
        if type(notify) == "function" then pcall(notify, BBB) end
    end
    if state == nil then
        if row.badge then call(row.badge, "Hide") end
        if row.badgeCount then call(row.badgeCount, "Hide") end
        boundNavLabel(row, false)
        return nil
    end
    local badge = ensureBadge(row)
    if badge == nil then return nil end
    badge:SetState(state, nil, nil)
    call(badge, "Show")
    -- The count's visibility is the sidebar's to decide, not the answer's alone.
    placeBadge(row)
    return state, count
end

-- WHAT A BADGE MEANS, in words, for the row's hover: the section's own sentence when
-- it registered one (`entry.badgeText`), else the status word the mark stands for and
-- the count, "Blocked: 2". A mark and a number mean something different on each row,
-- and the hover is where a player finds out which.
local BADGE_STATUS = { ok = "ready", warn = "blocked", danger = "attention", info = "waiting" }

local function badgeWords(row, id)
    local state = row._badgeState
    if state == nil then return nil end
    local entry = sectionEntries[id]
    if entry ~= nil and type(entry.badgeText) == "function" then
        local ok, text = pcall(entry.badgeText)
        if ok and type(text) == "string" and text ~= "" then return text, true end
    end
    local status = BADGE_STATUS[state]
    local word = status and type(UI.StatusWord) == "function" and UI.StatusWord(status) or nil
    if type(word) ~= "string" or word == "" then return nil end
    if row._badgeCount == nil then return word end
    return BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", word, row._badgeCount)
end

-- ── Applying a registration ─────────────────────────────────────────────────

local function applyRegistration(id)
    local win = window
    if win == nil then return false end
    local record = sectionRecord(win, id, false)
    if record == nil then
        -- No host yet: the section has never been opened, so the entry simply waits
        -- for the selection that builds one. Only the badge is live before then.
        refreshBadge(win, id)
        return false
    end
    if record.built ~= nil and record.built ~= sectionEntries[id] then
        deactivateSection(record, record.built)
    end
    record.pinned = nil
    paintSection(win, record)
    if win._section == id then activateSection(record) end
    refreshBadge(win, id)
    return true
end

-- The internal door. The public one below adds the kill switch and the validation;
-- the shell's own Settings section comes through here, so there is one registry and
-- one code path rather than a privileged builder beside a seam.
local function holdSection(id, entry)
    sectionEntries[id] = entry
    applyRegistration(id)
    return true
end

function UI.RegisterSection(id, entry)
    if not UI.ShellEnabled() then return nil end
    if type(id) ~= "string" then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function" then return false end
    if not SECTION_SET[id] then
        -- An optional row becomes a section here, in its NAV place among those held.
        local at = 1
        for i = 1, #NAV do
            local nav = NAV[i]
            if nav.id == id and nav.optional then
                table.insert(SECTIONS, at, id)
                SECTION_SET[id], NAV_BY_ID[id] = true, nav
                break
            end
            if nav.id ~= nil and SECTION_SET[nav.id] then at = at + 1 end
        end
        if not SECTION_SET[id] then return false end
    end
    if sectionEntries[id] == entry then
        -- The identical entry, registered twice by a file the client loaded twice.
        -- Held, and NOT rebuilt: a rebuild here would cost the player a second
        -- container for a section whose content did not change.
        return true
    end
    return holdSection(id, entry)
end

-- The dock's half. `tabKey`/`tabFallback` are required rather than optional: a
-- surface with no caption is a tab a player cannot read, and the dock cannot invent
-- one without minting a key in the wrong file.
function UI.RegisterDockSurface(id, entry)
    if not UI.ShellEnabled() then return nil end
    if type(id) ~= "string" or not AH_SECTION[id] then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function" then return false end
    if type(entry.tabKey) ~= "string" or type(entry.tabFallback) ~= "string" then
        return false
    end
    dockEntries[id] = entry
    return true
end

-- The dock tells the window it has taken a section's content. Answers what the
-- shell now believes: a section the auction house never holds always answers false.
function UI.SetSectionHeldByDock(id, held)
    if type(id) ~= "string" or not AH_SECTION[id] then return false end
    local flag = held and true or false
    dockHeld[id] = flag or nil
    local win = window
    if win ~= nil then
        local record = sectionRecord(win, id, false)
        if record ~= nil then
            record.pinned = nil
            paintSection(win, record)
            refreshBadge(win, id)
        end
    end
    return flag
end

-- Section `id` where it is shown: where the auction house's dock holds it, the hand-off's
-- own press (the dock on its tab, the window put away), so a press elsewhere never lands on
-- the hand-off page; else selected in the window. Answers whether it went.
function UI.ShowSection(id)
    local press = type(id) == "string" and dockHeld[id] and HELD_PRESS[heldMount()] or nil
    if press ~= nil then
        local ok, went = pcall(press.go, id)
        return ok and went == true
    end
    if window == nil or type(window.Select) ~= "function" then return false end
    local ok, selected = pcall(window.Select, window, id, true)
    return ok and selected == id
end

-- What a section's nav badge says, READ-ONLY: `state, count` as the sidebar draws them, or
-- nil, and third how many a press can work now (an ok badge's own count, and what a warn
-- badge's entry says beside the blocked ones). The Dashboard's to-do card reads every section
-- here, and refreshBadge tells the open card when a badge moves. It builds no badge and needs
-- no open window; a section the shell pins `unsupported`, or one the player hid, answers
-- nothing.
function UI.SectionBadgeState(id)
    if type(id) ~= "string" or not SECTION_SET[id] or UI.SectionHidden(id) then return nil end
    local entry = sectionEntries[id]
    if entry == nil or type(entry.badge) ~= "function" then return nil end
    if window ~= nil and shownVariant(sectionRecord(window, id, false)) == "unsupported" then
        return nil
    end
    local ok, state, count, ready = pcall(entry.badge)
    if not ok or type(state) ~= "string" then return nil end
    return state, tonumber(count), tonumber(state == "ok" and count or ready)
end

-- Whether the window is on the player's screen (shown, and its parent too). A sidebar no
-- one can see is not re-read on a section's word: the window's OnShow re-reads every row,
-- and the Dashboard's to-do card and /bbb dashboard ask the sections themselves.
local function windowOnScreen()
    if window == nil then return false end
    local ok, shown = false, nil
    if type(window.IsVisible) == "function" then ok, shown = pcall(window.IsVisible, window) end
    if not ok and type(window.IsShown) == "function" then
        ok, shown = pcall(window.IsShown, window)
    end
    if not ok then return true end
    return shown and true or false
end

-- A section's own count or state changed without a selection changing. No timer
-- polls for this: the section that knows says so.
function UI.RefreshSectionBadge(id)
    if not windowOnScreen() then return nil end
    return refreshBadge(window, id)
end

-- Every section's badge, for a change that moves several at once: the task list expiring
-- feeds the Tasks count and each family section's own.
function UI.RefreshSectionBadges()
    if not windowOnScreen() then return false end
    return window:RefreshBadges()
end

-- ── The chrome ──────────────────────────────────────────────────────────────

local function buildTitleBar(win)
    local pad = themeSpace("md", 8)
    local inset = grid.CHROME_INSET
    win.titleBar = UI.Frame(win, {
        height = UI.WINDOW_TITLE_BAR_HEIGHT,
        bg = grid.material("chrome") == nil and "bg.chrome" or nil,
        point = {
            { "TOPLEFT", win, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", win, "TOPRIGHT", 0, 0 },
        },
    })
    if not win.titleBar then return end
    win.titleBar.surface = grid.surface(win.titleBar, "chrome")
    -- The sidebar's own toggle in the title bar (no sidebar height): a chrome press with a
    -- palette-drawn mark, its hover naming what a press does now.
    win.sidebarToggle = grid.press(win.titleBar, {
        point = { "LEFT", win.titleBar, "LEFT", inset, 0 },
        onClick = function()
            grid.sound("press")
            win:SetSidebarExpanded(not sidebarExpanded(win))
        end,
    })
    local toggle = win.sidebarToggle
    if toggle then
        -- Three 2-px hairlines; grid.chrome sets their length and a whole-pixel pitch.
        toggle.bars = {}
        for i = 1, 3 do
            toggle.bars[i] = grid.rule(toggle, { layer = "ARTWORK", token = "text.mid",
                pixels = 2, axis = "h", points = { { "CENTER", toggle, "CENTER", 0, 0 } } })
        end
        toggle.marks = toggle.bars
        if type(UI.AttachTooltip) == "function" then
            UI.AttachTooltip(toggle, { captionFn = function()
                if sidebarExpanded(win) then
                    return label("UI_SIDEBAR_COLLAPSE", "Collapse the sidebar")
                end
                return label("UI_SIDEBAR_EXPAND", "Expand the sidebar")
            end })
        end
    end
    -- The window names itself quietly; each section's own title is the loud one.
    win.title = UI.Label(win.titleBar, {
        font = "windowTitle", color = "text.mid",
        point = toggle and { "LEFT", toggle, "RIGHT", themeSpace("sm", 4), 0 }
            or { "LEFT", win.titleBar, "LEFT", pad, 0 },
    })
    if win.title then win.title:SetResolver(TEXT.title) end
    -- No sound of its own: the window's hide plays the close.
    local function close() BBB:HideUIWindow() end
    local point = { "RIGHT", win.titleBar, "RIGHT", -inset, 0 }
    local t = theme()
    local drawn = t and type(t.glyph) == "function" and select(2, pcall(t.glyph, "close"))
    if type(drawn) == "table" then
        win.close = grid.press(win.titleBar, { point = point, onClick = close, tinted = true })
        local press = win.close
        press.glyph = press and grid.glyph(press, "close") or nil
        if press ~= nil and press.glyph ~= nil then
            press.marks[1] = press.glyph
            if type(UI.AttachTooltip) == "function" then
                UI.AttachTooltip(press, { captionFn = TEXT.close })
            end
        elseif press ~= nil then
            call(press, "Hide")
            win.close = nil
        end
    end
    -- Where no glyph can be drawn the press carries the word itself, fitted to it (`fit`
    -- sizes nothing until there is a word), so a translated "Close" is not cut.
    if win.close == nil then
        win.close = UI.Button(win.titleBar, {
            kind = "flat", border = false, fit = true, minWidth = grid.CHROME_PRESS,
            width = grid.CHROME_PRESS, height = grid.CHROME_PRESS,
            point = point, onClick = close, sound = false,
        })
        if win.close then win.close:SetCaption("CLOSE") end
    end
    win.titleBar.rule = grid.rule(win.titleBar, { layer = "OVERLAY", token = grid.RULE,
        points = { { "BOTTOMLEFT" }, { "BOTTOMRIGHT" } } })
end

-- The character the window reads, "Name · Realm": a Forever name kept whole
-- (BBB:GetPlayerName), the realm only from BBB:GetDisplayRealmName (nil rather than a
-- normalized spelling or "UnknownRealm"); with no realm the name stands alone. nil when the
-- client will not say who is playing.
local function characterLine()
    local nameFn = BBB.GetPlayerName
    if type(nameFn) ~= "function" then return nil end
    local ok, name = pcall(nameFn, BBB)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    local realmFn = BBB.GetDisplayRealmName
    local realm = nil
    if type(realmFn) == "function" then
        local okRealm, value = pcall(realmFn, BBB)
        if okRealm and type(value) == "string" and value ~= "" then realm = value end
    end
    if realm == nil then return name end
    return BBB.FormatLabel("UI_WINDOW_CHARACTER", "%s · %s", name, realm)
end

-- The footer: whose data this is on the left, the build on the right. Never a price or an
-- item value (this file is off the price fence's allowlist).
local function paintStatusBar(win)
    if win.status then
        local line = characterLine()
        -- Off the client, so through the sanitized route; nothing at all when the
        -- client does not say, rather than a placeholder name.
        if line ~= nil then win.status:SetUntrusted(line) else win.status:Clear() end
        if win.fitReport ~= nil then win.fitReport() end
    end
    if win.version then win.version:Refresh() end
    grid.news.mark(win)
end

local function buildStatusBar(win)
    local pad = themeSpace("md", 8)
    win.statusBar = UI.Frame(win, {
        height = UI.WINDOW_STATUS_BAR_HEIGHT,
        bg = grid.material("chrome") == nil and "bg.chrome" or nil,
        point = {
            { "BOTTOMLEFT", win, "BOTTOMLEFT", 0, 0 },
            { "BOTTOMRIGHT", win, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if not win.statusBar then return end
    win.statusBar.surface = grid.surface(win.statusBar, "chrome")
    win.statusBar.rule = grid.rule(win.statusBar, { layer = "OVERLAY", token = grid.RULE,
        points = { { "TOPLEFT" }, { "TOPRIGHT" } } })
    -- Short of the resize grip (UI.WINDOW_HIT_TARGET wide at the bar's right edge).
    win.version = UI.Label(win.statusBar, {
        font = "small", color = "text.low", justify = "RIGHT",
        point = { "RIGHT", win.statusBar, "RIGHT", -(UI.WINDOW_HIT_TARGET + pad), 0 },
    })
    if win.version then win.version:SetResolver(TEXT.version) end
    grid.news.press(win)
    -- An addon cannot open a browser, so the address opens ready to copy.
    local gap = themeSpace("sm", 4)
    local t = theme()
    local outward = t and type(t.glyph) == "function" and select(2, pcall(t.glyph, "external"))
    win.website = UI.Button(win.statusBar, {
        kind = "ghost", border = false, font = "small", fit = true,
        justify = "LEFT", captionLeft = pad,
        captionRight = type(outward) == "table" and grid.LINK_GLYPH_UNITS or nil,
        height = UI.WINDOW_HIT_TARGET,
        point = { "RIGHT", win.versionPress or win.version or win.statusBar, win.version and "LEFT" or "RIGHT",
                  win.versionPress and 0 or -gap, 0 },
        -- It sounds only when the address opens.
        sound = false,
        onClick = function()
            if UI.ShowWebsiteAddress() then grid.sound("press") end
        end,
    })
    local link = win.website
    if link then
        link:SetWords(TEXT.websiteHost)
        if type(outward) == "table" then
            link.glyph = grid.glyph(link, "external", grid.LINK_GLYPH_UNITS,
                { "RIGHT", "RIGHT", -pad, 0 })
            grid.ink(link.glyph, "text.low", true)
        end
        local wire = type(link.HookScript) == "function" and "HookScript" or "SetScript"
        call(link, wire, "OnEnter", function(self)
            self._over = true
            grid.ink(self.glyph, "text.hi", true)
            if self.caption then paintWord(self.caption, "text.hi") end
        end)
        call(link, wire, "OnLeave", function(self)
            self._over = nil
            grid.ink(self.glyph, "text.low", true)
            if self.caption then paintWord(self.caption, "text.mid") end
        end)
    end
    -- Where to report a problem, on Retail and WoW Forever: a glyph left of the link that
    -- opens the Help tab's feedback address, so nothing the bar already drew moves.
    if BBB.FIRST_OPEN == true and type(BBB.FEEDBACK_URL) == "string"
        and type(outward) == "table" then
        local press = grid.press(win.statusBar, {
            point = { "RIGHT", link or win.version or win.statusBar,
                (link or win.version) and "LEFT" or "RIGHT", -gap, 0 },
            onClick = function()
                if UI.ShowWebsiteAddress(BBB.FEEDBACK_URL) then grid.sound("press") end
            end,
            tinted = true,
        })
        if press ~= nil then
            call(press, "SetSize", UI.WINDOW_HIT_TARGET, UI.WINDOW_HIT_TARGET)
            press.glyph = grid.glyph(press, "info", grid.LINK_GLYPH_UNITS)
            if press.glyph ~= nil then
                press.marks[1] = press.glyph
                if type(UI.AttachTooltip) == "function" then
                    UI.AttachTooltip(press, { captionFn = TEXT.report })
                end
                win.report = press
            else
                call(press, "Hide")
            end
        end
    end
    -- BOUNDED ON BOTH EDGES: the name is the client's, of any length, so it is cut
    -- short of the link (or the version) rather than drawn under it.
    local bound = win.website or win.version
    win.status = UI.Label(win.statusBar, {
        font = "small", color = "text.mid",
        point = { { "LEFT", win.statusBar, "LEFT", pad, 0 },
                  { "RIGHT", bound or win.statusBar, bound and "LEFT" or "RIGHT",
                    -(win.website and gap or themeSpace("lg", 12)), 0 } },
    })
    if win.status then call(win.status, "SetWordWrap", false) end
    -- The name keeps its whole room: the glyph stands at the room's end and shows only while
    -- the name stops short of it, read again when the name, the bar's width or the scale moves.
    if win.report ~= nil and win.status ~= nil then
        local report, status = win.report, win.status
        win.fitReport = function()
            local room = BBB.PlainValue(call(status, "GetWidth"))
            local spare = type(room) == "number" and room - UI.TextWidth(status, 0) or nil
            call(report, "SetShown", spare ~= nil and spare >= UI.WINDOW_HIT_TARGET + gap)
        end
        call(win.statusBar, type(win.statusBar.HookScript) == "function" and "HookScript"
            or "SetScript", "OnSizeChanged", win.fitReport)
        win.statusBar.OnThemeChanged = win.fitReport
        if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(win.statusBar) end
    end
    paintStatusBar(win)
end

-- ── The website's address (the footer's link and `/bbb website`) ───────────
--
-- An addon cannot open a browser, so the address opens selected in an edit box to copy.
-- Parented to UIParent (`/bbb website` works with the window closed), built on first open
-- and kept, its state in ONE table (the chunk is near Lua 5.1's 200-local limit).
UI.WEBSITE_FRAME_NAME = "BootyBayBrokerWebsite"

local website = { frame = nil, escape = nil }

-- Focus and the whole address selected, so Ctrl+C copies it as it stands.
function website.select()
    local box = website.frame and website.frame.box
    if box == nil then return false end
    call(box, "SetFocus")
    call(box, "HighlightText")
    return true
end

-- Escape's list names the popup once per session, the way registerEscape names the
-- window. An absent list leaves the Close press and the box's own Escape.
function website.registerEscape()
    if website.escape ~= nil then return website.escape end
    local list = _G.UISpecialFrames
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        if list[i] == UI.WEBSITE_FRAME_NAME then
            website.escape = "already"
            return website.escape
        end
    end
    if not pcall(table.insert, list, UI.WEBSITE_FRAME_NAME) then return nil end
    website.escape = "inserted"
    return website.escape
end

function website.build()
    if not widgets() or type(UI.EditBox) ~= "function" then return nil end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local pad = themeSpace("lg", 12)
    local flat = grid.material("overlay") == nil
    local frame = UI.Frame(_G.UIParent, {
        name = UI.WEBSITE_FRAME_NAME, width = 380, height = 130,
        bg = flat and "bg.window" or nil, border = flat and "line.hard" or nil,
        strata = "DIALOG",
        point = { "CENTER", _G.UIParent, "CENTER", 0, 0 },
    })
    if not frame then return nil end
    frame.surface = grid.surface(frame, "overlay")
    call(frame, "Hide")
    call(frame, "EnableMouse", true)
    call(frame, "SetClampedToScreen", true)
    call(frame, "SetToplevel", true)
    frame.title = UI.Label(frame, {
        font = "head", color = "text.head",
        point = { { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
                  { "TOPRIGHT", frame, "TOPRIGHT", -pad, -pad } },
    })
    if frame.title then
        call(frame.title, "SetWordWrap", false)
        frame.title:SetResolver(TEXT.websiteTitle)
    end
    local gap = themeSpace("md", 8)
    local above = frame.title or frame
    local top = frame.title and -gap or -pad
    frame.box = UI.EditBox(frame, {
        point = { { "TOPLEFT", above, frame.title and "BOTTOMLEFT" or "TOPLEFT",
                    frame.title and 0 or pad, top },
                  { "TOPRIGHT", above, frame.title and "BOTTOMRIGHT" or "TOPRIGHT",
                    frame.title and 0 or -pad, top } },
        -- Any edit puts the address back, so a stray key cannot change what is copied.
        onChange = function(text)
            local address = website.address or BBB.WEBSITE_URL
            if text == address then return end
            local box = website.frame and website.frame.box
            if box == nil then return end
            box:SetContents(address)
            website.select()
        end,
    })
    if frame.box then
        -- Escape in the focused box closes the popup in one press; the edit box's own
        -- handler only drops the focus.
        call(frame.box, "SetScript", "OnEscapePressed", function(self)
            call(self, "ClearFocus")
            call(frame, "Hide")
        end)
    end
    frame.hint = UI.Label(frame, {
        font = "small", color = "text.mid", wrap = true, maxLines = 2,
        point = { { "TOPLEFT", frame.box or frame, frame.box and "BOTTOMLEFT" or "TOPLEFT",
                    frame.box and 0 or pad, -gap },
                  { "TOPRIGHT", frame.box or frame, frame.box and "BOTTOMRIGHT" or "TOPRIGHT",
                    frame.box and 0 or -pad, -gap } },
    })
    if frame.hint then frame.hint:SetResolver(TEXT.websiteHint) end
    -- A dialog's one press, on its plate at the window's press height.
    frame.close = UI.Button(frame, {
        kind = "secondary", caption = "CLOSE", fit = true, minWidth = 60,
        height = grid.controlHeight(),
        point = { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function() call(frame, "Hide") end,
    })
    return frame
end

-- Opens the popup with `address` (the website's own when none is given) in its box,
-- focused and selected. Truthy only when the popup is on screen.
function UI.ShowWebsiteAddress(address)
    if not UI.ShellEnabled() then return false end
    if website.frame == nil then website.frame = website.build() end
    local frame = website.frame
    if frame == nil then return false end
    website.address = type(address) == "string" and address or BBB.WEBSITE_URL
    website.registerEscape()
    if frame.title then frame.title:Refresh() end
    if frame.hint then frame.hint:Refresh() end
    local shown = (call(frame, "Show")) and true or false
    if not shown then return false end
    call(frame, "Raise")
    if frame.box then frame.box:SetContents(website.address) end
    website.select()
    return true
end

-- ── The sidebar's two widths (spec 2026-09-22 section 2.7) ──────────────────
--
-- ONE FUNCTION PLACES BOTH STATES, the build included: the rows, the group headers and
-- the badges move with the width in both directions, so nothing of the sidebar draws over
-- a widened content well, and a /reload restores the stored state.

-- A line of our own on the shared tooltip, by role, through the kit's one writer
-- (UI.TooltipLine: the client's white title, gold line, warn reason); plain where a build
-- has no kit.
function grid.tipLine(tip, role, text)
    if type(UI.TooltipLine) == "function" then return UI.TooltipLine(tip, role, text) end
    return (pcall(tip.AddLine, tip, text, nil, nil, nil, role ~= "title"))
end

-- The row's hover, in both sidebar states: the section's word, under a badge what the
-- badge means ("Blocked: 2"), then what the section is for (NAV_HINT). The live state
-- leads the standing sentence; a warning mark's meaning is drawn in the warn register,
-- and a warning the section says in its own sentence stands alone, so the standing
-- sentence never reads as its tail. Drawn and dismissed OURS-ONLY.
local function navHoverEnter(row)
    row._navHovered = true
    local win = row._window
    paintNavRow(row, type(win) == "table" and win.navRows ~= nil
        and win.navRows[win._section] == row)
    local meaning, own = badgeWords(row, row._navId)
    local warning = meaning ~= nil and (row._badgeState == "warn" or row._badgeState == "danger")
    local hint = not (warning and own) and NAV_HINT[row._navId] or nil
    local okHint, hintText = false, nil
    if hint ~= nil then okHint, hintText = pcall(hint) end
    if not okHint or type(hintText) ~= "string" or hintText == "" then hintText = nil end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    local resolver = row._navText
    if type(resolver) ~= "function" then return end
    local ok, word = pcall(resolver)
    if not ok or type(word) ~= "string" or word == "" then return end
    pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
    if type(tip.ClearLines) == "function" then pcall(tip.ClearLines, tip) end
    grid.tipLine(tip, "title", word)
    if warning then
        grid.tipLine(tip, "reason", meaning)
    elseif meaning ~= nil then
        grid.tipLine(tip, "line", meaning)
    end
    if hintText ~= nil then grid.tipLine(tip, "line", hintText) end
    pcall(tip.Show, tip)
    row._navTipShown = true
end

local function navHoverLeave(row)
    if row._navHovered then
        row._navHovered = nil
        local win = row._window
        paintNavRow(row, type(win) == "table" and win.navRows ~= nil
            and win.navRows[win._section] == row)
    end
    if not row._navTipShown then return end
    row._navTipShown = nil
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, owner = pcall(tip.GetOwner, tip)
        -- An owner the client will not name is not ours to hide.
        if ok and owner ~= nil then
            owner = BBB.PlainValue(owner)
            if owner == nil or owner ~= row then return end
        end
    end
    pcall(tip.Hide, tip)
end

-- Forward-declared: the content well is anchored by a function the chrome builder
-- below defines, and the collapse re-anchors it through the same one.
local anchorContent

local function applySidebar(win, expanded)
    win._sidebarExpanded = expanded and true or false
    if win.sidebar then
        call(win.sidebar, "SetWidth", expanded and UI.WINDOW_SIDEBAR_WIDTH
            or UI.WINDOW_SIDEBAR_COLLAPSED_WIDTH)
    end
    local rowWidth = expanded and UI.WINDOW_NAV_ROW_WIDTH or UI.WINDOW_NAV_ROW_COLLAPSED_WIDTH
    if type(win.navRows) == "table" then
        for _, row in pairs(win.navRows) do
            call(row, "SetWidth", rowWidth)
            if row.text then call(row.text, expanded and "Show" or "Hide") end
            -- The icon leads its label while there is one, and is centred in the
            -- 36-unit row once there is not: left at +4 it sat six units off the
            -- row's middle with nothing beside it.
            if row.iconTexture then
                call(row.iconTexture, "ClearAllPoints")
                if expanded then
                    call(row.iconTexture, "SetPoint", "LEFT", row, "LEFT", 4, 0)
                else
                    call(row.iconTexture, "SetPoint", "CENTER", row, "CENTER", 0, 0)
                end
            end
            placeBadge(row)
            -- A tooltip the collapsed row put up does not outlive the collapse.
            if expanded then navHoverLeave(row) end
        end
    end
    -- The headers' slots stay: an empty 24-unit gap between groups is the grouping,
    -- read without the words.
    if type(win.navGroups) == "table" then
        for _, header in pairs(win.navGroups) do
            call(header, (expanded and not win._navHeadersAway and not header._navEmpty) and "Show"
                or "Hide")
        end
    end
    -- The well takes back what the sidebar gave up (124 units), in the same call.
    if anchorContent then anchorContent(win) end
    return win._sidebarExpanded
end

-- THE SIDEBAR'S FOOT: Settings sits at the sidebar's foot (its place in NAV, and so
-- UI.WINDOW_SECTIONS, does not move) where there is room, and in the flow where there is
-- not (at the minimum height a bottom anchor would land on the Ledger row). Decided from
-- the sidebar's height when it changes, latched. Where even the flow is taller than the
-- sidebar, the group headers' slots give way first, down to the small face's line, and
-- past it their words, so the last row stays inside it. Before either, the rows give up to
-- NAV_ROW_GIVE units each where that keeps the headers' words, else where it keeps the
-- groups NAV_GAP_LEAST apart.
local NAV_FOOT = { settings = true }
grid.NAV_GAP_LEAST, grid.NAV_ROW_GIVE = 4, 2

local function placeNavFoot(win, sidebarHeight)
    if type(win.navRows) ~= "table" or win._navFlowEnd == nil then return end
    local pad = themeSpace("sm", 4)
    local rowHeight = themeRow("nav", 24)
    local height = tonumber(sidebarHeight)
    if height == nil or height <= 0 then
        local winHeight = tonumber(call(win, "GetHeight")) or UI.WindowState().height
        height = winHeight - UI.WINDOW_TITLE_BAR_HEIGHT - UI.WINDOW_STATUS_BAR_HEIGHT
    end
    local flow = win._navFlow
    if type(flow) == "table" then
        local rows, groups = 0, 0
        for i = 1, #flow do
            if flow[i].group then groups = groups + 1 else rows = rows + 1 end
        end
        local slot, away = rowHeight, false
        local room = height - pad - rows * rowHeight
        local pitch = rowHeight
        if groups > 0 and rows > 0 and room < groups * math.ceil(rowHeight * 0.6) then
            local least = rowHeight - grid.NAV_ROW_GIVE
            for _, need in ipairs({ "words", "gap" }) do
                for p = rowHeight - 1, least, -1 do
                    local per = need == "words" and math.ceil(p * 0.6) or grid.NAV_GAP_LEAST
                    if height - pad - rows * p >= groups * per then
                        pitch = p
                        break
                    end
                end
                if pitch ~= rowHeight or room >= groups * grid.NAV_GAP_LEAST then break end
            end
            if pitch == rowHeight and room < groups * grid.NAV_GAP_LEAST then pitch = least end
            room = height - pad - rows * pitch
        end
        if win._navPitch ~= pitch then
            win._navPitch, win._navHeaderSlot = pitch, nil
            for i = 1, #flow do
                if not flow[i].group then call(flow[i].frame, "SetHeight", pitch) end
            end
        end
        rowHeight = pitch
        if groups > 0 and room < groups * rowHeight then
            slot = math.floor(room / groups)
            -- Under the small face's line the words give way and their slots stay as bare
            -- gaps, the grouping read without them as the collapsed sidebar reads it.
            if slot < math.ceil(rowHeight * 0.6) then slot, away = math.max(0, slot), true end
        end
        if win._navHeadersAway ~= away then
            win._navHeadersAway = away
            for _, header in pairs(win.navGroups or {}) do
                call(header, (sidebarExpanded(win) and not away and not header._navEmpty) and "Show"
                    or "Hide")
            end
        end
        if win._navHeaderSlot ~= slot then
            win._navHeaderSlot, win._navFootPlaced = slot, nil
            local offset = pad
            for i = 1, #flow do
                local entry = flow[i]
                if entry.group then
                    call(entry.frame, "ClearAllPoints")
                    call(entry.frame, "SetPoint", "BOTTOMLEFT", win.sidebar, "TOPLEFT",
                        entry.x, -(offset + slot - themeSpace("xs", 2)))
                    offset = offset + slot
                elseif not entry.foot then
                    call(entry.frame, "ClearAllPoints")
                    call(entry.frame, "SetPoint", "TOPLEFT", win.sidebar, "TOPLEFT", pad, -offset)
                    offset = offset + rowHeight
                end
            end
            win._navFlowEnd = offset
        end
    end
    local atFoot = height - pad - rowHeight >= win._navFlowEnd
    if win._navFootPlaced == atFoot then return end
    win._navFootPlaced = atFoot
    for id in pairs(NAV_FOOT) do
        local row = win.navRows[id]
        if row ~= nil then
            call(row, "ClearAllPoints")
            if atFoot then
                call(row, "SetPoint", "BOTTOMLEFT", win.sidebar, "BOTTOMLEFT", pad, pad)
            else
                call(row, "SetPoint", "TOPLEFT", win.sidebar, "TOPLEFT", pad,
                    -win._navFlowEnd)
            end
        end
    end
end

-- Whether section `id` has its row, by its entry's `navShown`: asked as the sidebar is built,
-- a false standing the row down until the next reload, and, where the entry is `navLive`, at
-- each opening of the window (grid.nav.settle), so no row comes or goes under the pointer.
function grid.navShown(id)
    local entry = sectionEntries[id]
    if type(entry) ~= "table" or type(entry.navShown) ~= "function" then return true end
    if entry.navLive and window ~= nil and window._open then return window._navEligible[id] == true end
    local ok, shown = pcall(entry.navShown)
    return not ok or shown ~= false
end

-- ── Hidden sections (Retail and WoW Forever) ─────────────────────────────────
--
-- The sections the player took off the sidebar and the one the window opens on, the
-- profile's (`db.profile.sections`, `{ hidden = { id, .. }, open = id }`, written whole and
-- nil once neither is set). Settings is never hidden and one other section always stays: a
-- stored list that would leave none hides nothing. A hidden section has no row, is never
-- built or selected and answers no badge; what it does outside the window is its own.
grid.nav = { LAST = "last", IDS = {} }
for i = 1, #NAV do
    local id = NAV[i].id
    if id ~= nil and id ~= "settings" then grid.nav.IDS[id] = true end
end

function grid.nav.store()
    local db = BBB.db
    if BBB.FIRST_OPEN ~= true or type(db) ~= "table" then return nil end
    local ok, raw = pcall(function() return db.profile.sections end)
    if ok and type(raw) == "table" then return raw end
    return nil
end

-- A section the player may take off the sidebar: one this window has, Settings aside.
function grid.nav.keepable(id)
    return type(id) == "string" and id ~= "settings" and SECTION_SET[id] == true
end

-- The stored ids that name a section of NAV, as a set, registered here or not.
function grid.nav.stored(raw)
    local set, list = {}, raw and raw.hidden
    if type(list) ~= "table" then return set end
    for i = 1, #NAV do
        local id = list[i]
        if type(id) == "string" and grid.nav.IDS[id] then set[id] = true end
    end
    return set
end

-- Whether `set` leaves the sidebar a section besides Settings.
function grid.nav.leaves(set)
    for i = 1, #SECTIONS do
        local id = SECTIONS[i]
        if grid.nav.keepable(id) and not set[id] and grid.navShown(id) then return true end
    end
    return false
end

-- The sections hidden now, as a set.
function grid.nav.hidden()
    local set = grid.nav.stored(grid.nav.store())
    if next(set) == nil or not grid.nav.leaves(set) then return {} end
    return set
end

function UI.SectionHidden(id)
    return type(id) == "string" and grid.nav.hidden()[id] == true
end

--- Whether a press may bring section `id` up: one the window registers, the player did not
--- hide and, where its row comes and goes, that has its row.
function UI.SectionReachable(id)
    local entry = UI.Section(id)
    return entry ~= nil and not UI.SectionHidden(id) and (not entry.navLive or grid.navShown(id))
end

--- A press whose one job is to open section `id`, where its section is the one way to do what
--- it does: greyed while the player hides the section, its hover the one clause that says so.
--- Answers whether it is offered.
function UI.SectionPress(press, id)
    if type(press) ~= "table" or type(press.SetReason) ~= "function" then return false end
    if not UI.SectionHidden(id) then
        press:SetReason(nil)
        return true
    end
    press:SetReason("CMD_SECTION_HIDDEN", function()
        return BBB.FormatLabel("CMD_SECTION_HIDDEN",
            "%s is hidden; show it again in Settings, Sections.", UI.SectionLabel(id) or id)
    end)
    return false
end

--- Something section `id` waited on is here: its row, which its entry's `navShown` kept off the
--- built sidebar, stands at once where that says yes now. Never takes a row away.
function UI.SectionRowArrived(id)
    local win, entry = window, sectionEntries[id]
    if win == nil or type(win._navEligible) ~= "table" or win._navEligible[id] or type(entry) ~= "table"
        or type(entry.navShown) ~= "function" then
        return false
    end
    local ok, shown = pcall(entry.navShown)
    if not ok or shown == false then return false end
    win._navEligible[id] = true
    grid.nav.apply()
    return true
end

-- The first section after `id` in the sidebar's order, round from the start, that the
-- sidebar shows, Settings aside; nil where none does.
function grid.nav.after(id, set)
    set = set or grid.nav.hidden()
    local n, start = #SECTIONS, 0
    for i = 1, n do
        if SECTIONS[i] == id then start = i end
    end
    for step = 1, n do
        local other = SECTIONS[(start + step - 1) % n + 1]
        if grid.nav.keepable(other) and not set[other] and grid.navShown(other) then
            return other
        end
    end
    return nil
end

-- The section the window's own open lands on: the player's choice, the next shown one
-- where that is hidden, or nil for where the player left it.
function grid.nav.opening()
    local raw = grid.nav.store()
    local open = raw and raw.open
    if not grid.nav.keepable(open) then return nil end
    local set = grid.nav.hidden()
    if set[open] or not grid.navShown(open) then return grid.nav.after(open, set) end
    return open
end

-- What the window may open on, in the sidebar's order after where the player left it;
-- each word a resolver, or resolved for the registry.
function grid.nav.choices(resolved)
    local function word(resolver) return resolved and resolver() or resolver end
    local out = { { id = grid.nav.LAST, text = word(TEXT.navOpenLast) } }
    local set = grid.nav.hidden()
    for i = 1, #SECTIONS do
        local id = SECTIONS[i]
        if grid.nav.keepable(id) and not set[id] and grid.navShown(id) then
            out[#out + 1] = { id = id, text = word(NAV_BY_ID[id].text) }
        end
    end
    return out
end

function grid.nav.save(set, open)
    local db = BBB.db
    if type(db) ~= "table" then return false end
    local list = {}
    for i = 1, #NAV do
        local id = NAV[i].id
        if id ~= nil and set[id] then list[#list + 1] = id end
    end
    local value = nil
    if #list > 0 or open ~= nil then value = { hidden = list[1] and list or nil, open = open } end
    return (pcall(function() db.profile.sections = value end))
end

-- One section off the sidebar or back on it, the window following at once. True, or
-- false and why; the section the window opens on, hidden, gives way to the next.
function grid.nav.setShown(id, shown)
    if not grid.nav.keepable(id) then return false end
    local raw = grid.nav.store()
    -- From what the sidebar shows: a stored list that leaves nothing hides nothing, and the
    -- next switch writes over it.
    local set = grid.nav.hidden()
    set[id] = (not shown) or nil
    if not shown and not grid.nav.leaves(set) then return false, TEXT.navKeep() end
    local open = raw and raw.open
    if type(open) ~= "string" or not grid.nav.IDS[open] then open = nil end
    if not shown and open == id then open = grid.nav.after(id, set) end
    if not grid.nav.save(set, open) then return false end
    grid.nav.apply()
    return true
end

function grid.nav.setOpen(id)
    local set = grid.nav.hidden()
    local open = id ~= grid.nav.LAST and id or nil
    if open ~= nil and (not grid.nav.keepable(open) or set[open]) then return false end
    return grid.nav.save(set, open)
end

-- The built window follows the store: its rows, and an open section that went off the
-- sidebar gives way to the next.
function grid.nav.apply()
    local win = window
    if win == nil or win.sidebar == nil or win._navEligible == nil then return end
    grid.navFlow(win)
    applySidebar(win, sidebarExpanded(win))
    if UI.SectionHidden(win._section) then win:Select(win._section) end
    paintNav(win)
    win:RefreshBadges()
end

-- The menu of what the sidebar holds: a tick a section, Settings aside, the switches of
-- Settings' Sections tab. The last one ticked stays so.
function grid.nav.menu(win)
    if BBB.FIRST_OPEN ~= true or type(UI.Menu) ~= "function" then return false end
    win._navMenu = win._navMenu or UI.Menu(win.sidebar, {})
    local function entries()
        local list = { { kind = "title", text = TEXT.navShown } }
        for i = 1, #SECTIONS do
            local id = SECTIONS[i]
            if grid.nav.keepable(id) and win._navEligible[id] then
                local without = grid.nav.hidden()
                local last = not without[id]
                without[id] = true
                last = last and not grid.nav.leaves(without)
                list[#list + 1] = { kind = "check", text = NAV_BY_ID[id].text, disabled = last,
                    hint = last and TEXT.navKeep or nil,
                    checked = function() return not UI.SectionHidden(id) end,
                    onToggle = function(on)
                        grid.prefs.ask("SetPreference", "nav." .. id, on)
                        win._navMenu:Rebind(entries())
                    end }
            end
        end
        return list
    end
    return win._navMenu ~= nil and win._navMenu:Open(entries()) == true
end

-- As the window opens: the rows that come and go (`navLive`) as they stand now, and the open
-- section giving way to the first that has a row where its own went.
function grid.nav.settle(win)
    local moved = false
    for i = 1, #SECTIONS do
        local id = SECTIONS[i]
        local entry = sectionEntries[id]
        if type(entry) == "table" and entry.navLive then
            local shown = grid.navShown(id)
            moved = moved or shown ~= (win._navEligible[id] == true)
            win._navEligible[id] = shown or nil
            if not shown and win._section == id then
                win:Select(UI.SectionHidden(DEFAULT_SECTION) and grid.nav.after(DEFAULT_SECTION)
                    or DEFAULT_SECTION)
            end
        end
    end
    if moved then grid.nav.apply() end
end

-- One section's row, unplaced (the flow places it). Not a kit press, whose own hover
-- ground would draw a second shape.
function grid.navRow(win, entry)
    local pad = themeSpace("sm", 4)
    local rowHeight = themeRow("nav", 24)
    local row = UI.Frame(win.sidebar, {
        kind = "Button", height = rowHeight, width = UI.WINDOW_NAV_ROW_WIDTH,
        point = { "TOPLEFT", win.sidebar, "TOPLEFT", pad, -pad },
    })
    if not row then return nil end
    row._window, row._navText, row._navId = win, entry.text, entry.id
    call(row, "EnableMouse", true)
    -- A right-click opens the menu of what the sidebar holds, on Retail and WoW Forever.
    if BBB.FIRST_OPEN == true then
        call(row, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    else
        call(row, "RegisterForClicks", "LeftButtonUp")
    end
    call(row, "SetScript", "OnClick", function(_, button)
        if button == "RightButton" then return grid.nav.menu(win) end
        if win._section ~= entry.id then grid.sound("tab") end
        win:Select(entry.id, true)
    end)
    local hook = type(row.HookScript) == "function" and "HookScript" or "SetScript"
    call(row, hook, "OnEnter", navHoverEnter)
    call(row, hook, "OnLeave", navHoverLeave)
    -- On the row itself, not a child frame (see cueTexture), in one layer.
    row.fill = grid.navPlate(row)
    local material = UI.Material
    if type(material) == "table" and type(material.wash) == "function" then
        row.wash = material.wash(row, { token = "wash.select", fade = true,
            layer = "BACKGROUND", sublevel = 0, shown = false })
    end
    row.accent = grid.rule(row, { layer = "BACKGROUND", sublevel = 1,
        token = "select.mark", pixels = 3, axis = "w",
        points = { { "TOPLEFT" }, { "BOTTOMLEFT" } } })
    if row.accent then call(row.accent, "Hide") end
    -- text.mid at rest; the selected row's word is text.hi (paintNavRow).
    row.text = UI.Label(row, {
        font = "body", color = "text.mid",
        point = { { "LEFT", row, "LEFT", rowHeight, 0 },
            { "RIGHT", row, "RIGHT", -NAV_INSET, 0 } },
    })
    if row.text then row.text:SetResolver(entry.text) end
    -- The section's mark (UI.SectionMark). A row whose mark draws on neither arm loses
    -- the picture and keeps the row: the label is what carries the meaning, so nothing
    -- here depends on the texture landing.
    local mark, drawn = UI.SectionMark(row, entry.id, { size = rowHeight - 8,
        point = { "LEFT", row, "LEFT", 4, 0 } })
    if drawn then row.iconTexture = mark end
    -- NO BADGE IS BUILT HERE. A row's badge is a count or a state its SECTION owns, and a
    -- badge built now would render the muted glyph on all thirteen rows for the whole
    -- time no section has anything to say — thirteen frames and a row of dashes, both of
    -- them noise.
    return row
end

-- The sidebar's flow in NAV order: a hidden section's row is put by and off the screen,
-- a shown one built where it has none, and a group header goes while none of its rows
-- shows. Everything is then placed again (placeNavFoot).
function grid.navFlow(win)
    local hidden = grid.nav.hidden()
    local flow, header = {}, nil
    for i = 1, #NAV do
        local entry = NAV[i]
        local id = entry.id
        if entry.group then
            header = win.navGroups[entry.group]
            if header ~= nil then header._navEmpty = true end
        elseif win._navEligible[id] or win.navRows[id] ~= nil then
            local row = win.navRows[id] or win._navSpare[id]
            if hidden[id] or not win._navEligible[id] then
                if row ~= nil then
                    navHoverLeave(row)
                    call(row, "Hide")
                    win.navRows[id], win._navSpare[id] = nil, row
                end
            else
                row = row or grid.navRow(win, entry)
                if row ~= nil then
                    win.navRows[id], win._navSpare[id] = row, nil
                    call(row, "Show")
                    if header ~= nil and header._navEmpty and not NAV_FOOT[id] then
                        header._navEmpty = nil
                        flow[#flow + 1] = { frame = header, group = true, x = header._navX }
                    end
                    flow[#flow + 1] = { frame = row, foot = NAV_FOOT[id] }
                end
            end
        end
    end
    win._navFlow = flow
    for _, frame in pairs(win.navGroups) do
        call(frame, (sidebarExpanded(win) and not win._navHeadersAway and not frame._navEmpty)
            and "Show" or "Hide")
    end
    -- A row built just now stands at the theme's height: the pitch is set on every row again.
    win._navFlowEnd, win._navHeaderSlot, win._navFootPlaced, win._navPitch = 0, nil, nil, nil
    placeNavFoot(win)
end

local function buildSidebar(win)
    local pad = themeSpace("sm", 4)
    win.sidebar = UI.Frame(win, {
        width = UI.WINDOW_SIDEBAR_WIDTH,
        bg = grid.material("chrome") == nil and "bg.chrome" or nil,
        point = {
            { "TOPLEFT", win, "TOPLEFT", 0, -UI.WINDOW_TITLE_BAR_HEIGHT },
            { "BOTTOMLEFT", win, "BOTTOMLEFT", 0, UI.WINDOW_STATUS_BAR_HEIGHT },
        },
    })
    if not win.sidebar then return end
    win.sidebar.surface = grid.surface(win.sidebar, "chrome")
    win.navRows, win.navGroups, win._navFlow = {}, {}, {}
    win._navEligible, win._navSpare = {}, {}
    local rowHeight = themeRow("nav", 24)
    -- Where a row's icon sits, and so where a group header's word starts: the header
    -- names the rows under it, and hung four units left of their icons it read as a
    -- separate column.
    local iconInset = 4
    for i = 1, #NAV do
        local entry = NAV[i]
        if entry.group then
            -- AT THE FOOT OF ITS SLOT, `xs` over the first row it names: a header is a
            -- caption for the rows below it, and anchored at the slot's top it sat
            -- flush under the row above and read as that row's caption (placeNavFoot).
            local header = UI.Label(win.sidebar, {
                font = "small", color = "text.low",
                point = { "BOTTOMLEFT", win.sidebar, "TOPLEFT", pad + iconInset,
                    -(pad + rowHeight - themeSpace("xs", 2)) },
            })
            if header then
                header:SetResolver(entry.text)
                header._navX = pad + iconInset
                win.navGroups[entry.group] = header
            end
        elseif SECTION_SET[entry.id] and grid.navShown(entry.id) then
            -- An optional row no file registered has no row at all.
            win._navEligible[entry.id] = true
        end
    end
    grid.navFlow(win)
    local hook = type(win.sidebar.HookScript) == "function" and "HookScript" or "SetScript"
    call(win.sidebar, hook, "OnSizeChanged", function(_, _, height)
        placeNavFoot(win, height)
    end)
    win.sidebar.rule = grid.rule(win.sidebar, { layer = "OVERLAY", token = grid.RULE,
        axis = "w", points = { { "TOPRIGHT" }, { "BOTTOMRIGHT" } } })
    -- The stored state, applied at build, so a /reload restores it.
    applySidebar(win, UI.WindowState().sidebar)
end

-- The content well, beside the sidebar where there is one, else against the window's left
-- edge. BOTH ANCHORS NAME THE WINDOW (the sidebar's width in the left offset), so the
-- well's size is one frame's edges and every section in it hears it through OnSizeChanged
-- from the first layout.
anchorContent = function(win)
    local content = win.content
    if content == nil then return end
    local left = UI.WINDOW_CONTENT_PADDING
    local top = UI.WINDOW_TITLE_BAR_HEIGHT + UI.WINDOW_CONTENT_PADDING
    if win.sidebar then
        left = left + (sidebarExpanded(win) and UI.WINDOW_SIDEBAR_WIDTH
            or UI.WINDOW_SIDEBAR_COLLAPSED_WIDTH)
    end
    call(content, "ClearAllPoints")
    call(content, "SetPoint", "TOPLEFT", win, "TOPLEFT", left, -top)
    call(content, "SetPoint", "BOTTOMRIGHT", win, "BOTTOMRIGHT",
        -UI.WINDOW_CONTENT_PADDING,
        UI.WINDOW_STATUS_BAR_HEIGHT + UI.WINDOW_CONTENT_PADDING)
end

local function buildContent(win)
    win.content = UI.Frame(win, {})
    anchorContent(win)
end

-- The grip's picture: the client's own size grabber, the art at the chat frame's
-- corner, in its three states. A caption-less ghost button drawn in four 1-px edges
-- read as an unticked check box beside the status bar; this is the corner a player
-- already knows means "drag to resize".
local GRIP_ART = {
    up = "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up",
    highlight = "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight",
    down = "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down",
}

-- One texture over the whole grip. REGIONS rather than the Button's own
-- Set*Texture setters, so the picture is the same frame tree on every client and in
-- the render harness: the HIGHLIGHT draw layer is the one the client shows only under
-- the mouse. A client that refuses a texture keeps the grip's drag and loses only
-- that picture.
local function gripTexture(grip, layer, path)
    if type(grip.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(grip.CreateTexture, grip, nil, layer)
    if not ok or type(texture) ~= "table" then return nil end
    call(texture, "SetTexture", path)
    call(texture, "SetAllPoints", grip)
    return texture
end

-- The resize grip: SetResizeBounds, else the retired SetMinResize, else neither, where the
-- window ships fixed size with the grip hidden.
local function buildGrip(win)
    local bounds = false
    if type(win.SetResizeBounds) == "function" then
        bounds = call(win, "SetResizeBounds", UI.WINDOW_MIN_WIDTH, UI.WINDOW_MIN_HEIGHT)
            and true or false
    elseif type(win.SetMinResize) == "function" then
        bounds = call(win, "SetMinResize", UI.WINDOW_MIN_WIDTH, UI.WINDOW_MIN_HEIGHT)
            and true or false
    end
    if not bounds then return end
    call(win, "SetResizable", true)
    -- AT THE HIT-TARGET FLOOR, and INSIDE the status bar rather than laid over it as
    -- the window's own child: a sibling control drawn across the bar is what the
    -- layout census reports, and the bar's 22 units hold the 20-unit grip with a
    -- unit to spare above and below.
    local size = UI.WINDOW_HIT_TARGET
    local host = win.statusBar or win
    -- A plain Button with no border and no fill: the art below is the whole picture.
    win.grip = UI.Frame(host, {
        kind = "Button", width = size, height = size,
        point = { "BOTTOMRIGHT", host, "BOTTOMRIGHT", -1, 1 },
    })
    if not win.grip then return end
    local grip = win.grip
    call(grip, "EnableMouse", true)
    grip.dots = grid.gripMark(grip)
    if grip.dots == nil then
        grip.art = gripTexture(grip, "ARTWORK", GRIP_ART.up)
        grip.hover = gripTexture(grip, "HIGHLIGHT", GRIP_ART.highlight)
    end
    local function pressed(down)
        grip._held = down or nil
        grid.gripTone(grip)
        if grip.art then call(grip.art, "SetTexture", down and GRIP_ART.down or GRIP_ART.up) end
    end
    call(grip, "SetScript", "OnEnter", function()
        grip._over = true
        grid.gripTone(grip)
    end)
    call(grip, "SetScript", "OnLeave", function()
        grip._over = nil
        grid.gripTone(grip)
    end)
    call(grip, "SetScript", "OnMouseDown", function() pressed(true) end)
    call(grip, "SetScript", "OnMouseUp", function() pressed(false) end)
    call(grip, "RegisterForDrag", "LeftButton")
    call(grip, "SetScript", "OnDragStart", function()
        pcall(win.StartSizing, win, "BOTTOMRIGHT")
    end)
    -- The client leaves a resize at whatever fraction the pointer stopped on: the stored
    -- size is re-applied on the grid, a slide off the house kept.
    call(grip, "SetScript", "OnDragStop", function()
        pressed(false)
        pcall(win.StopMovingOrSizing, win)
        win:PersistGeometry(true)
        win:ApplyGeometry(true)
    end)
end

-- ── The Settings section (spec 2026-09-22 section 3.12) ─────────────────────
--
-- Built lazily on first selection. The section header, a row of tabs, then ONE CARD
-- holding the page: headed groups in a scrolling UI.Stack, the shown tab's only, each
-- after the first under a rule. Every setting the registry declares (Preferences.lua) has
-- a control here, and the rows of its own groups are drawn from it (grid.prefs). A
-- DISPLAY SWITCH ONLY HIDES: a price surface asks its switch after the kill switch and
-- its sources, so no control here grants a price, and a switch is drawn only where its
-- surface can draw (BBB:PreferenceOffered). Labelled rows share one label column per tab
-- and every control one height, so the controls line up down the page; a one-of choice
-- is a UI.ChipGroup, a switch a check row. Every position is MEASURED.

-- The tabs in order, each with the registry page it holds (Help holds none) and its
-- groups in order; a group is `section[name]`. The panels beside the game's windows and the
-- vendor's minimum profit stand on the page Preferences.lua declares the panels on: Sections on
-- Retail and WoW Forever, where In game holds every tooltip switch, else In game.
grid.PANELS_PAGE = (function()
    local info = type(BBB.PreferenceInfo) == "function" and BBB:PreferenceInfo("panel.merchant") or nil
    return type(info) == "table" and info.page == "sections" and "sections" or "game"
end)()

grid.SETTINGS_TABS = {
    { id = "general", page = "general",
      groups = { "window", "display", "sound", "chat", "farming" } },
    { id = "game", page = "game",
      groups = grid.PANELS_PAGE == "game" and { "tooltip", "bags", "professions", "panels", "vendor" }
          or { "tooltip", "bags", "professions" } },
    { id = "auction", page = "auction",
      groups = { "scan", "share", "house", "sell", "auctioning", "highlight", "deals" } },
    { id = "locks", page = "locks", groups = { "locks" } },
    { id = "sections", page = "sections",
      groups = grid.PANELS_PAGE == "sections"
          and { "sections", "docktabs", "panels", "vendor", "alerts" }
          or { "sections", "docktabs", "alerts" } },
    { id = "help", groups = { "news", "help" } },
}

-- The words of the tabs that head a group or that a door from outside the page names.
grid.TAB_WORDS = {
    general = function() return label("UI_SETTINGS_TAB_GENERAL", "General") end,
    game = function() return label("UI_SETTINGS_TAB_GAME", "In game") end,
    auction = function() return label("UI_SETTINGS_TAB_AUCTION", "Auction house") end,
    locks = function() return label("UI_SETTINGS_ITEM_LOCK", "Locked items") end,
    sections = function() return label("UI_SETTINGS_TAB_SECTIONS", "Sections") end,
    help = function() return label("UI_SETTINGS_TAB_HELP", "Help") end,
}

-- The groups whose rows are drawn from the registry, each with its heading.
grid.PREF_GROUPS = {
    sound = function() return label("PREF_GROUP_SOUND", "Sound") end,
    chat = function() return label("PREF_GROUP_CHAT", "Chat") end,
    farming = function() return label("PREF_GROUP_FARMING", "Farming") end,
    tooltip = function() return label("PREF_GROUP_TOOLTIP", "Item tooltips") end,
    bags = function() return label("PREF_GROUP_BAGS", "Bags") end,
    professions = function() return label("PREF_GROUP_PROFESSIONS", "Profession window") end,
    panels = function()
        return label("PREF_GROUP_PANELS", "Panels beside the game's windows")
    end,
    scan = function() return label("PREF_GROUP_SCAN", "Scanning") end,
    share = function() return label("PREF_GROUP_SHARE", "Sharing") end,
    sell = function() return label("PREF_GROUP_SELL", "Sell tab") end,
    alerts = function() return label("PREF_GROUP_ALERTS", "Alerts") end,
}

-- The page's measures: every control the window's press height (grid.controlHeight), an
-- sm gap between rows, and the width the first control of a row is at least, so what
-- follows it lines up.
grid.FORM_CONTROL = 110

-- A headed group: UI.Panel's own title takes a (key, fallback) pair the locale scanner
-- cannot read, so the heading is a Label of ours fed a resolver, in the heading
-- register. Its rule across the top shows while another group stands over it on the
-- shown tab (`_ruled`, grid.prefs.showGroups). Unanchored: the stack and the group's
-- layout place it.
local function titledPanel(parent, resolver)
    local panel = UI.Frame(parent, {})
    if not panel then return nil end
    panel.heading = UI.Label(panel, { font = "head", color = "text.head" })
    if panel.heading then panel.heading:SetResolver(resolver) end
    panel._heading = resolver
    if type(UI.Divider) == "function" then
        panel.rule = UI.Divider(panel, { color = "line.hard", layer = "BORDER",
            point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
                      { "TOPRIGHT", panel, "TOPRIGHT", 0, 0 } } })
        call(panel.rule, "Hide")
    end
    return panel
end

-- A row's label in the shared label column.
local function rowLabel(panel, resolver)
    local region = UI.Label(panel, { font = "body", color = "text.mid" })
    if region then region:SetResolver(resolver) end
    return region
end

-- ONE SWITCH: the kit's check row, the box and its words as one press as tall as the
-- page's other controls, so a click anywhere on the words ticks it. Where updates reach
-- (FirstOpen.lua loads), its words keep the room a wider face draws them in, so the client's
-- own face does not cut them.
local function checkRow(parent, resolver, checked, onToggle)
    return UI.CheckBox(parent, {
        row = true, text = resolver, checked = checked, faceRoom = BBB.FIRST_OPEN == true,
        height = grid.controlHeight(),
        onToggle = function(on) if type(onToggle) == "function" then onToggle(on) end end,
    })
end

-- ONE CHOICE OUT OF A CLOSED SET, as the kit's segmented group (the chosen member under
-- the track's raised thumb, in text.hi). Every member is also a HANDLE on the panel
-- under a non-method key, so frame walks reach it; each answers GetChecked.
local function choiceRow(panel, name, labelResolver, options, current, onChoose)
    local row = { boxes = {} }
    row.label = rowLabel(panel, labelResolver)
    local chips = {}
    for i = 1, #options do chips[i] = { id = options[i].id, text = options[i].text } end
    row.group = UI.ChipGroup(panel, {
        chips = chips, selected = current, height = grid.controlHeight(),
        onSelect = function(id)
            row._chosen = id
            if type(onChoose) == "function" then onChoose(id) end
        end,
    })
    if row.group then
        panel["choices:" .. name] = row.group
        for i = 1, #options do
            local chip = row.group:Chip(options[i].id)
            if chip then
                chip._optionId = options[i].id
                function chip:GetChecked() return self._chipActive == true end
                row.boxes[#row.boxes + 1] = chip
                panel["choice:" .. name .. ":" .. options[i].id] = chip
            end
        end
    end

    -- What is IN FORCE, set by RefreshSettings: quiet, because the change that moved
    -- it was already made.
    function row:Choose(id)
        if self.group then self.group:Select(id, true) end
        self._chosen = id
        return id
    end

    function row:Chosen() return self._chosen end

    row._chosen = current
    return row
end

-- Whether the auction-house mount choice means anything here: the dock docks into our
-- tab of the LEGACY AuctionFrame, or into the pane inside the modern house where
-- UI/AHPane.lua loaded (Retail and WoW Forever); on MoP Classic's modern house both
-- answers give the same window. Asked at build through the one generation discriminator.
local function dockChoiceOffered()
    if type(BBB.AuctionGeneration) ~= "function" then return false end
    local ok, generation = pcall(BBB.AuctionGeneration, BBB)
    if not ok then return false end
    if generation == "modern" then return type(UI.AHPane) == "table" end
    return generation == "legacy" and type(BBB.AuctionPanelDock) == "function"
end

-- Whether the auction house is on screen, as `call(host, "IsVisible") == true` reads it,
-- with the client's secret test asked first: a secret answer raises at any comparison,
-- so it reads as no answer.
function grid.houseVisible(host)
    if type(host) ~= "table" or type(host.IsVisible) ~= "function" then return false end
    local ok, visible = pcall(host.IsVisible, host)
    if not ok then return false end
    local isSecret = rawget(_G, "issecretvalue")
    if type(isSecret) == "function" then
        local okSecret, secret = pcall(isSecret, visible)
        if not okSecret or secret then return false end
    end
    return visible == nil or visible == true
end

-- A dock choice made while the auction house is open reaches the dock NOW rather than
-- at the next visit: the dock re-mounts through its own show edge, which reads the
-- stored choice, told it is a remount so it never selects its pane over the house.
-- Away from the house there is nothing mounted to move, and the choice waits in the
-- profile.
local function remountOpenDock()
    if type(UI.DockById) ~= "function" then return false end
    local ok, dock = pcall(UI.DockById, "auction")
    if not ok or type(dock) ~= "table" or type(dock.Host) ~= "function"
        or type(dock.Open) ~= "function" then
        return false
    end
    local okHost, host = pcall(dock.Host, dock)
    if not okHost or not grid.houseVisible(host) then return false end
    return (pcall(dock.Open, dock, nil, true))
end

-- WHETHER THE AUCTION-HOUSE LISTS HAVE A WINDOW OF THEIR OWN HERE. That mount is the
-- one the player can drag (UI/AHDock.lua `ensurePanel`), so it is the one with a
-- place to put back: always where the dock cannot dock in (MoP Classic's modern house),
-- and elsewhere while the player keeps a separate window or the pane could not mount.
-- Read at call time, so the press follows the chips: at the open house off the live
-- dock's mount; away from it off the stored choice, since the last visit's mount says
-- nothing about the next.
local function dockIsWindow()
    if type(UI.DockById) ~= "function" then return false end
    local okDock, dock = pcall(UI.DockById, "auction")
    if okDock and type(dock) == "table" and type(dock.Mode) == "function"
        and type(dock.Host) == "function" then
        local okHost, host = pcall(dock.Host, dock)
        local okMode, mode = pcall(dock.Mode, dock)
        if okHost and okMode and mode ~= nil and grid.houseVisible(host) then
            return mode == "companion"
        end
        -- A pane refused this session: every later visit takes the window.
        local okRefused, refused = pcall(dock.PaneRefused, dock)
        if okRefused and refused ~= nil then return true end
    end
    if not dockChoiceOffered() then return true end
    return UI.WindowState().dockMount == "companion"
end

-- A sentence in a panel: a bounded, wrapping block (UI.TextBlock) whose width is the
-- panel's, so it folds inside the panel rather than running past it.
local function sentence(panel, resolver, color, font, lines)
    local block = UI.TextBlock(panel, { maxLines = lines or 2, font = font or "small", color = color })
    if block and resolver then block:SetResolver(resolver) end
    return block
end

-- Pin a region at a point measured from its panel's top-left, `y` downward.
local function placeAt(region, point, panel, x, y)
    if region == nil then return end
    call(region, "ClearAllPoints")
    call(region, "SetPoint", point, panel, "TOPLEFT", x, -y)
end

-- A sentence block pinned across a group from `x` to its right edge, folded at that
-- width; answers the height it takes (0 when it says nothing).
local function placeBlock(block, panel, x, y, width)
    if block == nil then return 0 end
    block:SetTextWidth(math.max(width - x, 1))
    call(block, "ClearAllPoints")
    call(block, "SetPoint", "TOPLEFT", panel, "TOPLEFT", x, -y)
    call(block, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", 0, -y)
    return block:ContentHeight()
end

-- What a control does, said on the control's row from `x` wherever the whole sentence
-- folds there, the row as tall as the sentence where that is taller: how tall the client
-- stands a line then changes the row, never where the sentence goes. Else on lines of its
-- own under the row, from `under`. Answers the foot of what it took and the row's middle,
-- where the caller centres the control.
local function placeBeside(block, panel, x, under, y, width)
    local rowH = grid.controlHeight()
    local h = placeBlock(block, panel, x, y, width)
    if h <= 0 then return y + rowH, y + rowH / 2 end
    if not block:IsTruncated() then
        local row = math.max(rowH, h)
        placeBlock(block, panel, x, y + (row - h) / 2, width)
        return y + row, y + row / 2
    end
    local gapY = themeSpace("sm", 4)
    h = placeBlock(block, panel, under, y + rowH + gapY, width)
    return y + rowH + gapY + h, y + rowH / 2
end

-- The width every group is laid out at: the stack's own, less its padding on each side
-- and the scrollbar's band for the pass in hand (held only while the page scrolls:
-- `scrollBand = "auto"`), so a group's rule ends the padding short of the bar. Taken
-- from the SECTION rather than from a group, because the stack asks a group for its
-- height before it has placed it.
local function settingsWidth(section)
    local width = type(section.Width) == "function" and section:Width() or nil
    local band = type(section.ScrollBand) == "function" and tonumber(section:ScrollBand())
        or (UI.SCROLLBAR_WIDTH or 12)
    width = (tonumber(width) or 0) - band - 2 * themeSpace("md", 8)
    if width < 0 then width = 0 end
    return width
end

-- Whether every tab's groups share the one page: with no tab bar to choose by, and while the
-- search shows what it found (UI/SettingsFind.lua).
function grid.whole(section)
    return section.tabs == nil or section.finding ~= nil
end

-- THE LABEL COLUMN, shared by every group of the shown tab: every labelled row starts
-- its control at the same x, the longest label's measured end plus a gutter, so the
-- controls line up down the page. A row not offered holds no label and measures nothing.
local function labelColumn(section)
    local widest = 0
    for tab, regions in pairs(section.tabLabels or {}) do
        if tab == section.tab or grid.whole(section) then
            for i = 1, #regions do
                local w = UI.TextWidth(regions[i], 0)
                if w > widest then widest = w end
            end
        end
    end
    return math.ceil(widest) + themeSpace("lg", 12)
end

-- THE SENTENCE COLUMN: where the words beside a row's first control start, one x for
-- the scale's reset and the two sentences, after the widest of those controls.
function grid.besideColumn(section, column)
    local widest = grid.FORM_CONTROL
    -- The press is fitted to its words as they measure now, whichever group asks first.
    local rules = section.auctioning and section.auctioning.rules
    if rules ~= nil then widest = math.max(widest, rules:FitWidth()) end
    -- A box whose words are its hover has no sentence in this column (vendorGain.besideX).
    local vendor = section.vendor
    local boxes = { section.scale, vendor and not vendor.noteOnHover and vendor.gain or nil }
    for i = 1, 2 do
        local w = boxes[i] ~= nil and tonumber(call(boxes[i], "GetWidth")) or nil
        if w ~= nil and w > widest then widest = w end
    end
    return column + widest + themeSpace("lg", 12)
end

-- How far the page's spacing yields this pass (UI.Stack `YieldDepth`): 0 at rest.
function grid.yieldDepth(stack)
    if type(stack) ~= "table" or type(stack.YieldDepth) ~= "function" then return 0 end
    return tonumber(stack:YieldDepth()) or 0
end

-- A group's rule and heading row; answers where its first row starts. The heading row
-- is a header row tall, a step under the controls it names.
function grid.groupHead(panel)
    local y = 0
    if panel._ruled then
        y = grid.yieldDepth(panel._stack) >= 2 and themeSpace("sm", 4) or themeSpace("md", 8)
    end
    local rowH = themeRow("header", 22)
    placeAt(panel.heading, "LEFT", panel, 0, y + rowH / 2)
    return y + rowH
end

-- The same for a group that its own tab names: the tab's word heads it only on the one page of
-- every tab, and on the tab itself it takes no room.
function grid.tabHead(section, panel)
    local whole = grid.whole(section)
    call(panel.heading, whole and "Show" or "Hide")
    return whole and grid.groupHead(panel) or 0
end

-- One labelled row at `y`, as tall as its control: the label in the column, the
-- control centred on the row at `column`. Answers the row's foot.
local function layoutRow(panel, labelRegion, control, column, y)
    local rowH = grid.controlHeight()
    placeAt(labelRegion, "LEFT", panel, 0, y + rowH / 2)
    placeAt(control, "LEFT", panel, column, y + rowH / 2)
    return y + rowH
end

-- A choice group beside its label, or — where the group cannot hold the label column
-- and the whole track on one line — on a line of its own under its label, from the
-- group's edge. A segmented track does not break between its members: one cut in two
-- would read as two choices.
local function layoutChoices(panel, row, column, right, y)
    if row == nil then return y end
    local rowH = grid.controlHeight()
    placeAt(row.label, "LEFT", panel, 0, y + rowH / 2)
    local group = row.group
    if group == nil then return y + rowH end
    local w = group:Layout()
    local x = column
    if x + w > right then
        y = y + rowH
        x = 0
    end
    placeAt(group, "LEFT", panel, x, y + rowH / 2)
    -- Where the group landed, for a note that belongs to it (the colour row's).
    row._x = x
    return y + rowH
end

-- A check row beside its label, as wide as its words, and never past the group.
local function layoutCheck(panel, labelRegion, press, column, right, y)
    if press == nil then return y end
    local w = press:Measure()
    if column + w > right then w = math.max(right - column, UI.WINDOW_HIT_TARGET) end
    call(press, "SetWidth", w)
    return layoutRow(panel, labelRegion, press, column, y)
end

-- THE AUCTION HOUSE ROW: the mount choice where offered, then the press that puts the
-- separate window back, on its line or a line of its own under it; with no choice it is
-- the row's control. A press that does not apply (docked) is hidden and still anchored.
local function layoutDockRow(section, column, right, y)
    local panel = section.house
    local press = section.dockReset
    local choice = section.dock
    if choice == nil then
        if press == nil then return y end
        press:FitWidth()
        return layoutRow(panel, section.dockLabel, press, column, y)
    end
    y = layoutChoices(panel, choice, column, right, y)
    if press == nil then return y end
    local rowH = grid.controlHeight()
    local line = y - rowH
    local start = choice._x or column
    local x = start + (choice.group and choice.group:Width() or 0) + themeSpace("lg", 12)
    if x + press:FitWidth() > right then
        x = start
        if call(press, "IsShown") == true then
            line = y + themeSpace("sm", 4)
            y = line + rowH
        end
    end
    placeAt(press, "LEFT", panel, x, line + rowH / 2)
    return y
end

-- The Window group: the scale with its reset on the same row, the sidebar and the
-- minimap button's two switches. Answers its height.
local function layoutWindowPanel(section, width)
    local panel = section.window
    local gapY = themeSpace("sm", 4)
    local rowH = grid.controlHeight()
    local column = labelColumn(section)

    local y = grid.groupHead(panel)
    placeAt(section.scaleLabel, "LEFT", panel, 0, y + rowH / 2)
    placeAt(section.scale, "LEFT", panel, column, y + rowH / 2)
    if section.reset then
        -- After the stepper it resets, on the same row; under it where the row has
        -- no room, from the group's left edge where the column leaves too little.
        local resetW = section.reset:FitWidth()
        local x = grid.besideColumn(section, column)
        if x + resetW > width then
            y = y + rowH + gapY
            x = column + resetW > width and 0 or column
        end
        placeAt(section.reset, "LEFT", panel, x, y + rowH / 2)
    end
    y = y + rowH

    if section.sidebar then
        y = layoutCheck(panel, section.sidebarLabel, section.sidebar, column, width, y + gapY)
    end
    if section.minimap then
        y = layoutCheck(panel, section.minimapLabel, section.minimap, column, width, y + gapY)
    end
    -- The lock beside "Show the button" where the row has room, so the tab grows no taller
    -- (at the shipped window no tab scrolls), in the tab's second column where it fits there;
    -- under it, in the control column, where not.
    local lock = section.minimapLock
    if lock then
        local w, step = lock:Measure(), themeSpace("lg", 12)
        local x = section.minimap
            and column + (tonumber(call(section.minimap, "GetWidth")) or 0) + step
        if x and x + w <= width then
            x = math.max(x, grid.prefs.secondColumn(section, column, step, width)[lock] or x)
            call(lock, "SetWidth", w)
            placeAt(lock, "LEFT", panel, x, y - rowH / 2)
        else
            y = layoutCheck(panel, nil, lock, column, width, y + gapY)
        end
    end
    return y
end

-- The Display group: the row height, the colour vision and the note under it, then how
-- money is typed.
local function layoutDisplayPanel(section, width)
    local panel = section.display
    local gapY = themeSpace("sm", 4)
    local column = labelColumn(section)

    local y = grid.groupHead(panel)
    y = layoutChoices(panel, section.density, column, width, y)
    if section.colour then
        y = layoutChoices(panel, section.colour, column, width, y + gapY)
    end
    -- The note belongs to the colour row: it starts where the track does, in the
    -- control column or, with the track on a line of its own, under it.
    local noteX = section.colour and section.colour._x or column
    local h = placeBlock(section.access, panel, noteX, y + gapY, width)
    if h > 0 then y = y + gapY + h end
    local entry = section.prefById and section.prefById["money.copper"]
    if entry ~= nil and entry.shown and entry.check ~= nil then
        y = layoutCheck(panel, entry.label, entry.check, column, width, y + gapY)
    end
    return y
end

-- The Auctioning group: its heading, then the press that opens the posting rules where
-- they are edited, in the control column, with what the rules cover beside it.
local function layoutAuctioningPanel(section, width)
    local panel = section.auctioning
    local column = labelColumn(section)
    local y = grid.groupHead(panel)
    -- The press stands in the page's control column where its sentence stands beside it
    -- there; else at the group's edge where that keeps the sentence beside it.
    if panel.note ~= nil and placeBlock(panel.note, panel, grid.besideColumn(section, column),
        y, width) > 0 and panel.note:IsTruncated() then
        placeBlock(panel.note, panel, grid.besideColumn(section, 0), y, width)
        if not panel.note:IsTruncated() then column = 0 end
    end
    local foot, middle = placeBeside(panel.note, panel, grid.besideColumn(section, column),
        0, y, width)
    placeAt(panel.rules, "LEFT", panel, column, middle)
    return grid.hidden.layout(section, panel, foot, width)
end

-- A sentence block a row gap under what stands above it; one that says nothing takes
-- no room and stands at that foot, inside its group. Answers the foot of what it took.
function grid.placeUnder(block, panel, x, y, width)
    local gapY = themeSpace("sm", 4)
    local h = placeBlock(block, panel, x, y + gapY, width)
    if h > 0 then return y + gapY + h end
    placeBlock(block, panel, x, y, width)
    return y
end

-- The amount a money box's hint and its refusal show as an example.
function grid.moneyExample()
    local ok, example = pcall(BBB.FormatMoney, BBB, 124005)
    return ok and type(example) == "string" and example or "12g 40s 5c"
end

-- The kit's own sentence for an amount a money box cannot read (UI.MoneyInput's echo,
-- which the page keeps off).
function grid.moneyUnreadable()
    return BBB.FormatLabel("UI_MONEY_INPUT_INVALID",
        "That is not an amount this box can read. Type it like %s.", grid.moneyExample())
end

-- What a control's last entry could not do, under it in its own column: the mark, then
-- the sentence. Answers the foot of what it took, `y` while it says nothing.
function grid.placeRefusal(panel, status, mark, column, y, width)
    if status == nil or call(status, "IsShown") ~= true then return y end
    local gapY = themeSpace("sm", 4)
    local lead = mark ~= nil and (grid.BADGE_WIDTH + gapY) or 0
    local said = placeBlock(status, panel, column + lead, y + gapY, width)
    if said <= 0 then return y end
    if mark ~= nil then
        -- Centred on the sentence's first line.
        local line = tonumber(call(status.text, "GetLineHeight"))
        if line == nil or line <= 0 or line > said then line = said end
        placeAt(mark, "LEFT", panel, column, y + gapY + line / 2)
    end
    return y + gapY + said
end

-- Where a region a group's layout placed stands in that group: its top and foot measured
-- from the group's top, read back from its first anchor (placeAt's LEFT, placeBlock's
-- TOPLEFT); nil where it has none.
function grid.placedBand(region)
    if type(region) ~= "table" or type(region.GetPoint) ~= "function" then return nil end
    local ok, point, _, _, _, y = pcall(region.GetPoint, region, 1)
    if not ok or type(y) ~= "number" then return nil end
    local h = type(region.ContentHeight) == "function" and tonumber(region:ContentHeight())
        or tonumber(call(region, "GetHeight")) or 0
    if point == "LEFT" then return -y - h / 2, -y + h / 2 end
    return -y, -y + h
end

-- On Retail and WoW Forever, the page brought to a refusal just said and the control it was
-- said for, where the page's scroll left them out of view: it stands where the player caused it.
function grid.revealSaid(section, panel, ...)
    if BBB.FIRST_OPEN ~= true or type(section) ~= "table"
        or type(section.Reveal) ~= "function" then
        return false
    end
    local origin = section:ChildTop(panel)
    if origin == nil then return false end
    local top, foot
    for i = 1, select("#", ...) do
        local a, b = grid.placedBand((select(i, ...)))
        if a ~= nil then
            top, foot = math.min(top or a, a), math.max(foot or b, b)
        end
    end
    if top == nil then return false end
    return section:Reveal(origin + top, origin + foot)
end

-- THE VENDOR PANEL, built only where VendorHistory.lua publishes the setting
-- (`BBB:VendorWarnMinGain`, `BBB:SetVendorWarnMinGain`): the money box in the label
-- column with what the amount decides beside it (on Retail and WoW Forever on hover
-- only), and under the row, or there in its place, what the last entry could not do (an
-- amount the box cannot read, or the setting's own refusal).
local vendorGain = {}

function vendorGain.offered()
    return type(BBB.VendorWarnMinGain) == "function"
        and type(BBB.SetVendorWarnMinGain) == "function"
end

-- The amount in force, in copper, or nil where the setting cannot be read.
function vendorGain.current()
    local ok, copper = pcall(BBB.VendorWarnMinGain, BBB)
    if ok and type(copper) == "number" then return copper end
    return nil
end

-- The line under the box: a sentence, or nothing. The page re-lays itself, since the
-- line takes a row while it shows.
function vendorGain.say(win, panel, text)
    local status = panel and panel.gainStatus
    if status == nil then return end
    local said = type(text) == "string" and text ~= ""
    if said then
        status:SetUntrusted(text)
        call(status, "Show")
    else
        status:Clear()
        call(status, "Hide")
    end
    -- The refusal's mark goes with its sentence.
    if panel.gainMark ~= nil then call(panel.gainMark, said and "Show" or "Hide") end
    local settings = win and win._sections and win._sections.settings
    if type(settings) == "table" and type(settings.Reflow) == "function" then
        pcall(settings.Reflow, settings)
        if said then grid.revealSaid(settings, panel, panel.gain, status) end
    end
end

-- The amount in force, written into the box.
function vendorGain.fill(panel)
    panel.gainPainting = true
    pcall(panel.gain.SetCopper, panel.gain, vendorGain.current())
    panel.gainPainting = nil
end

-- Enter, or leaving the box: an amount it reads that differs from the one in force goes
-- to the setting, which validates it. What the box cannot read, and an amount the
-- setting refused, stay in the box with the reason under it (a refused amount is not
-- asked again); an empty box changes nothing and reads back the amount in force.
function vendorGain.commit(win, panel)
    local box = panel and panel.gain
    if box == nil or panel.gainPainting then return false end
    local copper, valid = box:Reparse()
    if not valid then
        vendorGain.say(win, panel, grid.moneyUnreadable())
        return false
    end
    if copper == nil or copper == vendorGain.current() then
        panel.gainRefused = nil
        vendorGain.say(win, panel, nil)
        if copper == nil then vendorGain.fill(panel) end
        return false
    end
    if copper == panel.gainRefused then return false end
    -- Through the registry where it offers the entry, so every listener hears it.
    local ok, done, refusal, _
    if grid.prefs.ask("PreferenceOffered", "vendor.gain") == true then
        ok, done, refusal = pcall(BBB.SetPreference, BBB, "vendor.gain", copper)
    else
        ok, done, _, refusal = pcall(BBB.SetVendorWarnMinGain, BBB, copper)
    end
    if ok and done == true then
        panel.gainRefused = nil
        vendorGain.say(win, panel, nil)
        win:RefreshSettings()
        return true
    end
    panel.gainRefused = copper
    vendorGain.say(win, panel, type(refusal) == "string" and refusal
        or label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed."))
    return false
end

-- The box shows the amount in force unless the player is typing in it; what the last
-- entry could not do goes with the entry.
function vendorGain.paint(win, panel)
    local box = panel and panel.gain
    if box == nil or call(box, "HasFocus") == true then return end
    vendorGain.fill(panel)
    panel.gainRefused = nil
    local status = panel.gainStatus
    if status ~= nil and call(status, "IsShown") == true then vendorGain.say(win, panel, nil) end
end

-- The label's own hover, the box's words, over the label's text.
function vendorGain.labelHover(panel)
    local words = panel.gainLabel
    if words == nil or type(UI.AttachTooltip) ~= "function" then return end
    local hover = UI.Frame(panel, {})
    if hover == nil then return end
    call(hover, "EnableMouse", true)
    call(hover, "SetPoint", "TOPLEFT", words, "TOPLEFT", 0, 0)
    call(hover, "SetPoint", "BOTTOMRIGHT", words, "BOTTOMRIGHT", 0, 0)
    UI.AttachTooltip(hover, { captionFn = TEXT.vendorGain, bodyFn = TEXT.vendorNote })
    panel.gainHover = hover
end

-- A refusal where the box has no sentence beside it: on the box's row from `x`, the row as
-- tall as it where that is taller, wherever it folds whole there; else under the row from
-- the box's column. Answers the foot of what it took and the row's middle.
-- Where a refusal starts beside the box whose words are its hover: the page's sentence
-- column, or a gutter after the box where its coin boxes reach past that.
function vendorGain.besideX(section, column)
    return math.max(grid.besideColumn(section, column),
        column + (tonumber(call(section.vendor.gain, "GetWidth")) or 0) + themeSpace("lg", 12))
end

function vendorGain.placeBeside(panel, x, column, y, width, status, mark)
    if status == nil then status, mark = panel.gainStatus, panel.gainMark end
    local rowH, gapY = grid.controlHeight(), themeSpace("sm", 4)
    local lead = mark ~= nil and (grid.BADGE_WIDTH + gapY) or 0
    local h = placeBlock(status, panel, x + lead, y, width)
    if h > 0 and not status:IsTruncated() then
        local row = math.max(rowH, h)
        grid.placeRefusal(panel, status, mark, x, y + (row - h) / 2 - gapY, width)
        return y + row, y + row / 2
    end
    return grid.placeRefusal(panel, status, mark, column, y + rowH, width), y + rowH / 2
end

local function layoutVendorPanel(section, width)
    local panel = section.vendor
    local column = labelColumn(section)
    local y = grid.groupHead(panel)
    if panel.gain then
        local middle
        local x = grid.besideColumn(section, column)
        if panel.noteOnHover and call(panel.gainStatus, "IsShown") == true then
            y, middle = vendorGain.placeBeside(panel, vendorGain.besideX(section, column), column,
                y, width)
            placeAt(panel.gainLabel, "LEFT", panel, 0, middle)
            placeAt(panel.gain, "LEFT", panel, column, middle)
            return y
        end
        y, middle = placeBeside(panel.note, panel, x, 0, y, width)
        placeAt(panel.gainLabel, "LEFT", panel, 0, middle)
        placeAt(panel.gain, "LEFT", panel, column, middle)
    end
    return grid.placeRefusal(panel, panel.gainStatus, panel.gainMark, column, y, width)
end

-- THE WATCH DEALS GROUP, built where AHWatchDeals.lua loaded (WoW Forever) and shown while
-- Deals can run: its minimum profit in one money box, what the amount decides on hover, and
-- beside the box what the last entry could not do. The Vendor group's line under its box
-- serves this one too (`vendorGain.say`, `vendorGain.placeBeside`).
grid.deals = {}

function grid.deals.offered()
    if type(BBB.WatchDealsMinProfit) ~= "function"
        or type(BBB.SetWatchDealsMinProfit) ~= "function" then
        return false
    end
    if BBB.AHW_ENABLED == false or BBB.AHW_DEALS_ENABLED == false then return false end
    -- Deals runs in the pane inside the house's own window alone.
    return type(UI.AHPane) == "table" and UI.WindowState().dockMount ~= "companion"
end

function grid.deals.current()
    local ok, copper = pcall(BBB.WatchDealsMinProfit, BBB)
    if ok and type(copper) == "number" then return copper end
    return nil
end

function grid.deals.fill(panel)
    panel.gainPainting = true
    pcall(panel.gain.SetCopper, panel.gain, grid.deals.current())
    panel.gainPainting = nil
end

-- Enter, or leaving the box, as the Vendor group's (`vendorGain.commit`): an amount it reads
-- that differs from the one in force goes to the setting through the registry; what the box
-- cannot read, and an amount the setting refused, stay with the reason beside it.
function grid.deals.commit(win, panel)
    local box = panel and panel.gain
    if box == nil or panel.gainPainting or panel._offered ~= true then return false end
    local copper, valid = box:Reparse()
    if not valid then
        vendorGain.say(win, panel, grid.moneyUnreadable())
        return false
    end
    if copper == nil or copper == grid.deals.current() then
        panel.gainRefused = nil
        vendorGain.say(win, panel, nil)
        if copper == nil then grid.deals.fill(panel) end
        return false
    end
    if copper == panel.gainRefused then return false end
    local ok, done, refusal = pcall(BBB.SetPreference, BBB, "watch.deals.profit", copper)
    if ok and done == true then
        panel.gainRefused = nil
        vendorGain.say(win, panel, nil)
        win:RefreshSettings()
        return true
    end
    panel.gainRefused = copper
    vendorGain.say(win, panel, type(refusal) == "string" and refusal
        or label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed."))
    return false
end

-- The group as the setting stands: its words while offered and none while not, and the box
-- reading back the amount in force unless the player is typing in it.
function grid.deals.paint(win, panel)
    local shown = grid.deals.offered()
    if panel._offered ~= shown then
        panel._offered = shown
        -- A group may be built with no heading of its own.
        local heading = panel.heading
        if shown then
            if heading ~= nil then heading:SetResolver(TEXT.dealsHeading) end
            panel.gainLabel:SetResolver(TEXT.dealGain)
        else
            if heading ~= nil then heading:Clear() end
            panel.gainLabel:Clear()
            panel.gainRefused = nil
            vendorGain.say(nil, panel, nil)
            pcall(panel.gain.SetCopper, panel.gain, nil)
        end
    end
    if not shown or call(panel.gain, "HasFocus") == true then return shown end
    grid.deals.fill(panel)
    panel.gainRefused = nil
    if call(panel.gainStatus, "IsShown") == true then vendorGain.say(win, panel, nil) end
    return true
end

function grid.deals.layout(section, width)
    local panel = section.deals
    local column = labelColumn(section)
    local y = grid.groupHead(panel)
    if call(panel.gainStatus, "IsShown") ~= true then
        return layoutRow(panel, panel.gainLabel, panel.gain, column, y)
    end
    local x = math.max(grid.besideColumn(section, column),
        column + (tonumber(call(panel.gain, "GetWidth")) or 0) + themeSpace("lg", 12))
    local middle
    y, middle = vendorGain.placeBeside(panel, x, column, y, width)
    placeAt(panel.gainLabel, "LEFT", panel, 0, middle)
    placeAt(panel.gain, "LEFT", panel, column, middle)
    return y
end

-- The group, or nil where this client has no Deals or the kit cannot make its box.
function grid.deals.build(win, section, canvas)
    if type(BBB.WatchDealsMinProfit) ~= "function" then return nil end
    local panel = titledPanel(canvas, TEXT.dealsHeading)
    if not panel then return nil end
    panel.gainLabel = rowLabel(panel, TEXT.dealGain)
    panel.gain = UI.MoneyInput(panel, {
        width = grid.FORM_CONTROL, height = grid.controlHeight(),
        onMode = grid.moneyMode, onEnter = function() grid.deals.commit(win, panel) end,
    })
    if not (panel.gainLabel and panel.gain) then
        call(panel, "Hide")
        return nil
    end
    grid.prefs.addLabel(section, "auction", panel.gainLabel)
    call(panel.gain.echo, "Hide")
    panel.gain.echo = nil
    call(panel.gain, "HookScript", "OnEditFocusLost", function() grid.deals.commit(win, panel) end)
    if type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(panel.gain, { captionFn = TEXT.dealGain, bodyFn = TEXT.dealNote })
    end
    panel.gainStatus = sentence(panel, nil, "text.hi")
    if panel.gainStatus then
        call(panel.gainStatus, "Hide")
        if type(UI.Badge) == "function" then
            panel.gainMark = UI.Badge(panel, { width = grid.BADGE_WIDTH })
        end
        if panel.gainMark then
            panel.gainMark:SetState("danger")
            call(panel.gainMark, "Hide")
        end
    end
    function panel:ContentHeight() return grid.deals.layout(section, settingsWidth(section)) end
    grid.deals.paint(win, panel)
    return panel
end

-- THE BAG HIGHLIGHT GROUP, built only where BagHighlight.lua loaded (Retail and WoW
-- Forever) and shown while the registry offers the highlight's switch: the player's
-- profiles in a list with New and Delete beside it, the name and the two amounts of the
-- one in force, and under them the rule in force in the model's own sentence. Every
-- change goes to the model, which validates it; what one could not do is said under the
-- control that asked. The profiles are what the player wrote, not settings with a
-- default: no registry entry holds them, so Restore defaults never reaches them.
grid.highlight = {
    -- The group's boxes in order, and the profile field each one edits.
    BOXES = { "name", "price", "gain" },
    FIELD = { name = "name", price = "minPrice", gain = "minGain" },
    -- The list's width and the name box's under it: the longest name a profile keeps,
    -- whole, at a translated client's wider letters too.
    WIDTH = 216,
}

-- The tab whose groups name this one: its labels join that tab's column.
function grid.highlight.tab()
    for i = 1, #grid.SETTINGS_TABS do
        local tab = grid.SETTINGS_TABS[i]
        for j = 1, #tab.groups do
            if tab.groups[j] == "highlight" then return tab.id end
        end
    end
    return nil
end

-- The profiles and the one in force, or nil where the group has nothing to show.
function grid.highlight.read()
    if grid.prefs.ask("PreferenceOffered", "bags.highlight") ~= true then return nil end
    local list, activeId = grid.prefs.ask("BagHighlightProfiles")
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        if list[i].id == activeId then return list, list[i] end
    end
    return nil
end

-- One change asked of the model: true, or false and the sentence to show.
function grid.highlight.ask(method, ...)
    local ok, done, _, refusal = pcall(BBB[method], BBB, ...)
    if ok and done then return true end
    return false, ok and type(refusal) == "string" and refusal
        or label("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
end

function grid.highlight.rule()
    return (grid.prefs.ask("BagHighlightRuleText"))
end

-- The line under one control (`at`: "profile", or a box), or none.
function grid.highlight.said(panel, at, text)
    local status = panel.status
    if status == nil then return end
    local said = type(text) == "string" and text ~= ""
    if said then status:SetUntrusted(text) else status:Clear() end
    call(status, said and "Show" or "Hide")
    -- The refusal's mark goes with its sentence.
    if panel.mark ~= nil then call(panel.mark, said and "Show" or "Hide") end
    panel._saidAt = said and at or nil
end

-- The same from a control's own handler: the page re-lays itself, since the line takes
-- a row while it shows.
function grid.highlight.say(panel, at, text)
    grid.highlight.said(panel, at, text)
    local section = panel._section
    if type(section.Reflow) == "function" then pcall(section.Reflow, section) end
    if panel._saidAt ~= nil then grid.revealSaid(section, panel, panel[at], panel.status) end
end

-- One box reading back what the profile holds; an entry kept in it goes.
function grid.highlight.fill(panel, kind, profile)
    local box = panel[kind]
    if kind == "name" then
        box:SetContents(profile.name)
    else
        pcall(box.SetCopper, box, profile[grid.highlight.FIELD[kind]])
    end
    panel._held[kind] = nil
end

-- Enter, or leaving a box: what it holds, where that differs from what the profile in
-- force holds, goes to the model. What the box cannot read, and what the model refused,
-- stays in the box with the reason under it and is not asked again until it is edited;
-- an empty box changes nothing and reads back what is in force.
function grid.highlight.commit(panel, kind)
    local H = grid.highlight
    local box = panel[kind]
    if panel._quiet then return false end
    local _, profile = H.read()
    if profile == nil then return false end
    local field = H.FIELD[kind]
    local text = box:GetContents()
    local value = text:match("%S") and text or nil
    if kind ~= "name" then
        local copper, valid = box:Reparse()
        if not valid then
            panel._held[kind] = text
            H.say(panel, kind, grid.moneyUnreadable())
            return false
        end
        value = copper
    end
    if value == nil or value == profile[field] then
        if value == nil then H.fill(panel, kind, profile) end
        panel._held[kind] = nil
        if panel._saidAt == kind then H.say(panel) end
        return false
    end
    if panel._held[kind] == text then return false end
    local done, refusal = H.ask("UpdateBagHighlightProfile", profile.id, { [field] = value })
    if not done then
        panel._held[kind] = text
        H.say(panel, kind, refusal)
        return false
    end
    -- The box reads back what was kept, which may be the entry trimmed.
    local _, now = H.read()
    if now ~= nil then H.fill(panel, kind, now) end
    if panel._saidAt == kind then H.say(panel) end
    return true
end

-- A box being typed in lets go before the list changes under it, so what it holds is
-- kept for the profile it was typed for; with `drop` it is let go of instead, its
-- profile being the one that goes.
function grid.highlight.settle(panel, drop)
    panel._quiet = drop or nil
    for i = 1, #grid.highlight.BOXES do
        local box = panel[grid.highlight.BOXES[i]]
        if call(box, "HasFocus") == true then call(box, "ClearFocus") end
    end
    panel._quiet = nil
end

-- The three presses. A change the model made reaches the group through the registry's
-- notice, as one made anywhere else does; one it refused is said under the list, which
-- reads back the profile in force.
function grid.highlight.choose(panel, id)
    local H = grid.highlight
    H.settle(panel)
    local done, refusal = H.ask("SelectBagHighlightProfile", id)
    if done then return true end
    H.paint(panel)
    H.say(panel, "profile", refusal)
    return false
end

function grid.highlight.add(panel)
    local H = grid.highlight
    H.settle(panel)
    local done, refusal = H.ask("AddBagHighlightProfile")
    if not done then H.say(panel, "profile", refusal) end
    return done
end

function grid.highlight.remove(panel)
    local H = grid.highlight
    H.settle(panel, true)
    local _, profile = H.read()
    if profile == nil then return false end
    local done, refusal = H.ask("RemoveBagHighlightProfile", profile.id)
    if done then return true end
    H.paint(panel)
    H.say(panel, "profile", refusal)
    return false
end

-- The group's words in or out: one not offered holds no string a frame walk could read.
function grid.highlight.words(panel, shown)
    local H = grid.highlight
    local function word(region, resolver)
        if region == nil then return end
        if shown then region:SetResolver(resolver) else region:Clear() end
    end
    word(panel.heading, panel._heading)
    word(panel.profileLabel, TEXT.highlightProfile)
    word(panel.nameLabel, TEXT.highlightName)
    word(panel.priceLabel, TEXT.highlightPrice)
    word(panel.gainLabel, TEXT.highlightGain)
    word(panel.sentence, H.rule)
    word(panel.price.placeholder, grid.moneyExample)
    word(panel.gain.placeholder, grid.moneyExample)
    panel.add:SetWords(shown and TEXT.highlightNew or nil)
    panel.remove:SetWords(shown and TEXT.highlightDelete or nil)
    if shown then return end
    panel._held, panel._sig, panel._on = {}, {}, nil
    H.said(panel)
    if panel.off ~= nil then panel.off:Clear() end
    panel.profile:SetItems({})
    local rows = panel.profile.popup and panel.profile.popup.rows or {}
    for i = 1, #rows do rows[i]:SetUntrusted(nil) end
    for i = 1, #H.BOXES do panel[H.BOXES[i]]:SetContents("") end
end

-- The group as the model stands now, whoever changed it: the list and the profile in
-- force, New and Delete greyed with their reasons at the list's two limits, and each box
-- reading back its amount unless the player is typing in it or it holds an entry that
-- was refused for the value still in force. Answers whether the group shows.
function grid.highlight.paint(panel)
    local H = grid.highlight
    local list, profile = H.read()
    local shown = profile ~= nil
    if panel._offered ~= shown then
        panel._offered = shown
        H.words(panel, shown)
    end
    if not shown then return false end
    local bytes = BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES, 24)
    local items = {}
    for i = 1, #list do
        items[i] = { id = list[i].id, untrusted = list[i].name, maxBytes = bytes }
    end
    panel.profile:SetItems(items, profile.id)
    if #list >= BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_PROFILES, 8) then
        -- An already-resolved sentence: as its own key it resolves to itself.
        local full = TEXT.highlightFull()
        panel.add:SetReason(full, full)
    else
        panel.add:SetReason(nil)
    end
    if #list <= 1 then
        panel.remove:SetReason("BAG_HIGHLIGHT_LAST", TEXT.highlightLast())
    else
        panel.remove:SetReason(nil)
    end
    if panel._saidAt == "profile" then H.said(panel) end
    for i = 1, #H.BOXES do
        local kind = H.BOXES[i]
        local sig = profile.id .. ":" .. tostring(profile[H.FIELD[kind]])
        if call(panel[kind], "HasFocus") ~= true
            and (panel._held[kind] == nil or panel._sig[kind] ~= sig) then
            H.fill(panel, kind, profile)
            if panel._saidAt == kind then H.said(panel) end
        end
        panel._sig[kind] = sig
    end
    if panel.sentence ~= nil then panel.sentence:Refresh() end
    -- While the switch is off no ring is drawn: the group says so, and that the tooltip's
    -- word still follows the rule where that word shows.
    local on = grid.prefs.ask("BagHighlightEnabled") == true
    if panel.off ~= nil and panel._on ~= on then
        panel._on = on
        if on then panel.off:Clear() else panel.off:SetResolver(TEXT.highlightOff) end
    elseif panel.off ~= nil and not on then
        -- Its words turn on the tooltip's switch too.
        panel.off:Refresh()
    end
    return true
end

-- The line under the control it was said for; answers the foot of what it took.
function grid.highlight.placeSaid(panel, at, column, y, width)
    if panel._saidAt ~= at then return y end
    return grid.placeRefusal(panel, panel.status, panel.mark, column, y, width)
end

-- One box's row and what its last entry could not do: under the row, or, where the page
-- yields its deepest (UI.Stack `yieldDeeper`), beside the box wherever it folds whole there,
-- as the Vendor box's refusal stands. Answers the foot of what it took.
function grid.highlight.layoutBox(section, panel, kind, column, y, width)
    local box, words = panel[kind], panel[kind .. "Label"]
    if panel._saidAt ~= kind or grid.yieldDepth(section) < 3 then
        y = layoutRow(panel, words, box, column, y)
        return grid.highlight.placeSaid(panel, kind, column, y, width)
    end
    local x = math.max(grid.besideColumn(section, column),
        column + (tonumber(call(box, "GetWidth")) or 0) + themeSpace("lg", 12))
    local foot, middle = vendorGain.placeBeside(panel, x, column, y, width, panel.status,
        panel.mark)
    placeAt(words, "LEFT", panel, 0, middle)
    placeAt(box, "LEFT", panel, column, middle)
    return foot
end

function grid.highlight.layout(section, width)
    local H = grid.highlight
    local panel = section.highlight
    local gapY, gapX = themeSpace("sm", 4), themeSpace("md", 8)
    local rowH = grid.controlHeight()
    local column = labelColumn(section)
    local y = grid.groupHead(panel)
    -- The list and the name box share a width, cut to the group's where the label
    -- column leaves less.
    local wide = math.max(math.min(H.WIDTH, width - column), UI.WINDOW_HIT_TARGET)
    if panel._wide ~= wide then
        panel._wide = wide
        call(panel.profile, "SetWidth", wide)
        call(panel.name, "SetWidth", wide)
    end
    placeAt(panel.profileLabel, "LEFT", panel, 0, y + rowH / 2)
    placeAt(panel.profile, "LEFT", panel, column, y + rowH / 2)
    -- New and Delete beside the list, or on a line of their own under it where the row
    -- has no room.
    local addW, removeW = panel.add:FitWidth(), panel.remove:FitWidth()
    local x = column + wide + gapX
    if x + addW + gapX + removeW > width then
        y = y + rowH + gapY
        x = column
    end
    placeAt(panel.add, "LEFT", panel, x, y + rowH / 2)
    placeAt(panel.remove, "LEFT", panel, x + addW + gapX, y + rowH / 2)
    y = H.placeSaid(panel, "profile", column, y + rowH, width)
    for i = 1, #H.BOXES do
        y = H.layoutBox(section, panel, H.BOXES[i], column, y + gapY, width)
    end
    -- The rule, and the line for the switch being off, in the control column under the
    -- amounts they are about.
    y = grid.placeUnder(panel.sentence, panel, column, y, width)
    return grid.placeUnder(panel.off, panel, column, y, width)
end

-- A money field that changed between three boxes and one after the page was laid out (the
-- switch pressed while the field held the keyboard): the page is laid out again, once, on
-- the next frame.
function grid.moneyMode(_, _, late)
    if not late or grid.moneyModeOwed or type(BBB.ClientAfter) ~= "function" then return end
    grid.moneyModeOwed = BBB.ClientAfter(0, function()
        grid.moneyModeOwed = nil
        local win = UI.WindowFrame()
        if type(win) == "table" and type(win.RefreshSettings) == "function" then
            pcall(win.RefreshSettings, win)
        end
    end) == true or nil
end

-- The group, or nil where this client has no bag highlight or the kit cannot make one
-- of its controls: half a group could not be used.
function grid.highlight.build(section, canvas)
    local H = grid.highlight
    local tab = H.tab()
    if tab == nil or type(BBB.BagHighlightProfiles) ~= "function" then return nil end
    local panel = titledPanel(canvas, TEXT.highlight)
    if not panel then return nil end
    local height = grid.controlHeight()
    local bytes = BBB.StoredBound(BBB.BAG_HIGHLIGHT_MAX_NAME_BYTES, 24)
    panel._section, panel._held, panel._sig = section, {}, {}
    panel.profile = UI.Dropdown(panel, {
        dynamic = true, width = H.WIDTH, height = height,
        onSelect = function(id) H.choose(panel, id) end,
    })
    panel.add = UI.Button(panel, { kind = "secondary", fit = true, height = height,
        onClick = function() H.add(panel) end })
    panel.remove = UI.Button(panel, { kind = "secondary", fit = true, height = height,
        onClick = function() H.remove(panel) end })
    panel.name = UI.EditBox(panel, {
        width = H.WIDTH, height = height, maxLetters = bytes, maxBytes = bytes,
        onEnter = function()
            H.commit(panel, "name")
            call(panel.name, "ClearFocus")
        end,
    })
    panel.price = UI.MoneyInput(panel, { width = grid.FORM_CONTROL, height = height,
        onMode = grid.moneyMode, onEnter = function() H.commit(panel, "price") end })
    panel.gain = UI.MoneyInput(panel, { width = grid.FORM_CONTROL, height = height,
        onMode = grid.moneyMode, onEnter = function() H.commit(panel, "gain") end })
    if not (panel.profile and panel.add and panel.remove and panel.name and panel.price
        and panel.gain) then
        call(panel, "Hide")
        return nil
    end
    panel.profileLabel = rowLabel(panel, TEXT.highlightProfile)
    panel.nameLabel = rowLabel(panel, TEXT.highlightName)
    panel.priceLabel = rowLabel(panel, TEXT.highlightPrice)
    panel.gainLabel = rowLabel(panel, TEXT.highlightGain)
    grid.prefs.addLabel(section, tab, panel.profileLabel)
    for i = 1, #H.BOXES do
        local kind = H.BOXES[i]
        local box = panel[kind]
        grid.prefs.addLabel(section, tab, panel[kind .. "Label"])
        call(box, "HookScript", "OnEditFocusLost", function() H.commit(panel, kind) end)
        if kind ~= "name" then
            -- No coin echo, as the Vendor group's box has none: the box reads back what
            -- it holds, and what it cannot read is said under its row.
            call(box.echo, "Hide")
            box.echo = nil
            if type(UI.AttachTooltip) == "function" then
                UI.AttachTooltip(box, {
                    captionFn = kind == "price" and TEXT.highlightPrice or TEXT.highlightGain,
                    bodyFn = kind == "price" and TEXT.highlightPriceNote
                        or TEXT.highlightGainNote,
                })
            end
        end
    end
    -- Tab moves down the three boxes; the one left commits as it lets go.
    if type(UI.ChainFocus) == "function" then
        UI.ChainFocus({ panel.name, panel.price, panel.gain })
    end
    panel.sentence = UI.TextBlock(panel, { maxLines = 4, font = "small", color = "text.mid" })
    panel.off = UI.TextBlock(panel, { maxLines = 5, font = "small", color = "text.low" })
    -- What the last change could not do, in the refusal's register: the kit's danger
    -- mark, then the sentence at full strength.
    panel.status = sentence(panel, nil, "text.hi")
    if panel.status then
        call(panel.status, "Hide")
        if type(UI.Badge) == "function" then
            panel.mark = UI.Badge(panel, { width = grid.BADGE_WIDTH })
        end
        if panel.mark then
            panel.mark:SetState("danger")
            call(panel.mark, "Hide")
        end
    end
    function panel:ContentHeight() return H.layout(section, settingsWidth(section)) end
    H.paint(panel)
    return panel
end

-- THE HIDDEN ITEMS, a row of the Auctioning group on Retail and WoW Forever: the items the
-- player hid from the Auctioning tab's bags list (AHPost.lua `AHPostHidden`), newest first,
-- each by the name its row drew, and Show again for the one picked. What the player wrote,
-- not a setting: no registry entry holds it, so Restore defaults never reaches it.
grid.hidden = {
    -- The list's width: the Bag highlight list's, and up to a long version name's where the
    -- row has room for it with Show again beside it.
    WIDTH = 216, WIDTH_MAX = 320,
}

function grid.hidden.offered()
    if type(BBB.AHPostHidden) ~= "function" or type(BBB.AHPostShowAgain) ~= "function" then
        return false
    end
    local version = grid.prefs.ask("GetGameVersion")
    return version == "retail" or version == "forever"
end

-- A name the game has not given yet repaints the group when it arrives.
function grid.hidden.arrived()
    local section = window and window._sections and window._sections.settings
    local panel = type(section) == "table" and section.auctioning or nil
    if type(panel) == "table" then grid.hidden.paint(panel) end
end

-- An entry's name: its version's whole name, else the item's, with its item level where
-- the level is what tells this entry apart (Retail gear keyed by its level).
function grid.hidden.name(entry)
    local name = nil
    local suffix = tonumber(entry.suffix) or 0
    if suffix > 0 then
        name = grid.prefs.ask("ItemVersionName", entry.itemId, entry.suffix)
    end
    if type(name) ~= "string" or name == "" then
        name = UI.ItemName(entry.itemId, grid.hidden.arrived)
    end
    if type(name) ~= "string" or name == "" then
        name = BBB.FormatLabel("AUC_POSTED_ITEM_FALLBACK", "Item %d", entry.itemId)
    end
    if suffix == 0 and tonumber(entry.level) ~= nil then
        name = BBB.FormatLabel("UI_SETTINGS_HIDDEN_LEVEL", "%s, item level %d", name,
            entry.level)
    end
    return name
end

-- The list as the lane holds it, the player's pick kept while it is still hidden, else
-- the newest; with none, the list says so in its field and both controls grey.
function grid.hidden.paint(panel)
    local drop = panel and panel.hidden
    if drop == nil then return false end
    local list = grid.prefs.ask("AHPostHidden")
    if type(list) ~= "table" then list = {} end
    local items, picked = {}, nil
    for i = #list, 1, -1 do
        local entry = list[i]
        items[#items + 1] = { id = entry.identity, untrusted = grid.hidden.name(entry),
            item = grid.prefs.ask("ItemVersionString", entry.itemId, entry.suffix)
                or entry.itemId }
        if entry.identity == panel._hiddenPick then picked = entry.identity end
    end
    drop:SetItems(items, picked or (items[1] and items[1].id))
    local any = #items > 0
    drop:SetUIEnabled(any)
    panel.showAgain:SetUIEnabled(any)
    return true
end

function grid.hidden.show(panel)
    local ok, identity = pcall(panel.hidden.Selected, panel.hidden)
    if not ok or type(identity) ~= "string" then return false end
    panel._hiddenPick = nil
    local called, done = pcall(BBB.AHPostShowAgain, BBB, identity)
    grid.hidden.paint(panel)
    return called and done == true
end

-- The row a row gap under what stands above it: its label in the tab's column, the list
-- in the control column, Show again beside it or under it where the row has no room.
-- Answers the row's foot.
function grid.hidden.layout(section, panel, y, width)
    if panel.hidden == nil then return y end
    local gapY, gapX = themeSpace("sm", 4), themeSpace("md", 8)
    local rowH = grid.controlHeight()
    local column = labelColumn(section)
    y = y + gapY
    local showW = panel.showAgain:FitWidth()
    local wide = math.max(math.min(grid.hidden.WIDTH_MAX, width - column - gapX - showW),
        grid.hidden.WIDTH)
    wide = math.max(math.min(wide, width - column), UI.WINDOW_HIT_TARGET)
    if panel._hiddenWide ~= wide then
        panel._hiddenWide = wide
        call(panel.hidden, "SetWidth", wide)
    end
    placeAt(panel.hiddenLabel, "LEFT", panel, 0, y + rowH / 2)
    placeAt(panel.hidden, "LEFT", panel, column, y + rowH / 2)
    local x = column + wide + gapX
    if x + showW > width then
        y = y + rowH + gapY
        x = column
    end
    placeAt(panel.showAgain, "LEFT", panel, x, y + rowH / 2)
    return y + rowH
end

-- The row's controls on the Auctioning group, where offered; nothing at all elsewhere.
function grid.hidden.build(section, panel)
    if not grid.hidden.offered() then return false end
    local height = grid.controlHeight()
    panel.hidden = UI.Dropdown(panel, {
        dynamic = true, width = grid.hidden.WIDTH, height = height,
        emptyText = TEXT.hiddenNone,
        onSelect = function(id) panel._hiddenPick = id end,
    })
    panel.showAgain = UI.Button(panel, { kind = "secondary", fit = true, height = height,
        onClick = function() grid.hidden.show(panel) end })
    if not (panel.hidden and panel.showAgain) then
        call(panel.hidden, "Hide")
        call(panel.showAgain, "Hide")
        panel.hidden, panel.showAgain = nil, nil
        return false
    end
    panel.showAgain:SetWords(TEXT.hiddenShow)
    panel.hiddenLabel = rowLabel(panel, TEXT.hidden)
    grid.prefs.addLabel(section, "auction", panel.hiddenLabel)
    grid.hidden.paint(panel)
    return true
end


-- THE LOCKED ITEMS, the one group of a tab of its own where ItemLock.lua loads: the lock's
-- own switch, then every lock on a list that takes the tab's free height, carried first and
-- then by name, each row its item, its stack's count, where it is and its own Unlock; under
-- the list Unlock all and, while a lock is not in the bags, a press for those, each asking
-- before it acts; last the put-back's switch. With the lock off and no lock, the switch alone.
-- No row repeats the tab's word. The locks are
-- what the player made, not a setting: Restore defaults reaches the switches, registry
-- entries, and never a lock.
grid.lock = {
    -- The list's least height in rows: under it the page scrolls rather than the list.
    MIN_ROWS = 3,
    -- An asking press's second press counts after a double-click's span and not long after
    -- the first (VendorHistory.lua's clear); a row drawn for another lock takes no press for
    -- that span after, the player not having seen it yet.
    AGAIN_MIN = 0.4, AGAIN_MAX = 10,
}

function grid.lock.api()
    local api = BBB.ItemLock
    if type(api) ~= "table" then return nil end
    for _, name in ipairs({ "entries", "release", "releaseAway", "releaseAll", "readOnly",
        "onChange" }) do
        if type(api[name]) ~= "function" then return nil end
    end
    return api
end

function grid.lock.offered() return grid.lock.api() ~= nil end

-- Whether the lock is switched on; off, every press under its switch greys.
function grid.lock.on(api)
    if type(api.enabled) ~= "function" then return true end
    local ok, on = pcall(api.enabled)
    return not ok or on ~= false
end

-- The reason a press under the switch gives while it is off, as a switch that needs another does.
function grid.lock.needs()
    local def = grid.prefs.ask("PreferenceInfo", "bags.lockEnabled")
    local ok, words = pcall(type(def) == "table" and def.text or nil)
    return TEXT.needs(ok and type(words) == "string" and words or "bags.lockEnabled")
end

-- The press that starts and ends the lock mode (ItemLockReach.lua), a row of its own under the
-- lock's switch that stands whatever bags are open: the same mode for everyone, shown by the bag
-- window's own button where one is open. "Lock items", and "Done" while the mode is on, as wide
-- as the wider word; greyed with its reason where the mode cannot start (the lock switched off
-- among them). The mode's changes, heard once a session, reach the press the tab now holds.
function grid.lock.modePress(panel)
    local reach = BBB.ItemLockReach
    if type(reach) ~= "table" or type(reach.toggle) ~= "function"
        or type(reach.state) ~= "function" or type(reach.onChange) ~= "function" then
        return nil
    end
    local press = UI.Button(panel, { kind = "secondary", height = grid.controlHeight(),
        onClick = function() pcall(reach.toggle, "settings") end })
    if press == nil then return nil end
    grid.lock.syncMode(press)
    if not grid.lock.modeHeard then
        grid.lock.modeHeard = pcall(reach.onChange, function()
            local section = window and window._sections and window._sections.settings
            local current = type(section) == "table" and type(section.locks) == "table"
                and section.locks.modePress or nil
            if current ~= nil then grid.lock.syncMode(current) end
            grid.lock.changed()
        end)
    end
    return press
end

-- The press as the mode stands: its word, its width and its reason.
function grid.lock.syncMode(press)
    local reach = BBB.ItemLockReach
    local ok, on, _, why = pcall(reach.state)
    if not ok then on, why = false, nil end
    local rest = function() return label("ITEM_LOCK_MODE", "Lock items") end
    local done = function() return label("ITEM_LOCK_DONE", "Done") end
    press:SetWords(done)
    local wide = press:FitWidth()
    press:SetWords(rest)
    wide = math.max(wide, press:FitWidth())
    if on then press:SetWords(done) end
    call(press, "SetWidth", wide)
    local api = grid.lock.api()
    local readOk, readOnly = true, false
    if api ~= nil then readOk, readOnly = pcall(api.readOnly) end
    readOnly = not readOk or readOnly == true
    if on then
        press:SetReason(nil)
    elseif readOnly or (api ~= nil and not grid.lock.on(api)) then
        grid.lock.reason(press, api == nil or grid.lock.on(api), readOnly)
    elseif type(why) == "function" then
        -- The mode's own words for what stops it, resolved at the hover.
        press:SetReason("ITEM_LOCK_MODE", why)
    else
        press:SetReason(nil)
    end
    call(press, press._lockHidden and "Hide" or "Show")
end

function grid.lock.now()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if ok and type(value) == "number" and value == value then return value end
    return nil
end

function grid.lock.rowHeight() return grid.controlHeight() end

-- A name or a quality the client gave late repaints the list.
function grid.lock.arrived() grid.lock.changed() end

-- The item a lock names: its key's id, else its link's.
function grid.lock.idOf(entry)
    local key = entry.key
    local id = tonumber(key) or (type(key) == "string" and tonumber(key:match("^i:(%d+)")))
    if id == nil and type(entry.link) == "string" then
        id = tonumber(entry.link:match("item:(%d+)"))
    end
    return id
end

-- The name the stack's link carries, else the item's once the client has it; nil until then.
function grid.lock.name(entry, id)
    local name = type(entry.link) == "string" and entry.link:match("|h%[(.-)%]|h") or nil
    if type(name) == "string" and name ~= "" then return name end
    if id == nil then return nil end
    name = UI.ItemName(id, grid.lock.arrived)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- The item's quality as the client answers it; nil until it does.
function grid.lock.quality(id)
    local ns = _G.C_Item
    local read = id ~= nil and type(ns) == "table" and ns.GetItemQualityByID or nil
    if type(read) ~= "function" then return nil end
    local ok, value = pcall(read, id)
    value = ok and BBB.PlainValue(value) or nil
    if type(value) == "number" then return value end
    UI.ItemName(id, grid.lock.arrived)
    return nil
end

-- Carried before not in the bags, each by name, one the client has not named after those it
-- has, then the store's own order.
function grid.lock.before(a, b)
    if a.away ~= b.away then return b.away end
    if (a.sortName == nil) ~= (b.sortName == nil) then return a.sortName ~= nil end
    if a.sortName ~= b.sortName then return a.sortName < b.sortName end
    return a.order < b.order
end

-- The locks as the list draws them, each with the count its lock last saw.
function grid.lock.model(api)
    local ok, list = pcall(api.entries)
    if not ok or type(list) ~= "table" then list = {} end
    local models = {}
    for i = 1, #list do
        local entry = list[i]
        if type(entry) == "table" and type(entry.guid) == "string" then
            local id = grid.lock.idOf(entry)
            local name = grid.lock.name(entry, id)
            models[#models + 1] = { guid = entry.guid, id = id, name = name,
                sortName = name and name:lower(), quality = grid.lock.quality(id),
                link = type(entry.link) == "string" and entry.link or nil,
                away = entry.away == true, count = tonumber(entry.count), order = i }
        end
    end
    table.sort(models, grid.lock.before)
    return models
end

-- The locks a press of `which` would unlock among `entries`: every one, or those not in the
-- bags; how many, and one string naming exactly which.
function grid.lock.setOf(entries, which)
    local guids = {}
    for _, entry in ipairs(entries) do
        if type(entry) == "table" and type(entry.guid) == "string"
            and (which ~= "away" or entry.away == true) then
            guids[#guids + 1] = entry.guid
        end
    end
    table.sort(guids)
    return #guids, table.concat(guids, "\n")
end

-- The same, as the locks stand now.
function grid.lock.liveSet(api, which)
    local ok, list = pcall(api.entries)
    if not ok or type(list) ~= "table" then return -1, nil end
    return grid.lock.setOf(list, which)
end

-- One row of the list, built the first time the list is that long and kept after: the item
-- (its icon, its name in its quality's ink, its tooltip on hover), the stack's count, where it
-- is, its Unlock; every other row striped, as the help list's.
function grid.lock.row(panel, index)
    local row = panel.rows[index]
    if row ~= nil then return row end
    local list = panel.list
    row = UI.Frame(list:Host(), {})
    if row == nil then return nil end
    row.item = UI.ItemCell(row, {})
    row.count = UI.Value(row, { font = "body", color = "text.mid" })
    row.place = UI.Label(row, { font = "body", color = "text.mid" })
    row.unlock = UI.Button(row, { kind = "ghost", fit = true,
        height = grid.lock.rowHeight() - 2 * themeSpace("xs", 2),
        onClick = function() grid.lock.releaseRow(panel, row) end })
    if not (row.item and row.count and row.place and row.unlock) then
        call(row, "Hide")
        return nil
    end
    row.unlock:SetWords(TEXT.lockRelease)
    local material = UI.Material
    if type(material) == "table" and type(material.wash) == "function" then
        local ok, band = pcall(material.wash, row, { token = "bg.row", blend = "BLEND",
            shown = false })
        if ok and type(band) == "table" then row.band = band end
    end
    list:Add(row, { height = grid.lock.rowHeight() })
    panel.rows[index] = row
    return row
end

function grid.lock.bind(row, model, index)
    if row.guid ~= nil and row.guid ~= model.guid then row._lockBoundAt = grid.lock.now() end
    row.guid = model.guid
    row.item:BindItem(model.id, model.name, model.quality, model.link)
    if model.count ~= nil and model.count > 1 then
        row.count:SetNumber(model.count)
    else
        row.count:Clear()
    end
    row.place:SetResolver(model.away and TEXT.lockAway or TEXT.lockBags)
    if row.band ~= nil then row.band:SetShown(index % 2 == 0) end
    call(row, "Show")
end

function grid.lock.unbind(row)
    row.guid, row._lockBoundAt = nil, nil
    row.item:SetItem(nil)
    row.count:Clear()
    row.place:Clear()
    call(row, "Hide")
end

-- The columns the rows share, measured on the rows drawn: from the row's right its Unlock, the
-- widest place, the widest count, and the item in the rest.
function grid.lock.placeColumns(panel, n)
    local gap, pad = themeSpace("md", 8), themeSpace("sm", 4)
    local countW, placeW = 0, 0
    for i = 1, n do
        local row = panel.rows[i]
        countW = math.max(countW, math.ceil(UI.TextWidth(row.count, 0)))
        placeW = math.max(placeW, math.ceil(UI.TextWidth(row.place, 0)))
    end
    for i = 1, n do
        local row = panel.rows[i]
        local pressW = row.unlock:FitWidth()
        local rowH = grid.lock.rowHeight()
        local shape = ("%d/%d/%d/%d"):format(countW, placeW, pressW, rowH)
        if row._lockShape ~= shape then
            row._lockShape = shape
            call(row.unlock, "ClearAllPoints")
            call(row.unlock, "SetPoint", "RIGHT", row, "RIGHT", -pad, 0)
            call(row.place, "ClearAllPoints")
            call(row.place, "SetPoint", "RIGHT", row.unlock, "LEFT", -gap, 0)
            call(row.place, "SetWidth", placeW)
            call(row.count, "ClearAllPoints")
            call(row.count, "SetPoint", "RIGHT", row.place, "LEFT", countW > 0 and -gap or 0, 0)
            call(row.count, "SetWidth", countW)
            call(row.item, "ClearAllPoints")
            call(row.item, "SetPoint", "LEFT", row, "LEFT", pad, 0)
            call(row.item, "SetPoint", "RIGHT", row.count, "LEFT", -gap, 0)
            -- The row's height: its hover is a target the pointer finds.
            call(row.item, "SetHeight", rowH)
        end
    end
end

-- A press under the switch greys with the store's reason, or the switch's, or is offered.
function grid.lock.reason(press, on, readOnly)
    if readOnly then
        press:SetReason("ITEM_LOCK_CHAT_READ_ONLY",
            "Locked items were saved by a newer version. Update to change them.")
    elseif not on then
        press:SetReason("UI_SETTINGS_NEEDS", grid.lock.needs)
    else
        press:SetReason(nil)
    end
end

-- Unlock all while any lock stands, the press for the locks not in the bags while one is
-- away: each says its question in the danger register while it asks. A press that does not
-- apply holds no words.
function grid.lock.paintPresses(panel)
    local armed = panel._armed
    local specs = {
        { press = panel.unlockAll, which = "all", count = panel._lockCount or 0,
          rest = TEXT.lockReleaseAll, ask = TEXT.lockAgainAll },
        { press = panel.unlockAway, which = "away", count = panel._lockAway or 0,
          rest = TEXT.lockReleaseAway, ask = TEXT.lockAgainAway },
    }
    for _, spec in ipairs(specs) do
        local press, count = spec.press, spec.count
        if count > 0 then
            press._lockRest = function() return spec.rest(count) end
            press._lockAsk = function() return spec.ask(count) end
            press._lockAsking = armed ~= nil and armed.which == spec.which
            press:SetWords(press._lockAsking and press._lockAsk or press._lockRest)
            press:SetKind(press._lockAsking and "danger" or "secondary")
            grid.lock.reason(press, panel._lockOn ~= false, panel._lockReadOnly == true)
            call(press, "Show")
        else
            press._lockRest, press._lockAsk, press._lockAsking = nil, nil, nil
            press:SetWords(nil)
            press:SetKind("secondary")
            call(press, "Hide")
        end
    end
    grid.lock.fitPresses(panel)
end

-- Each shown press as wide as the wider of its two words as they measure now, so it stands
-- still when it asks.
function grid.lock.fitPresses(panel)
    for _, press in ipairs({ panel.unlockAll, panel.unlockAway }) do
        if press._lockRest ~= nil then
            press:SetWords(press._lockAsk)
            local wide = press:FitWidth()
            press:SetWords(press._lockRest)
            press._lockWide = math.max(wide, press:FitWidth())
            if press._lockAsking then press:SetWords(press._lockAsk) end
            call(press, "SetWidth", press._lockWide)
        end
    end
end

-- The list as the locks stand: a row each, or "None" and how a lock is made; every press
-- greyed with its reason while the lock is off or its store a newer version's. A question
-- whose count moved, or that can no longer be answered, stands down.
function grid.lock.paint(panel)
    local api = grid.lock.api()
    if panel == nil or panel.list == nil or api == nil then return false end
    panel._dirty = nil
    local models = grid.lock.model(api)
    local on = grid.lock.on(api)
    local readOk, readOnly = pcall(api.readOnly)
    readOnly = not readOk or readOnly == true
    local sets = {}
    for _, which in ipairs({ "all", "away" }) do
        local count, key = grid.lock.setOf(models, which)
        sets[which] = { count = count, key = key }
    end
    panel._lockSets = sets
    panel._lockCount, panel._lockAway = sets.all.count, sets.away.count
    panel._lockOn, panel._lockReadOnly = on, readOnly
    local armed = panel._armed
    if armed ~= nil and (readOnly or not on or armed.key ~= sets[armed.which].key) then
        panel._armed = nil
    end
    local n = 0
    for i, model in ipairs(models) do
        local row = grid.lock.row(panel, i)
        if row == nil then break end
        grid.lock.bind(row, model, i)
        grid.lock.reason(row.unlock, on, readOnly)
        n = i
    end
    for i = n + 1, #panel.rows do grid.lock.unbind(panel.rows[i]) end
    panel._rowsShown = n
    -- The lock off and none made: the switch alone, no list and no press.
    local front = not on and n == 0
    panel._lockFront = front
    call(panel.well, front and "Hide" or "Show")
    local mode = panel.modePress
    if mode ~= nil then
        mode._lockHidden = front
        call(mode, front and "Hide" or "Show")
    end
    if n == 0 and not front then
        panel.none:SetResolver(TEXT.hiddenNone)
        call(panel.none, "Show")
        panel.howTo:SetResolver(TEXT.lockNone)
        call(panel.howTo, "Show")
    else
        panel.none:Clear()
        call(panel.none, "Hide")
        panel.howTo:Clear()
        call(panel.howTo, "Hide")
    end
    grid.lock.paintPresses(panel)
    return true
end

-- A change to the locks or their switch: the list repainted once, on the next frame, and the
-- page laid out again while it shows; out of sight, when it next does.
function grid.lock.changed()
    if grid.lock.due then return end
    if BBB.ClientAfter(0, grid.lock.turn) then
        grid.lock.due = true
    else
        grid.lock.turn()
    end
end

function grid.lock.turn()
    grid.lock.due = false
    local section = window and window._sections and window._sections.settings
    local panel = type(section) == "table" and section.locks or nil
    if type(panel) ~= "table" or panel.list == nil then return end
    if call(panel, "IsVisible") ~= true then
        panel._dirty = true
        return
    end
    grid.lock.paint(panel)
    if type(section.Reflow) == "function" then section:Reflow() end
end

-- A question no longer on screen stands down.
function grid.lock.disarm(panel)
    if panel._armed == nil then return end
    panel._armed = nil
    grid.lock.paintPresses(panel)
end

-- One lock's own Unlock, on the lock the row was drawn for, nothing where that lock is gone.
-- A row drawn for another lock moments ago takes no press: the player cannot have seen it.
function grid.lock.releaseRow(panel, row)
    local api = grid.lock.api()
    local guid = row and row.guid
    if api == nil or type(guid) ~= "string" then return false end
    local now, drawn = grid.lock.now(), row._lockBoundAt
    if now ~= nil and drawn ~= nil and now - drawn < grid.lock.AGAIN_MIN then return false end
    grid.lock.disarm(panel)
    local ok, done = pcall(api.release, guid)
    grid.lock.changed()
    return ok and done == true
end

-- Every lock, or every lock not in the bags, each with one change notice; how many went.
function grid.lock.releaseAll(api, which)
    local ok, n = pcall(which == "away" and api.releaseAway or api.releaseAll)
    return ok and tonumber(n) or 0
end

-- A press of Unlock all or of the press for the locks not in the bags: the first asks about
-- the locks the list shows; the second acts on exactly those, or, where they are no longer
-- the ones a press would unlock, asks again about the ones that are. One within a
-- double-click of the question is that same press, one long after it asks again. Answers how
-- many it unlocked.
function grid.lock.ask(panel, which)
    local api = grid.lock.api()
    if api == nil then return 0 end
    local shown = (panel._lockSets or {})[which] or { count = 0 }
    local now, armed = grid.lock.now(), panel._armed
    local same = armed ~= nil and armed.which == which and armed.key == shown.key
    local age = (same and armed.at ~= nil and now ~= nil) and (now - armed.at) or nil
    if shown.count <= 0 then
        panel._armed = nil
    elseif same and age ~= nil and age < grid.lock.AGAIN_MIN then
        return 0
    elseif same and (age == nil or age <= grid.lock.AGAIN_MAX) then
        local count, key = grid.lock.liveSet(api, which)
        if key == armed.key then
            panel._armed = nil
            local done = grid.lock.releaseAll(api, which)
            grid.lock.paintPresses(panel)
            grid.lock.changed()
            return done
        end
        panel._armed = count > 0 and { which = which, at = now, key = key } or nil
    else
        panel._armed = { which = which, at = now, key = shown.key }
    end
    if panel._armed then
        UI.ExpireConfirmation(panel, grid.lock.AGAIN_MAX, function() grid.lock.disarm(panel) end)
    end
    grid.lock.paintPresses(panel)
    return 0
end

-- The page's height for this group, less the page's own padding at the depth its spacing
-- yields to (UI.Stack's), where the group stands alone on its tab; nil where every tab
-- shares one page.
function grid.lock.room(section)
    if grid.whole(section) or type(section.Height) ~= "function" then return nil end
    local height = tonumber(section:Height())
    if height == nil or height <= 0 then return nil end
    local pad = themeSpace("md", 8)
    if grid.yieldDepth(section) >= 2 then pad = math.min(pad, themeSpace("sm", 4)) end
    return height - 2 * pad
end

-- How tall a switch of the group stands at `width`: one row, or two where its words fold.
function grid.lock.switchHeight(check, width)
    local rowH = grid.controlHeight()
    return check:Measure() > width and 2 * rowH or rowH
end

-- A switch of the group on a row of its own at the group's edge, at `y`, folded onto a second
-- line where its words do not fit on one. Answers the row's foot.
function grid.lock.placeSwitch(panel, check, width, y)
    local need = check:Measure()
    local fold = need > width
    local h = grid.lock.switchHeight(check, width)
    call(check.caption, "SetWordWrap", fold)
    call(check.caption, "SetMaxLines", fold and 2 or 1)
    call(check, "SetHeight", h)
    call(check, "SetWidth", fold and math.max(width, UI.WINDOW_HIT_TARGET) or need)
    placeAt(check, "LEFT", panel, 0, y + h / 2)
    return y + h
end

-- The presses under the list on as many lines as the group's width asks; each line's presses.
function grid.lock.pressLines(panel, width)
    local lines, line, x = {}, nil, 0
    local gapX = themeSpace("md", 8)
    for _, press in ipairs({ panel.unlockAll, panel.unlockAway }) do
        if call(press, "IsShown") == true then
            local w = math.min(press._lockWide or 0, width)
            call(press, "SetWidth", w)
            if line == nil or x + w > width then
                line, x = {}, 0
                lines[#lines + 1] = line
            end
            line[#line + 1] = press
            x = x + w + gapX
        end
    end
    return lines
end

-- The list's well at `y`, `height` tall across the group, the rows inside it in from its
-- corners; with no row, "None" where the first row would stand and how a lock is made under it.
function grid.lock.placeList(panel, y, width, height)
    local well, list = panel.well, panel.list
    call(well, "ClearAllPoints")
    call(well, "SetPoint", "TOPLEFT", panel, "TOPLEFT", 0, -y)
    call(well, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", 0, -y)
    call(well, "SetHeight", height)
    if well.surface ~= nil then pcall(well.surface.Recut, well.surface) end
    local inset = grid.wellInset(well)
    if list._lockInset ~= inset then
        list._lockInset = inset
        call(list, "ClearAllPoints")
        call(list, "SetPoint", "TOPLEFT", well, "TOPLEFT", inset, -inset)
        call(list, "SetPoint", "BOTTOMRIGHT", well, "BOTTOMRIGHT", -inset, inset)
    end
    list:LayAt(width - 2 * inset, height - 2 * inset)
    if call(panel.none, "IsShown") ~= true then return end
    local x, rowH = inset + themeSpace("md", 8), grid.lock.rowHeight()
    placeAt(panel.none, "LEFT", panel, x, y + inset + rowH / 2)
    local howTo = panel.howTo
    howTo:SetTextWidth(math.max(width - 2 * x, 1))
    call(howTo, "ClearAllPoints")
    call(howTo, "SetPoint", "TOPLEFT", panel, "TOPLEFT", x, -(y + inset + rowH))
    call(howTo, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -x, -(y + inset + rowH))
end

-- The group, its height the page's whole where it stands alone on its tab: the lock's own
-- switch, the place of the mode's press, the list in the free height (never under its least),
-- the presses under it, the put-back's switch last, every row from the group's edge.
function grid.lock.layout(section, panel, width)
    if panel._dirty then grid.lock.paint(panel) end
    -- Measured here, so a font that moved lays every column and press out again.
    grid.lock.placeColumns(panel, panel._rowsShown or 0)
    grid.lock.fitPresses(panel)
    local gapY, gapX = themeSpace("sm", 4), themeSpace("md", 8)
    local rowH = grid.controlHeight()
    local y = grid.tabHead(section, panel)
    local foot = y
    local switch = panel.lockEnabled
    if switch ~= nil and switch.shown then
        foot = grid.lock.placeSwitch(panel, switch.check, width, y)
        y = foot + gapY
    end
    local back = panel.lockReturn
    if panel._lockFront then
        if back ~= nil then call(back.check, "Hide") end
        return foot
    end
    if back ~= nil and back.shown then call(back.check, "Show") end
    local mode = panel.modePress
    if mode ~= nil and call(mode, "IsShown") ~= false then
        placeAt(mode, "LEFT", panel, 0, y + rowH / 2)
        y = y + rowH + gapY
    end
    local lines = grid.lock.pressLines(panel, width)
    local below = #lines > 0 and #lines * (gapY + rowH) or 0
    local backH = (back ~= nil and back.shown) and grid.lock.switchHeight(back.check, width) or 0
    if backH > 0 then below = below + gapY + backH end
    local least = grid.lock.MIN_ROWS * grid.lock.rowHeight() + 2 * grid.wellInset(panel.well)
    local room = grid.lock.room(section)
    local listH = room ~= nil and math.max(least, room - y - below) or least
    grid.lock.placeList(panel, y, width, listH)
    y = y + listH
    for _, line in ipairs(lines) do
        y = y + gapY
        local x = 0
        for _, press in ipairs(line) do
            placeAt(press, "LEFT", panel, x, y + rowH / 2)
            x = x + (tonumber(call(press, "GetWidth")) or 0) + gapX
        end
        y = y + rowH
    end
    if backH > 0 then y = grid.lock.placeSwitch(panel, back.check, width, y + gapY) end
    return y
end

-- A switch of this group (Preferences.lua `bags.lockEnabled`, `bags.lockReturn`), or of
-- the tab `tab`, as a registry row, painted and written as every row is, with no label: the
-- tab's word names it.
function grid.lock.switch(section, panel, id, tab)
    local def = grid.prefs.ask("PreferenceInfo", id)
    if type(def) ~= "table" or def.kind ~= "toggle" then return nil end
    local row = { id = id, def = def, panel = panel, section = section, tab = tab or "locks",
        indent = 0 }
    row.check = checkRow(panel, def.text, false, function(on) grid.prefs.write(row, on) end)
    if row.check == nil then return nil end
    panel["pref:" .. id] = row.check
    grid.prefs.tip(row, row.check)
    section.prefRows[#section.prefRows + 1] = row
    section.prefById[id] = row
    return row
end

-- The group, where the lock loads; nil elsewhere.
function grid.lock.build(section, canvas)
    local api = grid.lock.api()
    if api == nil then return nil end
    local panel = titledPanel(canvas, grid.TAB_WORDS.locks)
    if panel == nil then return nil end
    panel.rows = {}
    panel.well = UI.Frame(panel, {})
    if panel.well ~= nil then
        panel.list = UI.Stack(panel.well, { scroll = true, gap = 0, padding = 0,
            scrollBand = "auto" })
        panel.none = UI.Label(panel.well, { font = "body", color = "text.low" })
        panel.howTo = sentence(panel.well, nil, "text.low")
    end
    local height = grid.controlHeight()
    panel.unlockAll = UI.Button(panel, { kind = "secondary", height = height,
        onClick = function() grid.lock.ask(panel, "all") end })
    panel.unlockAway = UI.Button(panel, { kind = "secondary", height = height,
        onClick = function() grid.lock.ask(panel, "away") end })
    if not (panel.list and panel.none and panel.howTo and panel.unlockAll and panel.unlockAway) then
        call(panel, "Hide")
        return nil
    end
    panel.well.surface = grid.surface(panel.well, "well", { sideDepth = "corner" })
    -- Asked to clip, as the page's own scroll frame is, on every client.
    if panel.list.scrollFrame then call(panel.list.scrollFrame, "SetClipsChildren", true) end
    panel.lockEnabled = grid.lock.switch(section, panel, "bags.lockEnabled")
    panel.modePress = grid.lock.modePress(panel)
    panel.lockReturn = grid.lock.switch(section, panel, "bags.lockReturn")
    call(panel, "HookScript", "OnHide", function() grid.lock.disarm(panel) end)
    function panel:ContentHeight()
        return grid.lock.layout(section, self, settingsWidth(section))
    end
    if not grid.lock.heard then
        grid.lock.heard = pcall(api.onChange, grid.lock.changed)
    end
    grid.lock.paint(panel)
    return panel
end

-- THE SECTIONS TAB (Retail and WoW Forever): the section the window opens on, then a switch
-- for each section the sidebar can show, Settings aside, in the sidebar's order. Registry
-- rows of their own page (Preferences.lua "sections"), so Restore defaults puts them back.
grid.navTab = {}

function grid.navTab.build(section, canvas)
    if BBB.FIRST_OPEN ~= true then return nil end
    local panel = titledPanel(canvas, grid.TAB_WORDS.sections)
    if panel == nil then return nil end
    panel.open = UI.Dropdown(panel, {
        dynamic = true, width = grid.hidden.WIDTH, height = grid.controlHeight(),
        onSelect = function(id) grid.prefs.ask("SetPreference", "nav.open", id) end,
    })
    if panel.open == nil then
        call(panel, "Hide")
        return nil
    end
    panel.openLabel = rowLabel(panel, TEXT.navOpen)
    panel.shownLabel = rowLabel(panel, TEXT.navShown)
    grid.prefs.addLabel(section, "sections", panel.openLabel)
    grid.prefs.addLabel(section, "sections", panel.shownLabel)
    panel.rows = {}
    for i = 1, #NAV do
        local id = NAV[i].id
        if grid.nav.IDS[id] then
            local row = grid.lock.switch(section, panel, "nav." .. id, "sections")
            if row ~= nil then panel.rows[#panel.rows + 1] = row end
        end
    end
    function panel:ContentHeight()
        return grid.navTab.layout(section, self, settingsWidth(section))
    end
    grid.navTab.paint(panel)
    return panel
end

-- The choice in force and what it may be: where the player left it, or a shown section.
function grid.navTab.paint(panel)
    panel.open:SetItems(grid.nav.choices(false),
        grid.prefs.ask("Preference", "nav.open") or grid.nav.LAST)
end

-- The fewest lines `checks` take in `room`, read down then across, and how wide each column is:
-- as its own widest words.
function grid.navTab.columns(checks, room, gap)
    for lines = 1, #checks do
        local widths, total = {}, -gap
        for i = 1, #checks do
            local across = math.ceil(i / lines)
            widths[across] = math.max(widths[across] or 0, checks[i]:Measure())
        end
        for i = 1, #widths do total = total + widths[i] + gap end
        if total <= room or lines == #checks then return lines, widths end
    end
    return 0, {}
end

-- The choice on the tab's first row, and the switches under it from the control column.
function grid.navTab.layout(section, panel, width)
    local gapY, gapX = themeSpace("sm", 4), themeSpace("lg", 12)
    local rowH = grid.controlHeight()
    local column = labelColumn(section)
    local room = math.max(width - column, UI.WINDOW_HIT_TARGET)
    local wide = math.min(grid.hidden.WIDTH, room)
    if panel._wide ~= wide then
        panel._wide = wide
        call(panel.open, "SetWidth", wide)
    end
    local y = layoutRow(panel, panel.openLabel, panel.open, column,
        grid.tabHead(section, panel)) + gapY
    local shown = {}
    for i = 1, #panel.rows do
        if panel.rows[i].shown then shown[#shown + 1] = panel.rows[i].check end
    end
    local lines, widths = grid.navTab.columns(shown, room, gapX)
    placeAt(panel.shownLabel, "LEFT", panel, 0, y + rowH / 2)
    local x = column
    for i = 1, #shown do
        local across, down = math.ceil(i / lines), (i - 1) % lines
        if down == 0 and across > 1 then x = x + widths[across - 1] + gapX end
        call(shown[i], "SetWidth", math.min(widths[across], room))
        placeAt(shown[i], "LEFT", panel, x, y + down * (rowH + gapY) + rowH / 2)
    end
    return y + lines * rowH + math.max(lines - 1, 0) * gapY
end

-- THE AUCTION HOUSE TABS (Retail and WoW Forever: DockTabs.lua's `dock.open` and `dock.order`):
-- the tab each visit to the house opens on, and the dock's tabs as a track whose picked tab the
-- two presses after it move one place. The pick is the control's own, never a setting: kept
-- across the page's repaints, let go at the build and at the tab's Restore defaults.
grid.dockTabs = { words = {} }

-- The word the dock's row draws for a tab, as a resolver, so a translation is followed.
function grid.dockTabs.word(id)
    local words = grid.dockTabs.words
    if words[id] == nil then
        words[id] = function() return UI.DockTabWord(id) end
    end
    return words[id]
end

function grid.dockTabs.build(section, canvas)
    local DT = BBB.DockTabs
    if BBB.FIRST_OPEN ~= true or type(DT) ~= "table" or type(UI.DockTabWord) ~= "function" then
        return nil
    end
    local panel = titledPanel(canvas, DT.TEXT.group)
    if panel == nil then return nil end
    local height = grid.controlHeight()
    panel.open = UI.Dropdown(panel, {
        dynamic = true, width = grid.hidden.WIDTH, height = height,
        onSelect = function(id) grid.prefs.ask("SetPreference", "dock.open", id) end,
    })
    local order = UI.Frame(panel, {})
    if order ~= nil then
        local chips = {}
        for i, id in ipairs(DT.DEFAULT) do chips[i] = { id = id, text = grid.dockTabs.word(id) } end
        order.chips = UI.ChipGroup(order, { chips = chips, height = height,
            onSelect = function() grid.dockTabs.presses(panel) end })
        order.left = UI.IconButton(order, { glyph = "chevronLeft", size = height, kind = "secondary",
            tooltipFn = DT.TEXT.left, onClick = function() grid.dockTabs.move(panel, -1, "left") end })
        order.right = UI.IconButton(order, { glyph = "chevronRight", size = height,
            kind = "secondary", tooltipFn = DT.TEXT.right,
            onClick = function() grid.dockTabs.move(panel, 1, "right") end })
    end
    if not (panel.open and order and order.chips and order.left and order.right) then
        call(panel, "Hide")
        return nil
    end
    panel.order, order._tabsShown = order, {}
    order.chips:Select(nil, true)
    panel.openLabel = rowLabel(panel, DT.TEXT.open)
    panel.orderLabel = rowLabel(panel, DT.TEXT.order)
    grid.prefs.addLabel(section, "sections", panel.openLabel)
    grid.prefs.addLabel(section, "sections", panel.orderLabel)
    function panel:ContentHeight()
        return grid.dockTabs.layout(section, self, settingsWidth(section))
    end
    grid.dockTabs.paint(panel)
    return panel
end

-- The settings as they stand: the default tab's choices and its choice, the track in the order in force
-- showing the tabs the dock has, the pick kept where its tab still shows. Answers whether the
-- group shows.
function grid.dockTabs.paint(panel)
    local DT = BBB.DockTabs
    local order = panel.order
    local chips = order.chips
    local shown = grid.prefs.ask("PreferenceOffered", "dock.order") == true
    if panel._offered ~= shown then
        panel._offered = shown
        -- A group may be built with no heading or label of its own.
        local words = { heading = DT.TEXT.group, openLabel = DT.TEXT.open, orderLabel = DT.TEXT.order }
        for key, resolver in pairs(words) do
            local region = panel[key]
            if region ~= nil then
                if shown then region:SetResolver(resolver) else region:Clear() end
            end
        end
        if not shown then chips:Select(nil, true) end
    end
    if not shown then return false end
    local info = grid.prefs.ask("PreferenceInfo", "dock.open")
    local ok, choices = false, nil
    if type(info) == "table" and type(info.choices) == "function" then
        ok, choices = pcall(info.choices, BBB)
    end
    local items = {}
    for _, choice in ipairs(ok and type(choices) == "table" and choices or {}) do
        items[#items + 1] = { id = choice.id,
            text = choice.id == DT.LAST and DT.TEXT.openLast or grid.dockTabs.word(choice.id) }
    end
    panel.open:SetItems(items, grid.prefs.ask("Preference", "dock.open") or DT.DEFAULT_OPEN)
    local on = {}
    for _, id in ipairs(UI.DockTabIds() or {}) do on[id] = true end
    local list, placed = {}, {}
    local inForce = grid.prefs.ask("Preference", "dock.order")
    for _, id in ipairs(type(inForce) == "table" and inForce or {}) do
        if chips:Chip(id) ~= nil and not placed[id] then
            list[#list + 1], placed[id] = id, true
        end
    end
    for _, id in ipairs(DT.DEFAULT) do
        if not placed[id] then list[#list + 1] = id end
    end
    chips:SetOrder(list)
    for _, id in ipairs(DT.DEFAULT) do
        if order._tabsShown[id] ~= (on[id] == true) then
            order._tabsShown[id] = on[id] == true
            chips:SetChipShown(id, on[id] == true)
        end
    end
    local picked = chips:Selected()
    if picked ~= nil and not on[picked] then chips:Select(nil, true) end
    chips:Refresh()
    grid.dockTabs.presses(panel)
    return true
end

-- The order in force and where the picked tab stands in it, or nil while none is picked.
function grid.dockTabs.at(panel)
    local picked = panel.order.chips:Selected()
    local list = grid.prefs.ask("Preference", "dock.order")
    if picked == nil or type(list) ~= "table" then return list, nil end
    for i = 1, #list do
        if list[i] == picked then return list, i end
    end
    return list, nil
end

-- Each press live where the picked tab has a tab of the track on that side, else greyed with why.
function grid.dockTabs.presses(panel)
    local DT = BBB.DockTabs
    local order = panel.order
    local list, at = grid.dockTabs.at(panel)
    if at == nil then
        order.left:SetReason("UI_SETTINGS_DOCK_TABS_PICK", DT.TEXT.pick)
        order.right:SetReason("UI_SETTINGS_DOCK_TABS_PICK", DT.TEXT.pick)
        return
    end
    local chips = order.chips
    if list[at - 1] ~= nil and chips:Chip(list[at - 1]) ~= nil then
        order.left:SetReason(nil)
    else
        order.left:SetReason("UI_SETTINGS_DOCK_TABS_FIRST", DT.TEXT.first)
    end
    if list[at + 1] ~= nil and chips:Chip(list[at + 1]) ~= nil then
        order.right:SetReason(nil)
    else
        order.right:SetReason("UI_SETTINGS_DOCK_TABS_LAST", DT.TEXT.last)
    end
end

-- The picked tab one place toward `step` among the tabs shown, written as the new order: the
-- setting's own apply moves the open dock's row, and the page's repaint keeps the pick. The
-- press `side` names answers in its open hover, which says why once the move greyed it.
function grid.dockTabs.move(panel, step, side)
    local list, at = grid.dockTabs.at(panel)
    local to = at ~= nil and at + step or nil
    if to == nil or list[to] == nil or panel.order.chips:Chip(list[to]) == nil then return false end
    list[at], list[to] = list[to], list[at]
    local moved = grid.prefs.ask("SetPreference", "dock.order", list) == true
    if side ~= nil and type(UI.RefreshTooltip) == "function" then
        UI.RefreshTooltip(panel.order[side])
    end
    return moved
end

function grid.dockTabs.unpick(panel)
    if panel ~= nil then panel.order.chips:Select(nil, true) end
end

-- The default tab on the group's first row; the track and its two presses beside the order's label in the
-- control column, else on a line of their own from the group's edge, the presses on the line under
-- the track, from where it starts, where they still do not fit. The control frame holds them all.
function grid.dockTabs.layout(section, panel, width)
    local gapY, gapX, pair = themeSpace("sm", 4), themeSpace("lg", 12), themeSpace("sm", 4)
    local rowH = grid.controlHeight()
    local column = labelColumn(section)
    local wide = math.min(grid.hidden.WIDTH, math.max(width - column, UI.WINDOW_HIT_TARGET))
    if panel._wide ~= wide then
        panel._wide = wide
        call(panel.open, "SetWidth", wide)
    end
    local y = layoutRow(panel, panel.openLabel, panel.open, column, grid.groupHead(panel)) + gapY
    local order = panel.order
    placeAt(panel.orderLabel, "LEFT", panel, 0, y + rowH / 2)
    local track, presses = order.chips:Layout(), 2 * rowH + pair
    local x, line = column, y
    if x + track + gapX + presses > width then x, line = 0, y + rowH end
    local px, pressLine = x + track + gapX, line
    if px + presses > width then px, pressLine = x, line + rowH + gapY end
    local right = math.max(x + track, px + presses)
    local foot = pressLine + rowH
    call(order, "SetSize", right - x, foot - line)
    placeAt(order, "TOPLEFT", panel, x, line)
    placeAt(order.chips, "TOPLEFT", order, 0, 0)
    placeAt(order.left, "TOPLEFT", order, px - x, pressLine - line)
    placeAt(order.right, "TOPLEFT", order, px - x + rowH + pair, pressLine - line)
    return foot
end

-- THE HELP LIST: the command (or the binding's label) in text.hi, what it does in text.mid
-- in a column after the longest. Each entry is [key region, meaning block], under
-- `help.<name>Key` and `help.<name>`. The bindings' second row has an empty key: it says
-- where the first row's two are set.
local HELP_ROWS = { "slash", "slashHelp", "status", "autoscan", "tooltip", "bags", "peers",
    "binding", "bindingWhere" }
-- Statements about THIS client, each shown only while true, under their own
-- "does without" heading that shows only while one of them does.
local WITHOUT_LINES = { "noEscape", "noMinimap", "themeNotes" }

-- THE GAME'S OWN KEY PAGE, opened at the section our bindings stand in, on Retail and WoW
-- Forever where the client has it: the player sets the key there, the addon never one. The
-- game opens no options in a fight, so the press is greyed then.
grid.keys = {}

function grid.keys.page()
    local settings = BBB.FIRST_OPEN == true and rawget(_G, "Settings") or nil
    if type(settings) ~= "table" or type(settings.OpenToCategory) ~= "function" then return nil end
    return settings.OpenToCategory, BBB.PlainValue(settings.KEYBINDINGS_CATEGORY_ID)
end

-- The section's name as the page lists it: the category's global string, else its own name.
function grid.keys.section()
    local count = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetNumBindings")))
    for i = 1, type(count) == "number" and count or 0 do
        local ok, action, category = BBB.ClientCallAll(rawget(_G, "GetBinding"), i)
        category = ok and BBB.PlainValue(action) == "BBB_PRESS_AUCTION_BAR" and BBB.PlainValue(category) or nil
        if type(category) == "string" then
            local name = rawget(_G, category)
            return type(name) == "string" and name or category
        end
    end
    return nil
end

-- The section to unfold on that page and the names our two rows have there, for the press's
-- hover: the page closes this window, and heads our rows with no name.
function grid.keys.rows()
    local rows = tostring(rawget(_G, "BINDING_NAME_BBB_TOGGLE_WINDOW")) .. BBB.JoinSeparator()
        .. tostring(rawget(_G, "BINDING_NAME_BBB_PRESS_AUCTION_BAR"))
    local section = grid.keys.section()
    return section and BBB.FormatLabel("MARKET_CATEGORY_SUB", "%s: %s", section, rows) or rows
end

function grid.keys.open()
    local open, id = grid.keys.page()
    if id == nil or inCombat() then return end
    pcall(open, id, grid.keys.section())
end

function grid.keys.paint(help)
    if type(help) == "table" and help.setKeys ~= nil then
        help.setKeys:SetReason(inCombat() and "IN_COMBAT" or nil)
    end
end

-- A row's meaning from `x` to `pad` short of the group's right edge, folded there;
-- answers the height it takes.
function grid.placeRowText(block, panel, x, y, width, pad)
    if block == nil then return 0 end
    block:SetTextWidth(math.max(width - x - pad, 1))
    call(block, "ClearAllPoints")
    call(block, "SetPoint", "TOPLEFT", panel, "TOPLEFT", x, -y)
    call(block, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -pad, -y)
    return block:ContentHeight()
end

-- A row's stripe across the group from `y`, `h` tall, `inset` in from each side, shown or
-- put away.
function grid.placeBand(band, panel, y, h, shown, inset)
    if band == nil then return end
    local region = band.regions and band.regions[1]
    inset = inset or 0
    if region ~= nil and h > 0 then
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", panel, "TOPLEFT", inset, -y)
        call(region, "SetPoint", "BOTTOMRIGHT", panel, "TOPRIGHT", -inset, -(y + h))
    end
    band:SetShown(shown and h > 0)
end

-- How far a stripe stands in from a well's sides, as the list kit's row grounds do: the
-- well's corner as cut, so no square stripe crosses a rounded corner; a pixel on the flat arm.
function grid.wellInset(well)
    local surface = well and well.surface
    if type(surface) ~= "table" then return 0 end
    local fill = not surface.flat and type(surface.parts) == "table" and surface.parts.fill or nil
    local corner = fill and tonumber(fill.corner) or nil
    if corner ~= nil and corner > 0 then return corner end
    return 1 / grid.ratio(well)
end

-- THE COMMAND ROWS ON THE LIST KIT'S ROWS: a well under them, each row its words and the
-- gap the list always kept between rows (so the page is as tall as it was), the words
-- centred in it, and every other row striped, as a list on its own floor stripes its rows;
-- a row with no key goes on the row above (the bindings' second line). A row its command
-- does not answer here takes no room and no stripe. Answers the well's foot.
function grid.layoutHelpRows(panel, valueX, width, y, pad)
    local gap = themeSpace("sm", 4)
    local top, ordinal = y, 0
    for _, name in ipairs(HELP_ROWS) do
        local key, meaning = panel[name .. "Key"], panel[name]
        local keyH = key and call(key, "IsShown") ~= false and UI.TextHeight(key, 0) or 0
        local tall = math.max(keyH,
            grid.placeRowText(meaning, panel, valueX, y + gap / 2, width, pad))
        placeAt(key, "TOPLEFT", panel, pad, y + gap / 2)
        if name == "bindingWhere" and panel.setKeys ~= nil then
            -- Clear of the well's foot, which it stands on.
            tall = grid.controlHeight() + gap
            placeAt(panel.setKeys, "TOPLEFT", panel, valueX, y + gap / 2)
        end
        local h = tall > 0 and (tall + gap) or 0
        if h > 0 and (keyH > 0 or ordinal == 0) then ordinal = ordinal + 1 end
        local band = panel[name .. "Band"]
        if band ~= nil then band.helpY, band.helpH, band.helpOn = y, h, ordinal % 2 == 1 end
        y = y + h
    end
    local well = panel.commands
    if well ~= nil then
        call(well, "ClearAllPoints")
        call(well, "SetPoint", "TOPLEFT", panel, "TOPLEFT", 0, -top)
        call(well, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", 0, -top)
        call(well, "SetHeight", math.max(y - top, 1))
        if well.surface ~= nil then pcall(well.surface.Recut, well.surface) end
    end
    -- The stripes after the well's cut, at the corner it now has.
    local inset = grid.wellInset(well)
    for _, name in ipairs(HELP_ROWS) do
        local band = panel[name .. "Band"]
        if band ~= nil then grid.placeBand(band, panel, band.helpY, band.helpH, band.helpOn, inset) end
    end
    return y
end

-- The row that offers the feedback address, under the command list: its label at the
-- group's edge, its press in the meanings' column or just after the label where that is
-- wider, or on a line of its own where the group cannot hold both. Answers its foot.
function grid.layoutReportRow(panel, valueX, width, y)
    local press = panel.report
    if press == nil then return y end
    local rowH = grid.controlHeight()
    local gapY = themeSpace("sm", 4)
    y = y + gapY
    local labelW = panel.reportLabel and math.ceil(UI.TextWidth(panel.reportLabel, 0)) or 0
    local x = math.max(valueX, labelW + themeSpace("lg", 12))
    placeAt(panel.reportLabel, "LEFT", panel, 0, y + rowH / 2)
    if x + press:FitWidth() > width then
        x = 0
        y = y + rowH + gapY
    end
    placeAt(press, "LEFT", panel, x, y + rowH / 2)
    return y + rowH
end

-- Whether a shown meaning is wider than `room` on one line.
function grid.helpFolds(panel, room)
    for _, name in ipairs(HELP_ROWS) do
        local block = panel[name]
        if block ~= nil and block.text ~= nil and call(block, "IsShown") ~= false
            and UI.TextWidth(block.text, 0) > room + 0.5 then
            return true
        end
    end
    return false
end

local function layoutHelpPanel(section, width)
    local panel = section.help
    local gapX = themeSpace("lg", 12)
    local gapY = themeSpace("sm", 4)
    local rowH = themeRow("header", 22)
    local y = grid.groupHead(panel)

    -- A row its command does not answer here is hidden and empty (refreshHelp): still
    -- anchored, it takes no width and no height.
    local keyWidth = 0
    for _, name in ipairs(HELP_ROWS) do
        local key = panel[name .. "Key"]
        if key and call(key, "IsShown") ~= false then
            local w = UI.TextWidth(key, 0)
            if w > keyWidth then keyWidth = w end
        end
    end
    -- The meanings start in the page's control column where the keys, in from the rows'
    -- edge, leave it room, and where every meaning stands whole on its line there; else
    -- just after the keys, so the alignment never folds a meaning onto a second line.
    local pad = themeSpace("md", 8)
    local valueX = math.max(pad + math.ceil(keyWidth) + gapX, labelColumn(section))
    if grid.helpFolds(panel, width - valueX - pad) then
        valueX = pad + math.ceil(keyWidth) + pad
    end
    y = grid.layoutHelpRows(panel, valueX, width, y, pad)
    y = grid.layoutReportRow(panel, valueX, width, y)

    if panel.without and call(panel.without, "IsShown") == true then
        y = y + gapY
        placeAt(panel.without, "LEFT", panel, 0, y + rowH / 2)
        y = y + rowH
        for _, name in ipairs(WITHOUT_LINES) do
            local block = panel[name]
            if block and call(block, "IsShown") == true then
                local lineH = placeBlock(block, panel, 0, y, width)
                if lineH > 0 then y = y + lineH + gapY end
            end
        end
    end
    return y
end

-- The three conditional help lines, re-decided on every refresh rather than frozen
-- at build: the Escape registration and the theme's degraded arms are recorded as
-- the client answers, which can be after this section was first built.
local function refreshHelp(section)
    local help = section.help
    if help == nil then return end
    -- A line that does not apply carries no text as well as being hidden: a hidden
    -- region still holds its string, and "this version of WoW has no minimap frame"
    -- held under a client that has one is a false statement a frame walk would read.
    local function toggle(block, on, resolver)
        if block == nil then return end
        if on then
            block:SetResolver(resolver)
            call(block, "Show")
        else
            block:Clear()
            call(block, "Hide")
        end
    end
    -- A command row only where its command answers on this install.
    for name, gate in pairs(HELP_COMMANDS.gate) do
        local on = gate() == true
        local key = help[name .. "Key"]
        toggle(help[name], on, TEXT[name])
        if key ~= nil then
            if on then key:SetResolver(HELP_COMMANDS[name]) else key:Clear() end
            call(key, on and "Show" or "Hide")
        end
    end
    -- The bindings row names the keys bound now, which the game's own menu changes.
    if help.binding ~= nil then
        help.binding:SetResolver(TEXT.binding)
    end
    grid.keys.paint(help)
    local noEscape = UI.EscapeUnavailable() and true or false
    local noMinimap = UI.LauncherUnavailable() and true or false
    toggle(help.noEscape, noEscape, TEXT.noEscape)
    toggle(help.noMinimap, noMinimap, UI.LauncherUnavailableText)
    local themeText
    if help.themeNotes then
        -- The theme's own record of which degraded arm this client took. Already a
        -- resolved locale string, and routed through the untrusted setter anyway: it
        -- is the one string on this surface this file did not author.
        local t = theme()
        if t and type(t.diagnostics) == "function" then
            local ok, notes = pcall(t.diagnostics)
            if ok and type(notes) == "table" then
                for i = 1, #notes do
                    local note = notes[i]
                    if type(note) == "table" and type(note.text) == "string" then
                        themeText = note.text
                        break
                    end
                end
            end
        end
        if themeText ~= nil then
            help.themeNotes:SetUntrusted(themeText)
            call(help.themeNotes, "Show")
        else
            help.themeNotes:Clear()
            call(help.themeNotes, "Hide")
        end
    end
    -- The heading goes with its lines, text and all, for the reason `toggle` clears:
    -- a hidden region still holds its string, and a frame walk reads it.
    toggle(help.without, noEscape or noMinimap or themeText ~= nil, TEXT.diagnostics)
end

-- The help list's rows, built in HELP_ROWS order on their well: the command or the
-- bindings' label in the key column, what it does in the meaning column, and the row's
-- stripe (grid.layoutHelpRows shows every other one).
local function buildHelpRows(help)
    local rows = UI.Frame(help, {}) or help
    if rows ~= help then
        help.commands = rows
        -- Its stripes stand in by the corner (grid.wellInset), its left shade no deeper.
        rows.surface = grid.surface(rows, "well", { sideDepth = "corner" })
    end
    local material = UI.Material
    for _, name in ipairs(HELP_ROWS) do
        local key = UI.Label(rows, { font = "body", color = "text.hi" })
        local keyText = HELP_COMMANDS[name] or (name == "binding" and TEXT.keybindingLabel)
        if key and keyText then key:SetResolver(keyText) end
        help[name .. "Key"] = key
        if name == "bindingWhere" and select(2, grid.keys.page()) ~= nil then
            help.setKeys = UI.Button(rows, { kind = "secondary", fit = true,
                height = grid.controlHeight(), onClick = grid.keys.open })
        end
        if name == "bindingWhere" and help.setKeys ~= nil then
            help.setKeys:SetWords(TEXT.bindingSet)
            help.setKeys._hintFn = grid.keys.rows
        else
            -- Two actions and their keys: three lines in the longest languages.
            help[name] = sentence(rows, TEXT[name], "text.mid", "body", name == "binding" and 3 or nil)
        end
        if rows.surface ~= nil and type(material) == "table" and type(material.wash) == "function" then
            local ok, band = pcall(material.wash, rows, { token = "bg.row", blend = "BLEND",
                shown = false })
            if ok and type(band) == "table" then help[name .. "Band"] = band end
        end
    end
end

-- On Retail and WoW Forever, where to report a problem: its label and a press reading the
-- feedback address, which opens it in the website's copy box.
function grid.buildReportRow(help)
    if BBB.FIRST_OPEN ~= true or type(BBB.FEEDBACK_URL) ~= "string" then return end
    local press = UI.Button(help, {
        kind = "secondary", fit = true, height = grid.controlHeight(),
        -- It sounds only when the address opens.
        sound = false,
        onClick = function()
            if UI.ShowWebsiteAddress(BBB.FEEDBACK_URL) then grid.sound("press") end
        end,
    })
    if press == nil then return end
    press:SetWords(TEXT.feedbackAddress)
    help.report = press
    help.reportLabel = rowLabel(help, TEXT.report)
end

-- A press whose face is words another region draws (`words`, or `press._face` set later),
-- sized by its caller or `opts` (UI.Frame's): the words, in `rest`, brighten under the pointer,
-- the hover says `tip()`, and it sounds where `open()` opened something.
function grid.wordPress(parent, words, rest, tip, open, opts)
    opts = opts or {}
    opts.kind = "Button"
    local press = UI.Frame(parent, opts)
    if press == nil then return nil end
    press._face = words
    call(press, "EnableMouse", true)
    call(press, "RegisterForClicks", "LeftButtonUp")
    call(press, "SetScript", "OnClick", function()
        if open() then grid.sound("press") end
    end)
    local function ink(token)
        paintWord(press._face, token)
        if press.glyph ~= nil then grid.ink(press.glyph, token, true) end
    end
    local wire = type(press.HookScript) == "function" and "HookScript" or "SetScript"
    call(press, wire, "OnEnter", function() ink("text.hi") end)
    call(press, wire, "OnLeave", function() ink(rest) end)
    if type(UI.AttachTooltip) == "function" then UI.AttachTooltip(press, { captionFn = tip }) end
    return press
end

-- WHAT'S NEW, first on the Help tab (Retail and WoW Forever): the newest releases' lines
-- (Core.lua BBB:WhatsNew), each version once in a column before its lines, resolved when
-- drawn. A line about a setting stands in the press that opens it, through the door every cog
-- uses and with the cog after its words. The page read takes the dot off the footer's version.
grid.news = { COG = 20 }

function grid.news.words()
    return label("UI_SETTINGS_NEWS", "What's new")
end

function grid.news.door(panel, place)
    local press = grid.wordPress(panel, nil, "text.mid",
        function() return grid.opensWords(place[1], place[2]) end,
        function() return UI.ShowSettings(place[1], place[2]) end)
    if press ~= nil then press.glyph = grid.glyph(press, "navSettings", 12, { "RIGHT", "RIGHT", -2, 0 }) end
    return press
end

-- A line at `y`, in its press as wide as its words and the cog where it has one; answers its
-- height.
function grid.news.place(panel, i, x, y, width, gap)
    local block, press, cog = panel.lines[i], panel.doors[i], grid.news.COG
    if press == nil or block == nil then return placeBlock(block, panel, x, y, width) end
    local words = math.min(math.ceil(UI.TextWidth(block.text, 0)) + 1, math.max(width - x - cog, 1))
    local h = grid.placeRowText(block, press, 0, 0, words + cog, cog)
    placeAt(press, "TOPLEFT", panel, x, y)
    call(press, "SetSize", words + cog, h)
    -- Half of what parts it from the lines beside it.
    call(press, "SetHitRectInsets", 0, 0, -gap / 2, -gap / 2)
    return h
end

function grid.news.build(section, canvas)
    if BBB.FIRST_OPEN ~= true or type(BBB.WhatsNew) ~= "function" then return nil end
    local ok, version, lines, versions, _, doors = pcall(BBB.WhatsNew, BBB)
    if not ok or version == nil then return nil end
    local panel = titledPanel(canvas, grid.news.words)
    if panel == nil then return nil end
    panel.lines, panel.tags, panel.doors = {}, {}, {}
    for i = 1, #lines do
        local door = doors[i] ~= nil and grid.news.door(panel, doors[i]) or nil
        local line = sentence(door or panel, function()
            local _, now = BBB:WhatsNew()
            return now and now[i] or ""
        end, "text.mid", "body")
        panel.lines[i], panel.doors[i] = line, door
        if door ~= nil then door._face = line and line.text end
        if i == 1 or versions[i] ~= versions[i - 1] then
            panel.tags[i] = UI.Label(panel, { font = "body", color = "text.low" })
            if panel.tags[i] then panel.tags[i]:SetResolver(function() return versions[i] end) end
        end
    end
    function panel:ContentHeight()
        local width, gap = settingsWidth(section), themeSpace("sm", 4)
        local x = 0
        for _, tag in pairs(self.tags) do x = math.max(x, math.ceil(UI.TextWidth(tag, 0))) end
        x = x + themeSpace("lg", 12)
        local y = grid.groupHead(self)
        for i = 1, #self.lines do
            if i > 1 then y = y + gap end
            placeAt(self.tags[i], "TOPLEFT", self, 0, y)
            y = y + grid.news.place(self, i, x, y, width, gap)
        end
        return y
    end
    local function seen(self)
        if call(self, "IsVisible") ~= true or type(BBB.WhatsNewSeen) ~= "function" then return end
        BBB:WhatsNewSeen()
        if window ~= nil then grid.news.mark(window) end
    end
    call(panel, type(panel.HookScript) == "function" and "HookScript" or "SetScript", "OnShow", seen)
    return panel
end

-- The footer's version as a press on the same page, named on its hover, a dot before it until
-- the page was read.
function grid.news.press(win)
    if BBB.FIRST_OPEN ~= true or win.version == nil then return end
    local dotX, dotSize = 6, 5
    local press = grid.wordPress(win.statusBar, win.version, "text.low", grid.news.words,
        function() return UI.ShowSettings("help", "news") end, { height = UI.WINDOW_HIT_TARGET,
            point = { { "LEFT", win.version, "LEFT", -math.ceil(dotX + dotSize / 2), 0 },
                { "RIGHT", win.version, "RIGHT", 0, 0 } } })
    if press == nil then return end
    local material = UI.Material
    if type(material) == "table" and type(material.dot) == "function" then
        local ok, dot = pcall(material.dot, press, { token = "accent", size = dotSize,
            point = { "CENTER", win.version, "LEFT", -dotX, 0 } })
        if ok and type(dot) == "table" then press.dot = dot end
    end
    win.versionPress = press
end

function grid.news.mark(win)
    local press = win.versionPress
    if press == nil or press.dot == nil then return end
    press.dot:SetShown(type(BBB.WhatsNewUnread) == "function" and BBB:WhatsNewUnread() == true)
end

-- The Auction house window group: where the lists open at the auction house (the mount
-- choice, where the dock can embed) and the press that puts their separate window back.
function grid.layoutHousePanel(section, width)
    return layoutDockRow(section, labelColumn(section), width,
        grid.groupHead(section.house))
end

-- ── The window's own settings ───────────────────────────────────────────────
--
-- Each persisted and then BROADCAST through UI.BroadcastThemeChange (fonts re-dressed on
-- scale, lists re-pooled on density, badges, state views and bars repainted on colour),
-- so frames built before the change follow it. One function per setting, called by the
-- window's method and by the registry's write alike; `win` is nil while no window is
-- built, and the stored cell and what stands outside the window are then all there is
-- to move.
grid.prefs = {}

function grid.prefs.broadcast(kind)
    local fn = UI.BroadcastThemeChange
    if type(fn) ~= "function" then return 0 end
    local ok, reached = pcall(fn, kind)
    return ok and reached or 0
end

-- A window method wrote a cell of its own: the registry's other listeners hear it, and
-- the page is refreshed here, in the caller's own call.
function grid.prefs.changed(win, id)
    if type(BBB.PreferenceChanged) == "function" then
        local was = grid.prefs.quiet
        grid.prefs.quiet = true
        pcall(BBB.PreferenceChanged, BBB, id)
        grid.prefs.quiet = was
    end
    if win ~= nil then win:RefreshSettings() end
end

-- Always a PLAYER write: nothing restores a stored scale through here (that is
-- ApplyGeometry's job), so the future-build latch yields to it.
function grid.prefs.scale(win, value)
    local scale = clampScale(value)
    if win == nil then
        UI.SaveWindowState({ scale = scale }, true)
        grid.prefs.broadcast("scale")
        return scale
    end
    local g = grid.adopt(win)
    call(win, "SetScale", scale)
    -- RE-CLAMPED IN THE SAME CALL. A scale that pushes the frame past the screen bound
    -- would otherwise strand it, and the drag handle goes with it. The frame takes the
    -- bound, and its place, on the new scale's grid (a slide off the house kept); the
    -- player's asked size, in whole units, is what is stored, so a press and its undo
    -- give the window its size back.
    local width = clampSize(math.floor(BBB.StoredBound(g and g.width
        or call(win, "GetWidth"), UI.WINDOW_DEFAULT_WIDTH) + 0.5),
        UI.WINDOW_MIN_WIDTH, nil)
    local height = clampSize(math.floor(BBB.StoredBound(g and g.height
        or call(win, "GetHeight"), UI.WINDOW_DEFAULT_HEIGHT) + 0.5),
        UI.WINDOW_MIN_HEIGHT, nil)
    if g ~= nil then
        g.width, g.height = width, height
        grid.apply(win)
    else
        local maxW, maxH = sizeCeiling(scale)
        call(win, "SetSize", clampSize(width, UI.WINDOW_MIN_WIDTH, maxW),
            clampSize(height, UI.WINDOW_MIN_HEIGHT, maxH))
    end
    UI.SaveWindowState({ scale = scale, width = width, height = height }, true)
    -- The legibility floor is measured against this scale, so a step can rise or fall
    -- with it: every dressed region is re-dressed before anything re-measures.
    grid.prefs.broadcast("scale")
    return scale
end

function grid.prefs.sidebar(win, expanded)
    expanded = expanded and true or false
    if win ~= nil then expanded = applySidebar(win, expanded) end
    UI.SaveWindowState({ sidebar = expanded }, true)
    return expanded
end

function grid.prefs.density(_, id)
    local density = enumField(id, DENSITIES, "regular")
    UI.SaveWindowState({ density = density }, true)
    grid.prefs.broadcast("density")
    return density
end

function grid.prefs.colour(win, id)
    local mode = enumField(id, COLOR_VISION, "off")
    UI.SaveWindowState({ colorblind = mode }, true)
    if win ~= nil then paintNav(win) end
    grid.prefs.broadcast("colour")
    return mode
end

-- Choosing "Keep a separate window" is asking for that window: it opens at the next visit,
-- and now at an open house unless our pane is up in it (UI/AHDock.lua `PANE.wanted`),
-- rather than taking the lists out of our tab into a window that starts closed (the legacy
-- house's default).
function grid.prefs.dock(_, id)
    local mount = enumField(id, DOCK_MOUNTS, "auto")
    local fields = { dockMount = mount }
    if mount == "companion" then fields[UI.DOCK_OPEN_FIELD.auction] = true end
    UI.SaveWindowState(fields, true)
    remountOpenDock()
    return mount
end

-- The launcher's only visibility edge: without the apply, the switch would persist a
-- preference nothing acted on until the next /reload.
function grid.prefs.minimap(_, shown)
    local hide = not (shown and true or false)
    UI.SaveWindowState({ minimapHide = hide }, true)
    UI.ApplyLauncherVisibility()
    return not hide
end

-- The launcher's drag, held or let go at once (UI.ApplyLauncherLock).
function grid.prefs.minimapLock(_, locked)
    locked = locked and true or false
    UI.SaveWindowState({ minimapLock = locked }, true)
    UI.ApplyLauncherLock()
    return locked
end

-- ── The registry's rows ─────────────────────────────────────────────────────
--
-- A row per declared entry (BBB:PreferenceIds order) on the group it names: a switch as
-- a check row, a choice as a chip group with its hint under the track. What each shows
-- is re-read on every refresh (grid.prefs.sync), offered or not included: a row not
-- offered is hidden and holds no text, and a group with none is hidden with it.

-- BBB's answer to one registry question, or nil where it has none.
function grid.prefs.ask(method, ...)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, first, second = pcall(fn, BBB, ...)
    if ok then return first, second end
    return nil
end

-- A switch's status line as it reads now, or nil where it says nothing; and the server
-- instant it next reads differently, where its declaration answers one.
function grid.prefs.status(def)
    if type(def.status) ~= "function" then return nil end
    local ok, text, changes = pcall(def.status)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    if type(changes) ~= "number" or changes ~= changes then changes = nil end
    return text, changes
end

-- A status line read again at the instant it next reads differently (a guildmate's scan
-- closes by the clock, which fires no event): one callback a row at that instant, never a
-- poll, standing down once the line says nothing; each paint arms it anew.
function grid.prefs.statusDue(row)
    local due = row.statusDue
    local _, changes = grid.prefs.status(row.def)
    local now = grid.prefs.ask("ServerNow")
    local delay = changes ~= nil and type(now) == "number" and changes - now or nil
    if delay == nil or delay ~= delay or delay <= 0 or row.shown ~= true then
        if due ~= nil then due.live = false end
        row.statusDue = nil
        return
    end
    -- An earlier callback reads the line again and arms the next itself.
    if due ~= nil and due.at <= changes then return end
    if due ~= nil then due.live = false end
    local mine = { at = changes, live = true }
    row.statusDue = mine
    local armed = BBB.ClientAfter(delay, function()
        if row.statusDue == mine then row.statusDue = nil end
        if not mine.live or row.status == nil then return end
        row.status:Refresh()
        local section = row.section
        if call(section, "IsVisible") == true and type(section.Reflow) == "function" then
            section:Reflow()
        end
        grid.prefs.statusDue(row)
    end)
    if not armed then row.statusDue = nil end
end

-- An entry's hint as a line of its own, or nil.
function grid.prefs.hint(def)
    if type(def.hint) ~= "function" then return nil end
    local ok, text = pcall(def.hint)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return UI.OpenOnCapital(text) or text
end

-- A control's hover under its words: the hint, that an account-wide cell is one for every
-- character, then the command that sets the same cell.
function grid.prefs.body(def)
    local lines = {
        grid.prefs.hint(def),
        def.account == true and TEXT.account() or nil,
        type(def.command) == "string" and TEXT.also(def.command) or nil,
    }
    local out = {}
    for i = 1, 3 do
        if lines[i] ~= nil then out[#out + 1] = lines[i] end
    end
    if #out == 0 then return nil end
    return table.concat(out, "\n")
end

-- The hover of one control of a row. An entry with nothing to add to its own words where
-- it is drawn (no hint there, no command, a cell of its character's) speaks only while it
-- has a reason (greyed under its parent, or a write refused).
function grid.prefs.tip(row, control)
    if control == nil or type(UI.AttachTooltip) ~= "function" then return end
    local def = row.def
    UI.AttachTooltip(control, {
        captionFn = def.caption or (def.kind == "toggle" and def.text) or def.label,
        bodyFn = function() return grid.prefs.body(def) end,
        reasonFn = function() return row.reason end,
        reasonOnly = true,
    })
end

-- A choice's word for one member, from the registry's own list as it reads now.
function grid.prefs.choiceWord(def, id)
    local ok, choices = pcall(def.choices, BBB)
    if ok and type(choices) == "table" then
        for i = 1, #choices do
            local choice = choices[i]
            if type(choice) == "table" and choice.id == id and type(choice.text) == "string" then
                return choice.text
            end
        end
    end
    return nil
end

-- A write the registry refused leaves the control on the value in force, with the
-- refusal as its reason until the entry next changes.
function grid.prefs.write(row, value)
    local done, why = grid.prefs.ask("SetPreference", row.id, value)
    if done == true then return true end
    row.refusal = type(why) == "string" and why or nil
    grid.prefs.paint(row)
    return false
end

-- A choice entry's chips. False where its list cannot be read yet: it is asked again
-- when the entry is next offered.
function grid.prefs.choice(section, row)
    local def = row.def
    local ok, choices = pcall(def.choices, BBB)
    if not ok or type(choices) ~= "table" then return false end
    local options = {}
    for i = 1, #choices do
        local id = type(choices[i]) == "table" and choices[i].id or nil
        if id ~= nil then
            options[#options + 1] = { id = id,
                text = function() return grid.prefs.choiceWord(def, id) end }
        end
    end
    if #options == 0 then return false end
    local choice = choiceRow(row.panel, row.id, def.label, options,
        grid.prefs.ask("Preference", row.id), function(id) grid.prefs.write(row, id) end)
    if choice.group == nil then
        -- No chips to stand beside: the label goes too, and is not built again.
        if choice.label ~= nil then
            choice.label:Clear()
            call(choice.label, "Hide")
        end
        row.chipless = true
        return false
    end
    row.choice, row.label, row.words = choice, choice.label, options
    for i = 1, #choice.boxes do grid.prefs.tip(row, choice.boxes[i]) end
    row.hint = sentence(row.panel, nil, "text.low")
    if row.hint then row.panel["hint:" .. row.id] = row.hint end
    grid.prefs.addLabel(section, row.tab, row.label)
    return true
end

function grid.prefs.addLabel(section, tab, region)
    local labels = section.tabLabels[tab]
    if region ~= nil and labels ~= nil then labels[#labels + 1] = region end
end

-- How many switches deep an entry hangs: one for a switch that needs another, two for one
-- under that. A chain that does not end is cut at the page's deepest step.
function grid.prefs.depth(def)
    local depth = 0
    while type(def) == "table" and def.needs ~= nil and depth < 3 do
        depth = depth + 1
        def = grid.prefs.ask("PreferenceInfo", def.needs)
    end
    return depth
end

function grid.prefs.row(section, panel, tab, id, def)
    local row = { id = id, def = def, panel = panel, section = section, tab = tab,
        indent = grid.prefs.depth(def) }
    if def.kind == "toggle" then
        row.label = rowLabel(panel, def.label)
        row.check = checkRow(panel, def.text, false, function(on)
            grid.prefs.write(row, on)
            -- A switch whose hover says what it now does (the bag line with no window to
            -- draw in) answers the press there.
            if type(UI.RefreshTooltip) == "function" then UI.RefreshTooltip(row.check) end
        end)
        if row.check then
            panel["pref:" .. id] = row.check
            grid.prefs.tip(row, row.check)
        end
        if type(def.status) == "function" then
            row.status = sentence(panel, nil, "text.low")
            if row.status then panel["status:" .. id] = row.status end
        end
        grid.prefs.addLabel(section, tab, row.label)
    else
        grid.prefs.choice(section, row)
    end
    panel.prefRows[#panel.prefRows + 1] = row
    section.prefRows[#section.prefRows + 1] = row
    section.prefById[id] = row
    return row
end

-- One registry group of a tab: its heading and a row per switch or choice the tab's
-- page declares for it. nil where the registry declares none.
function grid.prefs.group(section, canvas, tab, name)
    local ids = grid.prefs.ask("PreferenceIds", tab.page)
    if type(ids) ~= "table" then return nil end
    local panel = nil
    for i = 1, #ids do
        local def = grid.prefs.ask("PreferenceInfo", ids[i])
        if type(def) == "table" and def.group == name
            and (def.kind == "toggle" or def.kind == "choice") then
            if panel == nil then
                panel = titledPanel(canvas, grid.PREF_GROUPS[name])
                if panel == nil then return nil end
                panel.prefRows = {}
            end
            grid.prefs.row(section, panel, tab.id, ids[i], def)
        end
    end
    if panel ~= nil then
        function panel:ContentHeight()
            return grid.prefs.layout(section, self, settingsWidth(section))
        end
    end
    return panel
end

-- A row's words in or out: one not offered holds no string a frame walk could read.
function grid.prefs.fill(row, offered)
    local def = row.def
    if row.label ~= nil then
        if offered then row.label:SetResolver(def.label) else row.label:Clear() end
        call(row.label, offered and "Show" or "Hide")
    end
    if row.check ~= nil then
        row.check:SetWords(offered and def.text or nil)
        call(row.check, offered and "Show" or "Hide")
    end
    if row.choice ~= nil then
        for i = 1, #row.choice.boxes do
            local chip = row.choice.boxes[i]
            chip:SetWords(offered and row.words[i].text or nil)
        end
        call(row.choice.group, offered and "Show" or "Hide")
    end
    if row.hint ~= nil then
        if offered then
            row.hint:SetResolver(function() return grid.prefs.hint(def) end)
        else
            row.hint:Clear()
        end
        call(row.hint, offered and "Show" or "Hide")
    end
    if row.status ~= nil then
        if offered then
            row.status:SetResolver(function() return grid.prefs.status(def) end)
        else
            row.status:Clear()
            grid.prefs.statusDue(row)
        end
        call(row.status, offered and "Show" or "Hide")
    end
end

-- One row as the registry answers now: offered or not, the value in force set quietly,
-- a switch that depends on another greyed with its reason while that one is off (its
-- tick still its own stored choice). Answers whether the row shows.
function grid.prefs.paint(row)
    local id, def = row.id, row.def
    local offered = grid.prefs.ask("PreferenceOffered", id) == true
    if offered and row.check == nil and row.choice == nil and def.kind == "choice"
        and row.section ~= nil and not row.chipless then
        grid.prefs.choice(row.section, row)
    end
    -- A value that cannot be read has no tick or member to show, so it has no row.
    local value = grid.prefs.ask("Preference", id)
    offered = offered and value ~= nil and (row.check ~= nil or row.choice ~= nil)
    if row.shown ~= offered then
        row.shown = offered
        grid.prefs.fill(row, offered)
    end
    row.reason = nil
    if not offered then return false end
    row.reason = row.refusal
    if row.check ~= nil then
        row.check:SetChecked(value == true)
        if row.status ~= nil then
            row.status:Refresh()
            grid.prefs.statusDue(row)
        end
    else
        row.choice:Choose(value)
        if row.hint ~= nil then row.hint:Refresh() end
    end
    -- What depends on a switch that is off greys with it, a choice as a switch.
    local usable = grid.prefs.ask("PreferenceUsable", id) == true
    for _, control in ipairs(row.check and { row.check } or row.choice.boxes) do
        control:SetUIEnabled(usable)
    end
    if not usable and def.needs ~= nil then
        local parent = grid.prefs.ask("PreferenceInfo", def.needs)
        local ok, words = pcall(type(parent) == "table" and parent.text or nil)
        row.reason = TEXT.needs(ok and type(words) == "string" and words or def.needs)
    end
    return true
end

-- A switch declared `beside` another entry stands on that one's line, a gutter after its
-- words or choices or at `at` where that is further right, where the line has room, its
-- label standing down; else on a row of its own under its label. `line` is that line as
-- placed this pass. Answers whether it did.
function grid.prefs.beside(panel, row, line, step, right, at)
    if row.def.beside == nil or row.check == nil then return false end
    local w = line ~= nil and row.check:Measure() or 0
    local x = line ~= nil and math.max(line.right + step, at or 0) or 0
    if line == nil or x + w > right then
        call(row.label, "Show")
        return false
    end
    call(row.label, "Hide")
    call(row.check, "SetWidth", w)
    layoutRow(panel, row.label, row.check, x, line.y)
    line.right = x + w
    return true
end

-- THE SECOND COLUMN: on the shown tab, a switch that is the one other switch on its line
-- stands at one x, a gutter after the widest such line, wherever it still fits there; a
-- line of three or more keeps its own gutters, and one whose second takes a row of its own
-- sets no column. The Window group's minimap line is one of them. Answers { [row] = x }, that
-- line's by its second switch.
function grid.prefs.secondColumn(section, column, step, right)
    local rows, lines = section.prefRows, {}
    for i = 1, #rows do
        local row = rows[i]
        if row.shown and row.found ~= false and row.check ~= nil
            and (row.tab == section.tab or grid.whole(section)) then
            local beside = row.def.beside
            if beside == nil then
                lines[row.id] = { host = row, count = 0 }
            elseif lines[beside] ~= nil then
                local line = lines[beside]
                line.count, line.second = line.count + 1, row
            end
        end
    end
    if section.minimap and section.minimapLock and section.window._found ~= false
        and (section.tab == "general" or grid.whole(section)) then
        lines[section.minimapLock] = { host = { check = section.minimap, indent = 0 }, count = 1,
            second = { check = section.minimapLock } }
    end
    local x = nil
    for _, line in pairs(lines) do
        if line.count == 1 then
            local host = line.host
            local at = column + host.indent * step
            local own = host.check:Measure()
            if at + own > right then own = math.max(right - at, UI.WINDOW_HIT_TARGET) end
            local onLine = at + own + step + line.second.check:Measure() <= right
            if onLine and (x == nil or at + own + step > x) then x = at + own + step end
        end
    end
    local out = {}
    for id, line in pairs(lines) do
        if line.count == 1 and x ~= nil and x + line.second.check:Measure() <= right then
            out[id == section.minimapLock and id or line.second] = x
        end
    end
    return out
end

-- Whether a switch is declared on row `id`'s line, drawn now or not.
function grid.prefs.shares(panel, id)
    for i = 1, #panel.prefRows do
        if panel.prefRows[i].def.beside == id then return true end
    end
    return false
end

-- A registry group's rows down the label column: a dependent switch one step in from
-- the control column for each switch it hangs under, a choice's hint under its track.
-- Answers the group's height.
function grid.prefs.layout(section, panel, width)
    local gapY = themeSpace("sm", 4)
    local column = labelColumn(section)
    local step = themeSpace("lg", 12)
    local y = grid.groupHead(panel)
    local placed, lines = 0, {}
    local aligned = grid.prefs.secondColumn(section, column, step, width)
    for i = 1, #panel.prefRows do
        local row = panel.prefRows[i]
        if row.shown and row.found ~= false and not grid.prefs.beside(panel, row,
            lines[row.def.beside], step, width, aligned[row]) then
            if placed > 0 then y = y + gapY end
            placed = placed + 1
            if row.check ~= nil then
                local x = column + row.indent * step
                lines[row.id] = { y = y }
                y = layoutCheck(panel, row.label, row.check, x, width, y)
                lines[row.id].right = x + (tonumber(call(row.check, "GetWidth")) or 0)
                if row.status ~= nil then
                    y = grid.placeUnder(row.status, panel,
                        x + UI.CHECK_BOX_SIZE + themeSpace("sm", 4), y, width)
                end
            else
                -- One step in from the switch it hangs under, where its track fits there and no
                -- switch shares its line, which needs that room in the longest languages.
                local x = column + row.indent * step
                if x + row.choice.group:Width() > width or grid.prefs.shares(panel, row.id) then x = column end
                y = layoutChoices(panel, row.choice, x, width, y)
                local track = row.choice._x or column
                lines[row.id] = { y = y - grid.controlHeight(), right = track + row.choice.group:Width() }
                y = grid.placeUnder(row.hint, panel, track, y, width)
            end
        end
    end
    return y
end

-- A tab's record by its id, or nil.
function grid.prefs.tabOf(id)
    for i = 1, #grid.SETTINGS_TABS do
        if grid.SETTINGS_TABS[i].id == id then return grid.SETTINGS_TABS[i] end
    end
    return nil
end

-- The registry page a tab holds, or nil (Help).
function grid.prefs.page(id)
    local tab = grid.prefs.tabOf(id)
    return tab and tab.page or nil
end

-- The shown tab's offered groups and no others, the first with no rule over it. On the one
-- page of every tab (grid.whole) every tab's offered groups show, in tab order, a search's
-- without those it left out, and a line of their own where it left out them all.
function grid.prefs.showGroups(section)
    local all = grid.whole(section)
    local first = true
    for i = 1, #grid.SETTINGS_TABS do
        local tab = grid.SETTINGS_TABS[i]
        if not all then first = true end
        for j = 1, #tab.groups do
            local panel = section[tab.groups[j]]
            if panel ~= nil then
                local shown = (all or tab.id == section.tab) and panel._offered ~= false
                    and panel._found ~= false
                call(panel, shown and "Show" or "Hide")
                if shown then
                    panel._ruled, panel._stack = not first, section
                    if panel.rule ~= nil then call(panel.rule, first and "Hide" or "Show") end
                    first = false
                end
            end
        end
    end
    if section.foundNone ~= nil then
        call(section.foundNone, section.finding ~= nil and first and "Show" or "Hide")
    end
end

-- Whether every offered setting of a page that Restore defaults puts back stands at its
-- default (an account-wide switch is not one).
function grid.prefs.pristine(page)
    local ids = grid.prefs.ask("PreferenceIds", page)
    if type(ids) ~= "table" then return true end
    for i = 1, #ids do
        if grid.prefs.ask("PreferenceResets", ids[i]) == true
            and grid.prefs.ask("PreferenceOffered", ids[i]) == true
            and grid.prefs.ask("PreferenceAtDefault", ids[i]) ~= true then
            return false
        end
    end
    return true
end

-- The Restore defaults press for the shown tab: away on Help, and where every tab is on one
-- page (a press could not say which page it puts back); greyed with its
-- reason while the page has nothing to put back, or while what it could not put back
-- stands unchanged since the press.
function grid.prefs.paintRestore(section)
    local press = section.restore
    if press == nil then return end
    local page = grid.prefs.page(section.tab)
    if page == nil or grid.whole(section) or type(BBB.ResetPreferences) ~= "function" then
        grid.prefs.standDown(section)
        call(press, "Hide")
        return
    end
    call(press, "Show")
    local held = section.restoreHeld
    if grid.prefs.pristine(page) then
        grid.prefs.standDown(section)
        press:SetReason("UI_SETTINGS_RESTORE_NONE", TEXT.restoreNone())
    elseif held ~= nil and held.page == page then
        -- An already-resolved sentence: as its own key it resolves to itself.
        press:SetReason(held.reason, held.reason)
    else
        press:SetReason(nil)
    end
end

-- RESTORE DEFAULTS ASKS ON ITSELF, on Retail and WoW Forever: a first press turns its words
-- to "Press again" and the next one restores. It takes its words back after ten seconds,
-- with its tab, and once nothing is left to restore; a double-click is one press.
function grid.prefs.askRestore(win, section)
    if BBB.FIRST_OPEN ~= true then return grid.prefs.restore(win, section) end
    local now, asked = grid.lock.now(), section.restoreAsked
    local age = asked ~= nil and now ~= nil and now - asked or nil
    if age ~= nil and age < grid.lock.AGAIN_MIN then return false end
    grid.prefs.standDown(section)
    if asked ~= nil and (age == nil or age <= grid.lock.AGAIN_MAX) then
        return grid.prefs.restore(win, section)
    end
    section.restoreAsked = now or 0
    UI.ExpireConfirmation(section.restore, grid.lock.AGAIN_MAX, function()
        grid.prefs.standDown(section)
    end)
    section.restore:Refresh()
    return false
end

function grid.prefs.standDown(section)
    if section.restoreAsked == nil then return end
    section.restoreAsked = nil
    section.restore:Refresh()
end

-- As wide as the wider of its two words, so nothing beside it moves as it asks.
function grid.prefs.fitRestore(section)
    local press = section.restore
    if press == nil then return end
    press._fitFloor = UI.BUTTON_FIT_FLOOR
    if BBB.FIRST_OPEN == true then
        press:SetWords(TEXT.restoreAgain)
        press._fitFloor = press:FitWidth()
    end
    press:SetWords(function()
        return section.restoreAsked ~= nil and TEXT.restoreAgain() or TEXT.restore()
    end)
    press._fitFloor = press:FitWidth()
end

-- The shown tab's settings back at their defaults, the page refreshed once after. A box
-- being typed in lets go first, so what it holds is committed and the reset then wins.
-- A setting that refused keeps its row's reason, and the press carries the first.
function grid.prefs.restore(win, section)
    local page = grid.prefs.page(section.tab)
    if page == nil then return false end
    for _, owner in ipairs({ section.vendor or false, section.deals or false }) do
        local box = owner and owner.gain
        if box and call(box, "HasFocus") == true then call(box, "ClearFocus") end
    end
    local was = grid.prefs.quiet
    grid.prefs.quiet = true
    local _, refusals = grid.prefs.ask("ResetPreferences", page)
    grid.prefs.quiet = was
    section.restoreHeld = nil
    for i = 1, type(refusals) == "table" and #refusals or 0 do
        local refusal = refusals[i]
        if type(refusal) == "table" and type(refusal.reason) == "string" then
            local row = section.prefById[refusal.id]
            if row ~= nil then row.refusal = refusal.reason end
            section.restoreHeld = section.restoreHeld or { page = page, reason = refusal.reason }
        end
    end
    if page == "sections" then grid.dockTabs.unpick(section.docktabs) end
    win:RefreshSettings()
    return true
end

-- The room the tabs have on their row: its width less the press at its end.
function grid.prefs.tabRoom(section)
    local width = tonumber(section.tabRow and section.tabRow._width)
    if width == nil then
        width = tonumber(section:Width())
        if width == nil then return nil end
        width = width + 2 * themeSpace("sm", 4)
    end
    local press = section.restore
    -- A search puts the press away and keeps its room, so no tab moves for it.
    if press ~= nil and (call(press, "IsShown") == true
        or section.finding ~= nil and grid.prefs.page(section.tab) ~= nil) then
        width = width - press:FitWidth() - themeSpace("lg", 12)
    end
    return width
end

-- The bar's tabs in order, the Locked items and Sections tabs only where a group of theirs was built.
function grid.prefs.tabSpecs(section)
    local tabs = {
        { id = "general", key = "UI_SETTINGS_TAB_GENERAL", fallback = "General" },
        { id = "game", key = "UI_SETTINGS_TAB_GAME", fallback = "In game" },
        { id = "auction", key = "UI_SETTINGS_TAB_AUCTION", fallback = "Auction house" },
    }
    if section.locks ~= nil then
        tabs[#tabs + 1] = { id = "locks", key = "UI_SETTINGS_ITEM_LOCK", fallback = "Locked items" }
    end
    local sections = false
    for _, name in ipairs(grid.prefs.tabOf("sections").groups) do
        sections = sections or section[name] ~= nil
    end
    if sections then
        tabs[#tabs + 1] = { id = "sections", key = "UI_SETTINGS_TAB_SECTIONS", fallback = "Sections" }
    end
    tabs[#tabs + 1] = { id = "help", key = "UI_SETTINGS_TAB_HELP", fallback = "Help" }
    return tabs
end

-- The tabs laid out, folded into rows where one row leaves the press no room, and the
-- row they stand on as tall as those rows.
function grid.prefs.layTabs(section)
    local tabs = section.tabs
    if tabs == nil then return end
    tabs:Layout()
    local _, tall = tabs:Rows()
    call(section.tabRow, "SetHeight", math.max(tonumber(tall) or 0, themeRow("header", 22)))
end

-- A tab chosen: its groups, the press for its page, and the page back at its top.
function grid.prefs.showTab(win, section, id)
    if section.tab == id then return false end
    if section.finding ~= nil then grid.find.stop(section) end
    grid.prefs.standDown(section)
    section.tab = id
    win._settingsTab = id
    if section.syncing then return true end
    grid.prefs.showGroups(section)
    grid.prefs.paintRestore(section)
    grid.prefs.layTabs(section)
    section:Reflow()
    section:ScrollTo(0)
    return true
end

-- Every registry row and group as the install stands now, then the tabs: one with no
-- group to show leaves the bar, and the page falls back to General from a tab that
-- left. Answers whether the shown tab moved.
function grid.prefs.sync(section)
    for i = 1, #section.prefRows do grid.prefs.paint(section.prefRows[i]) end
    for name in pairs(grid.PREF_GROUPS) do
        local panel = section[name]
        if panel ~= nil then
            local any = false
            for i = 1, #panel.prefRows do any = any or panel.prefRows[i].shown == true end
            if panel._offered ~= any then
                panel._offered = any
                local heading = panel.heading
                if heading ~= nil then
                    if any then heading:SetResolver(panel._heading) else heading:Clear() end
                end
            end
        end
    end
    local tabs, moved = section.tabs, false
    for i = 1, #grid.SETTINGS_TABS do
        local tab = grid.SETTINGS_TABS[i]
        local any = false
        for j = 1, #tab.groups do
            local panel = section[tab.groups[j]]
            any = any or (panel ~= nil and panel._offered ~= false)
        end
        if section.tabOffered[tab.id] ~= any then
            section.tabOffered[tab.id] = any
            if tabs ~= nil then tabs:SetTabShown(tab.id, any) end
        end
    end
    if not section.tabOffered[section.tab] and section.tab ~= "general" then
        moved = true
        if tabs ~= nil then
            section.syncing = true
            tabs:Select("general")
            section.syncing = nil
        end
        section.tab = "general"
    end
    if section.finding ~= nil then grid.find.scan(section) end
    grid.prefs.showGroups(section)
    grid.prefs.paintRestore(section)
    grid.prefs.layTabs(section)
    UI.SectionPress(section.auctioning and section.auctioning.rules, "auctioning")
    return moved
end

-- The page's own control for a registry entry the window registers (the rest are rows).
grid.prefs.OWN = {
    ["window.scale"] = function(section) return section.scale end,
    ["window.sidebar"] = function(section) return section.sidebar end,
    ["window.minimap"] = function(section) return section.minimap end,
    ["window.minimapLock"] = function(section) return section.minimapLock end,
    ["window.density"] = function(section) return section.density and section.density.group end,
    ["window.colour"] = function(section) return section.colour and section.colour.group end,
    ["window.dock"] = function(section) return section.dock and section.dock.group end,
    ["vendor.gain"] = function(section) return section.vendor and section.vendor.gain end,
    ["watch.deals.profit"] = function(section) return section.deals and section.deals.gain end,
    ["nav.open"] = function(section) return section.sections and section.sections.open end,
    ["dock.open"] = function(section) return section.docktabs and section.docktabs.open end,
    ["dock.order"] = function(section) return section.docktabs and section.docktabs.order end,
}

-- The control the page gives registry entry `id`, or nil.
function grid.prefs.control(section, id)
    local row = section.prefById[id]
    if row ~= nil then return row.check or (row.choice and row.choice.group) or nil end
    local own = grid.prefs.OWN[id]
    return own and own(section) or nil
end

-- A setting changed by any route (a `/bbb` command, a reset, a control here): the built
-- page follows at once, shown or not.
function grid.prefs.heard(id)
    local win = window
    local section = win and win._sections and win._sections.settings
    if type(section) ~= "table" then return end
    local row = section.prefById and section.prefById[id]
    if row ~= nil then row.refusal = nil end
    section.restoreHeld = nil
    if grid.prefs.quiet then return end
    win:RefreshSettings()
end

if type(BBB.OnPreferenceChanged) == "function" then
    BBB:OnPreferenceChanged(grid.prefs.heard)
end

-- The window's own settings in the registry, so the page's reset and every listener
-- know them; their controls are the page's own (grid.prefs.OWN).
function grid.prefs.register()
    local function choices(list)
        return function()
            local out = {}
            for i = 1, #list do out[i] = { id = list[i][1], text = list[i][2]() } end
            return out
        end
    end
    BBB:RegisterPreference({
        id = "window.scale", page = "general", group = "window", kind = "number",
        default = 1.0, label = TEXT.scale,
        read = function() return UI.WindowState().scale end,
        write = function(_, value) grid.prefs.scale(window, value) return true end,
    })
    BBB:RegisterPreference({
        id = "window.sidebar", page = "general", group = "window", kind = "toggle",
        default = true, label = TEXT.sidebarLabel, text = TEXT.sidebar,
        read = function() return UI.WindowState().sidebar end,
        write = function(_, on) grid.prefs.sidebar(window, on) return true end,
    })
    BBB:RegisterPreference({
        id = "window.minimap", page = "general", group = "window", kind = "toggle",
        default = true, label = TEXT.minimapLabel, text = TEXT.minimap,
        command = "/bbb minimap",
        read = function() return not UI.WindowState().minimapHide end,
        write = function(_, on) grid.prefs.minimap(window, on) return true end,
    })
    BBB:RegisterPreference({
        id = "window.minimapLock", page = "general", group = "window", kind = "toggle",
        default = false, label = TEXT.minimapLabel, text = TEXT.minimapLock, beside = "window.minimap",
        read = function()
            if type(UI.KeepLauncherLock) == "function" then UI.KeepLauncherLock() end
            return UI.WindowState().minimapLock
        end,
        write = function(_, on) grid.prefs.minimapLock(window, on) return true end,
    })
    BBB:RegisterPreference({
        id = "window.density", page = "general", group = "display", kind = "choice",
        default = "regular", label = TEXT.density,
        choices = choices({ { "regular", TEXT.densityRegular },
            { "compact", TEXT.densityCompact } }),
        read = function() return UI.WindowState().density end,
        write = function(_, id) grid.prefs.density(window, id) return true end,
    })
    BBB:RegisterPreference({
        id = "window.colour", page = "general", group = "display", kind = "choice",
        default = "off", label = TEXT.colour,
        choices = choices({ { "off", TEXT.colourOff }, { "deuter", TEXT.colourDeuter },
            { "protan", TEXT.colourProtan }, { "tritan", TEXT.colourTritan } }),
        read = function() return UI.WindowState().colorblind end,
        write = function(_, id) grid.prefs.colour(window, id) return true end,
    })
    BBB:RegisterPreference({
        id = "window.dock", page = "auction", group = "house", kind = "choice",
        default = "auto", label = TEXT.dock,
        offered = function() return dockChoiceOffered() end,
        choices = choices({ { "auto", TEXT.dockAuto }, { "companion", TEXT.dockCompanion } }),
        read = function() return UI.WindowState().dockMount end,
        write = function(_, id) grid.prefs.dock(window, id) return true end,
    })
    BBB:RegisterPreference({
        id = "vendor.gain", page = grid.PANELS_PAGE, group = "vendor", kind = "money",
        label = TEXT.vendorGain,
        offered = function()
            return vendorGain.offered() and type(BBB.VendorWarnMinGainDefault) == "function"
        end,
        default = function(self) return self:VendorWarnMinGainDefault() end,
        read = function() return vendorGain.current() end,
        write = function(self, copper)
            local done, _, refusal = self:SetVendorWarnMinGain(copper)
            if done == true then return true end
            return false, refusal
        end,
        -- Where VendorHistory.lua can clear the stored amount, the shipped one applies
        -- again and the setting says so itself; else the default is written back, and is
        -- the default by value.
        reset = function(self)
            if type(self.ResetVendorWarnMinGain) == "function" then
                return self:ResetVendorWarnMinGain() == true
            end
            local done, _, refusal = self:SetVendorWarnMinGain(self:VendorWarnMinGainDefault())
            return done == true, refusal
        end,
        atDefault = function(self)
            local copper, isDefault = self:VendorWarnMinGain()
            if type(self.ResetVendorWarnMinGain) == "function" and type(isDefault) == "boolean" then
                return isDefault
            end
            return copper == self:VendorWarnMinGainDefault()
        end,
    })
    BBB:RegisterPreference({
        id = "watch.deals.profit", page = "auction", group = "deals", kind = "money",
        label = TEXT.dealGain,
        offered = function() return grid.deals.offered() end,
        default = function(self) return self:WatchDealsMinProfitDefault() end,
        read = function() return grid.deals.current() end,
        write = function(self, copper)
            local done, _, refusal = self:SetWatchDealsMinProfit(copper)
            if done == true then return true end
            return false, refusal
        end,
        reset = function(self) return self:ResetWatchDealsMinProfit() == true end,
        atDefault = function(self) return select(2, self:WatchDealsMinProfit()) == true end,
    })
    -- The Sections tab's (Retail and WoW Forever): a switch for each section the sidebar can
    -- show, Settings aside, and the section the window opens on.
    for i = 1, #NAV do
        local id = NAV[i].id
        if grid.nav.IDS[id] then
            BBB:RegisterPreference({
                id = "nav." .. id, page = "sections", group = "sections", kind = "toggle",
                default = true, label = TEXT.navShown, text = NAV[i].text,
                offered = function()
                    return BBB.FIRST_OPEN == true and grid.nav.keepable(id) and grid.navShown(id)
                end,
                read = function() return not UI.SectionHidden(id) end,
                write = function(_, on) return grid.nav.setShown(id, on) end,
            })
        end
    end
    BBB:RegisterPreference({
        id = "nav.open", page = "sections", group = "sections", kind = "choice",
        default = grid.nav.LAST, label = TEXT.navOpen,
        offered = function() return BBB.FIRST_OPEN == true end,
        choices = function() return grid.nav.choices(true) end,
        read = function() return grid.nav.opening() or grid.nav.LAST end,
        write = function(_, id) return grid.nav.setOpen(id) end,
    })
end

if type(BBB.RegisterPreference) == "function" then grid.prefs.register() end

-- The page's search (UI/SettingsFind.lua, Retail and WoW Forever).
if type(BBB._settingsFind) == "function" then
    BBB._settingsFind({ grid = grid, text = TEXT, commands = HELP_COMMANDS, call = call })
    BBB._settingsFind = nil
end

local function buildSettings(win, host)
    local state = UI.WindowState()
    local md = themeSpace("md", 8)
    -- The section's title, outside the scroll frame so it stays put.
    local header = nil
    if type(UI.SectionHeader) == "function" then
        header = UI.SectionHeader(host, {
            titleResolver = NAV_BY_ID.settings.text,
            point = { { "TOPLEFT", host, "TOPLEFT", 0, 0 },
                      { "TOPRIGHT", host, "TOPRIGHT", 0, 0 } },
            search = grid.find and grid.find.box(function() return win._sections.settings end) or nil,
        })
    end
    -- THE TAB ROW, under the title and standing on the card it opens into: the tabs at
    -- its left, the press that restores the shown tab's defaults at its right end.
    local tabHeight = themeRow("header", 22)
    local tabRow = UI.Frame(host, {
        height = tabHeight,
        point = { { "TOPLEFT", header or host, header and "BOTTOMLEFT" or "TOPLEFT", 0,
                    header and -md or 0 },
                  { "TOPRIGHT", header or host, header and "BOTTOMRIGHT" or "TOPRIGHT", 0,
                    header and -md or 0 } },
    })
    if not tabRow then return nil end
    -- THE PAGE'S ONE SURFACE: a card filling the well under the tabs, the groups stacked
    -- on it, so the page is one raised sheet and no group draws a box of its own.
    local page = UI.Panel(host, {
        point = { { "TOPLEFT", tabRow, "BOTTOMLEFT", 0, 0 },
                  { "BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0 } },
    })
    if not page then return nil end
    -- The scrollbar's band only while the page scrolls; the stack's padding is the
    -- card's inset and the gutter before the bar. In from the card's edge, clear of its
    -- lip and its round corners.
    local inset = themeSpace("sm", 4)
    -- A page taller than its window lays its groups at the sm gap: the spacing never
    -- pushes a line out of view (UI.Stack `gapsYield`). On Retail and WoW Forever, where
    -- that still leaves a scroll, the page's padding and each rule's gap yield too, then a
    -- box's refusal leaves its own line (`yieldDeeper`: grid.groupHead,
    -- grid.highlight.layoutBox).
    local section = UI.Stack(page, {
        scroll = true, gap = "md", padding = "md", scrollBand = "auto",
        gapsYield = "always", yieldGap = "sm", yieldDeeper = BBB.FIRST_OPEN == true and 2 or 0,
        point = { { "TOPLEFT", page, "TOPLEFT", inset, -inset / 2 },
                  { "BOTTOMRIGHT", page, "BOTTOMRIGHT", -inset, inset / 2 } },
    })
    if not section then return nil end
    section.header, section.page, section.tabRow = header, page, tabRow
    -- The tab chosen since the page first opened is the window's for the session.
    section.tab = grid.prefs.tabOf(win._settingsTab) ~= nil and win._settingsTab or "general"
    section.tabLabels = { general = {}, game = {}, auction = {}, locks = {}, sections = {}, help = {} }
    section.prefRows, section.prefById, section.tabOffered = {}, {}, {}
    -- The scroll frame shows its canvas through a window the size of the stack; asked
    -- to clip, so a canvas taller than the card is cut inside the card's edge on every
    -- client rather than on the ones that clip scroll children by default.
    if section.scrollFrame then call(section.scrollFrame, "SetClipsChildren", true) end
    -- The card's inset around the stack is the page too: a wheel there scrolls it.
    call(page, "EnableMouseWheel", true)
    call(page, "SetScript", "OnMouseWheel", function(_, delta)
        local wheel = section.GetScript and section:GetScript("OnMouseWheel")
        if type(wheel) == "function" then wheel(section, delta) end
    end)
    local canvas = section:Host()

    -- ── The Window group ─────────────────────────────────────────────────
    local panel = titledPanel(canvas, TEXT.settingsWindow)
    if not panel then return nil end
    section.window = panel

    -- THE SCALE: the kit's stepper with a read-out ("100%"), each end greyed with its
    -- reason; each press stays under the pointer (win:NudgeScale), so the stepper is told
    -- which one asked.
    section.scaleLabel = rowLabel(panel, TEXT.scale)
    local lowest = math.floor(UI.WINDOW_MIN_SCALE * 100 + 0.5)
    local highest = math.floor(UI.WINDOW_MAX_SCALE * 100 + 0.5)
    section.scale = UI.Stepper(panel, {
        editable = false, min = lowest, max = highest,
        step = math.floor(UI.WINDOW_SCALE_STEP * 100 + 0.5),
        value = math.floor(state.scale * 100 + 0.5),
        width = grid.FORM_CONTROL, height = grid.controlHeight(),
        format = TEXT.scaleValue,
        onChange = function(value)
            local st = UI.WindowState()
            local current = math.floor(st.scale * 100 + 0.5)
            if value == current then return end
            local pressed = value < current and section.scaleDown or section.scaleUp
            win:NudgeScale(value / 100 - st.scale, pressed)
        end,
    })
    if section.scale then
        section.scaleDown = section.scale.minus
        section.scaleUp = section.scale.plus
        section.scaleValue = section.scale.readout
    end
    -- Sized to its own words, and named for all it does: it puts back the shipped
    -- size as well as the position.
    section.reset = UI.Button(panel, {
        kind = "secondary", fit = true, height = grid.controlHeight(),
        onClick = function() win:ResetPosition() end,
    })
    if section.reset then section.reset:SetWords(TEXT.reset) end

    section.sidebarLabel = rowLabel(panel, TEXT.sidebarLabel)
    section.sidebar = checkRow(panel, TEXT.sidebar, sidebarExpanded(win),
        function(on) win:SetSidebarExpanded(on) end)

    section.minimapLabel = rowLabel(panel, TEXT.minimapLabel)
    section.minimap = checkRow(panel, TEXT.minimap, not state.minimapHide,
        function(on) win:SetMinimapShown(on) end)
    -- The switch's hover names the command that sets it, as a registry row's does.
    local minimapDef = grid.prefs.ask("PreferenceInfo", "window.minimap")
    if type(minimapDef) == "table" then grid.prefs.tip({ def = minimapDef }, section.minimap) end
    section.minimapLock = checkRow(panel, TEXT.minimapLock, state.minimapLock,
        function(on) win:SetMinimapLocked(on) end)
    grid.prefs.addLabel(section, "general", section.scaleLabel)
    grid.prefs.addLabel(section, "general", section.sidebarLabel)
    grid.prefs.addLabel(section, "general", section.minimapLabel)

    -- ── The Display group: how the window draws, apart from where it sits.
    local display = titledPanel(canvas, TEXT.settingsDisplay)
    if display then
        section.density = choiceRow(display, "density", TEXT.density, {
            { id = "regular", text = TEXT.densityRegular },
            { id = "compact", text = TEXT.densityCompact },
        }, state.density, function(id) win:SetDensity(id) end)
        section.colour = choiceRow(display, "colour", TEXT.colour, {
            { id = "off", text = TEXT.colourOff },
            { id = "deuter", text = TEXT.colourDeuter },
            { id = "protan", text = TEXT.colourProtan },
            { id = "tritan", text = TEXT.colourTritan },
        }, state.colorblind, function(id) win:SetColorVision(id) end)
        section.access = sentence(display, TEXT.access, "text.low")
        grid.prefs.addLabel(section, "general", section.density.label)
        grid.prefs.addLabel(section, "general", section.colour.label)
        -- How every money box is typed (Preferences.lua `money.copper`), the registry's
        -- one row in this group.
        if type(grid.prefs.ask("PreferenceInfo", "money.copper")) == "table" then
            display.prefRows = {}
            grid.prefs.row(section, display, "general", "money.copper",
                grid.prefs.ask("PreferenceInfo", "money.copper"))
        end
    end
    section.display = display

    -- ── The Auction house window group: where the lists open at the auction house.
    -- The mount choice where the dock can embed, and the way back for a dragged dock:
    -- the press that lets go of its dropped place, built wherever a dock ships and shown
    -- only while the lists have a window to move (RefreshSettings).
    local house = (dockChoiceOffered() or type(UI.DockById) == "function")
        and titledPanel(canvas, TEXT.house) or nil
    if house then
        section.house = house
        if dockChoiceOffered() then
            section.dock = choiceRow(house, "dock", TEXT.dock, {
                { id = "auto", text = TEXT.dockAuto },
                { id = "companion", text = TEXT.dockCompanion },
            }, state.dockMount, function(id) win:SetDockMount(id) end)
            grid.prefs.addLabel(section, "auction", section.dock.label)
        end
        if type(UI.DockById) == "function" then
            section.dockReset = UI.Button(house, {
                kind = "secondary", fit = true, height = grid.controlHeight(),
                onClick = function() win:ResetDockPosition() end,
            })
            if section.dockReset then
                section.dockReset:SetWords(TEXT.dockReset)
                call(section.dockReset, dockIsWindow() and "Show" or "Hide")
                if section.dock == nil then
                    section.dockLabel = rowLabel(house, TEXT.dock)
                    grid.prefs.addLabel(section, "auction", section.dockLabel)
                end
            end
        end
        function house:ContentHeight()
            return grid.layoutHousePanel(section, settingsWidth(section))
        end
    end

    -- ── The Auctioning group: the door to the posting rules. The rules are
    -- edited in ONE place, the Auctioning section's own panel, which reads and
    -- writes them through the lane; this press opens the section with them open,
    -- rather than a second copy of eight controls that could disagree with it.
    local auctioning = titledPanel(canvas, TEXT.auctioning)
    if auctioning then
        auctioning.rules = UI.Button(auctioning, {
            kind = "secondary", fit = true, minWidth = grid.FORM_CONTROL,
            height = grid.controlHeight(),
            tooltipKey = "AUC_SETTINGS_NOTE", tooltipFallback = TEXT.auctioningNote(),
            onClick = function()
                -- Both calls guarded alike: a raise in the section switch must not
                -- take the rules panel's own open down with it, and the click's
                -- script is not wrapped for us.
                if type(win.Select) == "function" then
                    pcall(win.Select, win, "auctioning", true)
                end
                if type(BBB.AuctioningToggleRules) == "function" then
                    pcall(BBB.AuctioningToggleRules, BBB, true)
                end
                -- Where the auction house's dock holds the section, the rules opened
                -- there: the hand-off's own press goes to them, so the press does not
                -- leave the player on the hand-off sentence.
                local press = dockHeld.auctioning and HELD_PRESS[heldMount()] or nil
                if press ~= nil then pcall(press.go, "auctioning") end
            end,
        })
        if auctioning.rules then auctioning.rules:SetWords(TEXT.auctioningRules) end
        auctioning.note = sentence(auctioning, TEXT.auctioningNote, "text.mid")
        grid.hidden.build(section, auctioning)
    end
    section.auctioning = auctioning
    section.locks = grid.lock.build(section, canvas)
    section.sections = grid.navTab.build(section, canvas)
    section.docktabs = grid.dockTabs.build(section, canvas)

    -- ── The Vendor group: the least profit before the vendor's panel names an item.
    local vendor = vendorGain.offered() and titledPanel(canvas, TEXT.vendor) or nil
    if vendor then
        vendor.gainLabel = rowLabel(vendor, TEXT.vendorGain)
        grid.prefs.addLabel(section, grid.PANELS_PAGE, vendor.gainLabel)
        vendor.gain = UI.MoneyInput(vendor, {
            width = grid.FORM_CONTROL, height = grid.controlHeight(),
            onMode = grid.moneyMode,
            onEnter = function() vendorGain.commit(win, vendor) end,
        })
        if vendor.gain then
            -- No coin echo: the box itself reads back what it holds, and what it cannot
            -- read is said on the line under the row. Let go of, not only hidden, so no
            -- parse writes coin icons into a region the page still carries.
            call(vendor.gain.echo, "Hide")
            vendor.gain.echo = nil
            call(vendor.gain, "HookScript", "OnEditFocusLost", function()
                vendorGain.commit(win, vendor)
            end)
            if type(UI.AttachTooltip) == "function" then
                UI.AttachTooltip(vendor.gain,
                    { captionFn = TEXT.vendorGain, bodyFn = TEXT.vendorNote })
            end
            -- Retail and WoW Forever say it on hover alone, the label's too, and stand a
            -- refusal in its place on the box's row.
            if BBB.FIRST_OPEN == true then
                vendor.noteOnHover = true
                vendorGain.labelHover(vendor)
            else
                vendor.note = sentence(vendor, TEXT.vendorNote, "text.mid")
            end
        end
        -- What the last entry could not do, in the refusal's register: the kit's
        -- danger mark, then the sentence at full strength.
        vendor.gainStatus = sentence(vendor, nil, "text.hi")
        if vendor.gainStatus then
            call(vendor.gainStatus, "Hide")
            if type(UI.Badge) == "function" then
                vendor.gainMark = UI.Badge(vendor, { width = grid.BADGE_WIDTH })
            end
            if vendor.gainMark then
                vendor.gainMark:SetState("danger")
                call(vendor.gainMark, "Hide")
            end
        end
        vendorGain.paint(win, vendor)
    end
    section.vendor = vendor
    section.highlight = grid.highlight.build(section, canvas)
    section.deals = grid.deals.build(win, section, canvas)

    -- ── The help group: how to reach this window, and what this client does
    -- without. Titled as help, because that is what its standing lines are; the
    -- does-without heading is its own, over the client's differences, and shows only
    -- while there is one.
    local help = titledPanel(canvas, TEXT.help)
    if help then
        buildHelpRows(help)
        grid.buildReportRow(help)
        help.without = UI.Label(help, { font = "body", color = "text.head" })
        -- STATED, NOT SILENT. A client with no UISpecialFrames closes this window by
        -- its button alone, a client with no `Minimap` has no minimap button, and a
        -- difference the player cannot see is a difference they will report as a bug.
        help.noEscape = sentence(help, nil, "text.low")
        help.noMinimap = sentence(help, nil, "text.low")
        -- Retail and WoW Forever leave it to /bbb status (Core.lua).
        if BBB.FIRST_OPEN ~= true then help.themeNotes = sentence(help, nil, "text.low") end
    end
    section.help = help
    section.news = grid.news.build(section, canvas)

    -- Each group is MEASURED by the stack: its height is whatever its rows take at the
    -- width the section is laid out at.
    function panel:ContentHeight() return layoutWindowPanel(section, settingsWidth(section)) end
    if display then
        function display:ContentHeight()
            return layoutDisplayPanel(section, settingsWidth(section))
        end
    end
    if auctioning then
        function auctioning:ContentHeight()
            return layoutAuctioningPanel(section, settingsWidth(section))
        end
    end
    if vendor then
        function vendor:ContentHeight()
            return layoutVendorPanel(section, settingsWidth(section))
        end
    end
    if help then
        function help:ContentHeight() return layoutHelpPanel(section, settingsWidth(section)) end
    end
    -- The groups in tab order, the registry's own built as they are reached.
    for i = 1, #grid.SETTINGS_TABS do
        local tab = grid.SETTINGS_TABS[i]
        for j = 1, #tab.groups do
            local name = tab.groups[j]
            if section[name] == nil and grid.PREF_GROUPS[name] ~= nil then
                section[name] = grid.prefs.group(section, canvas, tab, name)
            end
            if section[name] ~= nil then section:Add(section[name], { measure = true }) end
        end
    end

    -- The press first: the tabs' room on the row is what it leaves them.
    section.restore = UI.Button(tabRow, {
        kind = "secondary", fit = true, height = tabHeight,
        point = { "TOPRIGHT", tabRow, "TOPRIGHT", 0, 0 },
        onClick = function() grid.prefs.askRestore(win, section) end,
    })
    grid.prefs.fitRestore(section)
    section.tabs = UI.TabBar(tabRow, {
        tabs = grid.prefs.tabSpecs(section),
        -- As wide as their words; the chosen tab wears the card it opens into.
        fit = true, wrap = true, ground = "bg.card", selected = section.tab,
        room = function() return grid.prefs.tabRoom(section) end,
        point = { "TOPLEFT", tabRow, "TOPLEFT", 0, 0 },
        onSelect = function(id) grid.prefs.showTab(win, section, id) end,
    })
    call(tabRow, "SetScript", "OnSizeChanged", function(self, width)
        self._width = tonumber(width)
        grid.prefs.layTabs(section)
    end)
    if grid.find ~= nil and header ~= nil and header.search ~= nil then
        grid.find.build(section, canvas)
    end

    function section:PreferenceControl(id) return grid.prefs.control(self, id) end

    -- A font that moved (the scale stepper's own legibility floor, a locale arriving)
    -- moves every caption's measured width, so the section re-lays itself.
    function section:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        grid.prefs.fitRestore(self)
        grid.prefs.layTabs(self)
        self:Reflow()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(section) end

    refreshHelp(section)
    grid.prefs.sync(section)
    section:Reflow()
    return section
end

-- THE SHELL'S OWN SECTION, REGISTERED THROUGH THE SHELL'S OWN SEAM (one registry, one
-- path; a consumer registering "settings" wins). At FILE SCOPE through the internal door:
-- the public one answers nil under the kill switch.
holdSection("settings", {
    build = function(container, win)
        win = win or window
        if win == nil then return nil end
        local panel = buildSettings(win, container)
        win._sections.settings = panel or false
        -- And as a handle on the container, so a frame walk reads this section's
        -- cells: `_sections` is underscore-prefixed and the derived walk skips it by
        -- design.
        container.panel = panel
        win:RefreshSettings()
        return panel
    end,
    -- Each showing re-reads the help rows and what the registry offers: a key bound in
    -- the game's menu, or a setting whose surface came or went, while the window was
    -- closed is as it stands when it opens again.
    activate = function()
        local panel = window and window._sections and window._sections.settings
        if type(panel) ~= "table" then return false end
        refreshHelp(panel)
        -- The lock is the page's own control, not a registry row: another addon's lock is read here.
        if type(UI.KeepLauncherLock) == "function" then UI.KeepLauncherLock() end
        if panel.minimapLock then panel.minimapLock:SetChecked(UI.WindowState().minimapLock) end
        -- The dock's row can be named after the page was built (a build read late).
        if panel.docktabs then grid.dockTabs.paint(panel.docktabs) end
        if type(panel.prefRows) == "table" then
            for i = 1, #panel.prefRows do panel.prefRows[i].refusal = nil end
            panel.restoreHeld = nil
            grid.prefs.sync(panel)
        end
        if type(panel.Reflow) == "function" then panel:Reflow() end
        return true
    end,
    -- The page left, or the window closed: it opens again on its tab.
    deactivate = function()
        local panel = window and window._sections and window._sections.settings
        if type(panel) ~= "table" then return end
        grid.prefs.standDown(panel)
        if panel.finding ~= nil then grid.find.leave(panel) end
    end,
})

-- ── Keeping a pressed control where the pointer is ──────────────────────────

-- A region's positive, finite effective scale, or 1 where the client will not say.
local function effectiveScaleOf(region)
    if type(region) ~= "table" or type(region.GetEffectiveScale) ~= "function" then
        return 1
    end
    local ok, value = pcall(region.GetEffectiveScale, region)
    if not ok or type(value) ~= "number" or value <= 0 or value ~= value then return 1 end
    return value
end

-- Where a region's centre is on the SCREEN: its centre in its own units times its
-- effective scale, the one space two scales can be compared in. nil where the client
-- will not answer a centre, and then nothing below moves the window.
local function screenCenter(region)
    if type(region) ~= "table" or type(region.GetCenter) ~= "function" then return nil end
    local ok, x, y = pcall(region.GetCenter, region)
    if not ok or type(x) ~= "number" or type(y) ~= "number" or x ~= x or y ~= y then
        return nil
    end
    local scale = effectiveScaleOf(region)
    return x * scale, y * scale
end

-- Move the window by however far `region` drifted from the screen point (x0, y0).
-- An anchor offset is in the window's own units, so the screen distance is divided
-- by its effective scale; the anchor points stay the ones the window already had. The
-- asked place moves by the exact distance and the frame lands on the grid, within half
-- a pixel of it.
local function keepOnScreen(win, region, x0, y0)
    local x1, y1 = screenCenter(region)
    if x1 == nil then return false end
    local dx, dy = x0 - x1, y0 - y1
    if dx == 0 and dy == 0 then return false end
    if type(win.GetPoint) ~= "function" or (tonumber(call(win, "GetNumPoints")) or 0) < 1 then
        return false
    end
    local g = grid.adopt(win)
    if g == nil then return false end
    local scale = effectiveScaleOf(win)
    g.x, g.y = g.x + dx / scale, g.y + dy / scale
    grid.apply(win)
    return win:PersistGeometry(true)
end

-- A frame's box in UIParent's units (left, right, bottom, top), or nil where the client
-- will not answer an edge.
local function boxInParent(frame)
    local edges = {}
    for i, method in ipairs({ "GetLeft", "GetRight", "GetBottom", "GetTop" }) do
        local value = call(frame, method)
        if type(value) ~= "number" or value ~= value then return nil end
        edges[i] = value
    end
    local ratio = effectiveScaleOf(frame) / effectiveScaleOf(_G.UIParent)
    return edges[1] * ratio, edges[2] * ratio, edges[3] * ratio, edges[4] * ratio
end

-- THE WINDOW STEPS OFF THE MODERN HOUSE. Called by the auction dock's show edge: a
-- window open on Shopping, Auctioning or Cancel scan that overlaps the house slides
-- right to the house's edge, as far as the screen allows. Neither the dock nor the
-- stored geometry is touched: the next open puts the window back where the player
-- keeps it, and the house closing moves nothing. Where the dock is open beside the
-- house it holds the list and the window already says so, so nothing slides over it.
-- The slide is kept apart from the player's place (`_slidDx`, in the window's units): a
-- resize or a scale press while slid stores the place without it, a drag makes the
-- dropped place the player's, and a section command on the shown window keeps it.
function UI.SlideWindowOffHouse()
    local win = window
    if win == nil or call(win, "IsShown") ~= true or not AH_SECTION[win._section] then
        return false
    end
    if type(BBB.AuctionGeneration) ~= "function" then return false end
    local okGen, generation = pcall(BBB.AuctionGeneration, BBB)
    if not okGen or generation ~= "modern" or type(UI.DockById) ~= "function" then
        return false
    end
    local okDock, dock = pcall(UI.DockById, "auction")
    if not okDock or type(dock) ~= "table" or type(dock.Host) ~= "function" then
        return false
    end
    -- The pane is inside the house, so a window over the house covers it as well: the
    -- window steps off whether or not the pane is up.
    local paned = type(dock.Mode) == "function" and select(2, pcall(dock.Mode, dock)) == "pane"
    if not paned and type(dock.IsOpen) == "function"
        and select(2, pcall(dock.IsOpen, dock)) == true then
        return false
    end
    local okHost, host = pcall(dock.Host, dock)
    if not okHost or type(host) ~= "table" then return false end
    return UI.SlideWindowOff(host)
end

-- THE SAME STEP OFF THE GAME'S MAIL WINDOW, which opens at the screen's left edge as ours does: a
-- window open on Mail (Retail and WoW Forever) as the mailbox opens, or opened there by the player.
function UI.SlideWindowOffMail()
    local win, host = window, rawget(_G, "MailFrame")
    if BBB.FIRST_OPEN ~= true or win == nil or win._section ~= "mail" or call(win, "IsShown") ~= true
        or type(host) ~= "table" or BBB.OnScreen(host, false) ~= true then
        return false
    end
    return UI.SlideWindowOff(host)
end

--- The shown window slid right off `host`, a game window it stands on, as far as the screen
--- allows, kept apart from the player's place as above. Answers whether it moved.
function UI.SlideWindowOff(host)
    local win = window
    if win == nil or type(host) ~= "table" or call(win, "IsShown") ~= true then return false end
    local hl, hr, hb, ht = boxInParent(host)
    local wl, wr, wb, wt = boxInParent(win)
    if hl == nil or wl == nil then return false end
    if math.min(wr, hr) - math.max(wl, hl) <= 0.5 or math.min(wt, ht) - math.max(wb, hb) <= 0.5
    then
        return false
    end
    local screenW = parentSize()
    local gap = tonumber(UI.DOCK_COMPANION_GAP) or 4
    local dx = hr + gap - wl
    if screenW ~= nil then dx = math.min(dx, screenW - wr) end
    if dx <= 0.5 or (tonumber(call(win, "GetNumPoints")) or 0) < 1 then return false end
    local ok, point = pcall(win.GetPoint, win, 1)
    if not ok or not ANCHOR_POINTS[point] then return false end
    if grid.adopt(win) == nil then return false end
    local ratio = effectiveScaleOf(win) / effectiveScaleOf(_G.UIParent)
    win._slidDx = (tonumber(win._slidDx) or 0) + dx / ratio
    grid.apply(win)
    return true
end

-- ── Building the window ─────────────────────────────────────────────────────

local function buildWindow()
    if not UI.ShellEnabled() then return nil end
    if not widgets() then return nil end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local state = UI.WindowState()
    local flat = grid.material("window") == nil
    local win = UI.Frame(_G.UIParent, {
        name = UI.WINDOW_FRAME_NAME,
        width = state.width, height = state.height,
        bg = flat and "bg.window" or nil, border = flat and "line.hard" or nil,
        strata = grid.WINDOW_STRATA,
    })
    if not win then return nil end
    grid.dress(win)
    -- The ratio the chrome's hairlines are about to be drawn at; ApplyGeometry re-snaps
    -- them only when the stored scale moves it.
    win._gridRatio = grid.ratio(win)
    call(win, "Hide")
    call(win, "EnableMouse", true)
    call(win, "SetMovable", true)
    call(win, "SetClampedToScreen", true)
    -- TOPLEVEL: a click brings the window above its strata's other frames; every show
    -- raises it too (BBB:ShowUIWindow).
    call(win, "SetToplevel", true)
    call(win, "RegisterForDrag", "LeftButton")
    call(win, "SetScript", "OnDragStart", function(self)
        pcall(self.StartMoving, self)
        grid.beginMove(self)
    end)
    -- The client leaves a drag at whatever fraction the pointer stopped on: the stored
    -- place is re-applied on the grid, where a /reload will put it.
    call(win, "SetScript", "OnDragStop", function(self)
        grid.endMove(self)
        pcall(self.StopMovingOrSizing, self)
        self._slidDx = nil
        self:PersistGeometry(true)
        self:ApplyGeometry()
    end)

    win._sections = {}
    -- The thirteen section shells, keyed by id. Separate from `_sections` above, which
    -- holds what a section's BUILD produced (the Settings panel, today): one is the
    -- shell's bookkeeping and the other is the section's own handle, and merging
    -- them would make `RefreshSettings` read a record rather than a panel.
    win._sectionRecords = {}

    -- ── The published surface ───────────────────────────────────────────
    --
    -- Every method takes `player` where a write can follow: restoring a stored section on
    -- open is not a change, so it writes nothing.

    function win:Section() return self._section end
    function win:NavRow(id) return self.navRows and self.navRows[id] or nil end

    -- The stored geometry, on the grid at the stored scale (SetScale first, so the grid is
    -- the scale's). `keepSlide`: a resize while slid off the house stays beside it.
    function win:ApplyGeometry(keepSlide)
        local st = UI.WindowState()
        call(self, "SetScale", st.scale)
        -- ANCHORED TO UIParent ONLY. A saved anchor naming a foreign frame — an
        -- addon the player has since uninstalled — would leave this window
        -- unreachable, so the relative frame is never persisted and never read.
        self._geom = { point = st.point, relPoint = st.relPoint, x = st.x, y = st.y,
            width = st.askWidth, height = st.askHeight }
        if not keepSlide then self._slidDx = nil end
        if grid.apply(self) then grid.resnap() end
        return st
    end

    -- Whole units, from what is ASKED (grid.adopt takes in a drag or a resize first), so a
    -- store after a change the player did not make writes back what was read.
    function win:PersistGeometry(player)
        local fields = {}
        local g = grid.adopt(self)
        -- The ASK, bounded below only: the screen's bound is applied where the frame is
        -- sized (grid.apply) and where the store is read (UI.WindowState), so a move at a
        -- scale that shrank the frame does not write the shrink back as the player's size.
        local width = BBB.StoredBound(g and g.width or call(self, "GetWidth"), nil)
        local height = BBB.StoredBound(g and g.height or call(self, "GetHeight"), nil)
        if width then
            fields.width = clampSize(math.floor(width + 0.5), UI.WINDOW_MIN_WIDTH, nil)
        end
        if height then
            fields.height = clampSize(math.floor(height + 0.5), UI.WINDOW_MIN_HEIGHT, nil)
        end
        if g ~= nil then
            fields.point, fields.relPoint = g.point, g.relPoint
            fields.x, fields.y = clampOffset(g.x), clampOffset(g.y)
        elseif type(self.GetPoint) == "function" and (call(self, "GetNumPoints") or 0) > 0 then
            local ok, point, _, relPoint, x, y = pcall(self.GetPoint, self, 1)
            if ok and ANCHOR_POINTS[point] then
                fields.point = point
                fields.relPoint = ANCHOR_POINTS[relPoint] and relPoint or point
                fields.x = clampOffset((tonumber(x) or 0) - (tonumber(self._slidDx) or 0))
                fields.y = clampOffset(y)
            end
        end
        return UI.SaveWindowState(fields, player)
    end

    -- LAZILY, ONCE. A section's host is created on its first selection and kept for
    -- the session: WoW frames cannot be destroyed, so thirteen trees built at open are
    -- thirteen trees a player who only ever looks at the Dashboard pays for. Leaving a
    -- section stands its own timers down through `deactivate`; arriving runs
    -- `activate`. Neither edge fires for a re-selection of the section already open.
    function win:Select(id, player)
        local wanted = SECTION_SET[id] and id or DEFAULT_SECTION
        local previous = self._section
        -- A hidden section is never opened: the window stays where it is, or, with none open
        -- or that one hidden too, takes the next the sidebar shows.
        if UI.SectionHidden(wanted) then
            wanted = (previous ~= nil and SECTION_SET[previous] and not UI.SectionHidden(previous))
                and previous or grid.nav.after(wanted) or "settings"
        end
        if previous ~= nil and previous ~= wanted then
            local leaving = sectionRecord(self, previous, false)
            if leaving ~= nil then deactivateSection(leaving) end
        end
        self._section = wanted
        paintNav(self)
        local record = sectionRecord(self, wanted, true)
        if record ~= nil then
            for otherId, other in pairs(self._sectionRecords) do
                if otherId ~= wanted then call(other.host, "Hide") end
            end
            paintSection(self, record)
            call(record.host, "Show")
            if previous ~= wanted then activateSection(record) end
        end
        -- EVERY row, not only the one just opened: a section's count changes while
        -- the player is looking at a different one, and the sidebar is where they
        -- find out. Thirteen guarded reads on a click, and no timer anywhere.
        self:RefreshBadges()
        if player == true then
            self._displaced = nil
            UI.SaveWindowState({ section = wanted }, true)
            -- Settings asked for anew shows its tab, not what was last searched for.
            local settings = wanted == "settings" and self._sections.settings
            if settings and settings.finding ~= nil then grid.find.leave(settings) end
        end
        return wanted
    end

    -- ── The section surface a sibling spec drives ───────────────────────
    --
    -- Every one of these is nil-safe on a section that has never been opened,
    -- because a consumer learns its plan went stale long before the player looks at
    -- its row.

    function win:SectionHost(id)
        local record = sectionRecord(self, id, false)
        return record and record.host or nil
    end

    function win:SectionContainer(id)
        local record = sectionRecord(self, id, false)
        return record and record.container or nil
    end

    function win:SectionView(id)
        local record = sectionRecord(self, id, false)
        return record and record.view or nil
    end

    function win:SectionState(id)
        return shownVariant(sectionRecord(self, id, false))
    end

    -- PINNED, so the player switching away and back does not silently drop a state
    -- the section put up. Cleared by ClearSectionState, by a re-registration and by
    -- the dock hand-off, each of which is a newer statement about the same section.
    function win:SetSectionState(id, variant, model)
        if UI.StateModel(variant) == nil then return false end
        local record = sectionRecord(self, id, true)
        if record == nil then return false end
        if not showState(record, variant, model) then return false end
        record.pinned = true
        refreshBadge(self, id)
        return true
    end

    function win:ClearSectionState(id)
        local record = sectionRecord(self, id, false)
        if record == nil then return false end
        record.pinned = nil
        paintSection(self, record)
        refreshBadge(self, id)
        return true
    end

    function win:Badge(id)
        local row = (type(self.navRows) == "table") and self.navRows[id] or nil
        return row and row.badge or nil
    end

    function win:BadgeCount(id)
        local row = (type(self.navRows) == "table") and self.navRows[id] or nil
        return row and row.badgeCount or nil
    end

    function win:RefreshBadge(id) return refreshBadge(self, id) end

    function win:RefreshBadges()
        for i = 1, #SECTIONS do refreshBadge(self, SECTIONS[i]) end
        return true
    end

    -- ── The settings (grid.prefs holds each one's body) ───────────────────

    function win:SetWindowScale(value)
        local scale = grid.prefs.scale(self, value)
        grid.prefs.changed(self, "window.scale")
        return scale
    end

    -- `pressed` is the control that asked, and it STAYS UNDER THE POINTER. A scale
    -- change rescales the window about its own anchor, so a stepper away from that
    -- anchor moved with it: one press of "-" at 1024x768 left the stepper 4.3 units
    -- from the pointer that pressed it, and the second press missed. The window's
    -- offset moves by what the press moved the control, then is stored like a drag.
    function win:NudgeScale(delta, pressed)
        local st = UI.WindowState()
        local x0, y0 = screenCenter(pressed)
        local scale = self:SetWindowScale(st.scale + (tonumber(delta) or 0), true)
        if x0 ~= nil then keepOnScreen(self, pressed, x0, y0) end
        return scale
    end

    function win:SidebarExpanded() return sidebarExpanded(self) end

    function win:SetSidebarExpanded(expanded)
        expanded = grid.prefs.sidebar(self, expanded)
        grid.prefs.changed(self, "window.sidebar")
        return expanded
    end

    function win:SetDensity(id)
        local density = grid.prefs.density(self, id)
        grid.prefs.changed(self, "window.density")
        return density
    end

    function win:SetColorVision(id)
        local mode = grid.prefs.colour(self, id)
        grid.prefs.changed(self, "window.colour")
        return mode
    end

    function win:SetDockMount(id)
        local mount = grid.prefs.dock(self, id)
        grid.prefs.changed(self, "window.dock")
        return mount
    end

    function win:SetMinimapShown(shown)
        shown = grid.prefs.minimap(self, shown)
        grid.prefs.changed(self, "window.minimap")
        return shown
    end

    function win:SetMinimapLocked(locked)
        locked = grid.prefs.minimapLock(self, locked)
        grid.prefs.changed(self, "window.minimapLock")
        return locked
    end

    function win:ResetPosition()
        UI.SaveWindowState({
            point = UI.WINDOW_DEFAULT_POINT, relPoint = UI.WINDOW_DEFAULT_POINT, x = 0, y = 0,
            width = UI.WINDOW_DEFAULT_WIDTH, height = UI.WINDOW_DEFAULT_HEIGHT,
        }, true)
        return self:ApplyGeometry()
    end

    -- The auction-house dock's own reset: this window's geometry is not touched.
    function win:ResetDockPosition()
        return UI.ResetDockPosition()
    end

    -- Every Settings control reads what is IN FORCE, whoever changed it: the sidebar
    -- switch follows a collapse made anywhere, and the choice rows follow the stored
    -- cells. Then the section re-lays itself, since a caption that moved changes the
    -- width everything after it is placed from.
    function win:RefreshSettings()
        local panel = self._sections and self._sections.settings
        if type(panel) ~= "table" then return false end
        if type(UI.KeepLauncherLock) == "function" then UI.KeepLauncherLock() end
        local st = UI.WindowState()
        if panel.scale then panel.scale:SetValue(math.floor(st.scale * 100 + 0.5), true) end
        if panel.sidebar then panel.sidebar:SetChecked(sidebarExpanded(self)) end
        if panel.minimap then panel.minimap:SetChecked(not st.minimapHide) end
        if panel.minimapLock then panel.minimapLock:SetChecked(st.minimapLock) end
        if panel.density then panel.density:Choose(st.density) end
        if panel.colour then panel.colour:Choose(st.colorblind) end
        if panel.dock then panel.dock:Choose(st.dockMount) end
        if panel.vendor then vendorGain.paint(self, panel.vendor) end
        if panel.highlight then grid.highlight.paint(panel.highlight) end
        if panel.deals then grid.deals.paint(self, panel.deals) end
        if panel.auctioning then grid.hidden.paint(panel.auctioning) end
        if panel.locks then grid.lock.paint(panel.locks) end
        if panel.sections then grid.navTab.paint(panel.sections) end
        if panel.docktabs then grid.dockTabs.paint(panel.docktabs) end
        -- The reset press follows the mount in force: a window to move, or none.
        if panel.dockReset then
            call(panel.dockReset, dockIsWindow() and "Show" or "Hide")
        end
        refreshHelp(panel)
        local moved = type(panel.prefRows) == "table" and grid.prefs.sync(panel)
        if type(panel.Reflow) == "function" then panel:Reflow() end
        if moved then panel:ScrollTo(0) end
        return true
    end

    -- The window's own tree PLUS the section frames, which the tree walk cannot
    -- reach: `_sections` is bookkeeping and underscore keys are skipped by design,
    -- so the roots are seeded explicitly rather than by widening the skip rule.
    function win:ConfirmButtons()
        local out, seen = {}, {}
        collectConfirmButtons(self, out, seen)
        for _, frame in pairs(self._sections) do
            collectConfirmButtons(frame, out, seen)
        end
        -- And every section shell, whose host is a CHILD of the content well rather
        -- than a keyed field on it: the tree walk follows the handles the addon
        -- kept, so a registered section's buttons are unreachable from `win` alone
        -- and a fight would leave them armed.
        for _, record in pairs(self._sectionRecords) do
            collectConfirmButtons(record.host, out, seen)
        end
        return out
    end

    -- THE WINDOW'S OWN SHOW AND HIDE ARE SECTION EDGES TOO: closing stands the open
    -- section down, reopening activates it again and re-reads every badge; the
    -- `activated` latch makes both idempotent. Hooked where the client can hook. ONLY THE
    -- WINDOW'S OWN HIDE IS A CLOSE: OnHide reaches every shown descendant when UIParent
    -- hides (Alt+Z, a cinematic), with the window's own flag still set, and standing the
    -- section down there would cost it its selection.
    -- `_open` is the player's open, so UIParent hiding and showing again is silent.
    local hook = type(win.HookScript) == "function" and "HookScript" or "SetScript"
    call(win, hook, "OnHide", function(self)
        if self:IsShown() then return end
        grid.endMove(self)
        grid.liftWindow(self, false)
        if self._open then
            self._open = nil
            grid.sound("windowClose")
        end
        local record = sectionRecord(self, self._section, false)
        if record ~= nil then deactivateSection(record) end
        if type(UI.MarketCool) == "function" then pcall(UI.MarketCool) end
    end)
    call(win, hook, "OnShow", function(self)
        -- A window opening is one of the live-slot lane's triggers (LiveSlots.lua): before the
        -- rows settle and the page paints, so what it lands stands in this same opening.
        if type(BBB.OnLiveSlotWindowShown) == "function" then
            pcall(BBB.OnLiveSlotWindowShown, BBB)
        end
        if not self._open then
            grid.nav.settle(self)
            self._open = true
            grid.sound("windowOpen")
        end
        local record = sectionRecord(self, self._section, false)
        if record ~= nil then activateSection(record) end
        self:RefreshBadges()
        paintStatusBar(self)
        if type(UI.MarketWarm) == "function" then pcall(UI.MarketWarm) end
    end)

    buildTitleBar(win)
    buildStatusBar(win)
    buildSidebar(win)
    buildContent(win)
    buildGrip(win)
    -- A theme listener (held weakly by the theme; `window` holds the frame).
    function win:OnThemeChanged(kind)
        if kind == nil or kind == "colour" then grid.repaint(self) end
    end
    if type(UI.OnThemeChange) == "function" then pcall(UI.OnThemeChange, win) end
    win:ApplyGeometry()
    -- BEFORE the first selection: a restored Settings section builds inside it and
    -- states whether Escape works, which is this registration's answer.
    registerEscape()
    -- A section whose row this window did not build (its file stood it down) is not
    -- restored: the window opens on its default instead. The section the player chose to open
    -- on comes first, and a hidden one gives way to the next (win:Select).
    local restored = grid.nav.opening() or UI.WindowState().section
    local nav = NAV_BY_ID[restored]
    if type(nav) == "table" and win:NavRow(restored) == nil and not UI.SectionHidden(restored) then
        restored = DEFAULT_SECTION
    end
    win:Select(restored)
    return win
end

-- ── Combat ──────────────────────────────────────────────────────────────────
--
-- A PRESS HOLDING A TASK IS NEVER TOUCHED HERE: its own regen edges grey it for the fight
-- and hand it back after, over whatever task the surface armed it on meanwhile, and a
-- press waiting on the game keeps its observation (UI/Confirm.lua). Replaying the task it
-- held at the fight's start would act on a row the surface has since replaced.
--
-- WHAT WE DISARMED is every press holding none, and what it was showing: a bar saying the
-- surface's own words is left alone through the fight (the press greyed, its reason given
-- back); an idle bar says "In combat" and then goes idle, the press greyed again under its
-- own reason or handed back. Keyed by the button: the set leaving combat must be the set
-- that entered (a button built mid-fight disarms itself; one greyed before must not be
-- handed back enabled).
local combatHeld = nil

-- The reason a press carried before the fight, off the button's own fields (UI.Button
-- keeps a vocabulary id, or a key and its fallback), or nil for none. IN_COMBAT is not
-- a reason of its own: a press the client's own regen edge already greyed is idle.
local function priorReason(button)
    local id, key = rawget(button, "_reasonId"), rawget(button, "_reasonKey")
    if type(id) == "string" and id ~= "IN_COMBAT" then return { id = id } end
    if type(key) == "string" then
        return { key = key, fallback = rawget(button, "_reasonFallback") }
    end
    return nil
end

-- Whether the press's bar is saying something of the surface's own: any state but
-- idle (nothing said), ready (an armed press, which holds a context) and combat (ours).
-- A press with no bar says nothing.
local QUIET_BAR = { idle = true, ready = true, combat = true }

local function barSaysItsOwn(button)
    if type(button.ActionBar) ~= "function" then return false end
    local ok, bar = pcall(button.ActionBar, button)
    if not ok or type(bar) ~= "table" or type(bar.State) ~= "function" then return false end
    local okState, state = pcall(bar.State, bar)
    return okState and type(state) == "string" and not QUIET_BAR[state]
end

-- A press greyed under the reason it carried, or handed back with none.
local function restoreReason(button, reason)
    if type(button.SetReason) ~= "function" then return end
    if reason == nil then
        pcall(button.SetReason, button, nil)
    elseif reason.id ~= nil then
        pcall(button.SetReason, button, reason.id)
    else
        pcall(button.SetReason, button, reason.key, reason.fallback)
    end
end

-- Every section state view showing the Reload press, greyed for the fight or handed
-- back after it (syncReloadPress keeps the rule for a view shown mid-fight).
local function syncReloadPresses()
    if not window or type(window._sectionRecords) ~= "table" then return end
    for _, record in pairs(window._sectionRecords) do
        local view = record.view
        if view ~= nil and view._shellReload then syncReloadPress(view, true) end
    end
end

function BBB:OnUIWindowCombatStart()
    combat.fighting = true
    if not window then return false end
    syncReloadPresses()
    grid.keys.paint(window._sections.settings and window._sections.settings.help)
    combatHeld = {}
    for _, button in ipairs(window:ConfirmButtons()) do
        local ok, ctx = pcall(button.Context, button)
        local holdsTask = ok and type(ctx) == "table"
        if not holdsTask and barSaysItsOwn(button) then
            -- Greyed for the fight with its bar untouched (see above).
            combatHeld[button] = { reason = priorReason(button), keepBar = true }
            if type(button.SetReason) == "function" then
                pcall(button.SetReason, button, "IN_COMBAT")
            end
        elseif not holdsTask then
            combatHeld[button] = { reason = priorReason(button) }
            pcall(button.Disarm, button, "IN_COMBAT")
        end
    end
    return true
end

function BBB:OnUIWindowCombatEnd()
    combat.fighting = false
    local held = combatHeld
    combatHeld = nil
    syncReloadPresses()
    if window then grid.keys.paint(window._sections.settings and window._sections.settings.help) end
    -- The Market's warm-up stood down for the fight behind the open window.
    if window and call(window, "IsShown") == true and type(UI.MarketWarm) == "function" then
        pcall(UI.MarketWarm)
    end
    if not window or not held then return false end
    for button, was in pairs(held) do
        -- A press its surface armed during the fight is the surface's now: its own
        -- regen edge has handed it back over that task, and nothing of the fight's
        -- start is put back over it.
        local ok, ctx = pcall(button.Context, button)
        local holdsTask = ok and type(ctx) == "table"
        if not holdsTask and was.keepBar then
            -- The bar kept the surface's words; the press gets its reason back.
            restoreReason(button, was.reason)
        elseif not holdsTask then
            -- Idle again, the bar off "In combat", and the press greyed under the
            -- reason it carried or handed back.
            pcall(button.Disarm, button)
            restoreReason(button, was.reason)
        end
    end
    return true
end

-- The client changed the size of the world the window is anchored in: geometry is re-read
-- (bounded against UIParent on READ), so the window and its drag handle stay on screen.
-- Where the pixel grid moved with it, every hairline the theme drew is re-snapped first,
-- the docks' and the tooltip's with the window's, built or not.
function BBB:OnUIWindowDisplayChanged()
    -- The one broadcast: fonts re-dressed, every hairline re-sized and every listener
    -- (a list re-pools its pitch and marks) on the new grid, not the hairlines alone. Only
    -- when UIParent's grid really moved: a windowed client's drag-resize repeats the edge
    -- and a resolution change fires both events. The first edge always broadcasts.
    local ratio = grid.ratio(_G.UIParent)
    local moved = ratio ~= grid.displayRatio
    if moved then
        grid.displayRatio = ratio
        if type(UI.BroadcastThemeChange) == "function" then
            pcall(UI.BroadcastThemeChange, "scale")
        else
            grid.resnap()
        end
    end
    if not window then return false end
    -- Re-snapped just now at the window's present scale: ApplyGeometry re-snaps again
    -- only when the stored scale moves it.
    if moved then window._gridRatio = grid.ratio(window) end
    window:ApplyGeometry()
    return true
end

-- ── The addon-facing surface ────────────────────────────────────────────────

-- The edges the shell listens on, and the method each one runs. A table because the
-- wiring below is identical lines otherwise, and a divergence between copies is
-- exactly the kind nobody reads.
local SHELL_EVENTS = {
    { "PLAYER_REGEN_DISABLED", "OnUIWindowCombatStart" },
    { "PLAYER_REGEN_ENABLED", "OnUIWindowCombatEnd" },
    { "UI_SCALE_CHANGED", "OnUIWindowDisplayChanged" },
    { "DISPLAY_SIZE_CHANGED", "OnUIWindowDisplayChanged" },
}

-- Called once from Core:OnEnable. It wires those edges and NOTHING else: the
-- frame tree is built on the first open, because a player who never opens the
-- window should not pay for one.
function BBB:InitUIWindow()
    if not UI.ShellEnabled() then return false end
    -- The minimap button is a way IN to the window, so it is built HERE rather than
    -- by the window itself: a player who has never typed /bbb still needs a door,
    -- and the window's own tree stays lazy. One frame, no timer; its events are below.
    UI.BuildLauncher()
    -- And the door in the game's own options list, beside it; a raise there must not
    -- cost the window the events below.
    pcall(UI.RegisterGameOptions)
    if type(self.AddEventListener) ~= "function" then return false end
    -- Through the fan-out, never a bare RegisterEvent (rule 5), and each in its own
    -- pcall: AddEventListener ends in a bare AceEvent registration, which RAISES on
    -- an event the client does not publish — and a client missing one of them must
    -- not cost the others.
    for i = 1, #SHELL_EVENTS do
        pcall(self.AddEventListener, self, SHELL_EVENTS[i][1], SHELL_EVENTS[i][2])
    end
    -- The logout only while LibDBIcon holds the button, since the native button persists its
    -- own drag; the entering of the world only for the native button, since LibDBIcon follows
    -- the map's shape itself.
    if UI.LauncherBorrowed() then
        pcall(self.AddEventListener, self, "PLAYER_LOGOUT", "OnUIWindowLogout")
    elseif UI.LauncherFrame() ~= nil then
        pcall(self.AddEventListener, self, "PLAYER_ENTERING_WORLD", "OnUIWindowEnteringWorld")
    end
    return true
end

function UI.WindowFrame() return window end

-- The open section's refresh edge, for a change of data no section heard (prices or a task
-- list a live slot or paste landed: Bridge.lua `LiveResettle`): a refresh in place
-- (refreshSection), keeping selection and scroll. Truthy only when a shown window had an
-- active section to repaint.
function UI.RepaintOpenSection()
    local win = window
    if win == nil or call(win, "IsShown") ~= true then return false end
    local record = sectionRecord(win, win._section, false)
    if record == nil or record.activated == nil then return false end
    refreshSection(record)
    win:RefreshBadges()
    return true
end

function BBB:ShowUIWindow()
    if not UI.ShellEnabled() then return false end
    if window == nil then window = buildWindow() end
    if window == nil then return false end
    -- A shown window slid beside the house stays there (UI.SlideWindowOffHouse).
    if window._slidDx == nil or call(window, "IsShown") ~= true then window:ApplyGeometry() end
    local shown = (call(window, "Show")) and true or false
    -- Above whatever the player last used in the window's strata.
    if shown then
        call(window, "Raise")
        UI.SlideWindowOffMail()
    end
    return shown
end

-- A group a press asked for, lit for two seconds so the eye finds it on the page.
grid.LIT_SECONDS = 2

function grid.light(section, panel)
    if section.lit ~= nil then section.lit:Hide() end
    local material, pad = UI.Material, themeSpace("sm", 4)
    if panel._light == nil and type(material) == "table" and type(material.wash) == "function" then
        local ok, wash = pcall(material.wash, panel, { token = "wash.select", shown = false, points = {
            { "TOPLEFT", panel, "TOPLEFT", -pad, 0 }, { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", pad, -pad } } })
        panel._light = ok and type(wash) == "table" and wash or false
    end
    local wash = panel._light
    if not wash then return end
    section.lit = wash
    wash:Show()
    local mark = {}
    section.litMark = mark
    if not BBB.ClientAfter(grid.LIT_SECONDS, function()
        if section.litMark == mark then wash:Hide() end
    end) then
        wash:Hide()
    end
end

-- What a door to a group of Settings says on its hover: the tab's word, and on In game, which
-- names no place to somebody who has not seen that tab, the group's.
function grid.opensWords(tab, group)
    local named = tab == "game" and grid.PREF_GROUPS[group] or grid.TAB_WORDS[tab]
    return BBB.FormatLabel("VENDOR_DOCK_SETTINGS_TIP", "Opens Settings: %s", named())
end

--- The cog that opens Settings at the group of a panel outside this window, on Retail and WoW
--- Forever: `opts.tab` (a word of grid.TAB_WORDS) and `opts.group`, each also a function
--- answering it at the press, and the kit's `size`, `glyphSize` (14) and `point`. With
--- `opts.line`, a line of text's height, it is the glyph alone, for the end of that line, and
--- takes a click over a whole press's height. nil elsewhere.
function UI.SettingsCog(parent, opts)
    if BBB.FIRST_OPEN ~= true or type(UI.IconButton) ~= "function" then return nil end
    local function asked(value)
        if type(value) == "function" then return value() end
        return value
    end
    local function words() return grid.opensWords(asked(opts.tab), asked(opts.group)) end
    local function open() UI.ShowSettings(asked(opts.tab), asked(opts.group)) end
    if opts.line == nil then
        return UI.IconButton(parent, { glyph = "navSettings", size = opts.size,
            glyphSize = opts.glyphSize or 14, point = opts.point, tooltipFn = words, onClick = open })
    end
    local press = grid.press(parent, { tinted = true, onClick = function()
        grid.sound("press")
        open()
    end })
    local glyph = press and grid.glyph(press, "navSettings", opts.glyphSize)
    if glyph == nil then
        call(press, "Hide")
        return nil
    end
    press.glyph, press.marks[1] = glyph, glyph
    call(press, "SetSize", opts.size, opts.line)
    local over = (UI.WINDOW_HIT_TARGET - opts.line) / 2
    call(press, "SetHitRectInsets", 0, 0, -over, -over)
    if type(UI.AttachTooltip) == "function" then UI.AttachTooltip(press, { captionFn = words }) end
    return press
end

-- The window opened on Settings at `tab` (an id of grid.SETTINGS_TABS); a tab it does not
-- know opens Settings on the tab it would open on anyway. `group`, a group of that tab, is
-- brought into the card and lit. Truthy once Settings is shown.
function UI.ShowSettings(tab, group)
    local ok, shown = pcall(BBB.ShowUIWindow, BBB)
    if not ok or not shown or window == nil then return false end
    local known = type(tab) == "string" and grid.prefs.tabOf(tab) ~= nil
    if known then window._settingsTab = tab end
    if not pcall(window.Select, window, "settings", true) then return false end
    local section = window._sections and window._sections.settings
    if known and type(section) == "table" and section.tabs ~= nil then
        pcall(section.tabs.Select, section.tabs, tab)
        local panel = type(group) == "string" and section[group] or nil
        if type(panel) == "table" and call(panel, "IsShown") == true then
            pcall(section.Reflow, section)
            local top = section:ChildTop(panel)
            if type(top) == "number" then
                pcall(section.Reveal, section, top, top + (tonumber(call(panel, "GetHeight")) or 0))
            end
            grid.light(section, panel)
        end
    end
    return true
end

--- The window opened on Settings with `words` in its search box (/bbb settings <words>).
--- Truthy once the page shows what they find; false where the page has no search.
function UI.FindSettings(words)
    if grid.find == nil or type(words) ~= "string" or not UI.ShowSettings() then return false end
    local box = window._sections.settings and window._sections.settings.header.search
    if box == nil then return false end
    box:SetQuery(words)
    return true
end

function BBB:HideUIWindow()
    if window == nil then return false end
    return (call(window, "Hide")) and true or false
end

-- ── Where the player stands (Retail and WoW Forever) ─────────────────────────
--
-- Another addon may put its own window over the auction house, a profession or the bank:
-- nothing of ours that hangs on the game's window is then on screen, while our own page still
-- does the work. The window's own open lands on that page, and at a mailbox on Mail while a
-- mail is ready to send.

-- Whether a press on section `id`'s page has something to do now, whatever is blocked beside it.
function grid.nav.waiting(id)
    local _, _, ready = UI.SectionBadgeState(id)
    return (ready or 0) > 0
end

-- A game window's own shown flag; nil where the client does not say it plainly.
function grid.nav.flag(frame)
    if type(frame) ~= "table" then return nil end
    return BBB.PlainValue(BBB.ClientCall(frame.IsShown, frame))
end

-- Whether a game window is out of sight. One whose state is not read plainly counts as in view,
-- as it does for what of ours hangs on it.
function grid.nav.away(frame) return not BBB.OnScreen(frame, true) end

-- `show` brings up the part of the page the stop is for, held for that showing alone.
grid.nav.STANDS = {
    { id = "auctioning", here = function()
        return BBB:AHVisitOpen() == true and grid.nav.away(_G.AuctionHouseFrame)
    end },
    { id = "crafting", here = function()
        local host = _G.ProfessionsFrame
        return grid.nav.flag(host) == true and grid.nav.away(host) and BBB:CraftOpenLine() ~= nil
    end, show = function() BBB:ShowCraftProfession(BBB:CraftOpenLine()) end },
    { id = "warehouse", here = function()
        local dock = UI.DockById("bank")
        return dock ~= nil and dock.atHost == true and grid.nav.away(_G.BankFrame)
            and grid.nav.away(_G.AccountBankPanel) and grid.nav.waiting("warehouse")
    end, show = function() BBB:SelectLogisticsTab("warehouse", "moves", { hold = true }) end },
    { id = "mail", here = function()
        -- Not the sidebar's count, where a refused mail of the task list stands before the
        -- player's own.
        return BBB:MailboxOpen() == true
            and (BBB:MailLocalReady() > 0 or BBB:LogisticsTaskListWaiting("mail") > 0)
    end },
}

-- The entry of STANDS the player stands at, or nil.
function grid.nav.place()
    if BBB.FIRST_OPEN ~= true or grid.nav.flag(_G.UIParent) == false then return nil end
    for i = 1, #grid.nav.STANDS do
        local place = grid.nav.STANDS[i]
        local ok, here = pcall(place.here)
        if ok and here == true and UI.SectionReachable(place.id) then return place end
    end
    return nil
end

--- The page for what the player stands at, by its section id: the auction house or a
--- profession whose game window is out of sight, a bank out of sight with moves to make, a
--- mailbox with a mail ready; nil in every other case, on a page with no row, and always on
--- the Classic manifests.
function BBB:WhereThePlayerStands()
    local place = grid.nav.place()
    return place and place.id or nil
end

-- The section the window's own open lands on, or nil for where the player left it, and what
-- shows its part of that page: the section they chose in Settings, else the one for where they
-- stand. The section that one took the place of comes back at the first open elsewhere, unless
-- any press has opened another since.
function grid.nav.landing(win)
    local chosen = grid.nav.opening()
    if chosen ~= nil then return chosen end
    if win._section ~= win._landed then win._displaced = nil end
    local place = grid.nav.place()
    if place == nil then
        local was = win._displaced
        win._displaced, win._landed = nil, nil
        return was
    end
    if win._section ~= place.id and win._displaced == nil then win._displaced = win._section end
    win._landed = place.id
    return place.id, place.show
end

-- TRUTHY ONLY WHEN IT ACTUALLY SHOWED OR HID A BUILT WINDOW. That is the whole
-- contract the `/bbb` arm is gated on: a falsy answer — the shell severed, a client
-- that refused CreateFrame, a window that never built — falls through to the
-- command list, so a player never loses the only discovery path the addon has.
function BBB:ToggleUIWindow()
    if not UI.ShellEnabled() then return false end
    if window == nil then window = buildWindow() end
    if window == nil then return false end
    local shown = call(window, "IsShown")
    if shown == true then return self:HideUIWindow() end
    -- The window's own open: the key, the minimap button, a bare /bbb.
    local open, show = grid.nav.landing(window)
    if open ~= nil and window._section ~= open then pcall(window.Select, window, open) end
    -- Also where the window already stands on that page, left on another part of it.
    if show ~= nil then pcall(show) end
    return self:ShowUIWindow()
end

-- ── The minimap launcher ────────────────────────────────────────────────────
--
-- SHIPS NO LIBRARY: LibDBIcon-1.0 has no immutable canonical source, and every `.pkgmeta`
-- external is shipped and executed. Where another addon already loaded LibDataBroker-1.1
-- and LibDBIcon-1.0, the launcher registers through those copies, because collectors such
-- as SexyMap adopt only LibDBIcon buttons; otherwise it is a native button.
--   1. The native button is NAMED `BootyBayBrokerMinimapButton`: collectors such as
--      MinimapButtonButton gather Minimap children by name and skip a trailing digit.
--      With the window it is one of the shell's two `^BootyBayBroker` globals.
--   2. No `Minimap` (probed by name and the methods read through it): no button is built
--      and Settings names the difference; `/bbb`, the binding and the compartment remain.
--   3. The ring centre is DERIVED (`cursor - offset`, the grab point kept), never read
--      off `Minimap:GetCenter()`.
--   4. ONE OnUpdate, installed in OnDragStart and cleared in OnDragStop, OnHide or a tick
--      that finds the drag lost, never armed where GetCursorPosition cannot answer.
--   5. The angle is the only persisted cell (`db.profile.ui.minimapAngle`, bounded on
--      read), written on the drag's END by either kind of button.
--   6. Every call into another addon's library is pcall'd, and a refusal (a taken name,
--      a registration that raises) leaves the native button.
--   7. The native button stands off the map's edge for the shape a minimap addon
--      publishes (`GetMinimapShape`), and is placed again when the map's size changes, or
--      when a mask set on it or the first entering of the world brings another shape.
--   8. It STANDS only while it is the map's child with one CENTER anchor at the offsets of
--      its own last placement. A button another addon took is never placed again, drags
--      nowhere and offers no drag on its hover.
--   9. Its strata and level are fixed: a minimap addon that moves the map's moves neither.
--  10. A lock (`minimapLock`) refuses the native drag and locks LibDBIcon's button while it
--      is the map's; a lock another addon set through LibDBIcon is kept at logout.
-- Each is pinned by a case in test_ui_launcher.lua.

-- 31 x 31 is the footprint the client's own minimap buttons occupy, so ours does not read
-- as a foreign object on the ring.
UI.LAUNCHER_SIZE = 31

-- The ring: the minimap's own half-width plus a small margin puts the button just
-- outside the circle, where every client's own buttons sit. 80 describes the
-- default 140-wide minimap and is what carries a client that will not answer a
-- width at all.
UI.LAUNCHER_RING_MARGIN = 5
UI.LAUNCHER_FALLBACK_RADIUS = 80

-- Where a button nobody moved starts, read with the state: 220 degrees, low on the map's
-- left; 250 on Retail, whose expansion button stands at 217. A stored angle never moves.
function UI.LauncherDefaultAngle() return BBB.IS_RETAIL == true and 250 or 220 end

UI.LAUNCHER_FRAME_NAME = "BootyBayBrokerMinimapButton"
-- The data-broker object's name; LibDBIcon names its button `LibDBIcon10_` .. this.
UI.LAUNCHER_BROKER_NAME = "BootyBayBroker"

-- Keep the client's tracking border around the shipped BB brand texture.
local LAUNCHER_BORDER = "Interface\\Minimap\\MiniMap-TrackingBorder"
local LAUNCHER_ICON = "Interface\\AddOns\\BootyBayBroker\\Media\\MinimapIcon.tga"

-- The hover's words: a hint per gesture, "Gesture: what it does", under what waits for the
-- player; resolvers holding their literal keys and fallbacks.
local LAUNCHER_TEXT = {
    -- The page it opens on, where that is the one for where the player stands.
    open = function()
        local shut = window == nil or call(window, "IsShown") ~= true
        local page = shut and grid.nav.opening() == nil and BBB:WhereThePlayerStands() or nil
        if page ~= nil then
            return BBB.FormatLabel("UI_LAUNCHER_HINT_OPEN_PAGE", "Left-click: open %s", UI.SectionLabel(page))
        end
        return label("UI_LAUNCHER_HINT_OPEN", "Left-click: open or close the window")
    end,
    more = function()
        return label("UI_LAUNCHER_HINT_MORE", "Right-click: open the settings")
    end,
    drag = function()
        return label("UI_LAUNCHER_HINT_DRAG", "Drag: move this button around the minimap")
    end,
    -- Sale gold on its way to the mailbox (SaleNotices.lua), above the hints while there is any.
    coming = function(money, due)
        return BBB.FormatLabel("UI_LAUNCHER_COMING", "Gold on the way: %s, next %s", money, due)
    end,
    undercut = function(n)
        if n == 1 then return label("UI_LAUNCHER_UNDERCUT_ONE", "Undercut: 1 auction") end
        return BBB.FormatLabel("UI_LAUNCHER_UNDERCUT", "Undercut: %d auctions", n)
    end,
    ready = function(item, character)
        return BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_READY", "%s (%s): ready", item, character)
    end,
    readyIn = function(item, character, span)
        return BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_IN", "%s (%s): ready in %s", item, character,
            span)
    end,
    others = function(n) return BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_MORE", "+%d more", n) end,
}

local launcher = nil
local launcherUnavailable = false
-- The registration through other addons' libraries: its functions and, once LibDBIcon
-- holds the button, that library, the db table handed to it and the last persisted angle.
local broker = {}

-- Everything in one region, newline-joined, through UI.AttachTooltip's BODY resolver (what a
-- click does is body, never the reason slot): the gold on its way, the undercut auctions, the
-- cooldowns, then the clicks, on Retail and WoW Forever in the ink of a note, so that what waits
-- stands out. The drag has a hint on the Classic manifests alone.
local function launcherHints(noDrag)
    local lines = {}
    lines[1] = broker.comingLine()
    lines[#lines + 1] = broker.undercutLine()
    broker.cooldownLines(lines)
    for _, hint in ipairs({ LAUNCHER_TEXT.open(), LAUNCHER_TEXT.more() }) do
        lines[#lines + 1] = BBB.FIRST_OPEN == true
            and BBB.PaletteText("token", "text.low", "9b968c", hint) or hint
    end
    if not noDrag and BBB.FIRST_OPEN ~= true then lines[#lines + 1] = LAUNCHER_TEXT.drag() end
    return table.concat(lines, "\n")
end

-- How many of the player's auctions the held prices call undercut (Undercuts.lua), or nil.
function broker.undercutLine()
    if type(BBB.UndercutHeldCount) ~= "function" then return nil end
    local ok, n = pcall(BBB.UndercutHeldCount, BBB)
    if not ok or type(n) ~= "number" or n < 1 then return nil end
    return LAUNCHER_TEXT.undercut(math.floor(n))
end

-- The crafts the player's characters may make again, or soonest (Cooldowns.lua), onto
-- `lines`: two, then how many more there are.
broker.COOLDOWNS = 2

function broker.cooldownLines(lines)
    if type(BBB.CooldownRows) ~= "function" then return end
    local ok, rows = pcall(BBB.CooldownRows, BBB)
    if not ok or type(rows) ~= "table" then return end
    for i = 1, math.min(#rows, broker.COOLDOWNS) do
        local row = rows[i]
        local text
        if row.ready then
            text = LAUNCHER_TEXT.ready(row.itemName, row.character)
        else
            local now = BBB:ServerNow()
            local span = type(now) == "number"
                and BBB.AgeSpanText(math.max(60, row.readyAt - now), { units = 2 }) or nil
            text = span and LAUNCHER_TEXT.readyIn(row.itemName, row.character, span)
        end
        lines[#lines + 1] = text or nil
    end
    if #rows > broker.COOLDOWNS then
        lines[#lines + 1] = LAUNCHER_TEXT.others(#rows - broker.COOLDOWNS)
    end
end

-- The character playing's sale gold on its way and when the next of it is due, or nil.
function broker.comingLine()
    if type(BBB.SaleNoticesComing) ~= "function" or type(BBB.FormatMoneyIcons) ~= "function" then
        return nil
    end
    local ok, coming = pcall(BBB.SaleNoticesComing, BBB)
    if not ok or type(coming) ~= "table" then return nil end
    local okMoney, money = pcall(BBB.SaleNoticesMoney, BBB, coming)
    local okDue, due = pcall(BBB.SaleNoticesDueText, BBB, coming)
    if not (okMoney and okDue) or type(money) ~= "string" or type(due) ~= "string" then
        return nil
    end
    return LAUNCHER_TEXT.coming(money, due)
end

-- What the Settings section says about a client with no minimap. Published rather
-- than held in TEXT because it is the launcher's own claim, and the diagnostics
-- block reads it at build time through this door.
function UI.LauncherUnavailableText()
    return label("UI_SETTINGS_NO_MINIMAP",
        "This version of WoW has no minimap frame, so there is no minimap button."
        .. " /bbb and a key binding still open the window.")
end

-- The minimap, or nil. Rule 2: probed by name AND by the frame methods this block
-- reads through it — a global that is neither measurable nor anchorable is the same
-- fact as no minimap at all, and `CreateFrame` parented to it would raise.
local function minimapFrame()
    local frame = _G.Minimap
    if type(frame) ~= "table" then return nil end
    if type(frame.GetWidth) ~= "function" and type(frame.SetPoint) ~= "function" then
        return nil
    end
    return frame
end

local function readWidth(frame)
    if type(frame) ~= "table" or type(frame.GetWidth) ~= "function" then return nil end
    local ok, value = pcall(frame.GetWidth, frame)
    if not ok then return nil end
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value <= 0 or value ~= value then return nil end
    return value
end

-- The map's shape and the ring's place on it, beside the radius below.
local ring = {}

-- The shape an addon that reshapes the minimap publishes through the global
-- `GetMinimapShape`, the name every minimap button library reads; "ROUND", the client's
-- own map, where none is published or its answer is no name.
function ring.shape()
    local fn = rawget(_G, "GetMinimapShape")
    if type(fn) ~= "function" then return "ROUND" end
    local ok, shape = pcall(fn)
    if not ok then return "ROUND" end
    shape = BBB.PlainValue(shape)
    if type(shape) ~= "string" then return "ROUND" end
    return shape
end

ring.CORNERS = { TOPLEFT = true, TOPRIGHT = true, BOTTOMLEFT = true, BOTTOMRIGHT = true }
ring.SIDES = { TOP = true, BOTTOM = true, LEFT = true, RIGHT = true }

-- Whether the quarter of the map the direction (x, y) points into is round. The shapes
-- published: SQUARE; CORNER-<corner>, that corner alone round; SIDE-<side>, the two
-- corners on that side round; TRICORNER-<corner>, every corner round but the one across
-- from it. Any other answer is read as the client's own round map.
function ring.round(shape, x, y)
    if shape == "SQUARE" then return false end
    local kind, where = shape:match("^(%u+)%-(%u+)$")
    local vertical = y > 0 and "TOP" or "BOTTOM"
    local horizontal = x < 0 and "LEFT" or "RIGHT"
    if kind == "CORNER" and ring.CORNERS[where] then
        return where == vertical .. horizontal
    elseif kind == "SIDE" and ring.SIDES[where] then
        return where == vertical or where == horizontal
    elseif kind == "TRICORNER" and ring.CORNERS[where] then
        return where ~= (y > 0 and "BOTTOM" or "TOP") .. (x < 0 and "RIGHT" or "LEFT")
    end
    return true
end

-- Three rungs, in this order. `MinimapCluster` is read ONLY as the second, and only
-- as a BOUND rather than a measurement: Retail restructured that frame in 10.1/11.0,
-- so a build that treated it as the minimap would be guessing about a shape it
-- cannot see.
local function ringRadius(map)
    local width = readWidth(map)
    if width == nil then width = readWidth(_G.MinimapCluster) end
    if width == nil then return UI.LAUNCHER_FALLBACK_RADIUS end
    return width / 2 + UI.LAUNCHER_RING_MARGIN
end

-- `math.pi`, `math.cos`, `math.sin`, `math.deg` and `math.atan2` are the LANGUAGE's
-- own library rather than client API, which is why they are called directly: the
-- client ships Lua 5.1 and the harness runs LuaJIT, both of which carry all five. A
-- feature detection here would be modelling a runtime nobody runs.
local function ringOffset(angle, radius, shape)
    local rad = angle * math.pi / 180
    local x, y = math.cos(rad), math.sin(rad)
    if shape == nil or ring.round(shape, x, y) then return radius * x, radius * y end
    -- A square quarter: where the angle's ray crosses the square the radius bounds, so the
    -- button stands off the map's straight edge as it stands off the circle.
    local reach = math.max(math.abs(x), math.abs(y))
    return radius * x / reach, radius * y / reach
end

-- One turn, forward, and nil for a number no ring position exists for. The nan
-- arrives from the drag: a cursor a client answered unusably makes both deltas nan
-- and `atan2` answers nan, and the caller then keeps the angle it had rather than
-- anchoring the button to a point no arithmetic can place.
local function normalizeAngle(raw)
    if type(raw) ~= "number" then return nil end
    local angle = raw % 360
    if angle ~= angle then return nil end
    if angle < 0 then angle = angle + 360 end
    return angle
end

local function placeLauncher(button, angle)
    local radius = ringRadius(button._ring)
    local shape = ring.shape()
    local x, y = ringOffset(angle, radius, shape)
    button._angle, button._radius, button._shape = angle, radius, shape
    button._x, button._y = x, y
    call(button, "ClearAllPoints")
    return (call(button, "SetPoint", "CENTER", button._ring, "CENTER", x, y))
end

-- Rule 8: the map's child, with one anchor, its centre to the map's at the offsets the
-- launcher last placed it at. A collector that took it into a bar of its own keeps it, and
-- so does a frame mover that anchored it to the map's centre somewhere else.
ring.OFFSET_SLACK = 0.01

function ring.standing(button)
    local map = button._ring
    if type(button.GetParent) ~= "function" or type(button.GetPoint) ~= "function" then
        return false
    end
    local okParent, parent = pcall(button.GetParent, button)
    if not okParent or BBB.PlainValue(parent) ~= map then return false end
    if type(button.GetNumPoints) == "function" then
        local okCount, count = pcall(button.GetNumPoints, button)
        if not okCount or BBB.PlainValue(count) ~= 1 then return false end
    end
    local okPoint, point, relativeTo, relativePoint, x, y = pcall(button.GetPoint, button, 1)
    if not okPoint or BBB.PlainValue(point) ~= "CENTER" or BBB.PlainValue(relativeTo) ~= map
        or BBB.PlainValue(relativePoint) ~= "CENTER" then
        return false
    end
    x, y = BBB.PlainValue(x), BBB.PlainValue(y)
    return type(x) == "number" and type(y) == "number" and type(button._x) == "number"
        and math.abs(x - button._x) <= ring.OFFSET_SLACK
        and math.abs(y - button._y) <= ring.OFFSET_SLACK
end

-- Placed again whenever the map's size changes, which moves the edge the button stands off,
-- and when a mask set on the map brings a shape other than the one it was placed for (a
-- square option switched on in play). An addon may set the mask on every pass, so the same
-- shape places nothing.
function ring.reshape(button)
    if ring.standing(button) and ring.shape() ~= button._shape then
        placeLauncher(button, button._angle)
    end
end

function ring.follow(button)
    local map = button._ring
    if type(map) ~= "table" or type(map.HookScript) ~= "function" then return false end
    local hook = rawget(_G, "hooksecurefunc")
    if type(hook) == "function" and type(map.SetMaskTexture) == "function" then
        pcall(hook, map, "SetMaskTexture", function()
            pcall(ring.reshape, button)
        end)
    end
    return (pcall(map.HookScript, map, "OnSizeChanged", function()
        if ring.standing(button) then placeLauncher(button, button._angle) end
    end))
end

-- A shape published after the mask, or in another addon's login handler after ours, comes with
-- no mask or resize to follow: the native button is checked once more as the world is entered.
function BBB:OnUIWindowEnteringWorld()
    broker.retext()
    if broker.entered or launcher == nil or broker.icon ~= nil then return end
    broker.entered = true
    pcall(ring.reshape, launcher)
end

local function effectiveScale(parent)
    if type(parent) ~= "table" or type(parent.GetEffectiveScale) ~= "function" then
        return 1
    end
    local ok, value = pcall(parent.GetEffectiveScale, parent)
    if not ok or type(value) ~= "number" or value <= 0 or value ~= value then return 1 end
    return value
end

-- The cursor in UI UNITS: GetCursorPosition answers screen PIXELS, so it is divided by the
-- effective scale before it meets the ring offset.
local function cursorPoint(map)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x, y = pcall(fn)
    if not ok or type(x) ~= "number" or type(y) ~= "number" then return nil end
    local scale = effectiveScale(map)
    return x / scale, y / scale
end

local function dragTick(self)
    -- Taken, locked or out of sight mid-drag: the drag ends here, and its end writes nothing.
    if not ring.standing(self) or broker.locked() or not call(self, "IsVisible") then
        call(self, "SetScript", "OnUpdate", nil)
        self._ringX, self._ringY = nil, nil
        broker.press(self, false)
        return
    end
    local cx, cy = cursorPoint(self._ring)
    if cx == nil then return end
    local dx, dy = cx - self._ringX, cy - self._ringY
    -- A cursor sitting exactly on the derived centre points nowhere, so the angle it
    -- would produce is arbitrary: the button keeps the one it had.
    if dx == 0 and dy == 0 then return end
    local angle = normalizeAngle(math.deg(math.atan2(dy, dx)))
    if angle == nil then return end
    placeLauncher(self, angle)
end

local function dragStart(self)
    if not ring.standing(self) or broker.locked() then return false end
    local cx, cy = cursorPoint(self._ring)
    if cx == nil then return false end
    -- `_angle` and `_radius` are whatever the last placement put there, and the
    -- build places the button before anything can drag it.
    local x, y = ringOffset(self._angle, self._radius, self._shape)
    -- Rule 3, in one line: the centre, derived from the grab rather than asked for.
    self._ringX, self._ringY = cx - x, cy - y
    return (call(self, "SetScript", "OnUpdate", dragTick))
end

local function dragStop(self)
    call(self, "SetScript", "OnUpdate", nil)
    broker.press(self, false)
    local armed = self._ringX ~= nil
    self._ringX, self._ringY = nil, nil
    -- A drag that never armed moved nothing, so it writes nothing: a write here
    -- would create `db.profile.ui` for a player who only brushed the button.
    if not armed then return false end
    local angle = normalizeAngle(self._angle)
    if angle == nil then return false end
    return UI.SaveWindowState({ minimapAngle = angle }, true)
end

-- TWO BUTTONS, TWO VERBS. Left toggles, right opens Settings and leaves it open — a
-- right click that toggled would hide the section it had just been asked for. Both
-- go through the addon's own published entry points rather than through `window`
-- directly, so a severed shell answers false here exactly as it does everywhere.
local function launcherClick(self, button)
    -- A broker display forwards every mouse button; nil is a display that names none.
    if button ~= nil and button ~= "LeftButton" and button ~= "RightButton" then return false end
    if button == "RightButton" then
        if type(BBB.ShowUIWindow) ~= "function" then return false end
        local ok, shown = pcall(BBB.ShowUIWindow, BBB)
        if not ok or not shown then return false end
        if window == nil then return false end
        pcall(window.Select, window, "settings", true)
        return true
    end
    if type(BBB.ToggleUIWindow) ~= "function" then return false end
    local ok, shown = pcall(BBB.ToggleUIWindow, BBB)
    if not ok then return false end
    return shown and true or false
end

local function launcherTexture(button, layer)
    if type(button.CreateTexture) ~= "function" then return nil end
    local ok, texture = pcall(button.CreateTexture, button, nil, layer)
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

-- The held look: the icon a shade darker while `down`, its own tint again otherwise. Only
-- the tint moves: a collector that adopted the button re-anchors and re-sizes the icon to
-- its slot, and a press leaves that layout as it found it. The tint it had is kept while
-- held, so a second down keeps it and a drag's end and the release both give it back.
broker.HELD_SHADE = 0.8

function broker.press(button, down)
    local icon = type(button) == "table" and button.icon or nil
    if icon == nil or type(icon.SetVertexColor) ~= "function" then return end
    local held = button._heldTint
    if not down then
        if held == nil then return end
        button._heldTint = nil
        pcall(icon.SetVertexColor, icon, held[1], held[2], held[3], held[4])
        return
    end
    if held ~= nil then return end
    local ok, r, g, b, a = false, nil, nil, nil, nil
    if type(icon.GetVertexColor) == "function" then
        ok, r, g, b, a = pcall(icon.GetVertexColor, icon)
    end
    if not ok or type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then
        r, g, b, a = 1, 1, 1, 1
    end
    a = tonumber(a) or 1
    button._heldTint = { r, g, b, a }
    local k = broker.HELD_SHADE
    pcall(icon.SetVertexColor, icon, r * k, g * k, b * k, a)
end

local function buildLauncherButton(map)
    if type(_G.CreateFrame) ~= "function" then return nil end
    -- NAMED (rule 1), and pcall'd like every create in this toolkit: the real one
    -- RAISES on a frame type the client does not know.
    local ok, button = pcall(_G.CreateFrame, "Button", UI.LAUNCHER_FRAME_NAME, map)
    if not ok or type(button) ~= "table" then return nil end
    button._ring = map
    call(button, "SetSize", UI.LAUNCHER_SIZE, UI.LAUNCHER_SIZE)
    -- ON THE SCREEN WHEREVER IT IS DRAGGED. The client places the minimap in the
    -- screen's corner, a few units in from its edge, and the ring the button rides
    -- runs past that edge on the corner's side: a button dragged there would be cut
    -- off, and one dragged all the way out of reach. The client's own clamp nudges
    -- it back by the few units the ring overhangs and leaves every other angle alone.
    call(button, "SetClampedToScreen", true)
    call(button, "SetFrameStrata", "MEDIUM")
    call(button, "SetFixedFrameStrata", true)
    -- Above the minimap's own overlay children, which sit at its level plus one.
    call(button, "SetFrameLevel", 8)
    call(button, "SetFixedFrameLevel", true)
    -- Both buttons, because the right one opens Settings. A client whose Button
    -- surface has no RegisterForClicks keeps the left click, which is its default.
    call(button, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    call(button, "RegisterForDrag", "LeftButton")

    -- The client's own minimap-button disc under the icon, darkened to the window's ground,
    -- so the logo reads off the map's terrain as the client's own buttons do.
    button.disc = launcherTexture(button, "BACKGROUND")
    if button.disc then
        call(button.disc, "SetSize", 20, 20)
        call(button.disc, "SetPoint", "CENTER", button, "CENTER", 0, 0)
        call(button.disc, "SetTexture", "Interface\\Minimap\\UI-Minimap-Background")
        grid.ink(button.disc, "bg.window", true, 0.85)
    end
    -- The icon first, the ring over it: 17 x 17 centred in the 31 x 31 button, the border
    -- art at 53 x 53 offset (11, -12), where its 64 x 64 texture's circle lands. Pixels are
    -- the owner's in-client check.
    button.icon = launcherTexture(button, "ARTWORK")
    if button.icon then
        call(button.icon, "SetSize", 17, 17)
        call(button.icon, "SetPoint", "CENTER", button, "CENTER", 0, 0)
        call(button.icon, "SetTexture", LAUNCHER_ICON)
    end
    button.ring = launcherTexture(button, "OVERLAY")
    if button.ring then
        call(button.ring, "SetSize", 53, 53)
        call(button.ring, "SetPoint", "CENTER", button, "CENTER", 11, -12)
        call(button.ring, "SetTexture", LAUNCHER_BORDER)
    end
    -- Feedback the client's own minimap buttons give: their glow under the pointer, and
    -- the icon darkening while the button is held (broker.press).
    call(button, "SetHighlightTexture", "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight",
        "ADD")
    local function clicks(which) return which == "LeftButton" or which == "RightButton" end
    call(button, "SetScript", "OnMouseDown", function(self, which)
        if clicks(which) then broker.press(self, true) end
    end)
    call(button, "SetScript", "OnMouseUp", function(self, which)
        if clicks(which) then broker.press(self, false) end
    end)

    call(button, "SetScript", "OnClick", launcherClick)
    call(button, "SetScript", "OnDragStart", dragStart)
    call(button, "SetScript", "OnDragStop", dragStop)
    -- Hidden while held or mid-drag, the button hears neither the release nor the drag's end.
    call(button, "SetScript", "OnHide", dragStop)
    -- The one widget-catalog call the launcher makes, and it is callability-checked
    -- like every other cross-file read here: a build whose UI files failed to load
    -- keeps the button and the two clicks, and loses only the hover.
    if type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(button, { captionFn = TEXT.title, anchorFn = broker.tipAnchor,
            bodyFn = function() return launcherHints(not broker.canDrag(button)) end })
    end
    -- A collector that cleared the drag scripts and kept the drag registration swallows the
    -- release of a press that moved: a leave with no drag of ours armed lets the press go.
    call(button, "HookScript", "OnLeave", function(self)
        if self._ringX == nil then broker.press(self, false) end
    end)
    return button
end

-- Whether a drag would move the button now, which is when a hover may offer one. A collector
-- clears the drag scripts, or keeps them and takes the button off the ring (rule 8).
-- LibDBIcon's button drags while it is the map's child and its db is not locked.
function broker.canDrag(button)
    if type(call(button, "GetScript", "OnDragStart")) ~= "function" then return false end
    if broker.icon == nil then return ring.standing(button) and not broker.locked() end
    local db = broker.db
    return broker.onMap(button) and not (type(db) == "table" and db.lock)
end

-- Whether LibDBIcon's button is still the child of a map that exists.
function broker.onMap(button)
    local map = minimapFrame()
    return map ~= nil and BBB.PlainValue(call(button, "GetParent")) == map
end

-- The player's lock, re-read (Settings, `minimapLock`).
function broker.locked() return UI.WindowState().minimapLock == true end

-- Where the hover opens: away from the screen edges the button is near, as LibDBIcon opens
-- its own. Under the button in the screen's top half and over it in the bottom half; by its
-- right edge in the right third, its left edge in the left third, centred between. False
-- where the button's place on the screen cannot be read: the hover opens to its right.
function broker.tipAnchor(tip, owner)
    local screen = _G.UIParent
    if type(owner) ~= "table" or type(owner.GetCenter) ~= "function" or type(screen) ~= "table"
        or type(screen.GetHeight) ~= "function" then
        return false
    end
    local ok, x, y = pcall(owner.GetCenter, owner)
    local okHeight, height = pcall(screen.GetHeight, screen)
    local width = readWidth(screen)
    x, y, height = BBB.PlainValue(x), BBB.PlainValue(y), BBB.PlainValue(height)
    if not (ok and okHeight) or type(x) ~= "number" or type(y) ~= "number" or x ~= x or y ~= y
        or type(height) ~= "number" or height <= 0 or width == nil then
        return false
    end
    local scale = effectiveScale(owner) / effectiveScale(screen)
    x, y = x * scale, y * scale
    local vertical = y > height / 2 and "TOP" or "BOTTOM"
    local side = x > width * 2 / 3 and "RIGHT" or (x < width / 3 and "LEFT" or "")
    tip:SetOwner(owner, "ANCHOR_NONE")
    call(tip, "ClearAllPoints")
    call(tip, "SetPoint", vertical .. side, owner, (vertical == "TOP" and "BOTTOM" or "TOP") .. side)
    return true
end

-- A copy of a library another addon loaded, or nil. Only the `LibStub(name, true)` form:
-- the client's LibStub is a callable table, and the silent flag answers nil, not a raise.
function broker.library(name)
    local stub = _G.LibStub
    if stub == nil then return nil end
    local ok, lib = pcall(stub, name, true)
    if ok and type(lib) == "table" then return lib end
    return nil
end

-- The broker's tooltip: the display that owns `tip` has already anchored it and shows it.
-- The Classic manifests' drag hint only on our own minimap button, since a broker bar's drag
-- is its own.
function broker.tooltip(tip)
    if type(tip) ~= "table" or type(tip.AddLine) ~= "function" then return end
    grid.tipLine(tip, "title", TEXT.title())
    local onRing = launcher ~= nil and BBB.PlainValue(call(tip, "GetOwner")) == launcher
        and broker.canDrag(launcher)
    grid.tipLine(tip, "line", launcherHints(not onRing))
end

-- What a display bar (Titan Panel) draws beside the icon: the hover's first live line, the gold on
-- its way or the undercut auctions, or no text. While gold is on its way it is worded anew each
-- minute, as the time to the next of it runs down. Retail and WoW Forever, which have both.
broker.TEXT_SECONDS = 60

function broker.retext()
    local object = broker.data
    if object == nil then return end
    local gold = broker.comingLine()
    local text = gold or broker.undercutLine()
    pcall(function() object.text = text end)
    if gold == nil or broker.counting then return end
    broker.counting = BBB.ClientAfter(broker.TEXT_SECONDS, function()
        broker.counting = nil
        broker.retext()
    end) or nil
end

-- The object's text follows what it says: the sales heard (SaleNotices.lua) and the count of
-- undercut auctions (Undercuts.lua). First worked out as the world is entered: before that neither
-- the prices nor the character are sure, and the count stands for a minute.
function broker.follow(object)
    broker.data = object
    for _, watch in ipairs({ "SaleNoticesWatch", "UndercutsWatch" }) do
        if type(BBB[watch]) == "function" then pcall(BBB[watch], BBB, broker.retext) end
    end
end

-- NewDataObject answers nil for a name already taken.
function broker.object(ldb)
    local ok, object = pcall(ldb.NewDataObject, ldb, UI.LAUNCHER_BROKER_NAME, {
        type = "launcher",
        icon = LAUNCHER_ICON,
        label = TEXT.title(),
        OnClick = launcherClick,
        OnTooltipShow = broker.tooltip,
    })
    if ok and type(object) == "table" then return object end
    return nil
end

-- LibDBIcon writes `db.minimapPos` on every frame of its drag; the profile takes it once,
-- at the end, and a drag that moved nothing writes nothing.
function broker.dragStop()
    local angle = normalizeAngle(broker.db and broker.db.minimapPos)
    if angle == nil or angle == broker.angle then return end
    if UI.SaveWindowState({ minimapAngle = angle }, true) then broker.angle = angle end
end

-- A lock any addon set or cleared through LibDBIcon is the player's lock: kept.
function broker.keepLock()
    local db = broker.db
    if type(db) ~= "table" then return end
    local locked = db.lock == true
    if locked ~= broker.locked() then UI.SaveWindowState({ minimapLock = locked }, true) end
end

-- For Settings and the setting's read, which stand before `broker` is declared.
UI.KeepLauncherLock = broker.keepLock

-- Another addon's Lock, Unlock or Refresh re-sets the drag scripts and drops the hook
-- above, so the angle is taken once more before SavedVariables are written.
function BBB:OnUIWindowLogout()
    broker.dragStop()
    broker.keepLock()
end

-- The lock applied where it lives (rule 10): the native drag start and tick read it;
-- LibDBIcon's Lock and Unlock keep `db.lock` and set the drag scripts. Both are asked only
-- while the button is the map's: a collector that took it keeps the drag scripts it took or
-- set. The scripts Unlock gives back carry no hook of ours, so the drag's end is hooked again.
function UI.ApplyLauncherLock()
    local locked = broker.locked()
    if broker.icon == nil or launcher == nil then return locked end
    if broker.onMap(launcher) then
        call(broker.icon, locked and "Lock" or "Unlock", UI.LAUNCHER_BROKER_NAME)
        if not locked then call(launcher, "HookScript", "OnDragStop", broker.dragStop) end
    end
    if type(broker.db) == "table" then broker.db.lock = locked or nil end
    return locked
end

-- The button's hover for the compartment row (Constants.lua), in the same inks; no drag
-- hint, since the row does not drag.
function UI.LauncherTooltip(tip) return broker.tooltip(tip) end

-- LibDBIcon's button for our broker object, or nil. Register RAISES on a name already
-- registered and on an object without an icon.
function broker.register(object)
    local icon = broker.library("LibDBIcon-1.0")
    if icon == nil then return nil end
    local state = UI.WindowState()
    local db = { hide = state.minimapHide == true, minimapPos = state.minimapAngle,
        lock = state.minimapLock or nil }
    if not pcall(icon.Register, icon, UI.LAUNCHER_BROKER_NAME, object, db) then return nil end
    local button = call(icon, "GetMinimapButton", UI.LAUNCHER_BROKER_NAME)
    if type(button) ~= "table" then return nil end
    broker.icon, broker.db, broker.angle = icon, db, state.minimapAngle
    call(button, "HookScript", "OnDragStop", broker.dragStop)
    return button
end

-- Whether the player asked for it, re-read rather than remembered: the Settings row
-- writes the preference and calls this, and a launcher built while the preference
-- said hide must start hidden. LibDBIcon's Show and Hide leave its `db.hide` alone.
function UI.ApplyLauncherVisibility()
    if launcher == nil then return nil end
    local shown = UI.WindowState().minimapHide ~= true
    if broker.icon == nil then
        call(launcher, shown and "Show" or "Hide")
    else
        broker.db.hide = not shown
        call(broker.icon, shown and "Show" or "Hide", UI.LAUNCHER_BROKER_NAME)
    end
    return shown
end

-- Built ONCE per session and latched, because WoW frames cannot be destroyed, a broker
-- name cannot be taken back, and a second button would be a second door onto the same
-- window. The broker object needs no minimap: a broker bar shows it on a client without one.
function UI.BuildLauncher()
    if not UI.ShellEnabled() then return nil end
    if broker.built then return launcher end
    broker.built = true
    local ldb = broker.library("LibDataBroker-1.1")
    local object = ldb and broker.object(ldb)
    if object then broker.follow(object) end
    local map = minimapFrame()
    if map == nil then
        -- STATED, NOT SILENT — the same rule the Escape registration follows: a
        -- difference the player cannot see is one they will report as a bug.
        launcherUnavailable = true
        return nil
    end
    local button = object and broker.register(object)
    if not button then
        button = buildLauncherButton(map)
        if button == nil then
            launcherUnavailable = true
            return nil
        end
        placeLauncher(button, UI.WindowState().minimapAngle)
        ring.follow(button)
    end
    launcher = button
    UI.ApplyLauncherVisibility()
    return button
end

function UI.LauncherFrame() return launcher end

function UI.LauncherBorrowed() return broker.icon ~= nil end

-- TRUE ONLY WHERE THE CLIENT IS THE REASON. A severed shell builds no launcher
-- either, and the Settings line must not tell the player their client cannot do
-- something this build simply did not offer.
function UI.LauncherUnavailable() return launcherUnavailable end

-- ── The game's own options list ─────────────────────────────────────────────
--
-- A DOOR, never a second settings page: one category named for the addon, whose canvas
-- says where the settings are and holds the press that opens them. The canvas is a
-- plain unnamed frame of ours: nothing is stored on a frame of the game's and no method
-- of its settings panel is called, either of which would taint it. Registered once per
-- session, through the modern Settings functions where the client has both, else the
-- older InterfaceOptions_AddCategory; a client with neither has no door, and `/bbb
-- settings` and the minimap button remain.

-- The window's own strata, and the one it is lifted to for a showing asked from the
-- game's options panel, which stands above the window's.
grid.WINDOW_STRATA, grid.LIFTED_STRATA = "MEDIUM", "DIALOG"

-- Lift the window over the game's panels, or put it back (the window's own hide does).
function grid.liftWindow(win, lifted)
    lifted = lifted and true or false
    if win == nil or (win._lifted == true) == lifted then return false end
    win._lifted = lifted or nil
    call(win, "SetFrameStrata", lifted and grid.LIFTED_STRATA or grid.WINDOW_STRATA)
    return true
end

-- The canvas: a heading, the sentence and the press, placed from its top-left so the
-- game can size it as it likes.
function grid.optionsCanvas()
    if type(_G.CreateFrame) ~= "function" or not widgets() then return nil end
    local ok, canvas = pcall(_G.CreateFrame, "Frame")
    if not ok or type(canvas) ~= "table" then return nil end
    local pad = themeSpace("lg", 12) + themeSpace("sm", 4)
    canvas.heading = UI.Label(canvas, { font = "head", color = "text.head",
        point = { "TOPLEFT", canvas, "TOPLEFT", pad, -pad } })
    if canvas.heading then canvas.heading:SetResolver(TEXT.title) end
    local above = canvas.heading or canvas
    if type(UI.TextBlock) == "function" then
        canvas.note = UI.TextBlock(canvas, { maxLines = 3, font = "body", color = "text.hi",
            point = { { "TOPLEFT", above, above == canvas and "TOPLEFT" or "BOTTOMLEFT",
                        above == canvas and pad or 0, -themeSpace("md", 8) },
                      { "RIGHT", canvas, "RIGHT", -pad, 0 } } })
        if canvas.note then canvas.note:SetResolver(TEXT.gameOptions) end
    end
    above = canvas.note or above
    canvas.open = UI.Button(canvas, {
        kind = "primary", fit = true, height = grid.controlHeight(),
        point = { "TOPLEFT", above, above == canvas and "TOPLEFT" or "BOTTOMLEFT",
            above == canvas and pad or 0, -themeSpace("lg", 12) },
        -- The minimap button's right click, then over the panel the press stands on.
        onClick = function()
            if not launcherClick(nil, "RightButton") then return end
            grid.liftWindow(window, true)
            call(window, "Raise")
        end,
    })
    if canvas.open then canvas.open:SetWords(TEXT.gameOptionsOpen) end
    -- The game shows the canvas when its category is chosen, and asks a canvas to
    -- commit, default and refresh settings it does not hold.
    call(canvas, "Hide")
    -- The game hides it when its panel closes or another category is chosen: the lift
    -- was for standing over that panel, so it ends there. Our own frame's script.
    call(canvas, "SetScript", "OnHide", function() grid.liftWindow(window, false) end)
    canvas.OnCommit, canvas.OnDefault, canvas.OnRefresh = grid.noop, grid.noop, grid.noop
    return canvas
end

function grid.noop() end

function UI.RegisterGameOptions()
    if not UI.ShellEnabled() then return false end
    if grid.options ~= nil then return grid.options.registered end
    local options = { registered = false }
    grid.options = options
    local settings = rawget(_G, "Settings")
    local modern = type(settings) == "table"
        and type(settings.RegisterCanvasLayoutCategory) == "function"
        and type(settings.RegisterAddOnCategory) == "function"
    local legacy = rawget(_G, "InterfaceOptions_AddCategory")
    if not modern and type(legacy) ~= "function" then return false end
    local canvas = grid.optionsCanvas()
    if canvas == nil then return false end
    options.canvas = canvas
    local okName, name = pcall(TEXT.title)
    if not okName or type(name) ~= "string" then return false end
    if modern then
        local made, category = pcall(settings.RegisterCanvasLayoutCategory, canvas, name)
        if made and category ~= nil then
            options.registered = (pcall(settings.RegisterAddOnCategory, category))
        end
    else
        -- The older list reads the category's name off the panel it is handed.
        canvas.name = name
        options.registered = (pcall(legacy, canvas))
    end
    return options.registered
end

-- The canvas, for a walk; nil where no door was built.
function UI.GameOptionsCanvas() return grid.options and grid.options.canvas or nil end

-- ── The window's binding global ─────────────────────────────────────────────
--
-- This file's one function global, the BBB_TOGGLE_WINDOW binding's entry point; the
-- other binding, BBB_PRESS_AUCTION_BAR, calls UI/Confirm.lua's BBB_PressAuctionBar.
-- PUBLISHED AT FILE SCOPE ON EVERY LOAD, the kill switch included (where it answers
-- false): Bindings.xml is loaded by the client whether or not this file reached here and is
-- guarded on this name, and run.lua's leak net exempts it beside COMPARTMENT_GLOBAL only
-- because every load republishes it. `BBB_` like BBB_OnAddonCompartmentClick: an entry
-- point the client calls, short enough for a macro.
function _G.BBB_ToggleWindow()
    if type(BBB.ToggleUIWindow) ~= "function" then return false end
    local ok, shown = pcall(BBB.ToggleUIWindow, BBB)
    if not ok then return false end
    return shown and true or false
end
