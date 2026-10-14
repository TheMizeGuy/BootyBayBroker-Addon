-- UI/AHDock.lua — the dock: our surfaces beside a Blizzard window, and the auction
-- house is the first of four.
--
-- SIX RULES DECIDE EVERY SHAPE IN THIS FILE.
--
-- 1. THE PATTERN IS PUBLISHED, NOT COPIED. `UI.Dock(id, spec)` is a generic factory
--    over a HOST FRAME, a show event, an optional hide event and an optional embed
--    region. The auction house is its first instance; `UI.MailDock`,
--    `UI.MerchantDock` and `UI.BankDock` are the other three declared here so the
--    logistics surfaces mount into the same contract rather than growing a second
--    implementation of it. Every host is FEATURE-DETECTED at call time (a mailbox
--    frame is not published until the client loads the addon that owns it), never
--    assumed, never cached and never derived from the flavor.
--
-- 2. THE GENERATION COMES FROM ONE PREDICATE, AND IT IS NOT OURS.
--    `BBB:AuctionGeneration()` (Constants.lua) is the sole discriminator. This file
--    calls it and never re-derives it: a second copy would be a second ladder, and
--    the shipped one carries the deprecation latch a realm may already have
--    tripped. There is NO flavor->generation table here, and a source guard in the
--    suite keeps it that way.
--
-- 3. TWO MOUNTS, ONE CONTENT TREE. The tab bar and the surface frames are built
--    ONCE, into a content frame that is then re-parented. Embedded is the legacy
--    auction house, where the shipped `BootyBayBrokerAuctionPanel` reserves us a
--    region; companion is everything else. The difference between the two modes is
--    a parent and an anchor.
--
-- 4. THE MODERN AUCTION HOUSE GETS A COMPANION FRAME, NEVER A BLIZZARD TAB.
--    Writing into `AuctionHouseFrame.Tabs`, or calling a `PanelTemplates_` function
--    on that frame, writes a tainted value into a table Blizzard's own auction code
--    reads — and the modern purchase calls (`PlaceBid`, `StartCommoditiesPurchase`,
--    `ConfirmCommoditiesPurchase`) have been protected since 9.1.5. A taint on the
--    way to one of those breaks THE PLAYER'S OWN BUYING, not merely our tab. So
--    this file CALLS no `PanelTemplates_` function and writes into no frame it does
--    not own, and the suite greps for both — over the COMMENT-STRIPPED source
--    (`tests/support/source.lua`), which is what lets a WHY comment below name one of
--    those functions to say what it does and why we do not need it. A name in a
--    comment is documentation; a name in code is the taint. The legacy embedded mount
--    is a different case again: the shipped panel has held that tab for the product's
--    whole life and the legacy purchase call is not protected.
--
-- 5. THE HOST MAY NOT HAVE LOADED YET, AND THE RETRY IS BOUNDED TO ONE.
--    `Blizzard_AuctionUI` / `Blizzard_AuctionHouseUI` are load-on-demand and
--    UIParent loads them from the same event we are handling. `AuctionTab.lua`
--    refuses to assert engine dispatch order and retries once on a zero-delay
--    timer; this file copies that shape exactly, because on the modern generation
--    there is no panel to fall back to and a first-visit miss would mean no dock
--    until the window is closed and reopened.
--
-- 6. THE DOCK RENDERS NO MARKET FIGURE AND NO TASK NUMBER. Its first version is a
--    tab bar, its surface frames and an empty state per surface naming the list the
--    site authors. The commit that first renders a task's own attributed number
--    into one of those frames lands that surface's own frame-walking test in the
--    same commit (docs/workflow-plans-design.md section 4.3); until then
--    `test_ui_ahdock`'s fence walks the dock AND the whole window tree under an
--    OPEN delivery window and classifies every numeric token it finds. THIS FILE
--    still renders none: the merchant and bank docks' surfaces (owner 2026-09-25)
--    are BUILT by VendorHistory.lua and Warehouse.lua, the files the price fence lets
--    read a quote, and this file only mounts what they build.
--
-- LOAD POSITION. After `UI\Window.lua` and before `Locales\enUS.lua` in every
-- TOC — the block every UI file shares, so a label captured at module load would be
-- nil for the whole session and loud in a test rather than frozen English on a
-- translated client. Every string below resolves at CALL time.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped UI file already uses.
local label = BBB.LocaleLabel

-- ── Named quantities ────────────────────────────────────────────────────────
--
-- The companion frame's COMPACT width is the one number a player reads as a shape
-- rather than as a value, and it is derived rather than chosen: the legacy
-- `AuctionFrame` is 832 px wide against this program's smallest supported UIParent
-- of 1024, so a column wider than ~380 cannot sit beside it on either side at scale
-- 1. A registered workflow may declare a wider content minimum; that takes the
-- existing screen-bound overlap fallback rather than crushing its panes into this
-- compact column.
UI.DOCK_COMPANION_WIDTH = 380
-- The gap between the host's edge and ours, on whichever side we land.
UI.DOCK_COMPANION_GAP = 4
-- Our listener's place in the Collectors fan-out. NOT 30: `Collectors.lua` seeds
-- `OnAuctionHouseModernCue` at 30 when it CREATES the AUCTION_HOUSE_SHOW list, and
-- the fan-out's contract is "lower runs first; equal priorities keep registration
-- order" — so an equal priority would make dispatch order depend on which file the
-- client happened to load first, the exact accident the priority argument exists to
-- remove. Verified neighbours: Scanner 0, OwnedAuctions 10, AuctionTab 20, the
-- modern cue 30, this 40. Last, deliberately: every collector has had its chance at
-- the visit before a surface of ours appears over it.
UI.DOCK_PRIORITY = 40
-- The FALLBACK spacing between two neighbouring bottom tabs, for a row this client
-- will not let us measure. It is Blizzard's Classic rhythm:
-- `Blizzard_AuctionHouseUI/Shared/Blizzard_AuctionHouseFrame.xml:57,65` anchors
-- SellTab LEFT -> BuyTab RIGHT at x = -15 and AuctionsTab at the same -15, because
-- the CLASSIC tab art's left and right caps overlap by that much.
--
-- IT IS NOT THE RHYTHM THE MODERN ROW IS DRAWN AT, which is why this is a fallback
-- rather than the number: `AuctionHouseFrameMixin:OnLoad` calls
-- `PanelTemplates_SetNumTabs` (`Shared/Blizzard_AuctionHouseFrame.lua:374`) ->
-- `PanelTemplates_AnchorTabs`, which re-points every tab after the first at
-- `TOPLEFT -> TOPRIGHT, x = 3` (`Blizzard_SharedXML/Mainline/SharedUIPanelTemplates
-- .lua:549-551`), and the modern tab art has no overlapping caps. A toggle dropped at
-- -15 beside that row is 15 px UNDER the Auctions tab. So the row's own rhythm is
-- MEASURED at mount (`tabRowGap`), exactly as its last tab is READ, and this constant
-- is what a row that cannot be measured gets.
UI.DOCK_TAB_OVERLAP = 15
-- How far above the HOST our toggle draws when its tab row cannot be read. The row
-- itself is the real reference and `liftToggle` reads it: every tab family Blizzard
-- could put there lifts ITSELF four levels at load (`PanelTabButtonMixin:OnLoad`,
-- `Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.lua:251-254`, and the Classic
-- template's own `OnLoad`), so a row whose frames are children at host + 1 actually
-- sits at host + 5 and a toggle at host + 2 is three levels UNDER it. +2 remains the
-- floor: it clears the host itself, which is the whole of the owner's first defect
-- (2026-09-18) — a toggle on UIParent, one level below the frame's own children, drew
-- UNDER "Buy" with only the letter it extended past Buy's left edge showing.
UI.DOCK_TOGGLE_LEVEL_LIFT = 2
-- The height Blizzard's own panel templates reserve above their content, read from
-- their XML rather than guessed: `DefaultPanelBaseTemplate`'s TitleContainer is 20
-- tall anchored at y = -1, and every template that ships a real `Inset` starts it at
-- y = -26 (`SimplePanelTemplate` :461, `ButtonFrameTemplate` :713). A body that began
-- at 0 would be drawn through the title.
UI.DOCK_TITLE_BAR = 26
-- The breathing room between the panel's own edge (or its inset's) and our content.
UI.DOCK_BODY_PAD = 12
-- The legacy well's inset. Inside the shipped panel's 736 x 332 well the dock is ONE
-- ground with the tab row and the selected pane on it, every edge one `lg` step in, so
-- no word, list or press of ours stands on the line it sits inside (the well used to
-- put the status text and the surfaces' first rows on its 1-unit border).
UI.DOCK_WELL_INSET = 12
-- The room between the tab row's rule and the pane under it, on the companion mount
-- (the embedded well keeps its own inset there, so its panes and the status view's
-- inset cells start on one line).
UI.DOCK_NAV_GAP = 8
-- What a section is worth when it cannot say. Every surface in this dock is an empty
-- state until its own story lands, and `UI.StateView` draws a glyph, a title and a
-- sentence — four theme rows plus the padding it sits in.
UI.DOCK_SECTION_MIN_HEIGHT = 96
-- The inner width a COMPACT surface lays itself out in: the companion less the body
-- padding on both sides. A surface's `contentWidth(container, "compact")` answers this
-- (design section 2.8), which is what keeps the companion at 380 and so beside the host
-- at UI scale 1 on a 16:9 screen.
UI.DOCK_COMPACT_CONTENT_WIDTH = UI.DOCK_COMPANION_WIDTH - (2 * UI.DOCK_BODY_PAD)
-- The band a compact dock needs before it will stand ABOVE or BELOW its host (the
-- ladder's third and fourth rungs, `UI.DockSide`). A shorter band holds the chrome,
-- the tab row and a sentence; the overlap rung serves the player better than a strip.
UI.DOCK_COMPACT_MIN_HEIGHT = 300

-- ── The dock's own vocabulary ───────────────────────────────────────────────
--
-- Each is a RESOLVER holding its literal key and its literal fallback, which is the
-- only shape test_locales' scanner can read: a key handed through a table field
-- would leave the key orphaned and its fallback unchecked against the shipped value.
--
-- The three surface captions are the dock's OWN and apply only while the surface has
-- not registered yet. A registered surface carries its own `tabKey`/`tabFallback`
-- through `UI.RegisterDockSurface` and that pair WINS, so the sidebar row and the
-- dock tab for one list cannot end up describing it in two different words once the
-- owning story lands.
local TEXT = {
    status = function() return label("UI_DOCK_TAB_STATUS", "Status") end,
    -- Forever's own tab, and the only one of these five whose surface this file
    -- draws. See the scan section below for why it is here rather than registered.
    scan = function() return label("UI_DOCK_TAB_SCAN", "Scan") end,
    shopping = function() return label("UI_DOCK_TAB_SHOPPING", "Shopping") end,
    auctioning = function() return label("UI_DOCK_TAB_AUCTIONING", "Auctioning") end,
    cancel = function() return label("UI_DOCK_TAB_CANCEL", "Cancel scan") end,
    -- The companion mount's toggle. It carries the ADDON'S name rather than a verb
    -- because it is drawn beside Blizzard's own tab row, where every neighbour is a
    -- noun the player reads as a place; the key is named for where the button puts
    -- the lists rather than for the word on it.
    toggle = function() return label("UI_DOCK_IN_AH", "BootyBayBroker") end,
    -- The same toggle on the LEGACY row, where the player kept a separate window: that
    -- row already ends in our own "BootyBay" tab (AuctionTab.lua's status panel), and
    -- a "BootyBayBroker" tab flush beside it was two tabs of one name opening two
    -- different things (final review hosts-5). There it is named for what it opens,
    -- still a noun the player reads as a place.
    toggleLegacy = function() return label("UI_DOCK_IN_AH_LEGACY", "Buying and selling") end,
}

-- The (key, fallback) pairs the widget catalog needs, because `UI.Button` captions
-- through a key pair and `UI/Widgets.lua` owns the directory's ONE `SetText` call
-- site — so a caption cannot be written here as a plain string. The pairs are
-- duplicated from the resolvers above and PINNED against them by
-- `the_dock_tabs_render_the_captions_their_resolvers_declare`: a drift between the
-- two shows up as a tab whose text is not what the accessor answers, in this
-- story's own suite, rather than as an untranslated tab on a live client.
local CAPTION = {
    status = { "UI_DOCK_TAB_STATUS", "Status" },
    scan = { "UI_DOCK_TAB_SCAN", "Scan" },
    shopping = { "UI_DOCK_TAB_SHOPPING", "Shopping" },
    auctioning = { "UI_DOCK_TAB_AUCTIONING", "Auctioning" },
    cancel = { "UI_DOCK_TAB_CANCEL", "Cancel scan" },
    toggle = { "UI_DOCK_IN_AH", "BootyBayBroker" },
    toggleLegacy = { "UI_DOCK_IN_AH_LEGACY", "Buying and selling" },
}

-- The one door onto that vocabulary, published so a sibling surface reads the same
-- words the dock's own tab does rather than minting a parallel key for them.
function UI.DockTabCaption(id)
    local resolver = TEXT[id]
    if type(resolver) ~= "function" then return nil end
    local ok, text = pcall(resolver)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

-- ── Guarded client access ───────────────────────────────────────────────────

-- One guarded method call, the shape every widget in this toolkit uses: a client
-- that publishes a method which then refuses costs the call, not the build.
local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- One guarded FIELD read off a frame we do not own. `call` covers methods; this is
-- its twin for the two handles below, because a Blizzard frame carrying a metatable
-- whose `__index` raises would otherwise take the raise out through the show event
-- and cost the player the whole auction-house visit rather than our anchor.
local function field(object, name)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(function() return object[name] end)
    if not ok then return nil end
    return value
end

local function theme()
    local t = UI.Theme
    if type(t) == "table" then return t end
    return nil
end

local function themeRow(token, fallback)
    local t = theme()
    if t and type(t.row) == "function" then
        local ok, value = pcall(t.row, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

local function themeSpace(token, fallback)
    local t = theme()
    if t and type(t.space) == "function" then
        local ok, value = pcall(t.space, token)
        if ok and type(value) == "number" then return value end
    end
    return fallback
end

-- A client object that is really a frame. `GetObjectType` is the client's own answer
-- to "is this a widget", and it is the check the shipped scan indicator already
-- applies before anchoring to a global it does not own: a global under a frame's
-- name may be another addon's table, and SetPoint against one raises.
local function frameOrNil(value)
    if type(value) ~= "table" then return nil end
    if type(value.GetObjectType) ~= "function" then return nil end
    return value
end

-- The sole discriminator, called rather than copied (rule 2). A build whose
-- Constants.lua failed to load answers `unknown`, which is the same verdict the
-- shipped ladder gives a client it cannot read — and `unknown` never embeds.
local function auctionGeneration()
    if type(BBB.AuctionGeneration) ~= "function" then return "unknown" end
    local ok, verdict = pcall(BBB.AuctionGeneration, BBB)
    if not ok or type(verdict) ~= "string" then return "unknown" end
    return verdict
end

-- ── The declared hosts ──────────────────────────────────────────────────────
--
-- Every one of them is a call-time feature detection over a GLOBAL the client
-- publishes when it loads the addon that owns the window. None asks which flavor
-- this is, and none is cached: a mailbox frame that does not exist at login exists
-- at the first mailbox, and a dock that captured nil at load would never mount again
-- for the session.
local HOSTS = {
    -- The auction house has TWO frames and the generation says which one is live.
    -- `unknown` (both namespaces present, or neither — the program's ruling on the
    -- discriminator) prefers the modern frame where the client published one and
    -- otherwise takes whatever is there: the dock issues no auction-house call, so
    -- an unknown generation costs the surfaces their adapters, not the player their
    -- surface.
    auction = function()
        local generation = auctionGeneration()
        if generation == "legacy" then return frameOrNil(_G.AuctionFrame) end
        if generation == "modern" then return frameOrNil(_G.AuctionHouseFrame) end
        return frameOrNil(_G.AuctionHouseFrame) or frameOrNil(_G.AuctionFrame)
    end,
    mail = function() return frameOrNil(_G.MailFrame) end,
    merchant = function() return frameOrNil(_G.MerchantFrame) end,
    -- Retail restructured banking and Classic never had a warband bank, so BOTH
    -- names are probed and the character bank is preferred where a client publishes
    -- it: that is the window a move task is anchored to on every flavor, and the
    -- warband panel is the one that only sometimes exists.
    bank = function()
        return frameOrNil(_G.BankFrame) or frameOrNil(_G.AccountBankPanel)
    end,
}

function UI.DockHost(id)
    local resolver = HOSTS[id]
    if type(resolver) ~= "function" then return nil end
    local ok, host = pcall(resolver)
    if not ok then return nil end
    return host
end

-- ── The reserved region on the legacy panel ─────────────────────────────────
--
-- `BBB:AuctionPanelDock()` is AuctionTab.lua's ONE new public function and the only
-- thing this file asks of that surface. It answers the panel's reserved child frame
-- or nil, and nil is an ordinary answer: Retail and WoW Forever do not load
-- AuctionTab.lua at all, and on the other three the panel may not have built.
local function panelRegion()
    if type(BBB.AuctionPanelDock) ~= "function" then return nil end
    local ok, region = pcall(BBB.AuctionPanelDock, BBB)
    if not ok then return nil end
    return frameOrNil(region)
end

-- ── The stored preference ───────────────────────────────────────────────────
--
-- `auto` lets the generation decide; `companion` is the player saying they want a
-- separate window even where we could embed. "embedded" is deliberately NOT a stored
-- value (Window.lua says so at `DOCK_MOUNTS`): where the dock embeds is a fact about
-- the client, never a preference, so a stored "embedded" on a modern realm would be
-- a setting that cannot be honoured.
local function windowState()
    if type(UI.WindowState) ~= "function" then return nil end
    local ok, state = pcall(UI.WindowState)
    if not ok or type(state) ~= "table" then return nil end
    return state
end

local function storedMount()
    local state = windowState()
    if state ~= nil and state.dockMount == "companion" then return "companion" end
    return "auto"
end

local function shellEnabled()
    if type(UI.ShellEnabled) ~= "function" then return false end
    local ok, enabled = pcall(UI.ShellEnabled)
    return ok and enabled == true
end

-- The shell's own model for a state, so the dock's empty sentence and the sidebar's
-- are the same words rather than a second vocabulary. A build whose Window.lua did
-- not load gets nil and `UI.StateView` renders its generic lines.
local function stateModel(id, variant)
    if type(UI.StateModel) ~= "function" then return nil end
    local ok, model = pcall(UI.StateModel, variant or "empty", id)
    if not ok or type(model) ~= "table" then return nil end
    -- The TITLE becomes the surface's own name rather than the generic one: inside a
    -- dock the player is already looking at a tab bar, and "Nothing here" under a
    -- tab called Shopping says less than "Shopping" over the sentence that explains
    -- why it is empty.
    if type(TEXT[id]) == "function" then model.titleResolver = TEXT[id] end
    return model
end

-- ── The Forever scan section ────────────────────────────────────────────────
--
-- WoW Forever is the one flavor where this dock is the ONLY scan surface there is.
-- `AuctionTab.lua` — the panel that has carried "Scan now", the progress band and the
-- last-scan line for the product's whole life — hooks the LEGACY `AuctionFrame` and
-- ships only on Vanilla, TBC and Mists. Forever has no legacy house at all, so it
-- carries no AuctionTab, so a Forever player standing at an auctioneer saw nothing of
-- ours to press and had to know `/bbb scan` existed (owner, in game on the beta,
-- 2026-09-17 23:49 EDT: "I cant see the bbb auction house tab"). This section is that
-- panel's sibling rather than a new vocabulary: the same verb, the same three facts,
-- the same shared formatters (`ScanAgeText`, `ListingPhrase`) — in the dock, because
-- that is what Forever has.
--
-- DECLARED HERE RATHER THAN REGISTERED. The other three sections arrive through
-- `UI.RegisterDockSurface`, which is gated on the three auction-house section ids
-- (Window.lua's `AH_SECTION`) because each of them ALSO has a sidebar row in the
-- shell and the gate is what keeps the two registries describing one list. The scan
-- section has no sidebar row, is never held by the window and is never handed off, so
-- registering it would mean widening a door whose whole job is that correspondence.
-- It is the dock's own surface, and `surfaceEntry` looks here first.
--
-- IT RENDERS NO MARKET FIGURE. Every number below is a COUNT of listings read or
-- stored, which is the `row_count` class the price fence has admitted since before
-- this file existed; no accessor in this section touches a price, and the suite walks
-- the tree under a planted market value to keep it that way.
--
-- THE GATE IS READ AT MOUNT TIME, never at file scope. `Scanner.lua`'s own
-- `if BBB.IS_RETAIL then return end` at load is the lesson: `Constants.lua` re-reads
-- the interface number until the client answers one, so a flavor latched while this
-- file loads is the wrong answer for the first seconds of a session. `UI.AHDock()`
-- asks `BBB:GetGameVersion()` when it builds the spec, which is `Core:OnEnable`.
--
-- AND MoP CLASSIC IS THE SECOND CLIENT IT SERVES. MoP 5.5.4 runs the MODERN auction
-- house (`IsUsingLegacyAuctionClient()` answers false), so Blizzard never creates the
-- legacy `AuctionFrame` there, `AuctionTab.lua` never builds its panel, and the
-- replicate lane (`ReplicateScan.lua`) is MoP's only scan. The companion dock is the
-- one surface of ours such a player sees, so the section goes wherever the replicate
-- lane is this client's lane — asked through `BBB:ReplicateLaneSupported()`, the one
-- place that is decided — and says the things that differ: the title names no client,
-- and the scan-fresh window it earns is FINITE there (`openScanPrices` reads
-- continuous only off a Forever envelope), which is the panel's own reward line.

local function foreverClient()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- Whether this client's scan lane is the modern house's whole-market replicate. Forever
-- by edition (the answer this file gave before MoP had the lane, kept so a Forever
-- client whose house cannot be read yet keeps its tab), and otherwise the lane's own
-- predicate, which answers true on a MoP realm running the modern house and false on
-- the legacy one.
local function replicateClient()
    if foreverClient() then return true end
    local fn = BBB.ReplicateLaneSupported
    if type(fn) ~= "function" then return false end
    local ok, supported = pcall(fn, BBB)
    return ok and supported == true
end

-- The two section lists. Separate constants rather than a copy-and-insert, so
-- "the replicate lane adds one tab in front" is readable as one line and every other
-- client's list is provably the one it always had.
local AH_SECTIONS = { "shopping", "auctioning", "cancel" }
local AH_SECTIONS_SCAN = { "scan", "shopping", "auctioning", "cancel" }

-- Which of the two this client carries. A function rather than a value because the
-- auction dock asks it twice — once for the spec and once at the build that turns
-- sections into tabs; see `resolveSections` for the window between them.
local function ahSections()
    return replicateClient() and AH_SECTIONS_SCAN or AH_SECTIONS
end

-- One guarded read off the addon table. Every fact this section renders comes through
-- here: the accessors live in `Scanner.lua` and `ReplicateScan.lua`, two of the four
-- TOCs do not list the second of them at all, and a surface may never be the thing
-- that raises out of a paint pass.
local function ask(name, arg)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, arg)
    if not ok then return nil end
    return value
end

-- Seconds until this account's whole-market allowance refills, or nil when a scan may
-- be asked for now. The lane's own reading (`BBB:ReplicateThrottleWait`, ReplicateScan
-- .lua's `allowanceWait`): inside the window the lane sends nothing and refuses a
-- manual scan, so a button that stayed live there would be a press that only prints a
-- refusal into chat, behind the auction house window.
local function replicateWait()
    local wait = tonumber(ask("ReplicateThrottleWait"))
    if wait == nil or wait ~= wait or wait <= 0 or wait == math.huge then return nil end
    return wait
end

-- The wait in whole minutes, rounded UP: "0 min" would read as "now" while the lane
-- still refuses, which is the one wrong answer this line can give.
local function waitMinutes(wait)
    return math.max(1, math.ceil(wait / 60))
end

-- The section's own words, as RESOLVERS holding their literal key beside their
-- literal fallback — the only shape `test_locales`' scanner reads, and the same
-- reason `TEXT` above is written this way rather than as a table of pairs.
--
-- `UI.Button` captions through a (key, fallback) PAIR rather than a resolver, because
-- `UI/Widgets.lua` owns the widget catalog's ONE `SetText` call site and a caption
-- cannot be written here as a plain string. So the two spellings below are
-- duplicated and PINNED against each other by this section's own suite — the identical
-- trade `TEXT` and `CAPTION` make for the tab captions.
local SCAN_TEXT = {
    title = function()
        if foreverClient() then
            return label("UI_DOCK_SCAN_TITLE", "WoW Forever auction house scan")
        end
        return label("UI_DOCK_SCAN_TITLE_CLASSIC", "Auction house scan")
    end,
    now = function() return label("UI_DOCK_SCAN_NOW", "Scan now") end,
    tip = function()
        return label("UI_DOCK_SCAN_TIP", "Asks this auction house for every listing"
            .. " at once. Leave the window open until it finishes.")
    end,
    -- The flush rule, said only once there is a scan to keep (`scanCaptured`), beside
    -- the press that does it: the game writes an addon's saved data at a reload or a
    -- logout, and a crash before either loses the sweep. It names neither a sync nor
    -- where a scan goes after it (owner 2026-09-25), so it is the same sentence on an
    -- install the desktop app manages and on one running without it.
    hint = function()
        return label("UI_DOCK_SCAN_SAVE_HINT",
            "This scan is saved when you reload or log out.")
    end,
    -- The press beside that sentence, and its hover: `BBB:RequestSync`, the legacy
    -- panel's own Sync now, which reloads the interface from the player's own click.
    save = function() return label("UI_DOCK_SCAN_SAVE", "Save now") end,
    saveTip = function()
        return label("UI_DOCK_SCAN_SAVE_TIP",
            "Reloads your interface to save this scan now.")
    end,
    -- What a scan does for the player on Forever, where the window it opens does not
    -- close: the scan-fresh source prices the tooltip and the bag line on this realm
    -- at once. No window, no figure and no site: a promise about the next scan.
    rewardForever = function()
        return label("UI_DOCK_SCAN_REWARD_FOREVER",
            "A finished scan prices your item tooltips and bags on this realm.")
    end,
    -- THE LANE'S OWN SENTENCE for the allowance window, with the minutes filled in: it
    -- is what `/bbb scan` prints in the same state, and one state gets one wording.
    wait = function()
        local wait = replicateWait()
        if wait == nil then return nil end
        return BBB.FormatLabel("SCANMSG_REPLICATE_WAIT", "The auction house allows one whole-market scan every"
            .. " 15 minutes. The next is available in %d min.",
            waitMinutes(wait))
    end,
    -- The FINITE window a scan earns off Forever, in the legacy panel's own words
    -- (`AuctionTab.lua`'s idle hint), because it is the same promise on the same
    -- lanes: the Classic grant and the scan-fresh window both close after hours.
    reward = function()
        return label("AH_TAB_SCAN_REWARD",
            "A completed scan opens item-tooltip prices on this realm for a few hours.")
    end,
    -- The greyed button's reason inside the allowance window: the RULE, without the
    -- minutes, because a hover reason is resolved when the player hovers and the line
    -- above the button already carries the number that moves.
    waitReason = function()
        return label("UI_DOCK_SCAN_WAIT_REASON",
            "The auction house allows one whole-market scan every 15 minutes.")
    end,
}

local SCAN_PAIR = {
    now = { "UI_DOCK_SCAN_NOW", "Scan now" },
    tip = { "UI_DOCK_SCAN_TIP", "Asks this auction house for every listing"
        .. " at once. Leave the window open until it finishes." },
    waitReason = { "UI_DOCK_SCAN_WAIT_REASON",
        "The auction house allows one whole-market scan every 15 minutes." },
    save = { "UI_DOCK_SCAN_SAVE", "Save now" },
    saveTip = { "UI_DOCK_SCAN_SAVE_TIP", "Reloads your interface to save this scan now." },
}

-- The section's state line: a title in the player's words over the lane's own
-- sentence, and a glyph in the title's tone (state is never carried by hue alone).
-- One resolver per title, the literal key beside its fallback where the locale
-- scanner reads it; `scanVerdict` hands back the one that applies.
local SCAN_STATE = {
    ready = function() return label("UI_DOCK_SCAN_STATE_READY", "Ready to scan") end,
    running = function() return label("UI_DOCK_SCAN_STATE_RUNNING", "Scanning") end,
    waiting = function() return label("UI_DOCK_SCAN_STATE_WAITING", "Waiting to scan") end,
    done = function() return label("UI_DOCK_SCAN_DONE", "Scan complete") end,
    partial = function()
        return label("UI_DOCK_SCAN_STATE_PARTIAL", "Scan incomplete")
    end,
    stopped = function() return label("UI_DOCK_SCAN_STATE_STOPPED", "Scan stopped") end,
    unavailable = function()
        return label("UI_DOCK_SCAN_STATE_UNAVAILABLE", "Scans are not available here")
    end,
    off = function() return label("UI_DOCK_SCAN_STATE_OFF", "Scans are off") end,
    setup = function()
        return label("UI_DOCK_SCAN_STATE_SETUP", "Waiting for the desktop app")
    end,
    neutral = function()
        return label("UI_DOCK_SCAN_STATE_NEUTRAL", "Neutral auction house")
    end,
}

-- The scan section's vocabulary by id, published for the caption pin and for any
-- sibling surface that has to say the same words.
function UI.ScanSurfaceText(id)
    local resolver = SCAN_TEXT[id] or SCAN_STATE[id]
    if type(resolver) ~= "function" then return nil end
    local ok, text = pcall(resolver)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

-- Is the scan lane OPEN on this client and this install? The same seam the lane opens
-- on (`ReplicateScan.lua`'s `beginVisit`: `ScanSweepAllowed`, which also opens the lane
-- on an install running without the desktop app), asked through the accessors rather
-- than re-derived, and answered as the two sentences the lane itself prints so the
-- greyed button and `/bbb scan` cannot come to disagree about why.
--
-- Returns nil when the lane is open, and otherwise the (key, fallback) pair naming the
-- refusal and the state title it goes under: a limit of the game version reads as a
-- fact (`unavailable`, muted), a closed lane the player can reopen as a warning.
local function scanLaneShut()
    local region = ask("GetUploadRegionKey")
    if not region or ask("IsScanUploadSupported", region) ~= true then
        return "STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region",
            "unavailable"
    end
    if ask("ScanSweepAllowed", region) ~= true then
        -- WHICH closed state, as `Core.lua`'s `ScanStatusText` asks it: an AppData.lua
        -- carrying no policy at all (an addon manager's clean copy) closes the lane while
        -- the app is signed in, so "sign in" would be advice the player cannot act on.
        -- Only an install the helper HAS written to reaches it: one no helper has ever
        -- written to is standalone, and the seam above has already opened its lane.
        if ask("CollectionPolicyUnwritten") == true then
            return "STATUS_POLICY_UNWRITTEN",
                "The desktop app has not written its settings to this install yet (an addon manager"
                    .. " may have replaced AppData.lua); /reload after the desktop app's next sync",
                "setup"
        end
        return "STATUS_SCAN_SHARING_OFF",
            "Auction scans are not collected; open the BootyBayBroker"
                .. " desktop app and follow its prompts, then /reload",
            "off"
    end
    return nil
end

-- Is the house in front of the player a NEUTRAL one (Booty Bay, Gadgetzan, Everlook)?
-- The scanner's own fail-safe reading (`BBB:IsNeutralAuctionHouse`: true only on a
-- positive deposit-rate reading no auctioneer contradicts), never re-derived. A neutral
-- house is a small market of its own that no export key can hold, so both lanes stand
-- down there; this is how the section says so rather than offering a press the lane
-- will refuse. Forever publishes no deposit rate, so it always answers false there.
local function neutralHouse()
    return ask("IsNeutralAuctionHouse") == true
end

-- The scanner's refusal sentence at a neutral house, the one `/bbb scan` prints there.
local function neutralText()
    return label("SCANMSG_NEUTRAL_HOUSE", "This is a neutral auction house, a market of its own that this"
        .. " addon does not scan. Use your faction's auction house.")
end

-- The server-clock instant THIS visit began, stamped at the dock's show edge
-- (`BBB:OnAuctionDockShow`). The lane's own AUCTION_HOUSE_SHOW listener runs earlier
-- in the same dispatch (priority 10 against the dock's 40) and may already have opened
-- this visit's record, so a visit in flight at the edge moves the stamp back to its
-- own start: that record is this visit's, whichever second the two reads landed in.
local visitSince = nil
-- The first such instant of the SESSION. The lane's record outlives a reload, so a
-- verdict reached inside the allowance window may belong to a sweep the last session
-- already wrote out at its reload; only one this session reached is still unsaved.
local sessionSince = nil

local function markVisit()
    local now = tonumber(ask("ServerNow"))
    if type(ask("ReplicateScanState")) == "table" then
        local last = ask("ReplicateLastVisit")
        local started = type(last) == "table" and tonumber(last.visitStartedAt) or nil
        if started ~= nil and (now == nil or started < now) then now = started end
    end
    visitSince = now
    if sessionSince == nil then sessionSince = now end
end

-- Is the lane's last verdict this house's to show? `scanner.lastVisit` is account-wide
-- and outlives the session, and with automatic scanning off (or inside the allowance)
-- a visit opens no record — so a fresh visit still holds whatever the last auctioneer
-- ANYWHERE left behind: another realm's "scan complete", days old, over "no scan saved
-- for this auction house yet". A verdict stands only for the house it was reached at
-- (the record's own `key`, spelled as the lane spells it), and only while it is this
-- market's freshest reading: reached during this visit, or inside the allowance window
-- where the lane asks for nothing new (the rule `Scanner.lua`'s OnAuctionHouseShow
-- keeps for the legacy verdict).
local function recordIsThisHouses(last)
    if type(last) ~= "table" then return false end
    local region = ask("GetUploadRegionKey")
    local realm = ask("GetRealmKey")
    if type(region) ~= "string" or type(realm) ~= "string" then return false end
    return last.key == region .. "/" .. realm
end

local function verdictIsThisVisits(last)
    if not recordIsThisHouses(last) then return false end
    local started = tonumber(last.visitStartedAt)
    if started ~= nil and visitSince ~= nil and started >= visitSince then return true end
    return replicateWait() ~= nil
end

-- Was the sweep this section would tell the player to save reached THIS session, at
-- this house, and did it bank rows? Only then is there something a reload writes out,
-- so only then does the save sentence (and its press) show: a first visit, a shut lane
-- and a neutral house have nothing to save, and "reload or log out to sync" under "no
-- scan saved for this auction house yet" was a sentence about nothing. The lane's
-- record has no `stored` field, so "captured" is read off its own three: the stop
-- reason, the rows banked, and when the visit began.
local CAPTURED = {
    ["replicate-complete"] = true, ["replicate-unresolved"] = true,
    ["replicate-row-cap"] = true,
}

-- NOT `verdictIsThisVisits`, and the difference is the session: that rule decides what
-- the STATE LINE may claim (this visit's verdict, or the allowance window's), and a
-- verdict 20 minutes old is no longer this visit's. But the sweep it settled is still
-- unwritten until a reload, so the save sentence and its press stay up on every later
-- visit to this house in the same session: the player who scans, closes the auction
-- house and comes back is the commonest path on Forever.
local function scanCaptured()
    local last = ask("ReplicateLastVisit")
    if not recordIsThisHouses(last) or not CAPTURED[last.stopReason] then return false end
    if (tonumber(last.rowsBanked) or 0) <= 0 then return false end
    local started = tonumber(last.visitStartedAt)
    if started == nil or sessionSince == nil then return false end
    return started >= sessionSince
end

-- Did THIS visit settle on a sweep (the state line's own reading)? Then the section is
-- reporting a result, and the promise of what a scan earns stands down under it, as
-- the legacy panel's reward line shows only while idle.
local function settledThisVisit()
    local last = ask("ReplicateLastVisit")
    return verdictIsThisVisits(last) and CAPTURED[last.stopReason] == true
end

-- Is the player in combat? `BBB:RequestSync` refuses a reload there and prints its
-- refusal to chat, behind the auction house window, so Save now greys instead.
--
-- THE EDGE FIRST, then the lockdown. The client fires PLAYER_REGEN_DISABLED BEFORE
-- InCombatLockdown answers true, so the repaint `watchCombat` runs inside that handler
-- read "not fighting" off the lockdown alone and left Save now live for the fight: the
-- section does not tick, and nothing else repainted it until the fight was over.
-- `fighting` is the edge the combat watch heard (Window.lua's `combat.fighting` keeps
-- the same one for the same reason); the lockdown still answers for a fight that began
-- before the watch was built.
local fighting = false

local function inCombat()
    if fighting then return true end
    local f = _G.InCombatLockdown
    if type(f) ~= "function" then return false end
    local ok, locked = pcall(f)
    return (ok and locked) and true or false
end

-- The state line, as three answers: the lane's own sentence for what this auction
-- house is doing for the player RIGHT NOW (or what it last did), the tone of the glyph
-- in front of it, and the title it goes under. The sentence may be nil where the title
-- already says it all ("Scan complete") or where another row carries the detail (the
-- allowance countdown).
--
-- A LADDER rather than a lookup table, and the reason is mechanical rather than
-- stylistic: `test_locales` scans the shipped sources for a resolver call whose
-- literal key is immediately followed by its literal fallback, and a table of pairs
-- handed to one resolver is invisible to it — every key here would read as an orphan
-- a translator is asked to translate for a surface that never shows it.
-- `Core.lua`'s `LastVisitText` states the same rule over the same scanner.
--
-- An outcome this ladder does not know falls to the idle sentence rather than being
-- narrated by a guess, which is the posture every other verdict reader in this
-- program keeps. The tones follow the panel's register: a limit of the game or of the
-- house is muted (a fact, not a fault), a state the player can clear or wait out is a
-- warning, and danger is kept for a scan the game refused or abandoned.
local function scanVerdict()
    local shutKey, shutFallback, shutRung = scanLaneShut()
    if shutKey then
        local tone = shutRung == "unavailable" and "muted" or "warn"
        return label(shutKey, shutFallback), tone, SCAN_STATE[shutRung] or SCAN_STATE.off
    end
    local live = ask("ReplicateScanState")
    if type(live) == "table" then
        if live.read then
            -- The TOTAL carries the noun, through the shared phrase, so "10,185
            -- listings" is grouped and pluralised here exactly as it is in chat.
            local total = BBB.ListingPhrase and BBB:ListingPhrase(live.listingsSeen)
            if total then
                return BBB.FormatLabel("UI_DOCK_SCAN_READING", "Read %s of %s.",
                    tostring(live.rows), total), "info", SCAN_STATE.running
            end
            return label("UI_DOCK_SCAN_ASKED", "Waiting for the auction house to answer."),
                "info", SCAN_STATE.running
        end
        if live.waitingForThrottle then
            return label("UI_DOCK_SCAN_WAITING",
                "The auction house has not allowed a scan yet."), "warn", SCAN_STATE.waiting
        end
        return label("UI_DOCK_SCAN_ASKED", "Waiting for the auction house to answer."),
            "info", SCAN_STATE.running
    end
    -- AHEAD OF THE LAST VERDICT: that verdict belongs to another house the player
    -- visited, and the question at a neutral auctioneer is why nothing runs HERE.
    if neutralHouse() then return neutralText(), "muted", SCAN_STATE.neutral end
    local last = ask("ReplicateLastVisit")
    local reason = verdictIsThisVisits(last) and last.stopReason or nil
    if reason == "replicate-complete" then
        -- The title is the whole verdict; the saved line under it carries the count.
        return nil, "ok", SCAN_STATE.done
    elseif reason == "replicate-refused" then
        return label("UI_DOCK_SCAN_REFUSED",
            "The game refused the scan request. Try again after a reload."),
            "danger", SCAN_STATE.stopped
    elseif reason == "no-replicate-api" then
        return label("UI_DOCK_SCAN_NO_API",
            "This version of WoW does not provide the auction house scan call."),
            "muted", SCAN_STATE.unavailable
    elseif reason == "replicate-timeout" then
        -- THE SAME SENTENCE THE LANE PRINTS. `ReplicateScan.lua` prints this one to a
        -- player who asked for the scan; the section shows it to one who did not, and
        -- a second wording would be two accounts of one visit. It is also the only
        -- verdict here that carries an instruction, because it is the only one whose
        -- retry has to wait for the throttle allowance.
        return label("SCANMSG_ANSWER_TIMEOUT", "The auction house sent no listing within"
            .. " two minutes, so the scan was"
            .. " cancelled. Try again in a few minutes."), "danger", SCAN_STATE.stopped
    elseif reason == "throttle-dropped" then
        return label("UI_DOCK_SCAN_DROPPED",
            "The auction house dropped the request. Try again in a few minutes."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-unresolved" then
        return label("UI_DOCK_SCAN_PARTIAL", "The game could not read some listings."),
            "warn", SCAN_STATE.partial
    elseif reason == "replicate-row-cap" then
        -- A DIFFERENT PARTIAL from the one above, and the difference is whose limit
        -- stopped it: the client answered for every listing, and the addon's own
        -- export ceiling refused the rest (40,000 rows off Forever, 120,000 on it).
        -- Said plainly because the player can do nothing about it — there is no "try
        -- again" that fits a market larger than one scan holds — under the title that
        -- calls it incomplete, so a capped scan is never read as a whole one.
        return label("UI_DOCK_SCAN_CAPPED",
            "Stopped at this addon's listing limit. The auction house holds more than"
            .. " one scan can save."), "warn", SCAN_STATE.partial
    end
    -- Nothing to report and nothing to press: inside the allowance window the lane
    -- will not ask, so the prompt to press would contradict the greyed button. The
    -- countdown row under the title carries the minutes.
    if replicateWait() ~= nil then return nil, "warn", SCAN_STATE.waiting end
    return label("UI_DOCK_SCAN_IDLE", "Press Scan now to read every listing in this"
        .. " auction house."), "info", SCAN_STATE.ready
end

-- The last scan this house banked, which is a different question from the state
-- above: the state is about this visit, this is about the sweep the store holds. Both
-- figures come off ONE envelope (`GetLastScanAt` and `GetLastScanRows` are twins over
-- the same fail-closed key), so the line cannot pair one realm's clock with another's
-- count. NOT "saved": the store reaches disk at the next reload, and the save sentence
-- under this line (with Save now beside it) is the one place this section says when,
-- so calling the banked sweep "saved" here contradicted it one row down.
local function scanLastText()
    local at = ask("GetLastScanAt")
    local rows = ask("GetLastScanRows")
    if at == nil or rows == nil then
        return label("UI_DOCK_SCAN_LAST_NEVER",
            "No finished scan of this auction house yet.")
    end
    local age = ask("ScanAgeText", at)
    local phrase = BBB.ListingPhrase and BBB:ListingPhrase(rows)
    if type(age) ~= "string" or not phrase then
        return label("UI_DOCK_SCAN_LAST_NEVER",
            "No finished scan of this auction house yet.")
    end
    return BBB.FormatLabel("UI_DOCK_SCAN_LAST", "Last scan: %s, %s", age, phrase)
end

-- ── The section's layout: one heading, one state line, the facts, one foot ──
--
-- The other tabs of this dock open on a heading row where they carry one (a heading
-- at the head step, with a meta line on the right: Auctioning's "My auctions",
-- Cancel's count), a list or a pane, and a bar whose primary press is right-aligned at
-- the foot; this section had none of that: its cells were inset 8 units further than every
-- other tab's, its one press sat alone at the top-left over 220 units of nothing, and
-- one-line cells were floored to a 20-unit row so the gaps alternated 8 and 16. It now
-- keeps the same frame: the heading, then a STATE LINE (a glyph in the state's tone,
-- a title in the player's words, and the lane's own sentence under it), the progress
-- bar while the read is counted, the facts, and the foot.
--
-- Each row in stacking order, with the gap it is owed from the row above it (a theme
-- spacing token) and whether it hangs under the state title's indent. A row that is
-- hidden takes no room and no gap. The foot row is the Scan now press, right-aligned;
-- Save now, when there is a scan to save, stands to its left on the same row.
local SCAN_ROWS = {
    { key = "scanTitle", gap = nil },
    { key = "scanState", gap = "md" },
    { key = "scanPhase", gap = "xs", indent = true, font = "small" },
    { key = "scanBar", gap = "sm", indent = true },
    { key = "scanWait", gap = "sm", indent = true, font = "small" },
    { key = "scanLast", gap = "lg", font = "small" },
    { key = "scanReward", gap = "xs", font = "small" },
    -- The save sentence is a note about the facts above, not one of them: a step of
    -- its own, so a wrapped saved-scan line and it never read as one paragraph.
    { key = "scanHint", gap = "md", font = "small" },
    { key = "scanNow", gap = "lg", foot = true },
}

-- The section's width: the compact column the chrome leaves (the companion less its
-- body padding on both sides). Every cell takes all of it; the dock's own padding is
-- the only inset, so the left edge does not move when the player changes tab.
local function scanCellWidth()
    return UI.DOCK_COMPACT_CONTENT_WIDTH
end

-- The state badge's box, and how far the lines under the state title hang in: the
-- badge and one small gap, so the title and the sentence under it start on one x. The
-- legacy panel's verdict keeps the same box and the same indent in front of its line.
local SCAN_BADGE_BOX = 16

local function scanIndent()
    return SCAN_BADGE_BOX + themeSpace("sm", 4)
end

-- One line of a font step, the floor a measured cell with text never goes under: a
-- string the client has not folded yet answers 0 for its height, and the deferred
-- refit (`deferFirstRefit`) re-measures it a frame later.
local function lineFloor(token)
    local t = theme()
    if t and type(t.font) == "function" then
        local ok, descriptor = pcall(t.font, token or "body")
        if ok and type(descriptor) == "table" and type(descriptor.size) == "number" then
            return math.ceil(descriptor.size * 1.2)
        end
    end
    return 12
end

-- One row's height. A LABEL is measured, because three of them wrap and no constant
-- here knows how many lines the client folds a sentence into; a FRAME (the heading,
-- the state line, the bar, the press) is its own height.
local function scanRowHeight(cell, row)
    if row.font ~= nil and type(UI.TextHeight) == "function" then
        local ok, measured = pcall(UI.TextHeight, cell, lineFloor(row.font))
        if ok and type(measured) == "number" then return measured end
        return lineFloor(row.font)
    end
    if type(cell.ContentHeight) == "function" then
        local ok, height = pcall(cell.ContentHeight, cell)
        if ok and type(height) == "number" and height > 0 then return height end
    end
    local own = call(cell, "GetHeight")
    if type(own) == "number" and own > 0 then return own end
    return themeRow("regular", 20)
end

-- Stack the section's rows from their MEASURED heights, top to bottom, and answer how
-- tall the stack came out.
--
-- ONE WALK, TWO CALLERS, and that is the point: `contentHeight` (the dock sizing
-- itself) and the repaint (the rows moving) must agree about what is drawn and how
-- tall it is, and two copies of this arithmetic would be two answers. `place = false`
-- measures without touching an anchor, which is what a dock asks for before the
-- section has been laid out at all.
local function stackScan(container, place)
    if type(container) ~= "table" then return nil end
    local indent = scanIndent()
    local y, shown = 0, 0
    for i = 1, #SCAN_ROWS do
        local row = SCAN_ROWS[i]
        local cell = container[row.key]
        if cell ~= nil and call(cell, "IsShown") ~= false then
            if shown > 0 and row.gap ~= nil then y = y + themeSpace(row.gap, 8) end
            if place then
                call(cell, "ClearAllPoints")
                if row.foot then
                    call(cell, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", 0, -y)
                    local save = container.scanSave
                    if save ~= nil then
                        call(save, "ClearAllPoints")
                        call(save, "SetPoint", "TOPRIGHT", cell, "TOPLEFT",
                            -themeSpace("sm", 4), 0)
                    end
                else
                    call(cell, "SetPoint", "TOPLEFT", container, "TOPLEFT",
                        row.indent and indent or 0, -y)
                end
            end
            y = y + scanRowHeight(cell, row)
            shown = shown + 1
        end
    end
    if shown == 0 then return nil end
    return y
end

-- What a built section is actually drawing, published for the suite and for
-- `/bbb verify`: the dock's own size is a reading of this, and a claim about the
-- panel's height that could not be checked against its content would be prose.
function UI.DockSurfaceHeight(container)
    return stackScan(container, false)
end

-- Show one optional cell with its sentence, or hide it with NO text: every walk over
-- this tree — both price fences, the census, `/bbb verify` — reads a region whether
-- or not it is shown, so a hidden cell must not carry a sentence that is not true.
local function noText() return nil end

local function showCell(cell, resolver, shown)
    if cell == nil then return false end
    pcall(cell.SetResolver, cell, shown and resolver or noText)
    call(cell, shown and "Show" or "Hide")
    return shown and true or false
end

-- THE COUNTDOWN'S ONE REPAINT. The allowance window closes on the server's clock and
-- no event says so, so a section that only repainted on the lane's announcements would
-- keep "the next is available in 12 min" — and a greyed button — on screen long after
-- the window had refilled. One timer, armed by the paint that shows the countdown and
-- due when the minute it shows changes (or the window ends); its repaint arms the next
-- while the window stays shut and the section stays on screen. A dozen at most per
-- window, and none at all for a section nobody is looking at.
local WAIT_TICK_SLACK = 0.5
local waitTick = nil

local function armWaitTick(view, wait)
    if waitTick ~= nil then return false end
    if call(view.container, "IsVisible") ~= true then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    local delay = wait - (waitMinutes(wait) - 1) * 60 + WAIT_TICK_SLACK
    local now = tonumber(ask("ServerNow"))
    local token = { due = now and (now + delay) or nil }
    local armed = pcall(timer.After, delay, function()
        if waitTick ~= token then return end
        waitTick = nil
        -- A callback run before its time is a queue being drained rather than a clock
        -- keeping time; it repaints nothing, so a drain can never spin on this chain.
        local at = tonumber(ask("ServerNow"))
        if token.due ~= nil and at ~= nil and at < token.due then return end
        UI.ScanSurfaceRefresh()
    end)
    if armed then waitTick = token end
    return armed
end

-- Repaint one mounted scan view. Called by the build, by the show edge below, by the
-- scan lane's own state hook and by the countdown's one timer; nothing else polls.
local function paintScan(view)
    if type(view) ~= "table" then return false end
    -- EVERY cell, including the ones whose text never changes: `Refresh` is also how a
    -- translation installed after the build reaches a rendered string, which is the
    -- whole reason this toolkit resolves at call time rather than at construction.
    if view.title then pcall(view.title.Refresh, view.title) end
    if view.last then pcall(view.last.Refresh, view.last) end
    -- THE STATE LINE, read once: the sentence, the glyph's tone and the title come off
    -- one pass of the ladder, so the three cannot describe two different states.
    local detail, tone, title = scanVerdict()
    view.detail = detail
    local state = view.state
    if state ~= nil then
        if state.title then pcall(state.title.SetResolver, state.title, title) end
        if state.badge then pcall(state.badge.SetState, state.badge, tone) end
    end
    showCell(view.phase, view.phaseResolver, detail ~= nil)
    -- The gates, read ONCE for the whole paint, in the order the lane itself refuses:
    -- a shut lane, then a visit already in flight, then a neutral house, then the
    -- allowance window. Each later reading is only asked where every earlier one let a
    -- scan through, so the button and the lines cannot answer two different gates.
    local shutKey, shutFallback = scanLaneShut()
    local liveState = shutKey == nil and ask("ReplicateScanState") or nil
    local live = type(liveState) == "table"
    local neutral = shutKey == nil and not live and neutralHouse()
    local wait = nil
    if shutKey == nil and not live and not neutral then wait = replicateWait() end
    showCell(view.wait, SCAN_TEXT.wait, wait ~= nil)
    -- THE BAR, while the read is counted: the lane's own rows against the listings the
    -- house advertised. It draws no number (the sentence above it carries both), so the
    -- price fence's walk has nothing new to classify here.
    if view.bar ~= nil then
        local seen = live and liveState.read and tonumber(liveState.listingsSeen) or nil
        if seen ~= nil and seen > 0 then
            pcall(view.bar.SetProgress, view.bar, tonumber(liveState.rows) or 0, seen)
            call(view.bar, "Show")
        else
            call(view.bar, "Hide")
        end
    end
    -- What a scan earns, where one is earned: never with the kill switch off, which
    -- grants nothing, and never where no scan can run, where naming the reward would
    -- read as a taunt (the legacy panel's own rule for the same sentence). Off Forever
    -- the window it opens is FINITE and the sentence says so; on Forever, whose prices
    -- carry no expiry, it names no window at all.
    --
    -- IDLE ONLY, as the legacy panel's own reward line is: it is a promise about the
    -- next press, so it stands down while a scan runs and under a verdict this visit
    -- reached ("Scan complete" over "A finished scan prices ..." described a scan that
    -- had already happened).
    local earns = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and shutKey == nil and not neutral
        and not live and not settledThisVisit()
    showCell(view.reward, foreverClient() and SCAN_TEXT.rewardForever or SCAN_TEXT.reward,
        earns and true or false)
    -- THE SAVE SENTENCE AND ITS PRESS, only over a sweep this session reached and has
    -- not written out yet (`scanCaptured`): before the first scan, with the lane shut
    -- or at a neutral house there is nothing a reload would keep.
    local captured = shutKey == nil and not live and not neutral and scanCaptured()
    showCell(view.hint, SCAN_TEXT.hint, captured and true or false)
    if view.save ~= nil then
        if type(view.save.Refresh) == "function" then pcall(view.save.Refresh, view.save) end
        -- GREYED IN COMBAT, with the refusal's own words: `BBB:RequestSync` declines a
        -- reload in combat and says so in chat, behind the auction house window, so an
        -- enabled press there did nothing the player could see. The legacy panel's
        -- Sync now greys for the same state with the same sentence; the combat edges
        -- repaint the section (`watchCombat`).
        if type(view.save.SetReason) == "function" then
            if captured and inCombat() then
                pcall(view.save.SetReason, view.save, "AH_TAB_SYNC_TIP_COMBAT",
                    "Not while you're in combat. Try again after the fight.")
            else
                pcall(view.save.SetReason, view.save, nil)
            end
        end
        call(view.save, captured and "Show" or "Hide")
    end
    local button = view.button
    if type(button) == "table" and type(button.Refresh) == "function" then
        pcall(button.Refresh, button)
    end
    if type(button) == "table" and type(button.SetReason) == "function" then
        -- DISABLED WITH A REASON, never disabled in silence: the widget catalog's rule
        -- 9, and the reason is the sentence `/bbb scan` would print in the same state.
        if shutKey then
            pcall(button.SetReason, button, shutKey, shutFallback)
        elseif live then
            pcall(button.SetReason, button, "AH_TAB_SCAN_TIP_BUSY",
                "A scan is already running.")
        elseif neutral then
            pcall(button.SetReason, button, "SCANMSG_NEUTRAL_HOUSE", "This is a neutral auction house, a market of"
                .. " its own that this addon does not scan."
                .. " Use your faction's auction house.")
        elseif wait then
            pcall(button.SetReason, button, SCAN_PAIR.waitReason[1],
                SCAN_PAIR.waitReason[2])
        else
            pcall(button.SetReason, button, nil)
        end
    end
    if wait then armWaitTick(view, wait) end
    return true
end

-- Repaint, THEN re-stack. Every sentence in this section changes length as a scan
-- runs — "Read 4,210 of 21,095 listings." is longer than "Scan complete" — so a layout
-- anchored once at build draws the next row through the last one the moment the
-- sentence gets longer. The measurement is the same walk the dock sizes itself from,
-- which is why the two cannot disagree.
local function repaintScan(view)
    if not paintScan(view) then return false end
    stackScan(view.container, true)
    return true
end

-- Every mounted scan view. One per dock in practice, a list because the dock factory
-- promises nothing about how many docks declare the section.
local scanViews = {}

-- Repaint every mounted scan view. Published because the hook below is installed on
-- the addon table and has to reach this file-local.
function UI.ScanSurfaceRefresh()
    for _, view in ipairs(scanViews) do pcall(repaintScan, view) end
    -- AND THE DOCK WITH THEM. This section's sentences change length as a scan runs,
    -- and a dock sized to its content at the mount would clip the taller state.
    -- Re-measured rather than grown: the reading is the same walk either way.
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock ~= nil and type(dock.Refit) == "function" then pcall(dock.Refit, dock) end
    return #scanViews
end

-- The mounted views, for the harness.
function UI.ScanSurfaceViews() return scanViews end

-- THE LANE'S OWN ANNOUNCEMENT, CHAINED RATHER THAN CLAIMED. `Scanner.lua`'s
-- `notifyScanState` calls `BBB.OnScanStateChanged` after every settle, every store and
-- every progress turn — one hook, and `AuctionTab.lua` already defines it on the three
-- flavors that carry the panel. Forever carries no AuctionTab, so on the client this
-- section exists for the hook is free; but installing it by assignment at FILE SCOPE
-- would make correctness depend on which file the client loaded first, so it is
-- installed at mount time and calls whatever was there first.
--
-- Installed ONCE. A second mount re-uses the chain rather than wrapping it again,
-- which is what would turn one settle into two repaints and, over a session of
-- auction-house visits, into a chain as long as the visits.
local scanHookInstalled = false

-- THE COMBAT EDGES, for Save now's greyed state (`paintScan`). Combat begins and ends
-- with no scan event behind it, and this section does not tick, so a private frame
-- hears the two edges and repaints the views on screen, re-stacking their own children
-- only: the dock is not refit here, because nothing in the section changes size with
-- combat and a refit in combat would move a frame for no reason. One frame per session,
-- built with the first scan view, so a player who never opens an auction house pays
-- for none.
local combatWatch = nil

local function watchCombat()
    if combatWatch ~= nil then return true end
    local create = _G.CreateFrame
    if type(create) ~= "function" then return false end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.SetScript) ~= "function"
        or type(frame.RegisterEvent) ~= "function" then
        return false
    end
    -- The edge is recorded BEFORE the repaint reads it (`inCombat`): inside this
    -- handler the lockdown has not begun yet, so the event is the only witness.
    -- Only a section on screen is repainted: every way back onto it (the auction
    -- house's show edge, the dock's own Show, its tab's `shown`) repaints it, so a
    -- section nobody is looking at costs nothing per pull.
    frame:SetScript("OnEvent", function(_, event)
        fighting = event == "PLAYER_REGEN_DISABLED"
        for _, view in ipairs(scanViews) do
            if call(view.container, "IsVisible") == true then pcall(repaintScan, view) end
        end
    end)
    -- Each in its own pcall: a client that does not publish one edge keeps the other.
    pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_DISABLED")
    pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
    combatWatch = frame
    return true
end

local function installScanHook()
    if scanHookInstalled then return true end
    scanHookInstalled = true
    watchCombat()
    local previous = BBB.OnScanStateChanged
    BBB.OnScanStateChanged = function(...)
        if type(previous) == "function" then pcall(previous, ...) end
        UI.ScanSurfaceRefresh()
        return true
    end
    return true
end

-- The surface. `container` is the frame `paintSurface` built for the tab; `dock` is
-- passed for parity with the registered surfaces' `build(container, host)` and is not
-- read, because this section renders nothing about the window it is docked to.
local SCAN_SURFACE = {
    tabKey = "UI_DOCK_TAB_SCAN",
    tabFallback = "Scan",
    -- What this section is worth to a dock sizing itself to its content. MEASURED, not
    -- declared: three of the cells wrap, and the client folds a paragraph at the
    -- region's width using the shipped font's own advances — which is exactly the
    -- reading `UI.TextHeight` exists to take and no constant in this file knows.
    contentHeight = function(container) return stackScan(container, false) end,
    build = function(container)
        if type(UI.Label) ~= "function" or type(UI.Button) ~= "function" then
            return false
        end
        local width = scanCellWidth()
        local indent = scanIndent()
        local view = { container = container }
        -- The resolver the sentence row reads, off the one ladder pass `paintScan`
        -- took; one closure per view, built once.
        view.phaseResolver = function() return view.detail end

        -- NO OFFSETS HERE. Every cell is created at the section's top-left and the
        -- stack below re-anchors all of them from their measured heights — once at the
        -- end of this build and again after every repaint, because the sentences these
        -- cells carry change length as a scan runs.
        local anchorTop = { { "TOPLEFT", container, "TOPLEFT", 0, 0 } }

        -- THE HEADING ROW: the section's own name in the HEADING face (font.head, 14),
        -- left-aligned, the step the dock's other headings take (Auctioning's "My
        -- auctions", Cancel's count). The band's default is the title step (16), which
        -- made this the largest text in the 356-unit dock, a step above every heading
        -- of the tabs beside it, under a tab that already names the surface. The
        -- chrome's title bar names the product (`paintPanelTitle`), so this is the one
        -- place the scan is named, and on Forever it names the market a scan there
        -- feeds.
        if type(UI.SectionHeader) == "function" then
            view.title = UI.SectionHeader(container, {
                width = width, point = anchorTop, titleResolver = SCAN_TEXT.title,
                titleFont = "head",
            })
        else
            view.title = UI.Label(container, {
                font = "head", width = width, point = anchorTop,
            })
            if view.title then pcall(view.title.SetResolver, view.title, SCAN_TEXT.title) end
        end

        -- THE STATE LINE: a glyph in the state's tone (never the hue alone) in front of
        -- a title in the player's words. `paintScan` sets both from one ladder pass.
        local row = themeRow("regular", 20)
        view.state = UI.Frame(container, { width = width, height = row, point = anchorTop })
        if view.state then
            if type(UI.Badge) == "function" then
                view.state.badge = UI.Badge(view.state, {
                    width = SCAN_BADGE_BOX, height = SCAN_BADGE_BOX,
                    point = { "TOPLEFT", view.state, "TOPLEFT", 0, -2 },
                })
            end
            view.state.title = UI.Label(view.state, {
                font = "body", color = "text.hi", width = width - indent,
                point = { "TOPLEFT", view.state, "TOPLEFT", indent, -2 },
            })
            -- THE MARK SITS ON THE TITLE'S LINE. The badge centres its glyph in its own
            -- box, and that box was the whole 20-unit row while the title stands 2 units
            -- down from the row's top, so the mark hung 2 units below the words it marks.
            -- Centred on the title's own line instead, whatever height the line comes to.
            if view.state.badge and view.state.title then
                call(view.state.badge, "ClearAllPoints")
                call(view.state.badge, "SetPoint", "LEFT", view.state.title, "LEFT",
                    -indent, 0)
            end
        end

        -- THE LANE'S OWN SENTENCE under the title, hung on its indent. FIVE LINES: the
        -- longest sentence it carries is the unwritten-policy wait (`scanLaneShut`'s
        -- STATUS_POLICY_UNWRITTEN), four lines in English at this width and five in
        -- German, and a lower cap cuts the one instruction at its end.
        view.phase = UI.Label(container, {
            font = "small", color = "text.mid", width = width - indent, wrap = true,
            maxLines = 5, point = anchorTop,
        })

        -- The read counted, while the lane is reading: the theme's accent on a row
        -- track, as wide as the sentence above it. Built hidden.
        if type(UI.ProgressBar) == "function" then
            view.bar = UI.ProgressBar(container, {
                width = width - indent, height = 6, point = anchorTop,
            })
            -- A client StatusBar draws its fill from a TEXTURE, and a colour with
            -- nothing behind it paints nothing: the flat white, tinted the accent, as
            -- the kit's own working view does with the same bar.
            if view.bar and view.bar._statusBar then
                call(view.bar, "SetStatusBarTexture", "Interface\\Buttons\\WHITE8X8")
                local t = theme()
                if t and type(t.color) == "function" then
                    local ok, r, g, b, a = pcall(t.color, "accent")
                    if ok and r ~= nil then call(view.bar, "SetStatusBarColor", r, g, b, a) end
                end
            end
            if view.bar then call(view.bar, "Hide") end
        end

        -- The allowance countdown, under the state it qualifies. Built hidden and
        -- empty; `paintScan` shows it while the lane is inside its window.
        --
        -- THREE LINES for every small-print row below: the countdown, the saved scan,
        -- the reward and the save sentence run 64 to 123 glyphs once translated
        -- (#164), and at the dock's width a German or Spanish one folds to three. The
        -- stack re-anchors each row from its measured height, so a third line moves
        -- the rows under it.
        view.wait = UI.Label(container, {
            font = "small", color = "text.mid", width = width - indent, wrap = true,
            maxLines = 3, point = anchorTop,
        })
        if view.wait then call(view.wait, "Hide") end

        view.last = UI.Label(container, {
            font = "small", color = "text.mid", width = width, wrap = true,
            maxLines = 3, point = anchorTop,
        })
        if view.last then pcall(view.last.SetResolver, view.last, scanLastText) end

        -- What a scan earns. Built hidden and empty; `paintScan` shows it wherever a
        -- scan can run.
        view.reward = UI.Label(container, {
            font = "small", color = "text.mid", width = width, wrap = true,
            maxLines = 3, point = anchorTop,
        })
        if view.reward then call(view.reward, "Hide") end

        -- The flush rule, beside the press that saves now. Built hidden.
        view.hint = UI.Label(container, {
            font = "small", color = "text.low", width = width, wrap = true,
            maxLines = 3, point = anchorTop,
        })
        if view.hint then call(view.hint, "Hide") end

        -- THE SAME ENTRY `/bbb scan` USES, and that is the whole point of the button:
        -- `BBB:StartScan(true)` is where Core's slash arm dispatches, where the legacy
        -- panel's own "Scan now" goes, and where `Scanner.lua` routes a Forever client
        -- on to the replicate lane. A button that called `C_AuctionHouse.ReplicateItems`
        -- itself would be a second scan lane with none of the consent, throttle or
        -- record handling the first one carries.
        --
        -- THE THEME'S PRIMARY PRESS, at the foot and on the right, where every other tab
        -- of this dock keeps its primary: one style of press and one place for it in
        -- one frame. It greys with a reason (`SetReason`), the catalog's rule 9.
        view.button = UI.Button(container, {
            kind = "primary", fit = true, minWidth = 120,
            key = SCAN_PAIR.now[1], fallback = SCAN_PAIR.now[2],
            tooltipKey = SCAN_PAIR.tip[1], tooltipFallback = SCAN_PAIR.tip[2],
            point = anchorTop,
            onClick = function()
                if type(BBB.StartScan) == "function" then
                    pcall(BBB.StartScan, BBB, true)
                end
                UI.ScanSurfaceRefresh()
            end,
        })

        -- SAVE NOW, the legacy panel's Sync now under the word this section's sentence
        -- uses: `BBB:RequestSync` reloads the interface, straight from the player's own
        -- click (ReloadUI is restricted, so it is never deferred), and refuses in combat
        -- with its own sentence. Built hidden; shown with the save sentence.
        --
        -- THE CLICK RE-CHECKS THE FIGHT, as the window's own Reload press does: a press
        -- that reached here in combat (a client that published only one of the two
        -- edges, say) greys under its reason instead of asking for a reload whose
        -- refusal lands in chat, behind the auction house window.
        view.save = UI.Button(container, {
            kind = "secondary", fit = true,
            key = SCAN_PAIR.save[1], fallback = SCAN_PAIR.save[2],
            tooltipKey = SCAN_PAIR.saveTip[1], tooltipFallback = SCAN_PAIR.saveTip[2],
            point = anchorTop,
            onClick = function()
                if inCombat() then
                    pcall(repaintScan, view)
                    return
                end
                -- The live-slot lane first (LiveSlots.lua): a sync press is one of its
                -- triggers, and the reload below never returns.
                if type(BBB.ConsumeLiveSlot) == "function" then
                    pcall(BBB.ConsumeLiveSlot, BBB, "sync")
                end
                if type(BBB.RequestSync) == "function" then pcall(BBB.RequestSync, BBB) end
            end,
        })
        if view.save then call(view.save, "Hide") end

        -- THE HANDLES GO ON THE CONTAINER as well as in the view table, and that is
        -- load-bearing rather than tidy: every price fence in this program is a
        -- DERIVED frame walk that follows a frame's non-underscore handles, and a
        -- BUTTON's caption is its own text rather than a region the container
        -- created — so a button reachable only through this file's own table would
        -- be rendered text no fence can see. The labels are named for the same
        -- reason a failure should read `scan.container.phase` and not `region 2`.
        container.scanTitle = view.title
        container.scanState = view.state
        container.scanPhase = view.phase
        container.scanBar = view.bar
        container.scanWait = view.wait
        container.scanLast = view.last
        container.scanReward = view.reward
        container.scanHint = view.hint
        container.scanNow = view.button
        container.scanSave = view.save

        scanViews[#scanViews + 1] = view
        installScanHook()
        repaintScan(view)
        return true
    end,
    -- NO `activate`. The three registered surfaces carry one and the shell calls it,
    -- but `paintSurface` in this file does not — and teaching it to would fire
    -- `CancelScan`'s activate, which spends the visit's owned-auction query, on every
    -- flavor. The show edge below is where this section is brought current instead.
    --
    -- AND ITS OWN TAB'S SHOW EDGE (`shown`, which `paintSurface` calls for the dock's
    -- own sections alone). A tab change shows a built section without painting it, and
    -- the countdown ticks only while the section is on screen (`armWaitTick`), so a
    -- player back from the Shopping tab read the minute the section last showed, over a
    -- Scan now still greyed after the window had refilled.
    shown = function(container)
        for _, view in ipairs(scanViews) do
            if view.container == container then return repaintScan(view) end
        end
        return false
    end,
}

-- The dock's own surfaces, by section id. One entry today.
local BUILTIN = { scan = SCAN_SURFACE }

-- ── The factory ─────────────────────────────────────────────────────────────
--
-- UI.Dock(id, spec) -> dock
--
--   spec.host           function -> frame|nil     the Blizzard window we live beside
--   spec.showEvent      string                    fanned out, never a bare register
--   spec.showMethod     string                    the BBB method the fan-out calls
--   spec.hideEvent      string|nil                optional; see the hide edge below
--   spec.hideMethod     string|nil
--   spec.hideClaimedBy  string|nil                a BBB method whose presence proves
--                                                 another file already holds it
--   spec.embed          function(host) -> frame|nil   a reserved region, or nil
--   spec.priority       number
--   spec.sections       list                      the surface ids this dock carries
--   spec.sectionsAt     function -> list|nil      optional; re-asked at the build that
--                                                 turns sections into tabs, for a list
--                                                 that depends on an answer the client
--                                                 may not have given at OnEnable
--   spec.statusTab      boolean                   a first tab for the host's own view
--   spec.ownSurfaces    boolean                   keep a private surface registry
--
-- The dock builds NOTHING until it is mounted: a player who never opens an auction
-- house pays for one listener and no frames.
local docks = {}

local Dock = {}
Dock.__index = Dock

local function surfaceEntry(dock, id)
    -- `UI.RegisterDockSurface` is the auction house's ONE door and it is gated on the
    -- three auction-house section ids by design (Window.lua's `AH_SECTION`), so a
    -- dock over a mailbox or a merchant keeps its own list rather than having its
    -- surfaces spelled as auction-house sections to become dockable.
    if dock.spec.ownSurfaces then return dock.surfaces[id] end
    -- The dock's OWN surfaces first. See the scan section above for why the Forever
    -- scan tab is declared in this file rather than registered through the window's
    -- door: it has no sidebar row for that door to keep it in step with.
    local builtin = BUILTIN[id]
    if builtin ~= nil then return builtin end
    if type(UI.DockSurface) ~= "function" then return nil end
    local ok, entry = pcall(UI.DockSurface, id)
    if not ok or type(entry) ~= "table" then return nil end
    return entry
end

local function captionPair(dock, id)
    local entry = surfaceEntry(dock, id)
    if entry ~= nil and type(entry.tabKey) == "string"
        and type(entry.tabFallback) == "string" then
        return entry.tabKey, entry.tabFallback
    end
    local pair = CAPTION[id]
    if pair == nil then return nil, nil end
    return pair[1], pair[2]
end

-- ── The layout mode (design section 2.8) ────────────────────────────────────
--
-- A surface entry may publish `layout(container, mode)` with `mode` "compact" or
-- "wide", and its `contentWidth(container, mode)` / `contentHeight(container, mode)`
-- answer for that mode. The COMPANION is always compact: its whole width budget is the
-- 380-px column, and even the host-wide band a below/above placement gives it is sized
-- for a compact stack's height. The EMBEDDED mount is the legacy panel's 736-px well,
-- which is wide. The mode is the MOUNT's, never the flavor's, so one surface lays itself
-- out two ways on one client when the player moves the dock between the two mounts.
local function mountMode(dock)
    if dock.mode == "embedded" then return "wide" end
    return "compact"
end

-- Lay one built section out for the mount it is in. Called after the build, on every
-- refit and whenever a tab is shown under a mount whose mode changed; a surface from
-- the older contract (no `layout`) keeps its one fixed layout, and its mode is still
-- recorded so the suite can say which mount it was handed.
local function applyLayout(dock, id)
    local frame = id ~= nil and dock.frames and dock.frames[id] or nil
    if frame == nil or frame.container == nil then return nil end
    local entry = surfaceEntry(dock, id)
    if entry == nil or frame._built ~= entry then return nil end
    local mode = mountMode(dock)
    dock.modes[id] = mode
    if type(entry.layout) == "function" then
        -- A layout that raises costs its own arrangement, never the dock: the surface
        -- built, and a half-laid-out surface is still the surface the player asked for.
        pcall(entry.layout, frame.container, mode)
    end
    return mode
end

-- One surface frame: the registered entry's own container where there is one, and an
-- empty state naming the list where there is not.
local function paintSurface(dock, id)
    local frame = dock.frames and dock.frames[id]
    if frame == nil then return false end
    local entry = surfaceEntry(dock, id)
    if entry ~= nil and frame._built ~= entry then
        if frame.container then call(frame.container, "Hide") end
        local container = UI.Frame(frame, {
            point = {
                { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 },
            },
        })
        if container ~= nil then
            -- Marked built BEFORE the call, exactly as the window's own section
            -- builder does it: a consumer that raises must not be rebuilt on every
            -- refresh for the rest of the session.
            frame.container, frame._built = container, entry
            if pcall(entry.build, container, dock) then
                if frame.state then call(frame.state, "Hide") end
                call(container, "Show")
                applyLayout(dock, id)
                return true
            end
            -- A surface that threw costs ITS OWN tab and nothing else. The state view
            -- says so rather than leaving a blank frame the player reads as a list
            -- with nothing in it.
            call(container, "Hide")
            if frame.state then
                pcall(frame.state.Set, frame.state, "error", stateModel(id, "error"))
                call(frame.state, "Show")
            end
            return false
        end
    end
    if entry ~= nil and frame._built == entry and frame.container then
        if frame.state then call(frame.state, "Hide") end
        call(frame.container, "Show")
        -- Built under the other mount: lay it out for this one before it is seen.
        if dock.modes[id] ~= mountMode(dock) then applyLayout(dock, id) end
        -- The dock's OWN sections are brought current as their tab comes up (the scan
        -- section's `shown`); a registered surface keeps the contract it was given.
        if BUILTIN[id] == entry and type(entry.shown) == "function" then
            pcall(entry.shown, frame.container)
        end
        return true
    end
    if frame.container then call(frame.container, "Hide") end
    if frame.state then call(frame.state, "Show") end
    return false
end

-- The height the nav row really occupies, and it is a READING of the bar rather than
-- the theme's own number: a tab is as tall as the bar made it, and a budget fixed at a
-- number the bar did not use either overhangs the section frames or leaves the panel
-- shorter than the content it was measured for. The theme row is the floor, for a bar
-- not built yet.
local function tabHeight(bar)
    local row = themeRow("header", 22)
    if type(bar) ~= "table" or type(bar.order) ~= "table" then return row end
    local tallest = row
    for i = 1, #bar.order do
        local button = bar.tabs[bar.order[i]]
        local height = button ~= nil and call(button, "GetHeight") or nil
        if type(height) == "number" and height > tallest then tallest = height end
    end
    return tallest
end

-- The padding a caption gets inside a press this file sizes by hand (the degraded
-- close button below): Blizzard's own `TAB_SIDES_PADDING`
-- (`Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.lua:473`). The nav row's tabs
-- no longer use it: they are the theme's own fitted tabs (`UI.TabBar`'s `fit`, the
-- caption's ink plus `md` each side).
UI.DOCK_NAV_TEXT_PADDING = 20
local NAV_TEXT_PADDING = UI.DOCK_NAV_TEXT_PADDING

-- Size every tab to ITS OWN CAPTION, and answer what the row came to: the bar's own
-- fitted layout, which closes up round a hidden tab.
--
-- THE FIXED 96 WAS A DEFECT. Four tabs at 96 with the theme's gap between them is 396,
-- and the dock is 380 wide with a body padding inside that — so the last tab ran off
-- the panel, which is what the owner's screenshot shows the nav row doing.
local function fitTabs(bar)
    if type(bar) ~= "table" or type(bar.Layout) ~= "function" then return 0 end
    local ok, width = pcall(bar.Layout, bar)
    if not ok or type(width) ~= "number" then return 0 end
    return width
end

-- The MINIMUM width the nav row has to live in: the compact dock, less the chrome's
-- body padding on both sides. A workflow surface may widen the frame, never narrow
-- it. Published so the suite can state the fit as a comparison rather than as two
-- literals that could drift apart.
function UI.DockNavWidth()
    return UI.DOCK_COMPANION_WIDTH - (UI.DOCK_BODY_PAD * 2)
end

-- What the nav row the bar LAID OUT comes to: its shown tabs' own widths and the
-- bar's gap between them. A READING, with no layout of its own, because every refit
-- asks and the bar re-fits itself when a translation or a text scale moves its words
-- (`UI.TabBar`'s Refresh). The gap is the kit's (the theme's `sm` step).
--
-- THE COMPANION IS NEVER NARROWER THAN THIS (`measureWidth`). Four fitted words are
-- 323 of the 356 the compact dock leaves in the widest shipped translation, and a
-- client font or a text scale a tenth wider than the one that was measured puts the
-- last tab past the rule it stands on and, at a 1024-wide UI, past the screen. The
-- words cannot be squeezed back in (at that width their ink alone fills the row), so
-- the window takes the width its own tabs need, as it does for a surface's.
local function navRowWidth(bar)
    if type(bar) ~= "table" or type(bar.order) ~= "table" or type(bar.tabs) ~= "table" then
        return 0
    end
    local gap = themeSpace("sm", 4)
    local total, shown = 0, 0
    for i = 1, #bar.order do
        local button = bar.tabs[bar.order[i]]
        -- In the row unless it ANSWERS that it is hidden, the bar's own rule for which
        -- tabs take room: a tab that cannot say is one the bar laid out.
        local hidden = false
        if type(button) == "table" and type(button.IsShown) == "function" then
            local ok, visible = pcall(button.IsShown, button)
            hidden = ok and visible == false
        end
        if type(button) == "table" and not hidden then
            local width = call(button, "GetWidth")
            -- `x ~= x` is NaN, which every comparison below would wave through.
            if type(width) == "number" and width == width and width > 0 then
                if shown > 0 then total = total + gap end
                total = total + width
                shown = shown + 1
            end
        end
    end
    return total
end

-- Published for the suite and the captures: the row's width as the dock budgets it.
function UI.DockNavRowWidth(bar)
    return navRowWidth(bar)
end

-- Show the tabs this mount carries and hide the rest, so a hidden one leaves no hole.
-- The bar is built ONCE with every tab it can ever carry (rule 3) and the mount decides
-- which of them apply; the bar's own `SetTabShown` closes the row up round a hidden tab
-- and lays its survivors out again. Answers how many are shown.
local function relayoutTabs(bar, hidden)
    if type(bar) ~= "table" or type(bar.order) ~= "table" then return 0 end
    local shown = 0
    for i = 1, #bar.order do
        local id = bar.order[i]
        local visible = not (hidden and hidden[id])
        if type(bar.SetTabShown) == "function" then
            pcall(bar.SetTabShown, bar, id, visible)
        else
            call(bar.tabs[id], visible and "Show" or "Hide")
        end
        if visible then shown = shown + 1 end
    end
    fitTabs(bar)
    return shown
end

-- Forward-declared: the chrome belongs to the companion mount and is built far below,
-- but `selectTab` is where a tab change happens and the title is repainted with it
-- (a translation installed after the build reaches it there) — so the repaint has to
-- be reachable from up here.
local paintPanelTitle

local function selectTab(dock, id)
    if dock.content == nil or dock.frames == nil then return false end
    dock.selected = id
    for _, sectionId in ipairs(dock.spec.sections) do
        local frame = dock.frames[sectionId]
        if frame ~= nil then
            if sectionId == id then
                call(frame, "Show")
                paintSurface(dock, sectionId)
            else
                call(frame, "Hide")
            end
        end
    end
    -- The status tab is the SHIPPED PANEL'S content, which this file does not own and
    -- does not draw: selecting it takes our surface stack down and leaves the panel
    -- exactly as it was. ES-UI-10 moves that content under this tab and shifts it
    -- below the bar; until then the bar is the only thing of ours in the well while
    -- Status is up, which is the sequencing spec 01 section 9.6 chose.
    if dock.statusFrame ~= nil then
        if id == "status" then call(dock.statusFrame, "Show")
        else call(dock.statusFrame, "Hide") end
    end
    -- The embedded well's ground is up under EVERY tab, Status included: the tab row
    -- and the pane stand on one ground (see `buildContent`). The companion's chrome is
    -- its own ground, so there it stays down.
    if dock.ground ~= nil then
        if dock.mode == "embedded" then call(dock.ground, "Show")
        else call(dock.ground, "Hide") end
    end
    if type(paintPanelTitle) == "function" then paintPanelTitle(dock) end
    -- Lazy-built tabs publish their sizing contract through the surface entry.
    -- Refit after painting so the selected surface's container is available.
    if type(dock.Refit) == "function" then dock:Refit() end
    return true
end

-- Re-ask a dock's section list, ONCE, at the build that turns it into tabs.
--
-- WHY A DOCK MAY NOT KNOW ITS OWN SECTIONS AT OnEnable. `UI.AHDock()` picks the
-- Forever list by asking `BBB:GetGameVersion()`, and that answer is not guaranteed at
-- the moment Core builds the spec: `Constants.lua` reads the interface number with a
-- pcall'd `GetBuildInfo` at FILE scope, keeps `BBB.INTERFACE` nil when the client does
-- not answer, and `GetGameVersion()` then falls to `classic-era` until a later ask
-- succeeds. Core's own repair for that window (`BBB:OnIdentitySettled`) re-runs the
-- realm registry, the faction watch and the collectors — it does not rebuild a dock,
-- and it could not: `UI.Dock` memoises by id and hands back the dock it already has.
-- So a spec built during the silence used to freeze the wrong tab set for the session.
--
-- AT THE BUILD rather than at the mount edge, because the build is where the list
-- STOPS being a question: `buildContent` memoises on `dock.content`, every other
-- reader of `spec.sections` runs at or after it (`selectTab`, `handOff`, `mount`'s own
-- `sections[1]`), and a list re-read after the tab bar exists would describe tabs
-- nobody built. One answer per session, taken as late as it can still be used.
--
-- It repairs the DOCK's half of that window and says so: on a silent load the same
-- absent reading also latches `BBB.IS_RETAIL` true, which stands `Scanner.lua` down at
-- LOAD time, and no runtime repair reaches a file that already returned.
local function resolveSections(dock)
    local resolver = dock.spec.sectionsAt
    if type(resolver) ~= "function" then return false end
    local ok, list = pcall(resolver)
    -- An empty or unreadable answer leaves the construction-time list alone: a dock
    -- with no sections is a dock with no tabs, which is strictly worse than the list
    -- that was good enough to build the spec with.
    if not ok or type(list) ~= "table" or #list == 0 then return false end
    dock.spec.sections = list
    return true
end

-- Lay the tab row and the frames under it out for the mount the dock is in, and answer
-- how far below the content's top the panes start.
--
-- COMPANION: the chrome already pads the content, so the row starts at the content's
-- own top-left and the panes `UI.DOCK_NAV_GAP` under its rule.
--
-- EMBEDDED: the legacy well is one ground (`dock.ground`, the whole content) with the
-- tab row `md` from its top and every pane `UI.DOCK_WELL_INSET` in from its other three
-- edges and from the row's rule — so nothing of ours touches the line it sits inside.
-- The status slot is the one exception, and it is deliberate: the shipped panel's
-- status view keeps that same inset INSIDE its own frame (it also stands alone in the
-- well when the dock is a separate window), so its slot is the pane's rect grown by
-- the inset and its cells land on the panes' own lines.
local function placeWell(dock)
    local content = dock.content
    if content == nil or dock.frames == nil then return nil end
    local embedded = dock.mode == "embedded"
    local inset = embedded and UI.DOCK_WELL_INSET or 0
    local top = embedded and themeSpace("md", 8) or 0
    local bar = content.tabBar
    local row = tabHeight(bar)
    if bar ~= nil then
        call(bar, "ClearAllPoints")
        call(bar, "SetPoint", "TOPLEFT", content, "TOPLEFT", inset, -top)
        call(bar, "SetPoint", "TOPRIGHT", content, "TOPRIGHT", -inset, -top)
        call(bar, "SetHeight", row)
    end
    local below = top + row + (embedded and UI.DOCK_WELL_INSET or UI.DOCK_NAV_GAP)
    for _, frame in pairs(dock.frames) do
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", content, "TOPLEFT", inset, -below)
        call(frame, "SetPoint", "BOTTOMRIGHT", content, "BOTTOMRIGHT", -inset, inset)
    end
    if dock.statusFrame ~= nil then
        call(dock.statusFrame, "ClearAllPoints")
        call(dock.statusFrame, "SetPoint", "TOPLEFT", content, "TOPLEFT", 0,
            -(below - inset))
        call(dock.statusFrame, "SetPoint", "BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
    end
    return below
end

local function buildContent(dock)
    if dock.content ~= nil then return dock.content end
    resolveSections(dock)
    if type(UI.Frame) ~= "function" or type(UI.TabBar) ~= "function" then return nil end
    -- Parented to UIParent at first and re-parented by the mount. A frame has to be
    -- born somewhere, and UIParent is the parent the companion mount keeps — so the
    -- embedded mount is the one that moves it, which is the rarer of the two across
    -- the five clients.
    local content = UI.Frame(_G.UIParent, {})
    if content == nil then return nil end
    call(content, "Hide")
    dock.content = content
    dock.frames = {}

    -- THE EMBEDDED WELL'S GROUND, under the tab row and every pane alike. Inside the
    -- legacy panel the dock used to draw its tabs straight on the auction house's
    -- parchment and only its panes on a ground — the "no surface" look the owner
    -- rejected in the panel itself (2026-09-04), and two visual languages in one well.
    -- One ground over the whole content, shown on the EMBEDDED mount only: the
    -- companion's chrome is its own ground. Created FIRST so the bar and the section
    -- frames, a level up by creation order, draw over it.
    if type(UI.Panel) == "function" then
        dock.ground = UI.Panel(content, {
            bg = "bg.panel", border = "line.hard",
            point = {
                { "TOPLEFT", content, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0 },
            },
        })
        if dock.ground ~= nil then
            call(dock.ground, "Hide")
            content.ground = dock.ground
        end
    end

    -- The surface frames FIRST, so the tab bar's own initial selection has something
    -- to select. `UI.TabBar` selects its first tab as it is built and calls back into
    -- `onSelect`, which is a live handler the moment the bar exists. Placed by
    -- `placeWell` once the bar exists and the mount is known.
    -- A provisional anchor (the companion's) until then, so a surface the bar's first
    -- selection builds is never laid out into a frame with no size.
    local provisional = {
        { "TOPLEFT", content, "TOPLEFT", 0, -(tabHeight() + UI.DOCK_NAV_GAP) },
        { "BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0 },
    }
    for _, id in ipairs(dock.spec.sections) do
        local frame = UI.Frame(content, { point = provisional })
        if frame ~= nil then
            call(frame, "Hide")
            -- A section with nothing to show yet states it in the MIDDLE of its pane,
            -- the place every list and whole section of the kit puts one.
            frame.state = UI.StateView(frame, {
                point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                          { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 } },
                placement = "center",
                variant = "empty", model = stateModel(id, "empty"),
            })
            dock.frames[id] = frame
            -- Kept on the CONTENT frame under the section's own name as well, and
            -- that is load-bearing rather than tidy: every price fence in this
            -- program is a DERIVED frame walk that follows non-underscore handles, so
            -- a surface reachable only through an inner table would be a surface the
            -- fence cannot see.
            content[id] = frame
        end
    end
    -- A placeholder for the host's own view, so the walk has a handle for that tab
    -- and the shipped panel has a frame to move its status view into. It draws nothing.
    if dock.spec.statusTab then
        dock.statusFrame = UI.Frame(content, { point = provisional })
        if dock.statusFrame then
            call(dock.statusFrame, "Hide")
            content.status = dock.statusFrame
        end
    end

    local tabs = {}
    if dock.spec.statusTab then
        local key, fallback = captionPair(dock, "status")
        tabs[#tabs + 1] = { id = "status", key = key, fallback = fallback }
    end
    for _, id in ipairs(dock.spec.sections) do
        local key, fallback = captionPair(dock, id)
        tabs[#tabs + 1] = { id = id, key = key, fallback = fallback }
    end
    -- THE THEME'S OWN TABS, fitted to their words, on the rule they stand on — the tab
    -- strip the BootyBayBroker window and every surface inside this dock already speak.
    -- Blizzard's art stays where it meets Blizzard's frame (the companion's own
    -- nine-slice, title bar and close X, and the toggle in Blizzard's tab row); inside,
    -- a red-and-gold tab strip over flat panes was two visual languages in one frame.
    content.tabBar = UI.TabBar(content, {
        tabs = tabs, fit = true,
        onSelect = function(id) selectTab(dock, id) end,
    })
    -- Each tab button gets a DIRECT handle on the content frame as well as its place
    -- in the bar's own index. The bar keeps its buttons in a plain table, which a
    -- derived frame walk cannot descend into — so without these the captions would be
    -- rendered text no price fence could see, including the shipped panel's own walk
    -- once the dock is embedded inside it.
    if content.tabBar ~= nil and type(content.tabBar.order) == "table" then
        for i = 1, #content.tabBar.order do
            local id = content.tabBar.order[i]
            content["tab_" .. id] = content.tabBar.tabs[id]
        end
    end
    placeWell(dock)
    return content
end

-- ── Geometry: where the companion mount goes ────────────────────────────────
--
-- THE LADDER (design section 2.8, A8-12): right -> left -> below -> above -> overlap.
-- The legacy `AuctionFrame` is 832 px wide against this program's smallest supported
-- UIParent of 1024, and the modern `AuctionHouseFrame` is 800 placed at x 20, so a
-- 380-px column fits beside the modern house on a 16:9 screen at UI scale 1 (20 + 800
-- + 4 + 380 = 1204 < 1365) and beside neither house on a 4:3 one. Where no column
-- fits, a band above or below the host is the next best: it hides nothing of the
-- house. Only where none of the four fits does the dock overlap the house — inside
-- UIParent's right edge, toplevel and raised, so it draws over the host's right column
-- rather than under it.
--
-- Every reading is feature-detected and taken AT THE CURRENT EFFECTIVE SCALE, in
-- UIParent's units. `GetRight` is the direct answer and `GetLeft() + GetWidth()` the
-- derived one (and `GetTop`/`GetBottom` likewise); a frame that answers neither is not
-- measurable, and an unmeasurable host keeps the DEFAULT side rather than a guess —
-- the same rule this addon applies to every other reading it cannot take.
local function scaleRatio(host)
    local hostScale = call(host, "GetEffectiveScale")
    local rootScale = call(_G.UIParent, "GetEffectiveScale")
    if type(hostScale) ~= "number" or type(rootScale) ~= "number" then return nil end
    -- `x ~= x` is NaN: a client that answers one must not be divided by it, and the
    -- arithmetic below would carry it through into every anchor.
    if rootScale == 0 or hostScale ~= hostScale or rootScale ~= rootScale then
        return nil
    end
    return hostScale / rootScale
end

-- One axis of a frame's box from whichever two of (low edge, high edge, extent) the
-- client answers; nil, nil where it answers fewer.
local function axisEdges(low, high, extent)
    if type(high) ~= "number" and type(low) == "number" and type(extent) == "number" then
        high = low + extent
    end
    if type(low) ~= "number" and type(high) == "number" and type(extent) == "number" then
        low = high - extent
    end
    if type(low) ~= "number" or type(high) ~= "number" then return nil, nil end
    return low, high
end

-- A frame's box in UIParent's units: left, right, bottom, top. The horizontal pair is
-- the whole of "measurable" (nil, and the dock takes its default side); the vertical
-- pair may be nil on its own, which costs the two band rungs and nothing else.
local function hostEdges(host)
    local left, right = axisEdges(call(host, "GetLeft"), call(host, "GetRight"),
        call(host, "GetWidth"))
    if left == nil then return nil end
    local bottom, top = axisEdges(call(host, "GetBottom"), call(host, "GetTop"),
        call(host, "GetHeight"))
    local ratio = scaleRatio(host) or 1
    return left * ratio, right * ratio, bottom and bottom * ratio, top and top * ratio
end

local function screenSize()
    local width, height = call(_G.UIParent, "GetWidth"), call(_G.UIParent, "GetHeight")
    return type(width) == "number" and width or nil,
        type(height) == "number" and height or nil
end

-- The room the band BELOW and the band ABOVE the host offer: the span between the
-- host's edge and the screen's, less the gap at each end. nil for a band that cannot
-- be measured.
local function bandRooms(bottom, top, screenHeight)
    local gap = UI.DOCK_COMPANION_GAP
    local below = type(bottom) == "number" and (bottom - 2 * gap) or nil
    local above = nil
    if type(top) == "number" and type(screenHeight) == "number" then
        above = screenHeight - top - 2 * gap
    end
    return below, above
end

-- "right" | "left" | "below" | "above" | "clamp", and nil where the host cannot be
-- measured. `width` is the dock's own (the companion's 380 unless a surface declared
-- more); `minHeight` is what a band has to hold, never less than
-- UI.DOCK_COMPACT_MIN_HEIGHT. A band takes the HOST's width, so a dock wider than its
-- host is never offered one.
function UI.DockSide(host, width, minHeight)
    local left, right, bottom, top = hostEdges(host)
    if left == nil then return nil end
    local screenWidth, screenHeight = screenSize()
    if screenWidth == nil then return nil end
    local wanted = type(width) == "number" and width or UI.DOCK_COMPANION_WIDTH
    local span = wanted + UI.DOCK_COMPANION_GAP
    if right + span <= screenWidth then return "right" end
    if left - span >= 0 then return "left" end
    if wanted <= right - left then
        local need = math.max(UI.DOCK_COMPACT_MIN_HEIGHT, tonumber(minHeight) or 0)
        local below, above = bandRooms(bottom, top, screenHeight)
        if below ~= nil and below >= need then return "below" end
        if above ~= nil and above >= need then return "above" end
    end
    return "clamp"
end

-- ── The companion mount's chrome ────────────────────────────────────────────
--
-- The owner's second defect, in game on the Forever beta (2026-09-18): the dock "is
-- fucked" — a nav row, a title, a faint button and three status lines floating on the
-- game world beside a gilded Blizzard window, with no frame, no border, no background
-- and no title bar. `buildContent` made the companion frame as `UI.Frame(UIParent, {})`
-- and `anchorCompanion` stretched it to the host's full height, so what the player
-- saw was a transparent 380-wide column of loose text as tall as the auction house.
--
-- THE CHROME IS A SEPARATE FRAME, and that is the whole reason the embedded mount is
-- untouched by this. Rule 3 says the tab bar and the surface frames are built ONCE
-- into a content tree that is then re-parented, and the difference between the two
-- mounts is a parent and an anchor. A panel template applied to the CONTENT frame
-- would follow it into the legacy panel's reserved region and draw a second window
-- inside the shipped one. So the chrome is built at the first COMPANION mount, the
-- content tree moves inside it, and the embedded mount never asks for one.
--
-- THE LADDER, in the order a client is asked. Every rung is feature-detected at call
-- time and none is chosen from the flavor (rule 1); `UI.Button`/`UI.Frame`'s
-- `templates` option walks it and `UI.NativeTemplate` says which rung answered.
--
--   DefaultPanelTemplate        the closest thing Blizzard ships to "the auction
--                               house's frame without the portrait": the same
--                               nine-slice, the same rock ground, the same title bar.
--                               `needs = SetTitle` because the title is the whole
--                               point and DefaultPanelMixin is where it comes from.
--   PortraitFrameFlatTemplate   the same family with a flat ground, and it brings its
--                               own CloseButton.
--   BasicFrameTemplateWithInset the older frame: no TitledPanelMixin, so the title is
--                               a bare `TitleText` region — hence `keys` rather than
--                               `needs`.
--   BackdropTemplate            NOT art. It is how a client that moved SetBackdrop off
--                               the frame lets `Theme.border` draw at all, so it is the
--                               `fallbackTemplate` rung: nothing was drawn, the theme
--                               still draws, and the dock keeps the flat panel it would
--                               have had.
local PANEL_TEMPLATES = {
    { name = "DefaultPanelTemplate", needs = { "SetTitle" } },
    { name = "PortraitFrameFlatTemplate", needs = { "SetTitle" } },
    { name = "BasicFrameTemplateWithInset", keys = { "TitleText" } },
}

-- The frame our content sits inside: the template's own inset where it published one
-- (only `ButtonFrameTemplate`'s family does), and the panel itself where it did not.
-- Both are frames we created, so anchoring into either writes nothing of Blizzard's.
local function panelBody(panel)
    return frameOrNil(field(panel, "Inset")) or panel
end

-- How far below the panel's top edge the content starts. An inset has already cleared
-- the title bar — that is what an inset IS — so the body only owes it the padding.
local function panelTopInset(panel)
    if frameOrNil(field(panel, "Inset")) ~= nil then return UI.DOCK_BODY_PAD end
    return UI.DOCK_TITLE_BAR + UI.DOCK_BODY_PAD
end

-- The title the panel's own bar carries: THE PRODUCT, on every tab, in the words the
-- legacy panel's title and the BootyBayBroker window already use. The bar used to name
-- the selected section, which put "Cancel scan" in the title, on the selected tab and
-- at the head of the pane within 60 units of each other, and left this the one window
-- of ours that never said whose it was. The tab names the surface; each surface's own
-- heading row names what is in it.
local function chromeTitle()
    return label("AH_TAB_TITLE", "BootyBayBroker")
end

-- Repaint the panel's title. Called on every select and on every mount, for the reason
-- every cell in this file is re-resolved rather than captured: a translation installed
-- after the build reaches a rendered string only through a repaint.
paintPanelTitle = function(dock)
    if dock.panel == nil or type(UI.SetNativeTitle) ~= "function" then return nil end
    local text = chromeTitle()
    if type(text) ~= "string" then return nil end
    return UI.SetNativeTitle(dock.panel, text)
end

-- The close control, and it is the TOGGLE'S OWN CODE PATH: `Dock:Toggle()` is where
-- the player's answer about this dock is stored, so a window closed by its X stays
-- closed at the next auctioneer exactly as one closed by the tab does. A template that
-- brought its own CloseButton has it wired; one that did not gets Blizzard's standalone
-- close button; a client with neither gets the catalog's own captioned button, because
-- a panel the player cannot close from the panel is worse than an unstyled X.
local function ensureClose(dock)
    local panel = dock.panel
    if panel == nil or dock.closeButton ~= nil then return dock.closeButton end
    local own = frameOrNil(field(panel, "CloseButton"))
    if own ~= nil then
        call(own, "SetScript", "OnClick", function() dock:Toggle() end)
        dock.closeButton = own
        return own
    end
    if type(UI.Button) ~= "function" then return nil end
    dock.closeButton = UI.Button(panel, {
        kind = "ghost", native = true, templates = { "UIPanelCloseButton" },
        caption = "CLOSE",
        point = { { "TOPRIGHT", panel, "TOPRIGHT", -UI.DOCK_COMPANION_GAP,
            -UI.DOCK_COMPANION_GAP } },
        onClick = function() dock:Toggle() end,
    })
    -- Blizzard's own close button is a glyph, so the caption the catalog resolved for
    -- the degraded arm would be drawn across its X. The word belongs to the arm that
    -- has no picture.
    if dock.closeButton ~= nil and type(UI.NativeTemplate) == "function"
        and UI.NativeTemplate(dock.closeButton) ~= nil then
        pcall(dock.closeButton.SetCaption, dock.closeButton, nil)
    elseif dock.closeButton ~= nil then
        -- AND THE WORD NEEDS A WIDTH. The template brings its own 24-px box; the
        -- catalog's degraded button was given a height and no width, which a client
        -- draws as a zero-wide control nobody can see or press. Sized to its caption,
        -- as the nav tabs are.
        local width = nil
        local caption = dock.closeButton.caption
        if caption ~= nil and type(UI.TextWidth) == "function" then
            local ok, measured = pcall(UI.TextWidth, caption, 0)
            if ok and type(measured) == "number" and measured > 0 then
                width = measured + NAV_TEXT_PADDING
            end
        end
        -- A caption the client will not measure keeps a box three paddings wide,
        -- which holds "Close" in the theme's body face.
        call(dock.closeButton, "SetWidth", width or 3 * NAV_TEXT_PADDING)
    end
    -- Hung on the panel for the price fence's derived walk, which follows
    -- non-underscore handles and cannot see a frame held only in the dock's table.
    panel.closeButton = dock.closeButton
    return dock.closeButton
end

-- Build the chrome, once, at the first companion mount.
--
-- A WINDOW, NOT A DECAL (A8-12). Both auction houses are `toplevel` frames the client
-- raises as it shows them, so a plain frame of ours beside or over one was drawn UNDER
-- it wherever the two met — the host covered the dock's item names on every overlap —
-- and a frame that never enabled the mouse let a click on its empty ground fall
-- through to whatever was beneath it. So the chrome is toplevel (the client raises it
-- when the player clicks it, exactly as it raises the house), takes the mouse over its
-- whole box, is raised on every show (`showSurface`), and is clamped to the screen as
-- the client's own last guard behind the placement arithmetic. Each call is
-- feature-detected; a client without one keeps the dock it had.
local function ensurePanel(dock)
    if dock.panel ~= nil then return dock.panel end
    if type(UI.Frame) ~= "function" then return nil end
    local panel = UI.Frame(_G.UIParent, {
        templates = PANEL_TEMPLATES, native = true,
        fallbackTemplate = "BackdropTemplate",
        bg = "bg.panel", border = "line.hard",
        width = UI.DOCK_COMPANION_WIDTH,
    })
    if panel == nil then return nil end
    call(panel, "Hide")
    call(panel, "SetToplevel", true)
    call(panel, "EnableMouse", true)
    call(panel, "SetClampedToScreen", true)
    -- THE PLAYER CAN MOVE IT. At a narrow UI (under ~1204 units wide: a UI scale above
    -- about 1.13 on 16:9, or any 4:3 screen) no rung of the ladder fits beside the
    -- house and the dock overlaps its right column; with no way to move it, the player
    -- lost that column for the visit. A drag anywhere on the dock's own ground moves it
    -- (moving a frame is not protected on any client), and where it is dropped is kept
    -- as an offset from the HOST's top-right corner for the rest of the session, so a
    -- refit or the next auctioneer puts it back where the player wanted it rather than
    -- where the ladder would. Kept in memory only: no saved variable carries it.
    if call(panel, "SetMovable", true) and type(panel.RegisterForDrag) == "function" then
        -- Called with its one argument and no trailing nils: the client rejects a nil
        -- mouse button, which `call`'s fixed arity would hand it.
        pcall(panel.RegisterForDrag, panel, "LeftButton")
        call(panel, "SetScript", "OnDragStart", function(self)
            pcall(self.StartMoving, self)
        end)
        call(panel, "SetScript", "OnDragStop", function(self)
            pcall(self.StopMovingOrSizing, self)
            -- The client may file a moved frame in its layout cache and restore it there
            -- over our anchor at the next load; the dock's place is ours to set.
            if type(self.SetUserPlaced) == "function" then
                pcall(self.SetUserPlaced, self, false)
            end
            local host = dock.host
            local _, right, _, top = hostEdges(host)
            local left, panelTop = call(self, "GetLeft"), call(self, "GetTop")
            if type(right) == "number" and type(top) == "number"
                and type(left) == "number" and type(panelTop) == "number" then
                dock.moved = { x = left - right, y = panelTop - top }
            end
            pcall(dock.Refit, dock)
        end)
    end
    dock.panel = panel
    ensureClose(dock)
    return panel
end

-- ── Geometry: how tall the dock is ──────────────────────────────────────────
--
-- The empty column was half the defect. A companion frame stretched to the host's
-- height is 380 x 800 of nothing under four lines of text, and the player reads the
-- emptiness as a surface that failed to load. Measured content is sized to what it
-- draws and clamped to the host; a fixed workflow minimum may exceed the host rather
-- than folding one of its own panes over another.
--
-- A surface states its inner size through `contentWidth(container, mode)` and
-- `contentHeight(container, mode)`, for the mode this mount laid it out in (a surface
-- from the older contract ignores the second argument and answers its one layout).
-- `contentMinimum = true` makes those measurements hard minimums: a workflow may
-- outgrow the host it stands beside instead of overlapping its own lists and action
-- bar. Measured surfaces such as Scan stay host-clamped. The floor describes a missing
-- surface's empty state.
local function sectionExtent(dock, id, field, floor)
    local entry = surfaceEntry(dock, id)
    local frame = dock.frames and dock.frames[id]
    local reader = entry ~= nil and entry[field] or nil
    if type(reader) == "function" and frame ~= nil then
        local ok, value = pcall(reader, frame.container or frame, mountMode(dock))
        if ok and type(value) == "number" and value > 0 then
            if value < floor then return floor, true end
            return value, true
        end
    end
    return floor, false
end

local function sectionHeight(dock, id)
    return sectionExtent(dock, id, "contentHeight", UI.DOCK_SECTION_MIN_HEIGHT)
end

local function sectionWidth(dock, id)
    return sectionExtent(dock, id, "contentWidth", UI.DOCK_COMPACT_CONTENT_WIDTH)
end

-- THE SELECTED section, because the compact Scan and the fixed workflow panes have
-- different jobs. Sizing to the tallest surface visited in the session makes Scan
-- inherit Auctioning's large queue forever; sizing before selection clips the lazy
-- surface that has not published its container yet.
local function measureContent(dock)
    local id = dock.selected or dock.spec.sections[1]
    local height, declared = sectionHeight(dock, id)
    local top = dock.panel ~= nil and panelTopInset(dock.panel) or 0
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    return top + tabHeight(bar) + UI.DOCK_NAV_GAP + height + UI.DOCK_BODY_PAD,
        declared
end

-- The companion's width: the compact column, or what the selected surface declared,
-- or what the dock's own nav row came to (`navRowWidth`), whichever is widest. The
-- row's claim stops at the screen less a gap on each side: a window wider than the
-- screen shows no more of its tabs, and the client's clamp would only move it.
local function measureWidth(dock)
    local id = dock.selected or dock.spec.sections[1]
    local pad = 2 * UI.DOCK_BODY_PAD
    local width = math.max(UI.DOCK_COMPANION_WIDTH, sectionWidth(dock, id) + pad)
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    local nav = navRowWidth(bar) + pad
    if nav > width then
        local screenWidth = screenSize()
        if screenWidth ~= nil then
            nav = math.min(nav, screenWidth - (2 * UI.DOCK_COMPANION_GAP))
        end
        if nav > width then width = nav end
    end
    return width
end

-- The rise that keeps a column's bottom on screen: 0 while the host's top leaves room
-- for the dock's height, otherwise just enough to bring its bottom to the screen's gap
-- — and never past the screen's top.
local function riseToFit(host, height)
    local _, _, _, top = hostEdges(host)
    local _, screenHeight = screenSize()
    if type(top) ~= "number" or screenHeight == nil then return 0 end
    local gap = UI.DOCK_COMPANION_GAP
    local bottom = top - height
    if bottom >= gap then return 0 end
    return math.max(0, math.min(gap - bottom, screenHeight - gap - top))
end

-- The screen's other resident in the corner the overlap rung uses. The minimap and
-- the launcher on its ring are controls a player keeps using while the auction house
-- is open, and a dock drawn over them takes their clicks. READ ONLY: each frame is
-- asked for its edges and nothing else, and one that is hidden or cannot be measured
-- is no obstacle. The cluster first, because where the client publishes it, it is the
-- whole of what sits there.
local CORNER_FRAMES = { "MinimapCluster", "Minimap" }

-- The bottom of a visible frame whose x-range meets the dock's column, or nil.
local function bottomInColumn(frame, dockLeft, dockRight)
    if frame == nil or call(frame, "IsVisible") ~= true then return nil end
    local left, right, bottom = hostEdges(frame)
    if left == nil or type(bottom) ~= "number" then return nil end
    if right <= dockLeft or left >= dockRight then return nil end
    return bottom
end

-- The LOWEST bottom edge the corner's residents reach in the dock's column: the
-- minimap cluster (or the minimap, where the client publishes no cluster) and the
-- launcher on its ring, which a player may drag below the minimap's own box.
local function cornerBottom(dockLeft, dockRight)
    local lowest = nil
    for _, name in ipairs(CORNER_FRAMES) do
        local bottom = bottomInColumn(frameOrNil(_G[name]), dockLeft, dockRight)
        if bottom ~= nil then lowest = bottom break end
    end
    local launcher = type(UI.LauncherFrame) == "function" and frameOrNil(UI.LauncherFrame())
        or nil
    local own = bottomInColumn(launcher, dockLeft, dockRight)
    if own ~= nil and (lowest == nil or own < lowest) then lowest = own end
    return lowest
end

-- The host's own close control, which sits in its top-right corner: the modern house's
-- `CloseButton` (the portrait-frame family's parentKey) or the legacy house's
-- `AuctionFrameCloseButton` (its name plus "CloseButton"), measured where either
-- answers. A host that publishes neither is given a close row HOST_CLOSE_ROW tall
-- across its right HOST_CLOSE_ROW units — the size of Blizzard's own close art.
-- READ ONLY, like every reading of the host here. Answers the button's bottom edge
-- when its x-range meets the dock's column, and nil when it does not.
local HOST_CLOSE_ROW = 32

local function closeBottom(host, dockLeft, dockRight)
    local button = frameOrNil(field(host, "CloseButton"))
    if button == nil then
        local name = call(host, "GetName")
        if type(name) == "string" then button = frameOrNil(_G[name .. "CloseButton"]) end
    end
    if button ~= nil then
        -- A close button the host hides is nothing to keep clear of.
        if call(button, "IsVisible") ~= true then return nil end
        local left, right, bottom = hostEdges(button)
        if left ~= nil and type(bottom) == "number" then
            if right <= dockLeft or left >= dockRight then return nil end
            return bottom
        end
    end
    local _, right, _, top = hostEdges(host)
    if right == nil or type(top) ~= "number" then return nil end
    if right <= dockLeft or right - HOST_CLOSE_ROW >= dockRight then return nil end
    return top - HOST_CLOSE_ROW
end

-- The legacy house's ACTION ROW, at the other end of its right column. Each of its
-- three panes (Browse, Bids, Auctions) ends in a row of Blizzard's buttons — Bid,
-- Buyout, Cancel Auction — hung off that pane's own Close button, which
-- Blizzard_AuctionUI.xml anchors BOTTOMRIGHT (66, 14) of a 758 x 447 pane: a 22-tall
-- row whose top stands ACTION_ROW_RISE above the frame's bottom and which runs from
-- the pane's left to that Close button's right edge. At a 1024-wide UI the overlap
-- rung's column meets it, and Buyout and Cancel Auction have no key that stands in
-- for them the way Escape stands in for the X.
--
-- EVERY PANE COUNTS, SHOWN OR NOT: Blizzard shows one at a time and the dock does not
-- move when the player changes tab, so a row hidden now is the row under the dock a
-- click later. A Close button the client cannot measure is placed where the XML puts
-- it. READ ONLY. Answers the highest row top that meets the dock's column, and nil
-- where the host publishes none of the three (the modern house).
local ACTION_ROW_CLOSERS = { "BrowseCloseButton", "BidCloseButton", "AuctionsCloseButton" }
local ACTION_ROW_RISE = 14 + 22

local function actionRowTop(host, dockLeft)
    local highest, unmeasured = nil, false
    for _, name in ipairs(ACTION_ROW_CLOSERS) do
        local button = frameOrNil(_G[name])
        if button ~= nil then
            local left, right, _, top = hostEdges(button)
            if left == nil or type(top) ~= "number" then
                unmeasured = true
            elseif right > dockLeft and (highest == nil or top > highest) then
                highest = top
            end
        end
    end
    if highest == nil and unmeasured then
        local _, _, bottom = hostEdges(host)
        if type(bottom) == "number" then highest = bottom + ACTION_ROW_RISE end
    end
    return highest
end

-- Does the host's bottom tab row — Blizzard's tabs (the modern `Tabs` array, or the
-- legacy house's named `<name>Tab<i>` buttons, ours included) and our toggle where it
-- follows that row — reach into the dock's column? Only then is the host's bottom edge
-- a limit on the overlap rung: a dock over the row would take the player's tab clicks.
-- A row that cannot be measured is assumed to reach, which is the rule this rung kept
-- before it measured anything.
local function tabRowReaches(dock, host, dockLeft)
    local widest, measured = nil, false
    local function note(tab)
        tab = frameOrNil(tab)
        if tab == nil or call(tab, "IsShown") ~= true then return end
        local _, right = hostEdges(tab)
        if right == nil then return end
        measured = true
        if widest == nil or right > widest then widest = right end
    end
    local tabs = field(host, "Tabs")
    if type(tabs) == "table" then
        for i = 1, #tabs do note(tabs[i]) end
    end
    -- The legacy row is published by NAME, contiguously from 1; the first gap ends it.
    local name = call(host, "GetName")
    if type(name) == "string" then
        for i = 1, 16 do
            local tab = _G[name .. "Tab" .. i]
            if tab == nil then break end
            note(tab)
        end
    end
    if dock.toggleAfterTab == true then note(dock.toggle) end
    if not measured then return true end
    return widest > dockLeft
end

-- The overlap rung's top edge, as the (negative) offset below UIParent's top.
--
-- CLEAR OF THE CORNER'S CONTROLS FIRST. At a 1024-wide UI the rung's column is the
-- screen's right 380 units, which is where the host's own close button, the minimap
-- and the launcher on its ring all live; a dock drawn level with the host's top took
-- the clicks of all three. So the dock starts below the lowest of them that meets its
-- column — the host's close button, the minimap cluster, the launcher — and never
-- above the host's own top, as long as it still ends on screen, one gap above the
-- legacy house's action row where that row meets its column (a dock over it would
-- take Buyout and Cancel Auction), and, where the host's tab row reaches its column,
-- within the host's own height (a dock over that row would take the player's tab
-- clicks instead).
--
-- Where that does not fit — a surface whose hard minimum is taller than the room under
-- them, or on the legacy house at 1024 wide any surface taller than the room between
-- the minimap and the action row — the rung keeps its older placement: level with the
-- host's top, lowered past the minimap only where the dock still ends within the
-- host's height and above the action row, and raised again only as far as keeping its
-- bottom on screen demands. Over the X is the lesser trade there: Escape stands in for
-- it, and nothing stands in for Buyout.
--
-- THE READINGS, apart from the decision, so the room they leave can be published
-- (`Dock:CornerRoom`) from the one arithmetic the rung itself runs: `clear` is how far
-- below the screen's top the dock starts under the corner's controls, `floor` how far
-- down it may end. nil where the screen cannot be measured.
local function overlapReadings(dock, host, width)
    local gap = UI.DOCK_COMPANION_GAP
    local screenWidth, screenHeight = screenSize()
    if screenWidth == nil or screenHeight == nil then return nil end
    local dockRight = screenWidth - gap
    local dockLeft = dockRight - width
    local down = gap
    local _, _, bottom, top = hostEdges(host)
    if type(top) == "number" then down = math.max(gap, screenHeight - top) end
    local corner = cornerBottom(dockLeft, dockRight)
    local row = actionRowTop(host, dockLeft)

    local clear = down
    local close = closeBottom(host, dockLeft, dockRight)
    if close ~= nil then clear = math.max(clear, screenHeight - close + gap) end
    if corner ~= nil then clear = math.max(clear, screenHeight - corner + gap) end
    local floor = screenHeight - gap
    if type(bottom) == "number" and tabRowReaches(dock, host, dockLeft) then
        floor = math.min(floor, screenHeight - bottom)
    end
    if row ~= nil then floor = math.min(floor, screenHeight - row - gap) end
    return { clear = clear, floor = floor, down = down, corner = corner, row = row,
        bottom = bottom, screenHeight = screenHeight }
end

local function clampOffset(dock, host, width, height)
    local gap = UI.DOCK_COMPANION_GAP
    local read = overlapReadings(dock, host, width)
    if read == nil then return -gap end
    local clear, floor, down = read.clear, read.floor, read.down
    local corner, row, bottom = read.corner, read.row, read.bottom
    local screenHeight = read.screenHeight
    if clear + height <= floor then return -clear end

    if corner ~= nil then
        local under = screenHeight - corner + gap
        local limit = type(bottom) == "number" and (screenHeight - bottom)
            or (screenHeight - gap)
        if row ~= nil then limit = math.min(limit, screenHeight - row - gap) end
        if under > down and under + height <= limit then down = under end
    end
    if down + height > screenHeight - gap then
        down = math.max(gap, screenHeight - gap - height)
    end
    return -down
end

-- A column's vertical offset from the host's top. A column that must rise to keep its
-- bottom on screen rises (`riseToFit`); otherwise one whose x-range meets the minimap
-- or the launcher on its ring — the legacy house's column at 1366 wide ends inside
-- the minimap's box — starts one gap below the lowest of them, as the overlap rung
-- does, wherever its bottom still ends on screen. `left`/`right` are the column's
-- edges in UIParent's units (nil where the host could not be measured).
local function columnOffset(host, left, right, height)
    local rise = riseToFit(host, height)
    if rise ~= 0 or left == nil or right == nil then return rise end
    local corner = cornerBottom(left, right)
    local _, _, _, top = hostEdges(host)
    if corner == nil or type(top) ~= "number" then return 0 end
    local gap = UI.DOCK_COMPANION_GAP
    local drop = top - (corner - gap)
    if drop <= 0 or top - drop - height < gap then return 0 end
    return -drop
end

-- Place the companion: lay the selected surface out COMPACT, measure it, climb the
-- ladder, and anchor. Called by every mount and every `Refit`.
local function anchorCompanion(dock, host)
    local frame = dock.panel or dock.content
    if frame == nil then return nil end
    local gap = UI.DOCK_COMPANION_GAP
    -- THE LAYOUT FIRST: every measurement below is the laid-out surface's own, and a
    -- surface asked for its compact width before it laid itself out compact would
    -- answer for the layout it had.
    applyLayout(dock, dock.selected)
    local width = measureWidth(dock)
    -- A measured surface is content-sized and host-clamped. A workflow carrying a
    -- hard content minimum keeps at least the host viewport but may grow beyond it:
    -- clipping the frame to the host would only move the overflow inside the frame.
    local need, declaredHeight = measureContent(dock)
    local available = call(host, "GetHeight")
    if type(available) == "number" and available > 0 then
        available = available * (scaleRatio(host) or 1)
    else
        available = nil
    end
    local selected = surfaceEntry(dock, dock.selected)
    local hardMinimum = declaredHeight and selected ~= nil
        and selected.contentMinimum == true
    local height = need
    if available ~= nil then
        if hardMinimum or (selected ~= nil and type(selected.contentHeight) ~= "function")
        then
            -- A registered surface from an older contract gets the host viewport too:
            -- its lack of a measurement callback cannot mean 96px of body.
            height = math.max(need, available)
        elseif available < need then
            height = available
        end
    end
    -- WHERE THE PLAYER PUT IT, ahead of the ladder: a dock dragged this session keeps
    -- its offset from the host's top-right corner (see `ensurePanel`), and the client's
    -- own clamp keeps it on screen. With nothing stored the ladder runs as it always has.
    local moved = dock.moved
    if moved ~= nil and hostEdges(host) ~= nil then
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", host, "TOPRIGHT", moved.x, moved.y)
        call(frame, "SetWidth", width)
        call(frame, "SetHeight", height)
        dock.height, dock.width, dock.side = height, width, "moved"
        return "moved"
    end
    -- A band has to hold what a hard minimum measured, never merely the floor.
    local side = UI.DockSide(host, width, hardMinimum and need or nil) or "right"
    call(frame, "ClearAllPoints")
    if side == "below" or side == "above" then
        -- The HOST'S width and the band's own height: the dock stands under (or over)
        -- the window it serves and hides none of it.
        local left, right, bottom, top = hostEdges(host)
        local _, screenHeight = screenSize()
        local below, above = bandRooms(bottom, top, screenHeight)
        width = right - left
        height = math.min(height, side == "below" and below or above)
        if side == "below" then
            call(frame, "SetPoint", "TOPLEFT", host, "BOTTOMLEFT", 0, -gap)
        else
            call(frame, "SetPoint", "BOTTOMLEFT", host, "TOPLEFT", 0, gap)
        end
    elseif side == "right" then
        local _, right = hostEdges(host)
        call(frame, "SetPoint", "TOPLEFT", host, "TOPRIGHT", gap,
            columnOffset(host, right and (right + gap), right and (right + gap + width),
                height))
    elseif side == "left" then
        local left = hostEdges(host)
        call(frame, "SetPoint", "TOPRIGHT", host, "TOPLEFT", -gap,
            columnOffset(host, left and (left - gap - width), left and (left - gap), height))
    else
        -- None of the four fits: overlap, inside UIParent's own right edge rather than
        -- half off screen. The chrome is toplevel and raised on show, so it draws over
        -- the host's right column rather than under it. A hard minimum is held at its
        -- own measure here rather than stretched to the host's: over the house, every
        -- row of dock the surface does not need is a row of the house hidden.
        if hardMinimum then height = need end
        call(frame, "SetPoint", "TOPRIGHT", _G.UIParent, "TOPRIGHT", -gap,
            clampOffset(dock, host, width, height))
    end
    call(frame, "SetWidth", width)
    call(frame, "SetHeight", height)
    dock.height, dock.width, dock.side = height, width, side
    return side
end

-- The LAST of Blizzard's own bottom tabs, read only.
--
-- `AuctionsTab` is the modern auction house's own parentKey for the rightmost of its
-- three (`Blizzard_AuctionHouseFrame.xml`: BuyTab, SellTab, AuctionsTab, each
-- inheriting `AuctionHouseFrameDisplayModeTabTemplate`); `Tabs` is the generic array
-- every `parentArray="Tabs"` tab row publishes on its parent, and it is the arm a
-- client whose tab set we do not know by name answers through.
--
-- READING EITHER IS A READ. Rule 4 bans WRITING into `AuctionHouseFrame.Tabs` —
-- inserting our button there taints a table Blizzard's own auction code walks on the
-- way to the protected purchase calls. Asking that table where its last tab ENDS
-- writes nothing, and the suite's source guard still holds: no `PanelTemplates_`
-- function is named and nothing is assigned into a frame this file does not own.
--
-- Feature-detected through `frameOrNil` in BOTH arms, because a `Tabs` array whose
-- entries are not frames is an ordinary thing to meet (a harness double, another
-- addon's bookkeeping under the same field) and `SetPoint` against a non-frame
-- raises.
--
-- THE ROW IS MEASURED BEFORE THE NAME IS TRUSTED. A tab-adding auction addon leaves
-- its own tabs in `Tabs` after Blizzard's three, so `AuctionsTab` is the last of
-- Blizzard's tabs but not the last tab drawn: a toggle anchored to it lands on the
-- first foreign tab, one level above it, and takes its clicks. The rightmost SHOWN
-- tab by its measured right edge is the one a fourth tab follows; the name, then the
-- array's order, answer only where no edge can be read (a row not laid out yet).
local function rightmostShownTab(tabs)
    local best, bestRight = nil, nil
    for i = 1, #tabs do
        local tab = frameOrNil(tabs[i])
        if tab ~= nil and call(tab, "IsShown") == true then
            local right = call(tab, "GetRight")
            if type(right) == "number" and (bestRight == nil or right >= bestRight) then
                best, bestRight = tab, right
            end
        end
    end
    return best
end

-- The LEGACY row, by name: the legacy `AuctionFrame` publishes no `Tabs` array and no
-- `AuctionsTab`; its tabs are the globals `<name>Tab1..n` (ours among them), contiguous
-- from 1, the first gap ending the row — the walk `tabRowReaches` already takes. READ
-- ONLY, like every other reading of the host's row. Answers the row as a list.
local function namedHostTabs(host)
    local name = call(host, "GetName")
    if type(name) ~= "string" then return nil end
    local row = {}
    for i = 1, 16 do
        local tab = frameOrNil(_G[name .. "Tab" .. i])
        if tab == nil then break end
        row[#row + 1] = tab
    end
    if #row == 0 then return nil end
    return row
end

-- The row the toggle joins: the `Tabs` array where the host publishes one, else the
-- legacy named row. Without the second the toggle on a legacy house (a player who
-- picked "Keep a separate window") hung alone under the frame's bottom-right corner,
-- far from the row whose last tab is our own.
local function hostTabRow(host)
    local tabs = field(host, "Tabs")
    if type(tabs) == "table" and rightmostShownTab(tabs) ~= nil then return tabs end
    return namedHostTabs(host) or tabs
end

local function lastHostTab(host)
    local tabs = hostTabRow(host)
    if type(tabs) == "table" then
        local measured = rightmostShownTab(tabs)
        if measured ~= nil then return measured end
    end
    local named = frameOrNil(field(host, "AuctionsTab"))
    if named ~= nil then return named end
    if type(tabs) ~= "table" then return nil end
    for i = #tabs, 1, -1 do
        local tab = frameOrNil(tabs[i])
        if tab ~= nil then return tab end
    end
    return nil
end

-- The rhythm the host's tab row is ACTUALLY drawn at, as a reading of two of its own
-- tabs. `lastHostTab` reads which tab is last; this reads how far the one before it
-- sits from it, and both are reads — nothing is written into the host.
--
-- The answer is the x offset a fourth tab takes off the last one's RIGHT edge:
-- negative where the caps overlap (the Classic family, Blizzard's own -15), positive
-- where they do not (the modern family, which `PanelTemplates_AnchorTabs` gaps by 3).
-- A reading wider than a tab is not a rhythm — it is a row that wrapped, a hidden
-- tab, or a client whose edges are not laid out yet — and it is refused so the
-- declared fallback stands.
local function tabRowGap(host, last)
    local tabs = hostTabRow(host)
    if type(tabs) ~= "table" then return nil end
    local index = nil
    for i = 1, #tabs do
        if frameOrNil(tabs[i]) == last then index = i break end
    end
    if index == nil or index < 2 then return nil end
    local previous = frameOrNil(tabs[index - 1])
    if previous == nil then return nil end
    local right = call(previous, "GetRight")
    local left = call(last, "GetLeft")
    if type(right) ~= "number" or type(left) ~= "number" then return nil end
    local gap = left - right
    local width = call(last, "GetWidth")
    if type(width) ~= "number" or width <= 0 then return nil end
    if gap < -width or gap > width then return nil end
    -- ON THE LEGACY ROW THE LAST TAB IS OUR OWN (AuctionTab.lua's), so a toggle laid
    -- over its cap at the row's overlapping rhythm would take the clicks of a tab of
    -- ours for nothing: it stands at the tab's edge instead.
    if gap < 0 and tabs ~= field(host, "Tabs") then return 0 end
    return gap
end

-- Strata and level, re-read from the HOST AND ITS ROW and re-applied on every mount
-- rather than taken once at build. UIParent's panel manager raises a window as it
-- shows it, so a level captured at the first auctioneer of a session is the level the
-- host happened to be on then — and a toggle left behind at that number is a toggle
-- under the tab row again at the next one.
--
-- THE ROW IS THE REFERENCE, NOT THE HOST. Blizzard's tabs are children of the
-- auction-house frame, so the client levels them at host + 1 — and then every tab
-- family's own `OnLoad` lifts itself four more
-- (`PanelTabButtonMixin:OnLoad`, Blizzard_SharedXML/Mainline/SharedUIPanelTemplates
-- .lua:251-254). A toggle at host + 2 is three levels under the row it stands beside.
-- One above the LAST tab is where a fourth tab belongs; the host + the declared lift
-- is the floor, for a row that answers no level of its own.
local function liftToggle(dock, host, last)
    local strata = call(host, "GetFrameStrata")
    if type(strata) == "string" then call(dock.toggle, "SetFrameStrata", strata) end
    local wanted = nil
    local level = call(host, "GetFrameLevel")
    if type(level) == "number" then wanted = level + UI.DOCK_TOGGLE_LEVEL_LIFT end
    local row = last ~= nil and call(last, "GetFrameLevel") or nil
    if type(row) == "number" and (wanted == nil or row + 1 > wanted) then
        wanted = row + 1
    end
    if wanted ~= nil then call(dock.toggle, "SetFrameLevel", wanted) end
    return true
end

-- The Blizzard tab our toggle WEARS, as a ladder of candidates rather than a name:
-- rule 1 says every template is feature-detected at call time and never chosen from
-- the flavor, and `UI.Button`'s `templates` option is that ladder's one door.
--
-- `PanelTabButtonTemplate` IS THE FAMILY THIS CLIENT'S OWN AH TABS WEAR.
-- `Blizzard_AuctionHouseUI/Mainline/Blizzard_AuctionHouseTab.xml:4` declares
-- `AuctionHouseFrameTabTemplate inherits="PanelTabButtonTemplate"`, and the modern
-- auction house is the only one Forever ships — so a toggle wearing it is, pixel for
-- pixel, a fourth tab in the row it stands beside.
--
-- `CharacterFrameTabButtonTemplate` WAS THE ONE RUNG HERE AND IS GONE, for two
-- reasons either of which is enough:
--   * THIS CLIENT DOES NOT HAVE IT. Blizzard_FrameXML/Blizzard_FrameXML.toc:46-48
--     gates `CharacterFrameTemplates.xml` to `vanilla, tbc, wrath` and its Cata copy
--     to `cata, mists`. Forever's game type is `camelot`, a MAINLINE-family type, and
--     Retail's is `mainline`: neither is in either list, so `CreateFrame` raises
--     "Couldn't find inherited node" on both and the ladder fell through to the ghost
--     chip. The `CharacterFrameTabButtonTemplate` version of the AH tab lives in
--     `Blizzard_AuctionHouseUI/Classic/Blizzard_AuctionHouseTab.xml:4` — the OTHER
--     family's file.
--   * WHERE IT DOES EXIST IT IS UNSAFE. Its XML `<Scripts>`
--     (Blizzard_FrameXML/Cata/CharacterFrameTemplates.xml:52-70) run
--     `PanelTemplates_TabResize` over `$parent`-named art on a frame we deliberately
--     leave nameless, and then call `CharacterFrame:UpdateTabBounds()` — a call into
--     a Blizzard frame, from ours, under our taint, with no token in this file for
--     the suite's guard to see.
--
-- AND THE `parentArray` IS WHY THE TOGGLE HAS A HOLDER.
-- Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.xml:932 puts
-- `parentArray="Tabs"` on `PanelTabButtonTemplate` itself, so the CLIENT appends the
-- button to its PARENT's `Tabs` array as it builds it, before a line of ours runs.
-- Parented to UIParent that is harmless but untidy; parented to the AUCTION HOUSE it
-- would be the exact write rule 4 forbids. So the toggle is parented to a holder
-- frame of OURS (`ensureToggleHolder`) and the array the client grows is ours — the
-- same reason the nav row inside the dock may wear the family: there the parent is a
-- tab bar of ours.
--
-- A client with neither keeps the ghost button this dock has always drawn.
local TOGGLE_TEMPLATES = { "PanelTabButtonTemplate" }

-- The padding around the toggle's own caption, and it is OURS rather than Blizzard's.
-- Blizzard's resizer lays one of its tabs out at text + 20 (`TAB_SIDES_PADDING`,
-- Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.lua:473, plus the parent's own
-- `tabPadding`, which the toggle's holder declares none of) — the number the nav row
-- above now uses, because those tabs stand in a row of ours. This one stands in a row
-- of THEIRS, next to three tabs whose captions are one short word each, and
-- "BootyBayBroker" at their padding reads as a word crammed between two caps. 40 is the
-- deliberate difference, not an approximation of their 20.
local TOGGLE_TEXT_PADDING = 40
-- The width a toggle keeps when its caption cannot be measured: the constant this
-- button carried before it was sized to its own word.
local TOGGLE_FALLBACK_WIDTH = 120

-- Size the toggle to its OWN CAPTION, the way every tab in Blizzard's row is sized.
-- A measurement this client refuses leaves the fallback width alone rather than
-- collapsing the tab to nothing — the rule every other reading in this file follows.
local function fitToggle(toggle)
    if type(UI.TextWidth) ~= "function" then return nil end
    local caption = toggle.caption
    if caption == nil then return nil end
    local ok, measured = pcall(UI.TextWidth, caption, 0)
    if not ok or type(measured) ~= "number" or measured <= 0 then return nil end
    local width = measured + TOGGLE_TEXT_PADDING
    if not call(toggle, "SetWidth", width) then return nil end
    return width
end

-- The one-frame holder the toggle is parented to, and the whole of its job is to OWN
-- the `Tabs` array `PanelTabButtonTemplate` grows (see the ladder's note above). It
-- draws nothing: no background, no border, no size of its own worth reading — a
-- child's rect comes from its own anchor, and the toggle's anchor is the host's last
-- tab. It hangs off UIParent, which is where the toggle hung before, so the parent
-- chain a case walks is one frame longer and ends in the same place.
local function ensureToggleHolder(dock)
    if dock.toggleHolder ~= nil then return dock.toggleHolder end
    if type(UI.Frame) ~= "function" then return nil end
    local holder = UI.Frame(_G.UIParent, {
        point = { { "BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", 0, 0 } },
        width = 1, height = 1,
    })
    if holder == nil then return nil end
    dock.toggleHolder = holder
    return holder
end

-- Blizzard's own selected art on the toggle, where the rung that built ships a pair:
-- the toggle IS a tab in that row and a tab that never looks selected while its
-- window is open is a control the player reads as inert. Both texture sets are on a
-- button we created, so this writes into our own frame — the same two writes
-- `UI.TabBar` already makes for the nav row, through the one published door.
local function paintToggleState(dock, open)
    if dock.toggle == nil or type(UI.SetNativeTabSelected) ~= "function" then
        return false
    end
    if type(UI.NativeTemplate) ~= "function" or UI.NativeTemplate(dock.toggle) == nil then
        return false
    end
    return UI.SetNativeTabSelected(dock.toggle, open) and true or false
end

-- The tab-shaped toggle, and the whole reason the modern mount is safe: it is a
-- button of OURS, parented to a holder of OURS that hangs off UIParent, anchored
-- beside the host's tab row. It is never inserted into a Blizzard tab array and no
-- `PanelTemplates_` function is called on the host — see rule 4 and the holder above.
--
-- WHERE IT GOES, and why not the corner it used to take. `BOTTOMLEFT` -> host
-- `BOTTOMLEFT` is the exact corner Blizzard hangs its own tab row from (BuyTab at
-- x = 20, y = -28), so our button and their Buy tab were drawn in the same place,
-- ours a level below. It now follows the row: LEFT -> the last tab's RIGHT, at the gap
-- that row is ACTUALLY drawn at (`tabRowGap`, which reads the two tabs before ours;
-- +3 on the modern family, -15 where the caps overlap), which is where a fourth tab
-- would have gone. `UI.DOCK_TAB_OVERLAP` stands in only where the row will not be
-- measured. A host with no readable tab row gets the frame's own bottom-RIGHT corner
-- instead — still under the window, still nowhere near the corner the row owns.
local function ensureToggle(dock, host)
    local pad = themeSpace("md", 8)
    local drop = tabHeight()
    if dock.toggle == nil then
        if type(UI.Button) ~= "function" then return nil end
        -- NO HOLDER, NO TOGGLE. The ladder's first rung carries `parentArray="Tabs"`,
        -- so falling back to UIParent here would hand a Blizzard frame the very write
        -- the holder exists to prevent. A client that cannot build a bare frame cannot
        -- build a button either, so this costs nothing real — it states that the
        -- parent is a precondition rather than a preference.
        local holder = ensureToggleHolder(dock)
        if holder == nil then return nil end
        local key, fallback = CAPTION.toggle[1], CAPTION.toggle[2]
        dock.toggle = UI.Button(holder, {
            kind = "ghost", native = true, templates = TOGGLE_TEMPLATES,
            width = TOGGLE_FALLBACK_WIDTH,
            key = key, fallback = fallback,
            onClick = function() dock:Toggle() end,
        })
        if dock.toggle == nil then return nil end
        -- HEIGHT COMES FROM WHICHEVER RUNG BUILT. A Blizzard tab is 32 tall because
        -- its art is; forcing this theme's 22 onto it crops the art rather than
        -- resizing it, so `UI.Button` leaves a native button's height alone and the
        -- theme's row is applied only to the ghost that has no art to crop.
        if type(UI.NativeTemplate) ~= "function" or UI.NativeTemplate(dock.toggle) == nil then
            call(dock.toggle, "SetHeight", drop)
        end
    end
    -- THE CAPTION FOR THE ROW IT JOINS. On the legacy named row the last tab is our own
    -- "BootyBay", so the toggle there is named for what it opens (`TEXT.toggleLegacy`)
    -- rather than wearing the product's name a second time; on the modern row it is
    -- the one tab of ours and keeps the name. Chosen on every mount, from the row this
    -- mount reads.
    local captionId = hostTabRow(host) ~= field(host, "Tabs") and "toggleLegacy" or "toggle"
    if dock.toggleCaption ~= captionId and type(dock.toggle.SetKey) == "function" then
        local pair = CAPTION[captionId]
        if pcall(dock.toggle.SetKey, dock.toggle, pair[1], pair[2]) then
            dock.toggleCaption = captionId
        end
    end
    -- Re-measured on every mount, not once at build: a translation installed after
    -- the first auctioneer of the session reaches the caption through `Refresh`, and
    -- a tab still sized to the English word would clip the German one.
    fitToggle(dock.toggle)
    call(dock.toggle, "ClearAllPoints")
    local last = lastHostTab(host)
    dock.toggleAfterTab = last ~= nil
    if last ~= nil then
        -- MEASURED, not assumed: the two families lay their rows out differently and
        -- the one this client drew is the one a fourth tab has to join. See
        -- `tabRowGap` and `UI.DOCK_TAB_OVERLAP`.
        local gap = tabRowGap(host, last)
        if type(gap) ~= "number" then
            -- The legacy named row's last tab is our own (see `tabRowGap`), so an
            -- unmeasured row there gets the tab's edge rather than the overlap.
            local named = hostTabRow(host) ~= field(host, "Tabs")
            gap = named and 0 or -UI.DOCK_TAB_OVERLAP
        end
        call(dock.toggle, "SetPoint", "LEFT", last, "RIGHT", gap, 0)
    else
        call(dock.toggle, "SetPoint", "TOPRIGHT", host, "BOTTOMRIGHT", -pad, 0)
    end
    liftToggle(dock, host, last)
    call(dock.toggle, "Show")
    paintToggleState(dock, dock.open == true)
    return dock.toggle
end

-- Tell the shell which of its sections are open over here, so the sidebar row shows
-- the hand-off sentence instead of an empty list the player is reading in another
-- window. One statement per section, both ways.
local function handOff(dock, held)
    if dock.spec.ownSurfaces then return false end
    if type(UI.SetSectionHeldByDock) ~= "function" then return false end
    for _, id in ipairs(dock.spec.sections) do
        pcall(UI.SetSectionHeldByDock, id, held and true or false)
    end
    return true
end

-- ── The mount ───────────────────────────────────────────────────────────────

-- Show or hide everything the player sees of this dock: the content tree, and the
-- chrome around it where the companion mount built one. BOTH, because `IsShown`
-- answers a frame's OWN flag rather than its effective visibility — hiding only the
-- outer frame would leave `Dock:Content():IsShown()` answering true for a dock that is
-- nowhere on the screen, which is the reading the suite and `/bbb verify` both take.
local function showSurface(dock, shown)
    local method = shown and "Show" or "Hide"
    if dock.panel ~= nil and dock.mode ~= "embedded" then
        call(dock.panel, method)
        -- RAISED ON EVERY SHOW, because the host was raised as IT showed: the client
        -- lifts a toplevel window above everything in its strata at that moment, so a
        -- dock shown after it and left where it was built draws under it again.
        if shown then call(dock.panel, "Raise") end
    end
    if dock.content ~= nil then call(dock.content, method) end
    -- The toggle STAYS: it is the way back in, and a player who closed our window is
    -- still standing at the auctioneer. What it does change is how it looks — a tab
    -- whose window is open is a selected tab. The toggle goes away only when the HOST
    -- does (`hostGone`), because then there is no row left to be the fourth tab of.
    paintToggleState(dock, shown and true or false)
    return true
end

-- The host window is gone, so the toggle goes with it. Visibility follows the PARENT
-- CHAIN and never the anchor: a toggle parented to a holder on UIParent and anchored
-- to a tab of a hidden frame keeps its own shown flag and keeps rendering at that
-- tab's last rect — a chip floating over the game world where the auction house used
-- to be, until the next auctioneer re-anchors it. `ensureToggle` shows it again at
-- the next mount.
local function hostGone(dock)
    dock:Hide()
    if dock.toggle ~= nil then call(dock.toggle, "Hide") end
    return true
end

-- ONE zero-delay refit after the FIRST companion mount, and it is a measurement
-- guard rather than a layout step.
--
-- `GetStringHeight` can answer 0 for a font string the client has never rendered, and
-- `UI.TextHeight` floors such a reading to the theme's row (Widgets.lua:449-461 says
-- so, citing the client's own `math.max(1, ...)`). Every cell in this dock is
-- measured during the mount that created it, so on the FIRST show of a session a
-- phase sentence that wraps to three lines can be budgeted one row and the line under
-- it drawn through. A frame later the same strings measure, and the scan surface's
-- refresh is the one pass that repaints, re-stacks and then refits the dock.
--
-- BOUNDED TO ONE PER DOCK, like the host retry above and for the same reason: the
-- content tree is built ONCE, so only its first paint can be unmeasured, and a timer
-- armed at every auctioneer would be an idle timer the suite is right to refuse.
local function deferFirstRefit(dock)
    if dock.refitArmed then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    local armed = pcall(timer.After, 0, function() pcall(UI.ScanSurfaceRefresh) end)
    if not armed then return false end
    dock.refitArmed = true
    return true
end

local function mount(dock, host)
    local content = buildContent(dock)
    if content == nil then return nil end
    local region = nil
    if type(dock.spec.embed) == "function" and storedMount() ~= "companion" then
        local ok, answered = pcall(dock.spec.embed, host)
        if ok then region = frameOrNil(answered) end
    end
    if region ~= nil then
        dock.mode = "embedded"
        call(content, "SetParent", region)
        call(content, "ClearAllPoints")
        call(content, "SetPoint", "TOPLEFT", region, "TOPLEFT", 0, 0)
        call(content, "SetPoint", "BOTTOMRIGHT", region, "BOTTOMRIGHT", 0, 0)
        -- The reserved region keeps the handle too, so the PANEL'S own frame walk
        -- descends into everything the dock renders inside it. A fence that could not
        -- see the dock's tree would be a fence with a hole exactly where the next
        -- number is going to land.
        region.content = content
        relayoutTabs(content.tabBar, nil)
        placeWell(dock)
        if dock.toggle then call(dock.toggle, "Hide") end
        -- A dock that mounted companion earlier in the session still owns its chrome;
        -- the panel's reserved region is the window here and a second frame around our
        -- tree inside it would be a window inside a window.
        if dock.panel then call(dock.panel, "Hide") end
        -- The sub-tab the player last picked, as the companion branch below keeps it:
        -- Status only on the first visit of the session, when nothing was picked yet.
        local wanted = dock.selected or "status"
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        call(content, "Show")
    else
        dock.mode = "companion"
        -- THE CHROME FIRST, because everything below is measured against it: the body
        -- the content sits in, the inset it clears and the title bar a section's own
        -- title stands down for. A client that would build none of it leaves `panel`
        -- nil and the dock is the bare frame it has always been — degraded, never
        -- absent.
        local panel = ensurePanel(dock)
        local body = panel ~= nil and panelBody(panel) or _G.UIParent
        call(content, "SetParent", body)
        call(content, "ClearAllPoints")
        if panel ~= nil then
            local pad = UI.DOCK_BODY_PAD
            call(content, "SetPoint", "TOPLEFT", body, "TOPLEFT", pad,
                -panelTopInset(panel))
            call(content, "SetPoint", "BOTTOMRIGHT", body, "BOTTOMRIGHT", -pad, pad)
            -- The chrome hangs off the content tree as well, so the price fence's
            -- derived walk — which follows non-underscore handles and starts at
            -- `Dock:Content()` — reaches the title bar. A number rendered into a
            -- window's own title is still a number the fence has to classify.
            content.chrome = panel
        end
        relayoutTabs(content.tabBar, { status = true })
        placeWell(dock)
        ensureToggle(dock, host)
        local first = dock.spec.sections[1]
        local wanted = (dock.selected ~= nil and dock.selected ~= "status")
            and dock.selected or first
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        paintPanelTitle(dock)
        -- SIZED LAST, because the size is a reading of what was drawn. `selectTab` is
        -- what builds a surface's container — until it has run, every section answers
        -- the declared floor rather than its own measured content, and a panel sized
        -- before it would be a panel its own content overflows on the first visit.
        anchorCompanion(dock, host)
        deferFirstRefit(dock)
        -- The player's own last answer about this dock, and the reason the stored
        -- field exists: a companion frame the player closed stays closed on the next
        -- visit, with the toggle still there to open it.
        local state = windowState()
        if state ~= nil and state.dockOpen == false then
            showSurface(dock, false)
            dock.host, dock.mode = host, "companion"
            dock.open = false
            handOff(dock, false)
            return dock.mode
        end
        showSurface(dock, true)
    end
    dock.host = host
    dock.open = true
    handOff(dock, true)
    return dock.mode
end

-- The hide edge. The hooked handler READS NOTHING from and WRITES NOTHING to the
-- Blizzard frame — it hides OUR frame and returns — which is the whole difference
-- between this and writing into a table Blizzard's own code reads. The shipped addon
-- already hooks Blizzard frames' scripts in three places (Bags.lua's ContainerFrame,
-- Tooltip.lua's GameTooltip, AuctionTab.lua's tab button) and none has produced a
-- taint report in the product's life.
local function hookHost(dock, host)
    if dock.hooked == host then return true end
    local wire = host.HookScript
    if type(wire) ~= "function" then
        -- A client that cannot be hooked keeps the manual toggle and the hide event;
        -- it does not lose the dock. Recorded rather than silent, so the Settings
        -- section can name what this client did without.
        dock.hookRefused = true
        return false
    end
    if not pcall(wire, host, "OnHide", function() hostGone(dock) end) then
        dock.hookRefused = true
        return false
    end
    dock.hooked = host
    return true
end

-- ── The dock object ─────────────────────────────────────────────────────────

function Dock:Mode() return self.mode end
function Dock:Content() return self.content end
function Dock:Host() return self.host end
function Dock:Side() return self.side end
function Dock:Toggle_() return self.toggle end
-- The frame the toggle is parented to, published so a case can state WHOSE `Tabs`
-- array a `parentArray` template grew rather than inferring it from a parent chain.
function Dock:ToggleHolder() return self.toggleHolder end
-- The chrome the companion mount built, and how tall the last mount made it.
function Dock:Panel() return self.panel end
-- Re-measure a mounted companion dock against what its surfaces are drawing NOW. A
-- no-op for the embedded mount, which is sized by the panel's reserved region.
function Dock:Refit()
    if self.mode ~= "companion" or self.host == nil then return false end
    return anchorCompanion(self, self.host) ~= nil
end
function Dock:Height() return self.height end
function Dock:Width() return self.width end
-- THE TALLEST COMPANION THE OVERLAP RUNG STARTS UNDER THE CORNER'S CONTROLS (the
-- host's close button, the minimap, the launcher), as the rung itself reads them
-- (`overlapReadings`): from one gap under the lowest of them down to the floor, which
-- the legacy house's action row and a tab row reaching the column lower. A panel
-- taller than this goes back up over them. Published for a surface that holds its
-- compact height under the corner (Shopping's own room estimate took the floor as the
-- screen's bottom gap, which is exact on the modern house and not on the legacy one).
-- In UIParent's units, the whole panel's height, chrome included; nil while the dock
-- has no host or the screen cannot be measured.
function Dock:CornerRoom(width)
    if self.host == nil then return nil end
    local w = tonumber(width) or tonumber(self.width) or UI.DOCK_COMPANION_WIDTH
    local read = overlapReadings(self, self.host, w)
    if read == nil then return nil end
    local room = read.floor - read.clear
    if room < 0 then room = 0 end
    return room
end
-- The mode a section was last laid out in ("compact" | "wide"), or nil before its build.
function Dock:LayoutMode(id) return self.modes[id] end
function Dock:CloseButton() return self.closeButton end
-- Whether the chrome carries a title bar of its own, so a surface does not draw the
-- same words a second time inside its own body.
function Dock:HasTitleBar()
    if self.panel == nil or type(UI.NativeTitleRegion) ~= "function" then return false end
    return UI.NativeTitleRegion(self.panel) ~= nil
end
-- Whether the last mount found Blizzard's own tab row to follow, published so the
-- suite can tell the two placements apart without re-deriving the detection.
function Dock:ToggleFollowsTabRow() return self.toggleAfterTab == true end
function Dock:IsOpen() return self.open == true end
function Dock:Selected() return self.selected end
function Dock:Retries() return self.retries or 0 end
function Dock:HookRefused() return self.hookRefused == true end
function Dock:IsWired() return self.wired == true end

-- The dock's own surface list, for a dock whose sections the window's registry does
-- not gate. See `surfaceEntry` for why the two registries are separate.
function Dock:AddSurface(id, entry)
    if not self.spec.ownSurfaces then return false end
    if type(id) ~= "string" then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function" then return false end
    local declared = false
    for _, known in ipairs(self.spec.sections) do
        if known == id then declared = true break end
    end
    if not declared then return false end
    self.surfaces[id] = entry
    if self.frames and self.frames[id] then paintSurface(self, id) end
    return true
end

function Dock:Surface(id) return surfaceEntry(self, id) end

function Dock:Select(id)
    if self.content == nil then return false end
    if self.content.tabBar == nil then return selectTab(self, id) end
    return (pcall(self.content.tabBar.Select, self.content.tabBar, id)) and true or false
end

function Dock:Hide()
    showSurface(self, false)
    self.open = false
    handOff(self, false)
    return true
end

function Dock:Show()
    local ok, host = pcall(self.spec.host)
    if not ok or host == nil then return false end
    local mounted = mount(self, host) ~= nil
    -- A dock the player opens by hand was hidden through the show edge's own repaint,
    -- so the scan section is brought current here — and its countdown, which only a
    -- section on screen arms, starts now.
    if mounted then UI.ScanSurfaceRefresh() end
    return mounted
end

-- The player's own toggle, and the ONE place the stored preference is written: a
-- restore is not a change the player made, so nothing else in this file writes it.
function Dock:Toggle()
    local opening = not self:IsOpen()
    if type(UI.SaveWindowState) == "function" then
        pcall(UI.SaveWindowState, { dockOpen = opening }, true)
    end
    if opening then return self:Show() end
    return self:Hide()
end

-- The show edge, with the single bounded retry (rule 5). `deferred` marks the retry
-- so an absent host cannot arm an unbounded chain.
function Dock:Open(deferred)
    if not shellEnabled() then return nil end
    local ok, host = pcall(self.spec.host)
    if not ok then return nil end
    if host == nil then
        if deferred or self.retryArmed then return nil end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then return nil end
        -- The flag is armed only once the call it guards has RETURNED, and the arm is
        -- pcall'd: set before it, a raise out of C_Timer.After would latch the flag
        -- and the session's ONE retry would be lost. The same shape AuctionTab.lua's
        -- ensureTab uses, and for the same reason.
        local armed = pcall(timer.After, 0, function()
            pcall(self.Open, self, true)
        end)
        if armed then
            self.retryArmed = true
            self.retries = (self.retries or 0) + 1
        end
        return nil
    end
    hookHost(self, host)
    return mount(self, host)
end

-- Wire the edges. NOTHING is built here: a player who never opens the host window
-- pays for one listener and no frames.
--
-- The hide event is claimed through the fan-out ONLY where nothing already holds it.
-- `Scanner.lua` claims AUCTION_HOUSE_CLOSED with a BARE `RegisterEvent` on
-- Vanilla/TBC/Mists and WoW Forever — including on a modern-generation realm,
-- where the companion mount is the one in use — so a fan-out registration there
-- would silently replace the scanner's crawl teardown. The probe is for the
-- scanner's OWN handler by name, exactly as `OwnedAuctions.lua` already does it:
-- every addon file loads long before OnEnable wires the collectors, so its absence
-- is proof the file did not ship on this client.
function Dock:Init()
    if not shellEnabled() then return false end
    local spec = self.spec
    -- A PRIVATE FRAME for the merchant and bank docks. Their show events are already
    -- claimed by bare AceEvent registrations (Inventory.lua's BANKFRAME_OPENED handler,
    -- which `/bbb` status and the collectors read as the registered callback), and a
    -- fan-out registration re-asserts the AceEvent callback as the dispatcher — it
    -- would take the event away from the file that holds it on every client where the
    -- location sweep has not already adopted it. A frame of our own hears the event
    -- beside them and takes nothing.
    if spec.privateEvents then
        if self.eventFrame == nil then
            local create = _G.CreateFrame
            if type(create) ~= "function" then return false end
            local ok, frame = pcall(create, "Frame")
            if not ok or type(frame) ~= "table" or type(frame.SetScript) ~= "function" then
                return false
            end
            frame:SetScript("OnEvent", function(_, event)
                local method = event == spec.showEvent and spec.showMethod
                    or (event == spec.hideEvent and spec.hideMethod) or nil
                local fn = method and BBB[method] or nil
                if type(fn) == "function" then pcall(fn, BBB, event) end
            end)
            self.eventFrame = frame
        end
        local frame = self.eventFrame
        local wired = pcall(frame.RegisterEvent, frame, spec.showEvent)
        if spec.hideEvent ~= nil then pcall(frame.RegisterEvent, frame, spec.hideEvent) end
        self.wired = wired and true or false
        return self.wired
    end
    if type(BBB.AddEventListener) ~= "function" then return false end
    -- Each registration in its own pcall: `AddEventListener` ends in a bare AceEvent
    -- registration, which RAISES on an event the client does not publish, and a
    -- client missing the hide edge must not cost us the show edge.
    local wired = pcall(BBB.AddEventListener, BBB, spec.showEvent, spec.showMethod,
        spec.priority)
    if spec.hideEvent ~= nil and spec.hideMethod ~= nil then
        local claimed = spec.hideClaimedBy ~= nil and BBB[spec.hideClaimedBy] ~= nil
        if not claimed then
            pcall(BBB.AddEventListener, BBB, spec.hideEvent, spec.hideMethod,
                spec.priority)
        end
    end
    self.wired = wired and true or false
    return self.wired
end

function UI.Dock(id, spec)
    if type(id) ~= "string" then return nil end
    if type(spec) ~= "table" or type(spec.host) ~= "function" then return nil end
    if type(spec.showEvent) ~= "string" or type(spec.showMethod) ~= "string" then
        return nil
    end
    if docks[id] ~= nil then return docks[id] end
    local dock = setmetatable({
        id = id,
        spec = {
            host = spec.host,
            embed = type(spec.embed) == "function" and spec.embed or nil,
            showEvent = spec.showEvent,
            showMethod = spec.showMethod,
            hideEvent = type(spec.hideEvent) == "string" and spec.hideEvent or nil,
            hideMethod = type(spec.hideMethod) == "string" and spec.hideMethod or nil,
            hideClaimedBy = type(spec.hideClaimedBy) == "string" and spec.hideClaimedBy
                or nil,
            priority = tonumber(spec.priority) or UI.DOCK_PRIORITY,
            sections = type(spec.sections) == "table" and spec.sections or {},
            sectionsAt = type(spec.sectionsAt) == "function" and spec.sectionsAt or nil,
            statusTab = spec.statusTab == true,
            ownSurfaces = spec.ownSurfaces == true,
            privateEvents = spec.privateEvents == true,
        },
        surfaces = {},
        -- The layout mode each built section was last handed (`applyLayout`).
        modes = {},
        retries = 0,
    }, Dock)
    docks[id] = dock
    return dock
end

function UI.DockById(id) return docks[id] end

-- Every dock this session built, by id. Published for the suite and for `/bbb
-- verify`'s readout; a caller that mutates it gets its own copy of nothing useful,
-- because the table it walks is rebuilt per call.
function UI.DockIds()
    local out = {}
    for id in pairs(docks) do out[#out + 1] = id end
    table.sort(out)
    return out
end

-- ── The four instances ──────────────────────────────────────────────────────
--
-- The auction house is the one this story mounts. The other three are declared with
-- the same contract so the logistics surfaces mount into it rather than growing a
-- second implementation of the pattern; their surfaces and their `Init()` belong to
-- the stories that own those files.
--
-- The taint argument in rule 4 is scoped to the auction house: `MailFrame`,
-- `MerchantFrame` and `BankFrame` carry no protected purchase path, so the reason
-- for refusing a Blizzard tab there does not apply — which is why they take the
-- ordinary companion mount and declare no embed function at all.
function UI.AHDock()
    return UI.Dock("auction", {
        host = HOSTS.auction,
        embed = function() return panelRegion() end,
        showEvent = "AUCTION_HOUSE_SHOW",
        showMethod = "OnAuctionDockShow",
        hideEvent = "AUCTION_HOUSE_CLOSED",
        hideMethod = "OnAuctionDockClosed",
        hideClaimedBy = "OnAuctionHouseClosed",
        priority = UI.DOCK_PRIORITY,
        -- THE SCAN TAB GOES FIRST, and only where the replicate lane is this client's
        -- scan (`ahSections`: WoW Forever, and MoP Classic on the modern house). First
        -- because it is the one section here that needs nothing from the site — the
        -- other three are workflow surfaces with nothing to show until a plan is
        -- resident — and `mount` selects `sections[1]` on the companion mount, so
        -- first is also what the player is looking at when the dock opens.
        --
        -- Asked HERE rather than at file scope: this function is reached from
        -- `BBB:InitAHDock`, which Core calls at OnEnable, and a list latched while
        -- this FILE loaded would predate the client's own identity by the whole
        -- bootstrap.
        --
        -- AND ASKED AGAIN AT THE BUILD, which is the half OnEnable cannot supply. This
        -- paragraph used to say the interface number is settled by the time Core calls
        -- in; `Constants.lua` says otherwise in so many words — a client that does not
        -- answer `GetBuildInfo` at load leaves `BBB.INTERFACE` nil and
        -- `GetGameVersion()` answering `classic-era` until a later ask succeeds, which
        -- is a state that file carries a whole repair seam for. `UI.Dock` memoises by
        -- id, so this answer is the spec's for the session; `sectionsAt` is the one
        -- `buildContent` re-asks before it turns sections into tabs. Both spellings are
        -- the same function, so on the five non-Forever flavors — and on a Forever
        -- client that answered normally — the two answers are the same list.
        sections = ahSections(),
        sectionsAt = ahSections,
        statusTab = true,
    })
end

function UI.MailDock()
    return UI.Dock("mail", {
        host = HOSTS.mail,
        showEvent = "MAIL_SHOW",
        showMethod = "OnMailDockShow",
        hideEvent = "MAIL_CLOSED",
        hideMethod = "OnMailDockClosed",
        priority = UI.DOCK_PRIORITY,
        sections = { "mail" },
        ownSurfaces = true,
        -- On a private frame, like the merchant's and the bank's: MAIL_SHOW is heard
        -- by files that hold it already (the Dashboard's mailbox reading among them),
        -- and a fan-out registration would take it from whichever holds it bare.
        privateEvents = true,
    })
end

-- The merchant's and the bank's docks carry the local-first overhaul's surfaces
-- (owner 2026-09-25): VendorHistory.lua's "this visit" and its warning, and
-- Warehouse.lua's move list with the one press that works through it. Both hear
-- their windows on a private frame (see `Dock:Init`).
function UI.MerchantDock()
    return UI.Dock("merchant", {
        host = HOSTS.merchant,
        showEvent = "MERCHANT_SHOW",
        showMethod = "OnMerchantDockShow",
        hideEvent = "MERCHANT_CLOSED",
        hideMethod = "OnMerchantDockClosed",
        priority = UI.DOCK_PRIORITY,
        sections = { "vendor" },
        ownSurfaces = true,
        privateEvents = true,
    })
end

function UI.BankDock()
    return UI.Dock("bank", {
        host = HOSTS.bank,
        showEvent = "BANKFRAME_OPENED",
        showMethod = "OnBankDockShow",
        hideEvent = "BANKFRAME_CLOSED",
        hideMethod = "OnBankDockClosed",
        priority = UI.DOCK_PRIORITY,
        sections = { "warehouse" },
        ownSurfaces = true,
        privateEvents = true,
    })
end

-- ── The addon's edges ───────────────────────────────────────────────────────
--
-- One pair per dock, because the Collectors fan-out dispatches to a METHOD NAME on
-- the addon table: a shared handler would have to ask which window opened, and the
-- event already answered that.

function BBB:OnAuctionDockShow()
    local dock = UI.AHDock()
    if dock == nil then return false end
    -- The visit's start, for the scan section's verdict (`verdictIsThisVisits`); ahead
    -- of the mount, whose first paint already asks.
    markVisit()
    local mode = dock:Open()
    -- BRING THE SCAN SECTION CURRENT AT EVERY VISIT. Its frames are built once and the
    -- lane's own announcement repaints them from then on, so the ONE moment they can
    -- be stale is the second auctioneer of a session: the surface still holds the
    -- verdict of the last visit until that visit's successor produces an event. A
    -- no-op on every flavor but Forever, where no scan view is mounted at all.
    UI.ScanSurfaceRefresh()
    return mode ~= nil
end

function BBB:OnAuctionDockClosed()
    local dock = UI.DockById("auction")
    if dock == nil then return false end
    return hostGone(dock)
end

function BBB:OnMailDockShow()
    local dock = UI.DockById("mail")
    if dock == nil then return false end
    return dock:Open() ~= nil
end

function BBB:OnMailDockClosed()
    local dock = UI.DockById("mail")
    if dock == nil then return false end
    return hostGone(dock)
end

function BBB:OnMerchantDockShow()
    local dock = UI.DockById("merchant")
    if dock == nil then return false end
    return dock:Open() ~= nil
end

function BBB:OnMerchantDockClosed()
    local dock = UI.DockById("merchant")
    if dock == nil then return false end
    return hostGone(dock)
end

function BBB:OnBankDockShow()
    local dock = UI.DockById("bank")
    if dock == nil then return false end
    return dock:Open() ~= nil
end

function BBB:OnBankDockClosed()
    local dock = UI.DockById("bank")
    if dock == nil then return false end
    return hostGone(dock)
end

-- Called once from Core:OnEnable, on every flavor.
--
-- ONE SIDE EFFECT IS WORTH STATING, because Collectors.lua treats listener counts as
-- a maintained fact: this file ships in every TOC and joins the
-- AUCTION_HOUSE_SHOW fan-out at priority 40 on every one of them, behind the post
-- lane. On Retail, where no scanner loads, whichever lane registers first creates
-- that list and so seeds `OnAuctionHouseModernCue` there; the cue is behaviourally
-- inert (it returns early where `IsAuctionHouseScannable` is absent, and Scanner.lua
-- does not load on that client), and the suite pins the list's order explicitly.
function BBB:InitAHDock()
    local dock = UI.AHDock()
    if dock == nil then return false end
    local wired = dock:Init()
    self:InitLogisticsDocks()
    return wired
end

-- The merchant, bank and mail docks, each with the one surface its owning file
-- builds. Feature-detected: a build without VendorHistory.lua, Warehouse.lua or a
-- published mail builder mounts no dock over that window, which is exactly what those
-- windows had before. Answers how many were wired.
function BBB:InitLogisticsDocks()
    local wired = 0
    for _, pair in ipairs({
        { dock = UI.MerchantDock, surface = "VendorDockSurface", id = "vendor" },
        { dock = UI.BankDock, surface = "WarehouseDockSurface", id = "warehouse" },
        -- The mailbox, the one host window of the four with no dock beside it: it
        -- mounts the moment the file that owns the mail pane publishes its builder,
        -- and is exactly what the mailbox had before until then.
        { dock = UI.MailDock, surface = "MailDockSurface", id = "mail" },
    }) do
        local build = self[pair.surface]
        if type(build) == "function" then
            local okEntry, entry = pcall(build, self)
            local dock = pair.dock()
            if okEntry and type(entry) == "table" and dock ~= nil then
                dock:AddSurface(pair.id, entry)
                if dock:Init() then wired = wired + 1 end
            end
        end
    end
    return wired
end
