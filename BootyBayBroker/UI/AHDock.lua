-- UI/AHDock.lua — the dock: our surfaces beside a Blizzard window. `UI.Dock(id, spec)`
-- is the generic factory (auction house, merchant, bank), every host
-- feature-detected at call time and never derived from the flavor; the auction
-- generation comes only from `BBB:AuctionGeneration()`. One content tree, three mounts:
-- embedded in the legacy panel's reserved region, a pane inside the modern house where
-- UI/AHPane.lua loaded (Retail and WoW Forever), or a companion frame. This file calls
-- no `PanelTemplates_` function and writes into no frame it does not own, since a taint
-- there breaks the player's own protected purchases; everything the pane does to the
-- house is UI/AHPane.lua's, under its own contract. This file renders no market figure
-- and no task number.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped UI file already uses.
local label = BBB.LocaleLabel

-- ── Named quantities ────────────────────────────────────────────────────────
--
-- The companion's COMPACT width: the legacy AuctionFrame is 832 px against the
-- smallest supported 1024-wide UIParent, so a column over ~380 cannot sit beside it at
-- scale 1. A wider registered minimum takes the screen-bound overlap fallback.
UI.DOCK_COMPANION_WIDTH = 380
-- The gap between the host's edge and ours, on whichever side we land.
UI.DOCK_COMPANION_GAP = 4
-- Our place in the Collectors fan-out ("lower runs first; equal priorities keep
-- registration order"): Scanner 0, OwnedAuctions 10, AuctionTab 20, the modern cue 30
-- (Collectors.lua seeds it), this 40, last, so every collector has had its turn.
UI.DOCK_PRIORITY = 40
-- The FALLBACK spacing between two bottom tabs, for a row this client will not let us
-- measure: Blizzard's Classic rhythm (SellTab and AuctionsTab anchored at x = -15, the
-- Classic caps overlapping). The modern row is re-anchored at x = 3 by
-- `PanelTemplates_AnchorTabs` with no overlap, so the real rhythm is MEASURED at mount
-- (`tabRowGap`).
UI.DOCK_TAB_OVERLAP = 15
-- How far above the HOST our toggle draws when its tab row cannot be read
-- (`liftToggle` reads the row): every Blizzard tab family lifts itself four levels at
-- load (`PanelTabButtonMixin:OnLoad`), so the row sits at host + 5. +2 is the floor that
-- clears the host itself.
UI.DOCK_TOGGLE_LEVEL_LIFT = 2
-- The height Blizzard's panel templates reserve above their content, from their XML:
-- `DefaultPanelBaseTemplate`'s TitleContainer is 20 tall at y = -1 and every real
-- `Inset` starts at y = -26. A body starting at 0 is drawn through the title.
UI.DOCK_TITLE_BAR = 26
-- Where those templates lay their own ground inside the metal (`DefaultPanelBaseTemplate`'s
-- `Bg` anchors): the companion's well ground stands on exactly that rect, so the kit reads
-- as a panel set into a Blizzard window rather than flat controls on its rock.
UI.DOCK_TEMPLATE_GROUND = { left = 6, top = -21, right = -2, bottom = 2 }
-- The breathing room between the panel's own edge (or its inset's) and our content.
UI.DOCK_BODY_PAD = 12
-- The legacy well's inset: inside the panel's 736 x 332 well the dock is ONE ground with
-- the tab row and the pane on it, every edge one `lg` step in.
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
-- Resolvers holding their literal key and fallback (the shape test_locales reads). The
-- surface captions apply only until the surface registers: a registered surface's own
-- `tabKey`/`tabFallback` (UI.RegisterDockSurface) WINS, so its sidebar row and dock tab
-- use one word.
local TEXT = {
    status = function() return label("UI_DOCK_TAB_STATUS", "Status") end,
    -- Forever's own tab, and the only one of these whose surface this file
    -- draws. See the scan section below for why it is here rather than registered.
    scan = function() return label("UI_DOCK_TAB_SCAN", "Scan") end,
    shopping = function() return label("UI_DOCK_TAB_SHOPPING", "Shopping") end,
    auctioning = function() return label("UI_DOCK_TAB_AUCTIONING", "Auctioning") end,
    cancel = function() return label("UI_DOCK_TAB_CANCEL", "Cancel scan") end,
    watch = function() return label("UI_DOCK_TAB_WATCH", "Watch") end,
    -- The companion mount's toggle. It carries the ADDON'S name rather than a verb
    -- because it is drawn beside Blizzard's own tab row, where every neighbour is a
    -- noun the player reads as a place; the key is named for where the button puts
    -- the lists rather than for the word on it.
    toggle = function() return label("UI_DOCK_IN_AH", "BootyBayBroker") end,
    -- The same toggle on the LEGACY row, which already ends in our own "BootyBay" tab
    -- (AuctionTab.lua): named for what it opens, so two tabs never share a name.
    toggleLegacy = function() return label("UI_DOCK_IN_AH_LEGACY", "Buying and selling") end,
}

-- The (key, fallback) pairs UI.Button captions through (Widgets.lua owns the one
-- SetText): duplicated from the resolvers above and pinned against them in
-- test_ui_ahdock.
local CAPTION = {
    status = { "UI_DOCK_TAB_STATUS", "Status" },
    scan = { "UI_DOCK_TAB_SCAN", "Scan" },
    shopping = { "UI_DOCK_TAB_SHOPPING", "Shopping" },
    auctioning = { "UI_DOCK_TAB_AUCTIONING", "Auctioning" },
    cancel = { "UI_DOCK_TAB_CANCEL", "Cancel scan" },
    watch = { "UI_DOCK_TAB_WATCH", "Watch" },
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
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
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
-- Each a call-time feature detection over a GLOBAL the client publishes when it loads
-- the window's addon; none asks the flavor, none is cached (a merchant frame missing at
-- login exists at the first merchant).
local HOSTS = {
    -- Two frames, and the generation says which is live. `unknown` prefers the modern
    -- frame where one exists, else whatever is there: the dock issues no auction-house
    -- call, so an unknown generation costs the surfaces their adapters, not the dock.
    auction = function()
        local generation = auctionGeneration()
        if generation == "legacy" then return frameOrNil(_G.AuctionFrame) end
        if generation == "modern" then return frameOrNil(_G.AuctionHouseFrame) end
        return frameOrNil(_G.AuctionHouseFrame) or frameOrNil(_G.AuctionFrame)
    end,
    merchant = function() return frameOrNil(_G.MerchantFrame) end,
    -- Retail restructured banking and Classic never had a warband bank, so BOTH
    -- names are probed and the character bank is preferred where a client publishes
    -- it: that is the window a move task is anchored to on every flavor, and the
    -- warband panel is the one that only sometimes exists.
    bank = function()
        return frameOrNil(_G.BankFrame) or frameOrNil(_G.AccountBankPanel)
    end,
}

-- ── The reserved region on the legacy panel ─────────────────────────────────
--
-- `BBB:AuctionPanelDock()`, AuctionTab.lua's one contract with this file: the panel's
-- reserved child frame, or nil (no panel on Retail, WoW Forever, or before it built).
local function panelRegion()
    if type(BBB.AuctionPanelDock) ~= "function" then return nil end
    local ok, region = pcall(BBB.AuctionPanelDock, BBB)
    if not ok then return nil end
    return frameOrNil(region)
end

-- ── The stored preference ───────────────────────────────────────────────────
--
-- `auto` lets the generation decide; `companion` is the player asking for a separate
-- window. "embedded" is never stored (Window.lua's `DOCK_MOUNTS`): where the dock
-- embeds is a fact about the client, not a preference.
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

-- The pane mount's own steps (UI/AHPane.lua does the house's part), kept in one table:
-- this file sits near the 200-local ceiling.
local PANE = {}

-- A reading off a frame the CLIENT owns (the house, its tabs and close button, the
-- library's tabs) may come back a SECRET: `type` answers its real type, and any
-- comparison, arithmetic or truth test of one raises. `issecretvalue` names one and is
-- asked before anything else reads the value, so a secret reading is an unreadable one:
-- `PANE.read` refuses it as `call` refuses a raise, `PANE.field` answers nil.
function PANE.secret(value)
    local test = rawget(_G, "issecretvalue")
    if type(test) ~= "function" then return false end
    local ok, answer = pcall(test, value)
    if not ok or answer then return true end
    return false
end

function PANE.read(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok or PANE.secret(value) then return false end
    if value == nil then return true end
    return value
end

function PANE.field(object, name)
    local value = field(object, name)
    if PANE.secret(value) then return nil end
    return value
end

-- WHERE THE PLAYER DROPPED EACH DOCK, kept across sessions in the saved window state's
-- `dockPlaces`: one place a dock, the chrome's top-left as an offset from the host's
-- top-right, with the name of the host it was dropped beside, which is the only host it is
-- read beside. Only the hosts `HOSTS` answers are kept, so the field stays this size.
PANE.PLACE_HOSTS = {
    auction = { AuctionHouseFrame = true, AuctionFrame = true },
    merchant = { MerchantFrame = true },
    bank = { BankFrame = true, AccountBankPanel = true },
}

function PANE.placeHost(dock, host)
    local names = type(dock) == "table" and PANE.PLACE_HOSTS[dock.id] or nil
    local name = names ~= nil and PANE.read(host, "GetName") or nil
    if type(name) ~= "string" or not names[name] then return nil end
    return name
end

-- An offset on whole units inside the window's own bound (UI/Window.lua's clampOffset).
function PANE.offset(value)
    local limit = tonumber(UI.WINDOW_MAX_OFFSET) or 4096
    return math.max(-limit, math.min(limit, math.floor(value + 0.5)))
end

-- Every kept place a reader takes whole, by dock id, and whether `id` holds a cell there at
-- all (a garbled one included). Read as stored, whichever build wrote the table.
function PANE.storedPlaces(id)
    local out, held = {}, false
    if type(BBB.ProfileTable) ~= "function" then return out, held end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    local raw = ok and type(section) == "table" and section.dockPlaces or nil
    if type(raw) ~= "table" then return out, held end
    for dockId, names in pairs(PANE.PLACE_HOSTS) do
        local cell = raw[dockId]
        if cell ~= nil and dockId == id then held = true end
        if type(cell) == "table" and names[cell.host] then
            local x, y = BBB.StoredBound(cell.x, nil), BBB.StoredBound(cell.y, nil)
            if x ~= nil and y ~= nil then
                out[dockId] = { host = cell.host, x = PANE.offset(x), y = PANE.offset(y) }
            end
        end
    end
    return out, held
end

-- The kept place for this dock beside `host`, or nil; none while the table is a newer
-- build's, which the shell reads at its shipped values.
function PANE.place(dock, host)
    local name = PANE.placeHost(dock, host)
    local state = windowState()
    if name == nil or state == nil or state.future then return nil end
    local place = PANE.storedPlaces(dock.id)[dock.id]
    if place == nil or place.host ~= name then return nil end
    return place
end

-- Keep a drop for the next session: the player's own drag is the only writer.
function PANE.keepPlace(dock, host, moved)
    local name = PANE.placeHost(dock, host)
    if name == nil or type(UI.SaveWindowState) ~= "function" then return false end
    local places = PANE.storedPlaces(dock.id)
    places[dock.id] = { host = name, x = PANE.offset(moved.x), y = PANE.offset(moved.y) }
    return (pcall(UI.SaveWindowState, { dockPlaces = places }, true))
end

-- Let go of this dock's kept place; nothing is written where none is stored.
function PANE.forgetPlace(dock)
    local places, held = PANE.storedPlaces(dock.id)
    if not held or type(UI.SaveWindowState) ~= "function" then return false end
    places[dock.id] = nil
    return (pcall(UI.SaveWindowState, { dockPlaces = places }, true))
end

-- Whether a host stands on the player's screen (BBB.OnScreen); a client that answers no
-- shown reading keeps its dock.
function PANE.onScreen(host) return BBB.OnScreen(host, true) end

-- The stored field that holds whether THIS dock is open (Window.lua `UI.DOCK_OPEN_FIELD`),
-- or nil for a dock that keeps no answer: one dock's close is never another's.
local function openField(dock)
    local fields = UI.DOCK_OPEN_FIELD
    if type(fields) ~= "table" or type(dock) ~= "table" then return nil end
    return fields[dock.id]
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
-- On WoW Forever and on a MoP realm running the modern house this dock is the ONLY scan
-- surface: AuctionTab.lua hooks the legacy AuctionFrame alone. The section is that
-- panel's sibling: the same verb, the same facts, the same formatters (`ScanAgeText`,
-- `ListingPhrase`). Declared here, not registered: UI.RegisterDockSurface is gated on
-- the sections that also have a sidebar row, and this one has none; `surfaceEntry`
-- looks here first.
--
-- It renders no market figure: every number is a COUNT of listings (the fence's
-- `row_count` class). The gate is read at MOUNT time (`BBB:GetGameVersion()` when
-- UI.AHDock() builds the spec), never at file scope, where the interface number may not
-- be answered yet. Off Forever the lane is decided by `BBB:ReplicateLaneSupported()`,
-- and the scan-fresh window it earns there is FINITE.

local function foreverClient()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- Retail or WoW Forever, where the scan lane waits five minutes for an answer.
local function retailOrForeverClient()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- ── A host kept off the screen ──────────────────────────────────────────────
--
-- Another addon may keep the host shown and out of the player's sight for the whole visit or
-- part of it. On Retail and WoW Forever the dock steps aside then and comes back with the
-- host: the pane selects nothing into the house and stores nothing (and comes back only onto
-- the page that stood as it began to wait), the separate window stands down, and a dock
-- whose spec asks for it (`edge`, the merchant's: its list to sell holds the only Sell
-- press there is) takes the screen-edge rung instead. A script on a frame of ours reads the
-- host every PARK_SECONDS from the show edge to the hide; nothing is hooked on the host. The
-- Classic manifests keep a host off the screen as gone.
PANE.PARK_SECONDS = 0.25

function PANE.parking() return retailOrForeverClient() end

-- The host's own shown flag: true, false, or nil where it is not read plain.
function PANE.flag(host)
    local fn = field(host, "IsShown")
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, host)
    if not ok or PANE.secret(value) or type(value) ~= "boolean" then return nil end
    return value
end

-- Shown by its own flag and off the player's screen.
function PANE.parked(host)
    return host ~= nil and PANE.parking() and PANE.flag(host) == true
        and not PANE.onScreen(host)
end

function PANE.edge(dock, host) return dock.spec.edge == true and PANE.parked(host) end

-- The whole interface hidden (Alt+Z, a cinematic): every host is off the screen and nothing
-- of ours is in sight, so nothing moves, hands off or stores until it returns.
function PANE.screenHidden() return PANE.flag(rawget(_G, "UIParent")) == false end

-- Whether this client's scan lane is the modern house's whole-market replicate: Forever
-- by edition (so a Forever client whose house is unread keeps its tab), else the lane's
-- own predicate.
local function replicateClient()
    if foreverClient() then return true end
    local fn = BBB.ReplicateLaneSupported
    if type(fn) ~= "function" then return false end
    local ok, supported = pcall(fn, BBB)
    return ok and supported == true
end

-- The section lists, each in the order the Classic manifests show it; Retail and WoW
-- Forever show a copy in the order DockTabs.lua keeps (`ahSections`).
local AH_SECTIONS = { "shopping", "auctioning", "cancel" }
local AH_SECTIONS_SCAN = { "scan", "shopping", "auctioning", "cancel" }
-- With Watch's own tab, where Watch loaded and its surface registered.
local AH_SECTIONS_WATCH = { "scan", "shopping", "watch", "auctioning", "cancel" }

-- The dock's tabs that are no window section, by id, each registered by the file that
-- builds its surface.
local DOCK_ONLY = {}

--- A dock tab with no sidebar row (WoW Forever's Watch): true, or false for an id other
--- than "watch", an entry without build/tabKey/tabFallback, or a second, different entry.
function UI.RegisterDockOnlySurface(id, entry)
    if id ~= "watch" then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function"
        or type(entry.tabKey) ~= "string" or type(entry.tabFallback) ~= "string" then
        return false
    end
    if DOCK_ONLY[id] ~= nil then return DOCK_ONLY[id] == entry end
    DOCK_ONLY[id] = entry
    return true
end

-- Asked at call time: a client that did not load Watch's engine has no Watch tab.
local function watchClient()
    return type(BBB.WatchState) == "function" and DOCK_ONLY.watch ~= nil
end

-- One guarded call into DockTabs.lua (Retail and WoW Forever), nil where it is absent.
function PANE.tell(name, ...)
    local model = BBB.DockTabs
    local fn = type(model) == "table" and model[name] or nil
    if type(fn) ~= "function" then return nil end
    local ok, answer = pcall(fn, ...)
    if not ok then return nil end
    return answer
end

-- Which of the lists this client carries. A function rather than a value because the
-- auction dock asks it twice — once for the spec and once at the build that turns
-- sections into tabs; see `resolveSections` for the window between them.
local function ahSections()
    local list = AH_SECTIONS
    if replicateClient() then
        list = watchClient() and AH_SECTIONS_WATCH or AH_SECTIONS_SCAN
    end
    local ordered = PANE.tell("Order", list)
    if type(ordered) == "table" and #ordered == #list then return ordered end
    return list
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

-- Seconds until the whole-market allowance refills, or nil when a scan may be asked for
-- now (`BBB:ReplicateThrottleWait`): inside the window the lane refuses a manual scan,
-- so the button greys rather than print a refusal behind the window.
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

-- The section's own words, as resolvers (the shape test_locales reads). UI.Button
-- captions through a (key, fallback) PAIR, so the two spellings below are duplicated
-- and pinned against each other by the section's suite, as TEXT and CAPTION are.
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
    -- What a live press spends, after its hover on Retail and WoW Forever: the account's
    -- allowance (`allowanceWait`). A greyed press's reason says the rule instead.
    allowance = function()
        return label("UI_DOCK_SCAN_TIP_ALLOWANCE",
            "Your account can run one whole-market scan every 15 minutes.")
    end,
    -- The press that keeps a scan this session reached (`scanCaptured`), and its hover:
    -- `BBB:RequestSync`, the legacy panel's own Sync now, which reloads the interface
    -- from the player's own click. Its caption and hover say what it does, so no line
    -- beside it repeats them.
    save = function() return label("UI_DOCK_SCAN_SAVE", "Reload to save") end,
    saveTip = function()
        return label("UI_DOCK_SCAN_SAVE_TIP",
            "Reloads your interface to save this scan now.")
    end,
    -- Beside that press while a fight greys it.
    combat = function()
        return label("UI_DOCK_SCAN_COMBAT", "In combat: reload once the fight ends.")
    end,
    -- What a scan does for the player on Forever, where the window it opens does not
    -- close: the scan-fresh source prices the tooltip and the bag line on this realm
    -- at once. No window, no figure and no site: a promise about the next scan, said
    -- only until this house has a finished scan (`paintScan`).
    rewardForever = function()
        return label("UI_DOCK_SCAN_REWARD_FOREVER",
            "When a scan finishes, your item tooltips and bags show this"
            .. " realm's prices right away.")
    end,
    -- THE LANE'S OWN SENTENCE for the allowance window, with the minutes filled in: it
    -- is what `/bbb scan` prints in the same state, and one state gets one wording.
    wait = function()
        local wait = replicateWait()
        if wait == nil then return nil end
        return BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
            "One whole-market scan every 15 min: the next in %d min.", waitMinutes(wait))
    end,
    -- The same countdown where Scan now reads the house page by page instead
    -- (`BBB:BrowseWalkOffered`), and the press's hover then. Under the ready title the line
    -- names what the live press does before the wait.
    waitWalk = function()
        local wait = replicateWait()
        if wait == nil then return nil end
        return BBB.FormatLabel("UI_DOCK_SCAN_WAIT_WALK", "\"Scan now\" reads page by page. A"
            .. " whole-market scan is available in %d min.", waitMinutes(wait))
    end,
    tipWalk = function()
        return label("UI_DOCK_SCAN_TIP_WALK", "Reads every item's min buyout page by page, pausing"
            .. " on other tabs. Tooltips add the min buyout only for items already priced. A new"
            .. " search ends the scan and keeps nothing.")
    end,
    -- A count of items, as the walk counts them.
    items = function(n)
        local phrase = BBB.ItemCountPhrase and BBB:ItemCountPhrase(n)
        return phrase or tostring(tonumber(n) or 0)
    end,
    -- The same promise off Forever, in the legacy panel's own words (`AuctionTab.lua`'s
    -- idle hint), because it is the same scan-fresh source on the same lanes.
    reward = function()
        return label("AH_TAB_SCAN_REWARD",
            "When a scan finishes, your item tooltips and bags show this"
            .. " realm's prices right away.")
    end,
    -- The greyed button's reason inside the allowance window: the RULE, without the
    -- minutes, because a hover reason is resolved when the player hovers and the line
    -- above the button already carries the number that moves.
    waitReason = function()
        return label("UI_DOCK_SCAN_WAIT_REASON",
            "The auction house allows one whole-market scan every 15 minutes.")
    end,
    -- The shut lane's two sentences a Reload fixes, by `scanLaneShut`'s rung.
    setup = function()
        -- A desktop app never signed in waits on its sign-in, not on a sync.
        if ask("AppNotSignedIn") == true then
            local text = ask("PolicyUnwrittenText")
            if type(text) == "string" then return text .. "." end
        end
        return label("UI_DOCK_SCAN_POLICY_UNWRITTEN",
            "The desktop app has not set up this install yet. Open it, let it sync, then"
                .. " press Reload.")
    end,
    off = function()
        return label("UI_DOCK_SCAN_SHARING_OFF",
            "Open the BootyBayBroker desktop app, follow its prompts, then press Reload.")
    end,
    -- /bbb status's own sentence for an install whose sweeps are kept here because the
    -- desktop app withholds its market lane (`BBB:SweepKeptHere`): the hover of the open
    -- tab's state title, which names no Reload press since none is drawn. nil elsewhere.
    kept = function()
        if ask("SweepKeptHere") ~= true then return nil end
        if ask("CollectionPolicyUnwritten") == true then
            local text = ask("PolicyUnwrittenText")
            if type(text) == "string" then return text .. "." end
            return label("STATUS_POLICY_UNWRITTEN",
                "The desktop app has not written its settings to this install yet (an addon manager"
                .. " may have replaced AppData.lua); /reload after the desktop app's next sync")
                .. "."
        end
        return label("STATUS_SCAN_SHARING_OFF",
            "Auction scans are not collected; open the BootyBayBroker"
            .. " desktop app and follow its prompts, then /reload") .. "."
    end,
}

local SCAN_PAIR = {
    now = { "UI_DOCK_SCAN_NOW", "Scan now" },
    tip = { "UI_DOCK_SCAN_TIP", "Asks this auction house for every listing"
        .. " at once. Leave the window open until it finishes." },
    waitReason = { "UI_DOCK_SCAN_WAIT_REASON",
        "The auction house allows one whole-market scan every 15 minutes." },
    save = { "UI_DOCK_SCAN_SAVE", "Reload to save" },
    reload = { "UI_STATE_RELOAD", "Reload" },
    saveTip = { "UI_DOCK_SCAN_SAVE_TIP", "Reloads your interface to save this scan now." },
}

-- The section's state line: a title in the player's words over the lane's own
-- sentence, and a glyph in the title's tone (state is never carried by hue alone).
-- One resolver per title, the literal key beside its fallback where the locale
-- scanner reads it; `scanVerdict` hands back the one that applies.
local SCAN_STATE = {
    ready = function() return label("UI_DOCK_SCAN_STATE_READY", "Ready to scan") end,
    -- Over the delivered prices' line, which says no scan is needed (Retail and WoW Forever).
    loaded = function() return label("UI_DOCK_SCAN_STATE_LOADED", "Prices loaded") end,
    running = function() return label("UI_DOCK_SCAN_STATE_RUNNING", "Scanning") end,
    walking = function()
        return label("UI_DOCK_SCAN_STATE_WALKING", "Reading page by page")
    end,
    waiting = function() return label("UI_DOCK_SCAN_STATE_WAITING", "Waiting to scan") end,
    done = function() return label("UI_DOCK_SCAN_DONE", "Scan complete") end,
    partial = function()
        return label("UI_DOCK_SCAN_STATE_PARTIAL", "Scan incomplete")
    end,
    stopped = function() return label("UI_DOCK_SCAN_STATE_STOPPED", "Scan stopped") end,
    walked = function() return label("UI_DOCK_SCAN_STATE_WALKED", "Read page by page") end,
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

-- Is the scan lane OPEN here? The seam the lane opens on (ReplicateScan.lua's
-- `beginVisit`: `ScanSweepAllowed`, standalone installs included), through the
-- accessors, answered as the lane's own sentences. nil when open, else the (key,
-- fallback) refusal and its title: a market no sweep can run on (`HasSweepLane`, which
-- counts the own-sweep markets) is muted (`unavailable`), a lane the player can reopen
-- a warning.
local function scanLaneShut()
    local region = ask("GetUploadRegionKey")
    if not region or ask("HasSweepLane", region) ~= true then
        return "STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region",
            "unavailable"
    end
    if ask("ScanSweepAllowed", region) ~= true then
        -- Which closed state, as Core's `ScanStatusText` asks it: an AppData.lua with no
        -- policy closes the lane while the app is signed in, so "sign in" would be wrong
        -- advice. Only a helper-written install reaches it (standalone is open above).
        -- The dock's own words, which name the Reload press beside them; /bbb status
        -- keeps the chat sentences with their file name and slash command.
        if ask("CollectionPolicyUnwritten") == true then
            if ask("AppNotSignedIn") == true then
                -- The chat sentence carries no full stop; the reason closes it, as the phase does.
                return "STATUS_POLICY_NOT_SIGNED_IN", function()
                    return label("STATUS_POLICY_NOT_SIGNED_IN",
                        "The desktop app has not been signed in yet; sign in to it, then /reload")
                        .. "."
                end, "setup"
            end
            return "UI_DOCK_SCAN_POLICY_UNWRITTEN",
                "The desktop app has not set up this install yet. Open it, let it sync, then"
                    .. " press Reload.",
                "setup"
        end
        return "UI_DOCK_SCAN_SHARING_OFF",
            "Open the BootyBayBroker desktop app, follow its prompts, then press Reload.",
            "off"
    end
    return nil
end

-- Is the house a neutral one the replicate lane scans as its own market
-- (`BBB:NeutralHouseKeyed`, WoW Forever under the desktop app's capability)?
local function neutralKeyed()
    return ask("NeutralHouseKeyed") == true
end

-- Is the house a NEUTRAL one this client does not scan? The scanner's fail-safe reading
-- (`BBB:IsNeutralAuctionHouse`), never re-derived, where the lane does not key that
-- market: both lanes stand down and the section says so.
local function neutralHouse()
    return ask("IsNeutralAuctionHouse") == true and not neutralKeyed()
end

-- Is it a WoW Forever house the scanner's reading cannot name
-- (`BBB:IsUnidentifiedAuctionHouse`)? The lane stands down there as at a neutral house it
-- does not key, and the section says so in the lane's sentence.
local function unnamedHouse()
    return ask("IsUnidentifiedAuctionHouse") == true
end

-- How old the newest delivered price is ("6 m ago"), where the desktop app delivers this
-- install with no scan, on Retail or WoW Forever, away from a goblin house (the delivery
-- is the faction market's), while the delivery holds rows and is no older than
-- HELD_VERDICT_MAX_AGE_SECONDS; else nil. A stamp inside the delivery's clock lead
-- (Bridge.lua observedStamp) reads as now.
local function deliveredAgeText()
    local version = ask("GetGameVersion")
    if version ~= "retail" and version ~= "forever" then return nil end
    if ask("PricesDeliveredWithoutScan") ~= true then return nil end
    if version == "forever" and ask("IsNeutralAuctionHouse") == true then return nil end
    local at, now = ask("DeliveredObservedAt"), ask("ServerNow")
    local maxAge = tonumber(BBB.HELD_VERDICT_MAX_AGE_SECONDS)
    if type(at) ~= "number" or type(now) ~= "number" or not maxAge then return nil end
    if at > now then at = math.floor(now) end
    if now - at > maxAge or ask("HasPrices") ~= true then return nil end
    local age = ask("AgeSinceText", at)
    if type(age) ~= "string" or age == "" then return nil end
    return age
end

-- Would the desktop app's capability alone key this neutral house? WoW Forever, a
-- helper-written install whose desktop app does not yet upload a neutral house
-- (`HelperNeutralHouseScans`), and every other condition the lane keys it on
-- (ReplicateScan.lua `neutralHouseKeyed`): the player's faction readable and a market
-- whose sweeps are uploaded. Only then is updating the desktop app the way to the scan.
local function neutralWantsNewerApp()
    if not foreverClient() or ask("HelperNeutralHouseScans") == true then return false end
    if ask("IsStandalone") ~= false then return false end
    local faction = ask("GetUploadFaction")
    if faction ~= "Alliance" and faction ~= "Horde" then return false end
    local region = ask("GetUploadRegionKey")
    return type(region) == "string" and ask("LocalSweepOnlyMarket", region) == false
        and ask("SweepKeptHere", region) ~= true
end

-- The scanner's refusal sentence at a neutral house, the one `/bbb scan` prints there, as
-- a (key, fallback) pair for the state line and the greyed press alike; where a newer
-- desktop app would scan the house, the dock says so instead.
local function neutralPair()
    if neutralWantsNewerApp() then
        return "UI_DOCK_SCAN_NEUTRAL_UPDATE", "Update the BootyBayBroker desktop app to scan"
            .. " this house; until then, use your faction's auction house."
    end
    return "SCANMSG_NEUTRAL_HOUSE", "Neutral auction houses are not scanned: use your faction's."
end

local function neutralText()
    if neutralWantsNewerApp() then
        return label("UI_DOCK_SCAN_NEUTRAL_UPDATE", "Update the BootyBayBroker desktop app"
            .. " to scan this house; until then, use your faction's auction house.")
    end
    return label("SCANMSG_NEUTRAL_HOUSE", "Neutral auction houses are not scanned: use your faction's.")
end

-- And where that house is scanned as its own market.
local function neutralKeyedText()
    return label("SCANMSG_NEUTRAL_HOUSE_KEYED", "This is a neutral auction house. Its scan is saved"
        .. " separately from your faction's.")
end

-- The server-clock instant THIS visit began, stamped at the dock's show edge. The lane's
-- own listener runs first (priority 10 against 40) and may have opened this visit's
-- record, so a visit in flight moves the stamp back to its own start.
local visitSince = nil

local function markVisit()
    local now = tonumber(ask("ServerNow"))
    if type(ask("ReplicateScanState")) == "table" then
        local last = ask("ReplicateLastVisit")
        local started = type(last) == "table" and tonumber(last.visitStartedAt) or nil
        if started ~= nil and (now == nil or started < now) then now = started end
    end
    visitSince = now
end

-- This house's market key, spelled as the lane's record spells it, or nil.
local function thisHouseKey()
    local region = ask("GetUploadRegionKey")
    local realm
    if neutralKeyed() then
        realm = ask("GetUploadRealmName")
        if type(realm) == "string" then realm = realm .. "-Neutral" end
    else
        -- With no upload realm named, the own scan's key where the realm ladder answers one
        -- (ScanStore.lua OwnScanKey).
        if type(BBB.OwnScanRealm) == "function" and ask("GetUploadRealmName") == nil then
            local own = ask("OwnScanKey")
            if type(own) == "string" then return own end
        end
        realm = ask("GetRealmKey")
    end
    if type(region) ~= "string" or type(realm) ~= "string" then return nil end
    return region .. "/" .. realm
end

-- Is the lane's last verdict this house's to show? `scanner.lastVisit` is account-wide
-- and outlives the session, so a verdict stands only for the house it was reached at
-- (the record's own `key`) and only while it is this market's freshest reading: reached
-- this visit, or inside an allowance window the lane's own answer opened (Scanner.lua's
-- rule for the legacy verdict). Another addon's answer spends the window too
-- (`BBB:ReplicateWindowForeign`), over a record that can be sessions old.
local function recordIsThisHouses(last)
    if type(last) ~= "table" then return false end
    local key = thisHouseKey()
    return key ~= nil and last.key == key
end

local function verdictIsThisVisits(last)
    if not recordIsThisHouses(last) then return false end
    local started = tonumber(last.visitStartedAt)
    if started ~= nil and visitSince ~= nil and started >= visitSince then return true end
    -- A record of another addon's answer read here is the answer that spent the window.
    return replicateWait() ~= nil
        and (ask("ReplicateWindowForeign") ~= true or last.origin == "foreign")
end

-- That reading, for the warning on the tab (UI/ScanTab.lua).
function UI.ScanVerdictStands(last) return verdictIsThisVisits(last) end

-- Did the store take a sweep at this house THIS session? Only that is unwritten until a
-- reload or logout, so only then does Reload to save show. The lane's own reading
-- (`BBB:ReplicateSweepUnsaved`), never the last verdict: a visit the store refused left
-- nothing to save, and a refusal after a stored sweep leaves that sweep unsaved. Not
-- `verdictIsThisVisits` either: the press stays up on every later visit to this house in
-- the session.
local function scanCaptured()
    local key = thisHouseKey()
    return key ~= nil and ask("ReplicateSweepUnsaved", key) == true
end

-- Is the player in combat? `BBB:RequestSync` refuses a reload there (into chat, behind
-- the window), so Save now greys. THE EDGE FIRST, then the lockdown:
-- PLAYER_REGEN_DISABLED fires BEFORE InCombatLockdown answers true, so `fighting` is the
-- edge the combat watch heard (as Window.lua's `combat.fighting`).
local fighting = false

local function inCombat()
    if fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- Is the player's own display switch for `section` on (/bbb tooltip, /bbb bags)? False
-- for every way the preference cannot be read, as Tooltip.lua and Bags.lua read it.
local function priceLineShown(section)
    local preference = ask("ProfileTable", section)
    return type(preference) == "table" and preference.enabled and true or false
end

-- Did the sweep that just settled become what this realm's tooltips and bag line read?
-- The store took it (a refusal keeps the older export), and the scan-fresh source is
-- open on it; never with in-game prices switched off. Answers the sentence naming the
-- lines the player has switched on, or nil. A Retail scan keeps one figure per item, so
-- there the sentence about gear and battle pets follows it.
local function scanPricedText()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED then return nil end
    local outcome = ask("GetLastScanOutcome")
    if type(outcome) ~= "table" or outcome.stored ~= true then return nil end
    -- A neutral house's own market prices nothing on this client.
    if outcome.house ~= nil then return nil end
    if ask("ScanPriceSourceOpen") ~= true then return nil end
    local tooltip, bags = priceLineShown("tooltip"), priceLineShown("bags")
    local priced = nil
    if tooltip and bags then
        priced = label("UI_DOCK_SCAN_PRICED",
            "Your item tooltips and bags now use this scan's prices.")
    elseif tooltip then
        priced = label("UI_DOCK_SCAN_PRICED_TOOLTIPS",
            "Your item tooltips now use this scan's prices.")
    elseif bags then
        priced = label("UI_DOCK_SCAN_PRICED_BAGS", "Your bags now use this scan's prices.")
    end
    if ask("RetailOwnScanMarket") == true then
        local variants = label("SCANMSG_CAPTURE_VARIANTS_UNPRICED",
            "Gear and battle pets are not priced from a scan: their price depends"
            .. " on the exact item.")
        priced = priced and (priced .. " " .. variants) or variants
    end
    return priced
end

-- Under "Scan complete": what the tooltips and the bag line read now, where the store took
-- the sweep (naming only the lines switched on; a sweep the store refused, a larger recent
-- one kept, leaves them on the older one and the title stands alone), and whose request it
-- was where another addon asked.
function SCAN_TEXT.done(last)
    local priced = scanPricedText()
    if last.origin == "foreign" then
        local foreign = label("UI_DOCK_SCAN_FOREIGN",
            "Read from another addon's whole-market scan.")
        priced = priced and (priced .. " " .. foreign) or foreign
    end
    return priced
end

-- The state line: the lane's own sentence for what this house is doing (or last did),
-- the glyph's tone, and the title (nil sentence where the title says it all or another
-- row carries it). A LADDER of resolver calls, never a table of pairs, which
-- test_locales could not read (Core.lua's `LastVisitText` keeps the same rule). An
-- unknown outcome falls to the ready title alone. Tones: a limit of the game or house is
-- muted, a state the player can clear or wait out a warning, danger a refused or
-- abandoned scan. A fourth answer, true, marks the delivered prices' line.
local function scanVerdict()
    local shutKey, shutFallback, shutRung = scanLaneShut()
    if shutKey then
        local tone = shutRung == "unavailable" and "muted" or "warn"
        local said = SCAN_TEXT[shutRung]
        return said and said() or label(shutKey, shutFallback), tone,
            SCAN_STATE[shutRung] or SCAN_STATE.off
    end
    local live = ask("ReplicateScanState")
    if type(live) == "table" then
        if live.read then
            -- The TOTAL carries the noun, through the shared phrase, so "10,185
            -- listings" is grouped and pluralised here exactly as it is in chat.
            local total = BBB.ListingPhrase and BBB:ListingPhrase(live.listingsSeen)
            -- The listings read and answered, past the rows a visit holds too: one still
            -- waiting on its item's data counts once the retry banks it. Grouped as the
            -- total is.
            local answered = live.listingsRead
                and math.max(0, live.listingsRead - (tonumber(live.pending) or 0)) or live.rows
            local read = BBB.GroupDigits(("%.0f"):format(tonumber(answered) or 0))
            -- Between two parts of a list all that has come is read, and no total is known.
            if total and live.more == true then
                return BBB.FormatLabel("UI_DOCK_SCAN_READING_MORE", "Read %s so far. Keep the"
                    .. " auction house open until the scan finishes.",
                    BBB:ListingPhrase(tonumber(answered) or 0)), "info", SCAN_STATE.running
            end
            -- A Retail read is kept only whole, and a close can take its list away; on WoW
            -- Forever a close now would leave listings unread (the lane's keepOpen).
            if total and (live.keepOpen == true
                or ask("RetailOwnScanMarket", live.region) == true) then
                return BBB.FormatLabel("UI_DOCK_SCAN_READING_KEEP_OPEN", "Read %s of %s. Keep"
                    .. " the auction house open until the scan finishes.",
                    read, total), "info", SCAN_STATE.running
            end
            if total then
                return BBB.FormatLabel("UI_DOCK_SCAN_READING", "Read %s of %s.",
                    read, total), "info", SCAN_STATE.running
            end
            return label("UI_DOCK_SCAN_ASKED", "Waiting for the auction house to answer."),
                "info", SCAN_STATE.running
        end
        if live.waitingForThrottle then
            return label("UI_DOCK_SCAN_WAITING",
                "The auction house has not allowed a scan yet."), "warn", SCAN_STATE.waiting
        end
        -- The request is out and nothing has come back: how long this house's last scan took
        -- (UI/ScanTab.lua), else the bound the lane gives up at (ReplicateScan.lua's
        -- answerDeadline, five minutes on Retail and WoW Forever), so a long silence reads as
        -- expected.
        local took = ask("LastScanTook", thisHouseKey())
        if type(took) == "number" then
            return BBB.FormatLabel("UI_DOCK_SCAN_ASKED_TOOK", "Waiting for the auction house."
                .. " Last time it took %d s.", took), "info", SCAN_STATE.running
        end
        if retailOrForeverClient() then
            return label("UI_DOCK_SCAN_ASKED_BOUND_LONG", "Waiting for the auction house to"
                .. " answer. It can take up to five minutes."), "info", SCAN_STATE.running
        end
        return label("UI_DOCK_SCAN_ASKED_BOUND", "Waiting for the auction house to"
            .. " answer. It can take up to two minutes."), "info", SCAN_STATE.running
    end
    -- A page-by-page read under way (BrowseWalk.lua): its count, or what it waits on. A
    -- wait between its own pages (the gate's gap, the client's pace) is reading.
    local walk = ask("BrowseWalkState")
    if type(walk) == "table" then
        local hold = walk.phase == "held" and walk.hold or nil
        if hold == "watch" then
            return label("UI_DOCK_SCAN_WALK_HELD_WATCH", "Paused while Watch searches."),
                "info", SCAN_STATE.walking
        elseif hold ~= nil and hold ~= "gate" and hold ~= "pace" and hold ~= "hidden" then
            return label("UI_DOCK_SCAN_WALK_HELD", "Paused while the auction house is busy."),
                "info", SCAN_STATE.walking
        end
        return BBB.FormatLabel("UI_DOCK_SCAN_WALK_READING", "Read %s so far.",
            SCAN_TEXT.items(walk.keys)), "info", SCAN_STATE.walking
    end
    -- AHEAD OF THE LAST VERDICT: that verdict belongs to another house the player
    -- visited, and the question at a neutral auctioneer is why nothing runs HERE.
    if neutralHouse() then return neutralText(), "muted", SCAN_STATE.neutral end
    if unnamedHouse() then
        return label("SCANMSG_UNIDENTIFIED_HOUSE",
            "Can't tell which auction house this is. Use your faction's."),
            "muted", SCAN_STATE.unavailable
    end
    local last = ask("ReplicateLastVisit")
    -- How this visit's walk ended here: read to the end, handed back to the whole-market
    -- scan by the allowance refilling (BrowseWalk.lua's "free"), stopped with what it read
    -- kept, or stopped with nothing kept (its `kept`), named as a new search's doing where a
    -- browse call it did not send ended it ("replaced"); unless a whole-market scan began here
    -- after it ended, whose verdict is the newer. A page figure draws only beside a figure the
    -- item already has (Tooltip.lua), and the lines say so.
    local walked = ask("BrowseWalkLastVerdict")
    local superseded = type(walked) == "table" and recordIsThisHouses(last)
        and (tonumber(last.visitStartedAt) or 0) >= (tonumber(walked.at) or math.huge)
    if type(walked) == "table" and walked.key ~= nil and walked.key == thisHouseKey()
        and not superseded then
        if walked.complete == true then
            return BBB.FormatLabel("UI_DOCK_SCAN_WALK_DONE", "Read %s. Your tooltips show their"
                .. " min buyout beside the prices you already have.",
                SCAN_TEXT.items(walked.keys)), "ok", SCAN_STATE.walked
        elseif walked.kept == true and walked.reason == "free" then
            return BBB.FormatLabel("UI_DOCK_SCAN_WALK_HANDED_BACK", "Read %s. Your tooltips"
                .. " show their min buyout beside the prices you already have. You can scan the"
                .. " whole market again.",
                SCAN_TEXT.items(walked.keys)), "info", SCAN_STATE.walked
        elseif walked.kept == true then
            return BBB.FormatLabel("UI_DOCK_SCAN_WALK_STOPPED", "Stopped after %s. Your tooltips"
                .. " show their min buyout beside the prices you already have.",
                SCAN_TEXT.items(walked.keys)), "warn", SCAN_STATE.stopped
        elseif walked.reason == "replaced" then
            return label("UI_DOCK_SCAN_WALK_STOPPED_SEARCH", "Stopped by a new search. Nothing"
                .. " from this scan was kept."), "warn", SCAN_STATE.stopped
        end
        return label("UI_DOCK_SCAN_WALK_STOPPED_NONE", "Stopped early; nothing was kept."),
            "warn", SCAN_STATE.stopped
    end
    local reason = verdictIsThisVisits(last) and last.stopReason or nil
    -- What the visit read and priced comes before why it stopped: a house larger than one
    -- upload is still read, and priced, whole.
    local priced = reason ~= nil and last.priced or nil
    if priced == "whole" then
        local withheld = last.withheldItems == nil and 0 or tonumber(last.withheldItems)
        if not withheld or withheld ~= withheld or withheld < 0 or withheld == math.huge then
            -- A count that cannot be read vouches for no item.
            return label("UI_DOCK_SCAN_PARTIAL", "The game could not read some listings."),
                "warn", SCAN_STATE.partial
        end
        if withheld > 0 then
            return BBB.FormatLabel("UI_DOCK_SCAN_ITEMS_UNREAD", "This scan priced everything"
                .. " except %s the game did not load.", SCAN_TEXT.items(withheld)),
                "warn", SCAN_STATE.partial
        end
        local said = SCAN_TEXT.done(last)
        -- An upload that carries fewer listings than were read says how many it carries.
        local shared, read = tonumber(last.sharedRows), tonumber(last.listingsRead)
        local total = read and BBB.ListingPhrase and BBB:ListingPhrase(read)
        if shared and total and shared >= 0 and shared < read then
            local part = BBB.FormatLabel("UI_DOCK_SCAN_SHARED_PART", "The desktop app shares"
                .. " %s of these %s: one upload holds no more.",
                BBB.GroupDigits(("%.0f"):format(shared)), total)
            said = said and (said .. " " .. part) or part
        end
        return said, "ok", SCAN_STATE.done
    elseif priced == "none" then
        -- A read that stopped short priced nothing; the prices before it stand. Only a
        -- read the close cut names the close: one that raised, or a timer the client
        -- refused, stopped with the house open, whenever it closed after.
        local read, seen = tonumber(last.listingsRead), tonumber(last.listingsSeen)
        local total = seen and BBB.ListingPhrase and BBB:ListingPhrase(seen)
        if read and total and read < seen and last.cutByClose == true then
            return BBB.FormatLabel("UI_DOCK_SCAN_CUT_SHORT", "The auction house closed after %s"
                .. " of %s were read, so this scan priced nothing. Keep it open until the scan"
                .. " finishes.", BBB.GroupDigits(("%.0f"):format(read)), total),
                "warn", SCAN_STATE.stopped
        end
        return label("UI_DOCK_SCAN_NOTHING_PRICED", "The scan could not read every listing,"
            .. " so nothing was priced."), "warn", SCAN_STATE.stopped
    end
    if reason == "replicate-complete" then
        return SCAN_TEXT.done(last), "ok", SCAN_STATE.done
    elseif reason == "replicate-empty" then
        -- The house answered with no listings: nothing was read, so never "complete".
        -- The allowance is spent all the same, which the countdown under it says.
        return label("UI_DOCK_SCAN_EMPTY", "The auction house answered with no listings."
            .. " It may not have been ready; scan again when the wait ends."),
            "warn", SCAN_STATE.partial
    elseif reason == "replicate-refused" then
        return label("UI_DOCK_SCAN_REFUSED",
            "The game refused the scan request. Try again after a reload."),
            "danger", SCAN_STATE.stopped
    elseif reason == "no-replicate-api" then
        return label("UI_DOCK_SCAN_NO_API",
            "This version of WoW does not provide the auction house scan call."),
            "muted", SCAN_STATE.unavailable
    elseif reason == "replicate-timeout" then
        -- The sentence ReplicateScan.lua prints for the same timeout, so the two never
        -- give two accounts of one visit.
        if retailOrForeverClient() then
            return label("SCANMSG_ANSWER_TIMEOUT_LONG",
                "No listings arrived in five minutes, so the scan was cancelled."),
                "danger", SCAN_STATE.stopped
        end
        return label("SCANMSG_ANSWER_TIMEOUT",
            "No listings arrived in two minutes, so the scan was cancelled."),
            "danger", SCAN_STATE.stopped
    elseif reason == "throttle-dropped" then
        return label("UI_DOCK_SCAN_DROPPED",
            "The auction house dropped the request. Try again in a few minutes."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-list-gone" then
        -- The lane's own chat sentence for the same ending.
        return label("SCANMSG_LIST_GONE",
            "The auction house stopped answering, so the scan priced nothing."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-cut-short"
        or (reason == "replicate-unresolved" and ask("RetailOwnScanMarket") == true) then
        -- A Retail read that is not whole prices nothing.
        return label("UI_DOCK_SCAN_NOTHING_PRICED", "The scan could not read every listing,"
            .. " so nothing was priced."), "warn", SCAN_STATE.stopped
    elseif reason == "replicate-unresolved" then
        return label("UI_DOCK_SCAN_PARTIAL", "The game could not read some listings."),
            "warn", SCAN_STATE.partial
    elseif reason == "no-consent" then
        -- The market lane moved under the visit (ReplicateScan.lua laneHolds). One that
        -- ended before it was sent ("lane-moved") stands as no scan at all.
        return label("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-row-cap" then
        -- A house larger than one upload whose read the store did not take: no item fitted
        -- the upload whole (chat says the same), or the store's own refusal, which its
        -- chat sentence named.
        if (tonumber(last.rowsBanked) or 0) == 0 then
            return label("SCANMSG_NO_WHOLE_ITEM",
                "No item was read in full; your last saved scan is kept."), "warn",
                SCAN_STATE.partial
        end
        return nil, "warn", SCAN_STATE.partial
    end
    -- Nothing to report and nothing to press: inside the allowance window the lane
    -- will not ask, so the prompt to press would contradict the greyed button. The
    -- countdown row under the title carries the minutes. Where Scan now reads page by
    -- page instead (`BBB:BrowseWalkOffered`) the press is live, and so is the title over it.
    if replicateWait() ~= nil then
        if ask("BrowseWalkOffered") == true then return nil, "info", SCAN_STATE.ready end
        return nil, "warn", SCAN_STATE.waiting
    end
    -- No automatic request comes (Bridge.lua AutoscanEnabled: the install's default or
    -- the player's off), so the line says so over Scan now.
    if ask("AutoscanEnabled") == false then
        -- Where delivered prices already price this house, the line says how fresh they
        -- are and that the scan Scan now offers is not needed, under a title that agrees.
        local delivered = deliveredAgeText()
        if delivered ~= nil then
            return BBB.FormatLabel("UI_DOCK_SCAN_IDLE_DELIVERED", "Updated %s.",
                delivered), "info", SCAN_STATE.loaded, true
        end
        return label("UI_DOCK_SCAN_IDLE_MANUAL", "The automatic scan is off."), "info",
            SCAN_STATE.ready
    end
    -- The title and the press beside it say it all.
    return nil, "info", SCAN_STATE.ready
end

-- The last scan this house banked (the state above is this visit's), or nil where it
-- has none. Both figures off ONE envelope (`GetLastScanAt` / `GetLastScanRows`, twins
-- over one fail-closed key), so a clock and a count never come from two realms. Not
-- "saved": the store reaches disk at the next reload, which Reload to save does. The
-- second answer, true, is this house's scan RECORD, which the reward line also reads.
local function scanLastText()
    local at = ask("GetLastScanAt")
    -- The listings that scan read, which its rows may fall short of (GetLastScanListings).
    local rows = ask("GetLastScanListings")
    if rows == nil then rows = ask("GetLastScanRows") end
    if at == nil or rows == nil then return nil end
    local age = ask("ScanAgeText", at)
    local phrase = BBB.ListingPhrase and BBB:ListingPhrase(rows)
    if type(age) ~= "string" or not phrase then return nil end
    return BBB.FormatLabel("UI_DOCK_SCAN_LAST", "Last scan: %s, %s", age, phrase), true
end

-- Reload to save's hover. Under any title but "Scan complete" (a stop, a wait, a later visit)
-- the scan it keeps is not the one the state line describes, so on Retail and WoW Forever the
-- hover names it by its age (the scan under the key the press is shown for, a goblin house's
-- own where the lane keys it), and says nothing else: the caption there, "Save now (reload)",
-- already says what the press does. Elsewhere, and where that scan has no age, the shared
-- sentence.
local function saveTipText(view)
    if BBB.FIRST_OPEN ~= true then return SCAN_TEXT.saveTip() end
    if type(view) == "table" and view.saveNamesAge == true then
        local age = ask("AgeSinceText", ask("GetLastScanAt", thisHouseKey()))
        if type(age) == "string" and age ~= "" then
            return BBB.FormatLabel("UI_DOCK_SCAN_SAVE_TIP_AGO",
                "Reload or log out to save your scan from %s.", age)
        end
        return SCAN_TEXT.saveTip()
    end
    return nil
end

-- ── The section's layout: one heading, one state line, the facts, one foot ──
--
-- The dock's frame: the heading, a STATE LINE (glyph in the state's tone, a title, the
-- lane's sentence under it), the progress bar while the read is counted, the facts, and
-- the foot: Scan now right-aligned, Save now to its left when there is a scan to save.
-- Each row below in stacking order with the gap it is owed (a spacing token) and whether
-- it hangs under the state title's indent; a hidden row takes no room and no gap.
-- `group` rows are the status the wide layout centres in its well, with the gap and face
-- they take there (`wideGap`, `wideFont`) where those differ.
local SCAN_ROWS = {
    { key = "scanTitle", gap = nil },
    { key = "scanState", gap = "md", group = true },
    { key = "scanPhase", gap = "xs", indent = true, font = "small", group = true,
        wideGap = "sm", wideFont = "body" },
    { key = "scanBar", gap = "sm", indent = true, group = true, wideGap = "md" },
    { key = "scanWait", gap = "sm", indent = true, font = "small", group = true,
        wideGap = "md" },
    { key = "scanLast", gap = "lg", font = "small", group = true },
    -- Said only where no last scan stands, so it opens the facts at their step.
    { key = "scanReward", gap = "lg", font = "small", group = true },
    -- The combat line a fight puts beside the greyed reload press: a step of its own
    -- under the facts, so it never reads as one of them.
    { key = "scanHint", gap = "md", font = "small", note = true },
    { key = "scanNow", gap = "lg", foot = true },
}

-- THE WIDE LAYOUT, on the pane's well, framed as the pane's other tabs are: the heading,
-- one list well under it down to the press row, and in the well one centred status in
-- the kit's state-view order (the state's badge and title in the heading register, its
-- sentence, the bar while a read is counted, then the facts), each line on the well's
-- axis at the state view's measure (`UI.STATE_CENTER_MAX_WIDTH`), the group centred
-- down the well. The presses stand at the section's foot on its own ground, Scan now at
-- the right end, as Shopping's press stands under its list; the combat line takes the
-- row's left.
SCAN_ROWS.WIDE_MEASURE = 540
-- The turning mark's size, in units (`turn`).
SCAN_ROWS.MARK = 14
-- The presses that stand left of Scan now on the wide layout's press row.
SCAN_ROWS.FOOT_PRESSES = { "scanSave", "scanReload" }

-- Every mounted scan view. One per dock in practice, a list because the dock factory
-- promises nothing about how many docks declare the section.
local scanViews = {}

--- The Scan tab as the page-by-page walk reads it (BrowseWalk.lua): `shown`, a mounted
--- section in sight; `foreignTab`, another addon's auction-house tab shown in front of the
--- house. Each reading goes through BBB.PlainValue: a secret one is not in sight, and is a
--- tab in front.
function BBB:ScanSectionView()
    local shown = false
    for _, view in ipairs(scanViews) do
        if BBB.PlainValue(call(view.container, "IsVisible")) == true then shown = true end
    end
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    -- The pane's section stands in the house: a house off the screen shows it to no one.
    if shown and type(dock) == "table" and dock.mode == "pane" and dock.host ~= nil
        and not PANE.onScreen(dock.host) then
        shown = false
    end
    local foreign = false
    local api = UI.AHPane
    if type(api) == "table" and type(api.ForeignTabs) == "function" then
        local ours = PANE.field(PANE.field(dock, "pane"), "frame")
        local ok, tabs = pcall(api.ForeignTabs)
        for _, tab in ipairs(ok and type(tabs) == "table" and tabs or {}) do
            local frame = PANE.field(tab, "frameRef")
            if type(frame) == "table" and frame ~= ours
                and BBB.PlainValue(call(frame, "IsShown")) ~= false then
                foreign = true
            end
        end
    end
    return { shown = shown, foreignTab = foreign }
end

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

-- One row's height, in the face it wears on the well where `wide`. A LABEL is measured,
-- because three of them wrap and no constant here knows how many lines the client folds
-- a sentence into; a FRAME (the heading, the state line, the bar, the press) is its own
-- height.
local function scanRowHeight(cell, row, wide)
    local font = wide and row.wideFont or row.font
    if font ~= nil and type(UI.TextHeight) == "function" then
        local ok, measured = pcall(UI.TextHeight, cell, lineFloor(font))
        if ok and type(measured) == "number" then return measured end
        return lineFloor(font)
    end
    if type(cell.ContentHeight) == "function" then
        local ok, height = pcall(cell.ContentHeight, cell)
        if ok and type(height) == "number" and height > 0 then return height end
    end
    local own = call(cell, "GetHeight")
    if type(own) == "number" and own > 0 then return own end
    return themeRow("regular", 20)
end

-- Whether anchor `i` of `frame` is exactly this one.
function SCAN_ROWS.at(frame, i, point, relativeTo, relativePoint, x, y)
    if type(frame.GetPoint) ~= "function" then return false end
    local ok, p, r, rp, px, py = pcall(frame.GetPoint, frame, i)
    return ok and p == point and r == relativeTo and rp == relativePoint and px == x
        and py == y
end

-- Anchor `frame` by one point, or two where a second is given, unless it already stands
-- exactly there: a re-anchor to the same place moves nothing, yet the client lays the
-- frame and every region hung from it out again, and the wide layout places on every
-- repaint of a running scan. Answers whether it moved.
function SCAN_ROWS.pin(frame, p1, r1, rp1, x1, y1, p2, r2, rp2, x2, y2)
    if type(frame) ~= "table" then return false end
    if call(frame, "GetNumPoints") == (p2 and 2 or 1)
        and SCAN_ROWS.at(frame, 1, p1, r1, rp1, x1, y1)
        and (p2 == nil or SCAN_ROWS.at(frame, 2, p2, r2, rp2, x2, y2)) then
        return false
    end
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", p1, r1, rp1, x1, y1)
    if p2 ~= nil then call(frame, "SetPoint", p2, r2, rp2, x2, y2) end
    return true
end

-- The wide layout's press row, measured and (with `place`) placed at the section's foot:
-- Scan now at its right end, the press beside it to its left, and the combat line from
-- the section's left edge to that press, every part on the row's middle line. As tall
-- as the kit's press row, or as the line where it wraps. Answers the row's height.
function SCAN_ROWS.placeFoot(view, place)
    local container = view.container
    local width = call(container, "GetWidth")
    if type(width) ~= "number" or width <= 0 then width = nil end
    local row = type(UI.ActionBarRowHeight) == "function" and UI.ActionBarRowHeight(width)
        or themeRow("bar", 24)
    local now, hint = container.scanNow, container.scanHint
    local height = row
    if hint ~= nil and call(hint, "IsShown") == true then
        for _, spec in ipairs(SCAN_ROWS) do
            if spec.note then height = math.max(row, scanRowHeight(hint, spec)) end
        end
    end
    if not place then return height end
    local left = now
    SCAN_ROWS.pin(now, "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, (height - row) / 2)
    local step = -themeSpace("sm", 4)
    for _, key in ipairs(SCAN_ROWS.FOOT_PRESSES) do
        local press = container[key]
        SCAN_ROWS.pin(press, "TOPRIGHT", now, "TOPLEFT", step, 0)
        if call(press, "IsShown") == true then left = press end
    end
    SCAN_ROWS.pin(hint, "LEFT", container, "BOTTOMLEFT", 0, height / 2,
        "RIGHT", left, "LEFT", -themeSpace("md", 8), 0)
    return height
end

-- How many lines `cell` folds into at its width, off one line's height.
function SCAN_ROWS.lines(cell, line)
    return math.floor(UI.TextHeight(cell, 0) / line + 0.5)
end

-- A centred sentence's lines balanced as the kit's state view balances its own: where the
-- last line would hold under a quarter of the measure (a word or two alone), the width
-- narrows to the least that keeps the line count, found on the client's own wrap in a
-- few tries and cut nowhere. Answers the width set.
function SCAN_ROWS.balance(cell, measure, font)
    call(cell, "SetWidth", measure)
    if type(UI.TextHeight) ~= "function" or type(UI.TextWidth) ~= "function" then
        return measure
    end
    local line = call(cell, "GetLineHeight")
    if type(line) ~= "number" or line <= 0 then line = lineFloor(font) end
    local count = SCAN_ROWS.lines(cell, line)
    if count < 2 then return measure end
    local whole = UI.TextWidth(cell, 0)
    if whole - (count - 1) * measure > measure / 4 then return measure end
    local lo, hi = math.floor(whole / count), measure
    for _ = 1, 8 do
        if hi - lo <= 1 then break end
        local mid = math.floor((lo + hi) / 2)
        call(cell, "SetWidth", mid)
        if SCAN_ROWS.lines(cell, line) <= count and call(cell, "IsTruncated") ~= true then
            hi = mid
        else
            lo = mid
        end
    end
    call(cell, "SetWidth", hi)
    return hi
end

-- The wide layout, measured and (with `place`) placed: the heading at the section's top
-- left, the well from under it to the press row, the shown `group` rows centred in the
-- well (each line on its axis at the measure, a sentence balanced within it, the
-- state's badge and title together as one line), and the press row. Answers the height
-- the section's content comes to.
function SCAN_ROWS.placeWide(view, place)
    local container = view.container
    local measure = tonumber(UI.STATE_CENTER_MAX_WIDTH) or 440
    local width = call(container, "GetWidth")
    if type(width) == "number" and width > 0 then
        measure = math.max(1, math.min(measure, width - 2 * themeSpace("lg", 12)))
    end
    local state = container.scanState
    if place and state ~= nil and state.title ~= nil then
        local indent = scanIndent()
        local own = type(UI.TextWidth) == "function" and UI.TextWidth(state.title, 0) or 0
        local titleWidth = math.max(1, math.min(math.ceil(own) + 1, measure - indent))
        call(state.title, "SetWidth", titleWidth)
        call(state, "SetWidth", indent + titleWidth)
    end
    -- The shown rows and their offsets, in two lists the view keeps, so a placing builds
    -- no table.
    local cells, offsets = view.wideCells, view.wideOffsets
    if cells == nil then
        cells, offsets = {}, {}
        view.wideCells, view.wideOffsets = cells, offsets
    end
    local count, height = 0, 0
    for i = 1, #SCAN_ROWS do
        local row = SCAN_ROWS[i]
        local cell = container[row.key]
        if row.group and cell ~= nil then
            -- The width first, so a sentence folds at the measure before it is measured.
            local font = row.wideFont or row.font
            if place and font ~= nil then
                SCAN_ROWS.balance(cell, measure, font)
            elseif place and cell ~= state then
                call(cell, "SetWidth", measure)
                if type(cell.FillToWidth) == "function" then pcall(cell.FillToWidth, cell) end
            end
            if call(cell, "IsShown") ~= false then
                if count > 0 then height = height + themeSpace(row.wideGap or row.gap, 8) end
                count = count + 1
                cells[count], offsets[count] = cell, height
                height = height + scanRowHeight(cell, row, true)
            end
        end
    end
    local foot = SCAN_ROWS.placeFoot(view, place)
    local gap, footGap = themeSpace("sm", 4), themeSpace("md", 8)
    if place then
        local well = view.well
        if well ~= nil then
            SCAN_ROWS.pin(well, "TOPLEFT", container.scanTitle, "BOTTOMLEFT", 0, -gap,
                "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, foot + footGap)
            -- One level UNDER the container, re-asserted on every placing: the status's
            -- lines are regions of the container and draw on the well.
            local level = call(container, "GetFrameLevel")
            if type(level) == "number" then
                call(well, "SetFrameLevel", math.max(0, level - 1))
            end
        end
        local half = math.floor(height / 2 + 0.5)
        for i = 1, count do
            SCAN_ROWS.pin(cells[i], "TOP", well or container, "CENTER", 0, half - offsets[i])
        end
    end
    return scanRowHeight(container.scanTitle, SCAN_ROWS[1]) + gap + height
        + 2 * themeSpace("xl", 16) + footGap + foot
end

-- The status's faces for the mount: on the well the state title in the heading register
-- and each `wideFont` row in its face, as the kit's state view sets its title and reason,
-- every line centred; in the companion the faces and the left edge its build gave them.
function SCAN_ROWS.dress(view, wide)
    local container, t = view.container, theme()
    if t ~= nil and type(t.applyFont) == "function" then
        local title = view.state ~= nil and view.state.title or nil
        if title ~= nil then
            pcall(t.applyFont, title, wide and "head" or "body")
            if type(t.color) == "function" then
                local ok, r, g, b, a = pcall(t.color, wide and "text.head" or "text.hi")
                if ok and r ~= nil then call(title, "SetTextColor", r, g, b, a) end
            end
        end
        for _, row in ipairs(SCAN_ROWS) do
            local cell = container[row.key]
            if row.wideFont ~= nil and cell ~= nil then
                pcall(t.applyFont, cell, wide and row.wideFont or row.font)
            end
        end
    end
    for _, cell in ipairs({ view.phase, view.wait, view.last, view.reward }) do
        call(cell, "SetJustifyH", wide and "CENTER" or "LEFT")
    end
end

-- Stack the section's rows from their MEASURED heights and answer the total. One walk
-- for both callers, `contentHeight` (the dock sizing itself) and the repaint, so they
-- agree; `place = false` measures without touching an anchor. The wide layout is
-- `SCAN_ROWS.placeWide`'s.
local function stackScan(container, place)
    if type(container) ~= "table" then return nil end
    local view = nil
    for _, candidate in ipairs(scanViews) do
        if candidate.container == container then view = candidate end
    end
    if view ~= nil and view.mode == "wide" then return SCAN_ROWS.placeWide(view, place) end
    local indent = scanIndent()
    local y, shown = 0, 0
    for i = 1, #SCAN_ROWS do
        local row = SCAN_ROWS[i]
        local cell = container[row.key]
        -- The combat line's row is held, one line at least, while Reload to save stands,
        -- so a fight's line takes room the companion was sized with.
        local held = row.note and call(container.scanSave, "IsShown") == true
        if cell ~= nil and (held or call(cell, "IsShown") ~= false) then
            if shown > 0 and row.gap ~= nil then y = y + themeSpace(row.gap, 8) end
            if place then
                call(cell, "ClearAllPoints")
                if row.foot then
                    call(cell, "SetPoint", "TOPRIGHT", container, "TOPRIGHT", 0, -y)
                    for _, press in ipairs({ container.scanSave, container.scanReload }) do
                        call(press, "ClearAllPoints")
                        call(press, "SetPoint", "TOPRIGHT", cell, "TOPLEFT",
                            -themeSpace("sm", 4), 0)
                    end
                else
                    call(cell, "SetPoint", "TOPLEFT", container, "TOPLEFT",
                        row.indent and indent or 0, -y)
                end
            end
            local height = scanRowHeight(cell, row)
            if held then height = math.max(height, lineFloor(row.font)) end
            y = y + height
            shown = shown + 1
        end
    end
    if shown == 0 then return nil end
    return y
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

-- THE COUNTDOWN'S ONE REPAINT: the allowance window closes on the server's clock with no
-- event, so one timer, armed by the paint that shows the countdown, fires when its
-- minute changes (or the window ends) and re-arms while the window is shut and the
-- section on screen.
local WAIT_TICK_SLACK = 0.5
local waitTick = nil

local function armWaitTick(view, wait)
    if waitTick ~= nil then return false end
    if call(view.container, "IsVisible") ~= true then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    -- The server clock counts whole seconds. Only the timer needs the extra half second.
    local delay = wait - (waitMinutes(wait) - 1) * 60
    local now = tonumber(ask("ServerNow"))
    local token = { due = now and (now + delay) or nil }
    local armed = pcall(timer.After, delay + WAIT_TICK_SLACK, function()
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

-- Whether a scan is out and the house has not answered it yet.
function SCAN_ROWS.unanswered()
    local live = ask("ReplicateScanState")
    return type(live) == "table" and not live.read
end

-- The turning mark in the state badge's place while `turning` (Retail and WoW Forever), as the
-- action bar's wait draws its own (UI/Confirm.lua); a client that turns none keeps the badge.
function SCAN_ROWS.turn(state, turning)
    if state.badge == nil or BBB.FIRST_OPEN ~= true then return end
    local material = UI.Material
    if turning and state.spinner == nil then
        local ok, mark = false, nil
        if type(material) == "table" and type(material.spinner) == "function" then
            ok, mark = pcall(material.spinner, state, { size = SCAN_ROWS.MARK, token = "text.hi",
                point = { "CENTER", state.badge.glyph or state.badge, "CENTER", 0, 0 } })
        end
        state.spinner = ok and type(mark) == "table" and mark.group ~= nil and mark or false
        if state.spinner == false and type(mark) == "table" then pcall(mark.Hide, mark) end
    end
    local up = turning and state.spinner ~= false
    if state.spinner then pcall(state.spinner.SetShown, state.spinner, up) end
    call(state.badge, up and "Hide" or "Show")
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
    local detail, tone, title, delivered = scanVerdict()
    view.detail = detail
    local state = view.state
    if state ~= nil then
        if state.title then pcall(state.title.SetResolver, state.title, title) end
        if state.badge then pcall(state.badge.SetState, state.badge, tone) end
        SCAN_ROWS.turn(state, title == SCAN_STATE.running and SCAN_ROWS.unanswered())
        -- The title answers the pointer only where its hover has something to say.
        local hovers = SCAN_TEXT.kept() ~= nil
        if state._hovers ~= hovers then
            state._hovers = hovers
            if not call(state, "SetMouseMotionEnabled", hovers) then
                call(state, "EnableMouse", hovers)
            end
        end
    end
    showCell(view.phase, view.phaseResolver, detail ~= nil)
    -- The gates, read ONCE for the whole paint, in the order the lane itself refuses:
    -- a shut lane, then a visit already in flight, then a neutral house, then the
    -- allowance window. Each later reading is only asked where every earlier one let a
    -- scan through, so the button and the lines cannot answer two different gates.
    local shutKey, shutFallback, shutRung = scanLaneShut()
    local liveState = shutKey == nil and ask("ReplicateScanState") or nil
    local live = type(liveState) == "table"
    local neutral = shutKey == nil and not live and neutralHouse()
    -- A house the reading cannot name stands down the same way, under its own reason.
    local unnamed = shutKey == nil and not live and not neutral and unnamedHouse()
    local standDown = neutral or unnamed
    -- The last scan banked is the faction house's, and a neutral house is never
    -- scanned: under its verdict the line could only promise a scan that cannot come.
    -- Where the neutral house IS scanned as its own market, the row says that instead,
    -- since the faction house's last scan does not describe this one.
    local keyed = shutKey == nil and neutralKeyed()
    -- This house's scan RECORD (the envelope `scanLastText` reads, never a price): only a
    -- scan that did finish is said.
    local finished = select(2, scanLastText()) == true
    if keyed then
        showCell(view.last, neutralKeyedText, true)
    else
        showCell(view.last, scanLastText, not standDown and finished)
    end
    local wait = nil
    if shutKey == nil and not live and not standDown then wait = replicateWait() end
    -- Over an allowance an answer that read nothing here spent, Scan now reads page by
    -- page: the countdown says so and the press stays live. A walk under way is busy.
    local walking = shutKey == nil and not live and type(ask("BrowseWalkState")) == "table"
    local walkable = wait ~= nil and not walking and ask("BrowseWalkOffered") == true
    view.walkable = walkable
    showCell(view.wait, walkable and SCAN_TEXT.waitWalk or SCAN_TEXT.wait, wait ~= nil)
    -- THE BAR, while the read is counted: the lane's own rows against the listings the
    -- house advertised, or its last scan's where the list still arrives in parts. None without a
    -- share of the lane's: on a first scan it would fill at every part. It draws no number (the
    -- sentence above it carries both), so the price fence's walk has nothing new to classify here.
    if view.bar ~= nil then
        local seen = live and liveState.read and liveState.percent ~= nil
            and tonumber(liveState.listingsExpected or liveState.listingsSeen) or nil
        if seen ~= nil and seen > 0 then
            local answered = liveState.listingsRead
                and math.max(0, liveState.listingsRead - (tonumber(liveState.pending) or 0))
            pcall(view.bar.SetProgress, view.bar, answered or tonumber(liveState.rows) or 0, seen)
            call(view.bar, "Show")
        else
            call(view.bar, "Hide")
        end
    end
    -- What a scan does: never with the kill switch off, never where no scan can run,
    -- and IDLE ONLY (it promises the next press): under the "Ready to scan" title alone,
    -- never beside a wait, a stop, a result or delivered prices, which need no scan. It
    -- names no window on any edition, and it is said only until this house has a
    -- finished scan: once the player has scanned here it explains nothing new.
    local earns = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and shutKey == nil and not standDown
        and not keyed and not live and title == SCAN_STATE.ready and not delivered
        and not finished and wait == nil
    showCell(view.reward, foreverClient() and SCAN_TEXT.rewardForever or SCAN_TEXT.reward,
        earns and true or false)
    -- RELOAD TO SAVE, only over a sweep this session reached and has not written out yet
    -- (`scanCaptured`): before the first scan, with the lane shut or at a neutral house
    -- there is nothing a reload would keep.
    local captured = shutKey == nil and not live and not standDown and scanCaptured()
    view.saveNamesAge = title ~= SCAN_STATE.done
    -- In a fight the reload press greys (below): its line says so, and when it comes
    -- back, as Cancel scan's and Auctioning's do. In the companion it stands in the row
    -- the stack holds while the press stands (`stackScan`): the dock does not refit in a
    -- fight, so a row it did not already hold would push the presses past its foot. With
    -- the lane shut the greyed Reload's own reason says the fight.
    showCell(view.hint, SCAN_TEXT.combat, inCombat() and captured)
    if view.save ~= nil then
        if type(view.save.Refresh) == "function" then pcall(view.save.Refresh, view.save) end
        -- GREYED IN COMBAT with the refusal's own words (RequestSync declines in
        -- combat, into chat); the combat edges repaint the section (`watchCombat`).
        if type(view.save.SetReason) == "function" then
            if captured and inCombat() then
                pcall(view.save.SetReason, view.save, "AH_TAB_SYNC_TIP_COMBAT",
                    "Not while you're in combat.")
            else
                pcall(view.save.SetReason, view.save, nil)
            end
        end
        call(view.save, captured and "Show" or "Hide")
    end
    -- THE RELOAD PRESS the shut lane's sentence names, where the desktop app is the fix
    -- and a reload then reads what it wrote; greyed in a fight as Save now is.
    if view.reload ~= nil then
        local reloadable = shutRung == "setup" or shutRung == "off"
        if type(view.reload.Refresh) == "function" then pcall(view.reload.Refresh, view.reload) end
        if reloadable and inCombat() then
            pcall(view.reload.SetReason, view.reload, "AH_TAB_SYNC_TIP_COMBAT",
                "Not while you're in combat.")
        else
            pcall(view.reload.SetReason, view.reload, nil)
        end
        call(view.reload, reloadable and "Show" or "Hide")
    end
    local button = view.button
    if type(button) == "table" and type(button.Refresh) == "function" then
        pcall(button.Refresh, button)
    end
    -- Beside a line that says no scan is needed, Scan now stays as the plain press.
    if type(button) == "table" and type(button.SetKind) == "function" then
        pcall(button.SetKind, button, delivered and "secondary" or "primary")
    end
    if type(button) == "table" and type(button.SetReason) == "function" then
        -- DISABLED WITH A REASON, never disabled in silence: the widget catalog's rule
        -- 9, and the reason is the sentence `/bbb scan` would print in the same state.
        if shutKey then
            pcall(button.SetReason, button, shutKey, shutFallback)
        elseif live or walking then
            pcall(button.SetReason, button, "AH_TAB_SCAN_TIP_BUSY",
                "A scan is already running.")
        elseif neutral then
            pcall(button.SetReason, button, neutralPair())
        elseif unnamed then
            pcall(button.SetReason, button, "SCANMSG_UNIDENTIFIED_HOUSE",
                "Can't tell which auction house this is. Use your faction's.")
        elseif wait and not walkable then
            pcall(button.SetReason, button, SCAN_PAIR.waitReason[1],
                SCAN_PAIR.waitReason[2])
        else
            pcall(button.SetReason, button, nil)
        end
    end
    if wait then armWaitTick(view, wait) end
    return true
end

-- Repaint, THEN re-stack: every sentence here changes length as a scan runs, and the
-- measurement is the walk the dock sizes itself from.
local function repaintScan(view)
    if not paintScan(view) then return false end
    stackScan(view.container, true)
    return true
end

-- Repaint every mounted scan view. Published because the hook below is installed on
-- the addon table and has to reach this file-local.
function UI.ScanSurfaceRefresh()
    if type(UI.ScanTab) == "table" then pcall(UI.ScanTab.Refresh) end
    for _, view in ipairs(scanViews) do pcall(repaintScan, view) end
    -- And re-measure the dock: a dock sized at mount would clip the taller state.
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock ~= nil and type(dock.Refit) == "function" then pcall(dock.Refit, dock) end
    return #scanViews
end

-- THE LANE'S ANNOUNCEMENT, CHAINED RATHER THAN CLAIMED: Scanner.lua's `notifyScanState`
-- calls `BBB.OnScanStateChanged` after every settle, store and progress turn, and
-- AuctionTab.lua defines it on the legacy flavors. Installed at mount time (never by
-- file-scope assignment, which would depend on load order), calling whatever was there
-- first, and ONCE per session.
local scanHookInstalled = false

-- THE COMBAT EDGES for Save now's greyed state: a private frame hears the two edges and
-- repaints the views on screen (their own children only; no dock refit in combat). One
-- frame per session, built with the first scan view.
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
    -- The edge is recorded BEFORE the repaint reads it: inside this handler the
    -- lockdown has not begun. Only a section on screen is repainted; every way back
    -- onto it repaints it.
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
-- passed for parity with the registered surfaces' `build(container, host)` and read only
-- for its first-mount re-measure (`PANE.remeasure`): this section renders nothing about
-- the window it is docked to.
local SCAN_SURFACE = {
    tabKey = "UI_DOCK_TAB_SCAN",
    tabFallback = "Scan",
    -- MEASURED, not declared: three cells wrap at the client's own advances. Measured as
    -- the section is laid out, which the dock asks for before it measures.
    contentHeight = function(container) return stackScan(container, false) end,
    -- The compact column, or the wide layout's measure.
    contentWidth = function(_, mode)
        if mode == "wide" then return SCAN_ROWS.WIDE_MEASURE end
        return scanCellWidth()
    end,
    -- The dock's say on the shape, after the build and on every refit. The companion's
    -- stack is the build's own, so a compact call on a compact view moves nothing; a
    -- change of mode dresses the cells for it, puts the well up or away and re-stacks.
    layout = function(container, mode)
        local view = nil
        for _, candidate in ipairs(scanViews) do
            if candidate.container == container then view = candidate end
        end
        if view == nil then return false end
        mode = mode == "wide" and "wide" or "compact"
        if view.mode == mode then
            if mode == "wide" then repaintScan(view) end
            return true
        end
        view.mode = mode
        local wide = mode == "wide"
        local indent = scanIndent()
        local width = scanCellWidth()
        local row = nil
        if wide then
            width = SCAN_ROWS.WIDE_MEASURE
            local own = call(container, "GetWidth")
            if type(own) == "number" and own > 0 and own < width then width = own end
            row = type(UI.ActionBarRowHeight) == "function"
                and UI.ActionBarRowHeight(type(own) == "number" and own or nil)
                or themeRow("bar", 24)
            if view.well == nil then
                -- The kit's list well (Theme.material "well"), the ground the pane's
                -- other tabs set their lists in: scenery under the status's words
                -- (`placeWide` keeps it a level under the container), never in the
                -- mouse's way.
                view.well = UI.Frame(container, { material = "well" })
                if view.well ~= nil then
                    view.well._decoration = true
                    call(view.well, "EnableMouse", false)
                end
                container.scanWell = view.well
            end
        end
        call(view.title, "SetWidth", width)
        SCAN_ROWS.dress(view, wide)
        -- On the well `placeWide` sizes the status's cells to its measure at every
        -- placing; back in the companion they take the column the build gave them.
        if not wide then
            if view.state ~= nil then
                call(view.state, "SetWidth", width)
                call(view.state.title, "SetWidth", width - indent)
            end
            call(view.phase, "SetWidth", width - indent)
            call(view.bar, "SetWidth", width - indent)
            if view.bar ~= nil and type(view.bar.FillToWidth) == "function" then
                pcall(view.bar.FillToWidth, view.bar)
            end
            call(view.wait, "SetWidth", width - indent)
            call(view.last, "SetWidth", width)
            call(view.reward, "SetWidth", width)
        end
        -- The presses stand at the kit's press row on the well's foot and at their own
        -- height in the companion, read before the first change.
        view.pressHeights = view.pressHeights or {}
        for _, press in ipairs({ view.button, view.save, view.reload }) do
            if view.pressHeights[press] == nil then
                local own = call(press, "GetHeight")
                view.pressHeights[press] = type(own) == "number" and own or false
            end
            local height = row or view.pressHeights[press]
            if height then call(press, "SetHeight", height) end
        end
        call(view.well, wide and "Show" or "Hide")
        -- Back in the companion every cell starts where the build put it, so a hidden one
        -- keeps no anchor the well gave it; the stack then places the shown ones.
        if not wide then
            for i = 1, #SCAN_ROWS do
                local cell = container[SCAN_ROWS[i].key]
                call(cell, "ClearAllPoints")
                call(cell, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
            end
        end
        repaintScan(view)
        return true
    end,
    build = function(container, dock)
        if type(UI.Label) ~= "function" or type(UI.Button) ~= "function" then
            return false
        end
        local width = scanCellWidth()
        local indent = scanIndent()
        -- Built compact; the dock's `layout` call lays it out wide on the pane's well.
        local view = { container = container, mode = "compact" }
        -- The resolver the sentence row reads, off the one ladder pass `paintScan`
        -- took; one closure per view, built once.
        view.phaseResolver = function() return view.detail end

        -- No offsets here: every cell starts at the section's top-left and the stack
        -- re-anchors them from their measured heights after the build and every repaint.
        local anchorTop = { { "TOPLEFT", container, "TOPLEFT", 0, 0 } }

        -- THE HEADING ROW in the heading face (font.head), the step the dock's other
        -- headings take; the chrome's title bar names the product, so this names the
        -- scan (on Forever, the market it feeds).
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
            -- The mark sits on the title's own line: the badge centres its glyph in its
            -- box, so the box is centred on the title's line, whatever its height.
            if view.state.badge and view.state.title then
                call(view.state.badge, "ClearAllPoints")
                call(view.state.badge, "SetPoint", "LEFT", view.state.title, "LEFT",
                    -indent, 0)
            end
            if type(UI.AttachTooltip) == "function" then
                local state = view.state
                UI.AttachTooltip(state, {
                    captionFn = function() return state.title and state.title:GetText() end,
                    reasonFn = SCAN_TEXT.kept,
                    reasonOnly = true,
                })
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

        -- The allowance countdown, under the state it qualifies; built hidden, shown by
        -- `paintScan` inside the window. THREE LINES for every small-print row below: a
        -- translated row folds to three at the dock's width, and the stack moves the
        -- rows under it.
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

        -- What a scan does. Built hidden and empty; `paintScan` shows it wherever a
        -- scan can run. FOUR LINES for it and the combat row, room for a translated
        -- sentence in the widest face.
        view.reward = UI.Label(container, {
            font = "small", color = "text.mid", width = width, wrap = true,
            maxLines = 4, point = anchorTop,
        })
        if view.reward then call(view.reward, "Hide") end

        -- The combat line, beside the reload press a fight greys. Built hidden.
        view.hint = UI.Label(container, {
            font = "small", color = "text.low", width = width, wrap = true,
            maxLines = 4, point = anchorTop,
        })
        if view.hint then call(view.hint, "Hide") end

        -- THE SAME ENTRY `/bbb scan` USES (`BBB:StartScan(true)`), which routes a
        -- modern-house client to the replicate lane with its consent, throttle and record
        -- handling; never a direct ReplicateItems call. The theme's primary press, at the
        -- foot on the right, greyed with a reason.
        view.button = UI.Button(container, {
            kind = "primary", fit = true, minWidth = 120,
            key = SCAN_PAIR.now[1], fallback = SCAN_PAIR.now[2],
            tooltipKey = SCAN_PAIR.tip[1], tooltipFallback = SCAN_PAIR.tip[2],
            point = anchorTop,
            onClick = function()
                if type(BBB.StartScan) == "function" then
                    pcall(BBB.StartScan, BBB, true, true)
                end
                UI.ScanSurfaceRefresh()
            end,
        })
        -- Where the press reads the house page by page (`view.walkable`), its hover says
        -- so: a hover of its own after the press's (its SetOwner wipes those lines), with
        -- the caption and a greyed press's reason. On Retail and WoW Forever a live press
        -- that asks for the whole market also says what it spends.
        if view.button and type(UI.AttachTooltip) == "function" then
            local press = view.button
            UI.AttachTooltip(press, {
                captionFn = function() return press:GetText() end,
                bodyFn = function()
                    if view.walkable then return SCAN_TEXT.tipWalk() end
                    if BBB.FIRST_OPEN == true and press:Reason() == nil then
                        return SCAN_TEXT.tip() .. " " .. SCAN_TEXT.allowance()
                    end
                    return SCAN_TEXT.tip()
                end,
                reasonFn = function() return press:Reason() end,
            })
        end

        -- SAVE NOW: `BBB:RequestSync` reloads straight from the player's click (ReloadUI
        -- is restricted, so never deferred) and refuses in combat. Built hidden, shown
        -- over a sweep a reload would keep. The click re-checks the fight, so a press
        -- reached in combat greys under its reason. On Retail and WoW Forever its caption
        -- says what it does, so its hover opens only on a reason or an earlier scan's age.
        view.save = UI.Button(container, {
            kind = "secondary", fit = true,
            key = SCAN_PAIR.save[1], fallback = SCAN_PAIR.save[2],
            tooltipKey = BBB.FIRST_OPEN ~= true and SCAN_PAIR.saveTip[1] or nil,
            tooltipFallback = BBB.FIRST_OPEN ~= true and SCAN_PAIR.saveTip[2] or nil,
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
        -- Its hover names the scan it keeps where another state stands over it
        -- (`saveTipText`): the kit's own hover's body where the hover is quiet, else a
        -- hover of its own after the press's, as Scan now's.
        if view.save and BBB.FIRST_OPEN == true then
            view.save._hintFn = function() return saveTipText(view) end
        elseif view.save and type(UI.AttachTooltip) == "function" then
            local press = view.save
            UI.AttachTooltip(press, {
                captionFn = function() return press:GetText() end,
                bodyFn = function() return saveTipText(view) end,
                reasonFn = function() return press:Reason() end,
            })
        end

        -- RELOAD, beside a shut lane whose sentence names it: the same reload, from the
        -- player's own click, refused in a fight.
        view.reload = UI.Button(container, {
            kind = "secondary", fit = true,
            key = SCAN_PAIR.reload[1], fallback = SCAN_PAIR.reload[2],
            point = anchorTop,
            onClick = function()
                if inCombat() then
                    pcall(repaintScan, view)
                    return
                end
                if type(BBB.RequestSync) == "function" then pcall(BBB.RequestSync, BBB) end
            end,
        })
        if view.reload then call(view.reload, "Hide") end

        -- The handles go on the CONTAINER too: every price fence is a frame walk over
        -- non-underscore handles, and a button's caption is its own text, so a button
        -- reachable only through this file's table would be text no fence sees.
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
        container.scanReload = view.reload

        scanViews[#scanViews + 1] = view
        installScanHook()
        repaintScan(view)
        PANE.remeasure(dock)
        return true
    end,
    -- NO `activate`: `paintSurface` does not call it (CancelScan's activate spends the
    -- visit's owned-auction query). The section is brought current on the show edge and
    -- on its own tab's (`shown`), so the countdown is never stale after a tab change.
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
--   spec.embed          function(host) -> frame|nil   a reserved region, or nil
--   spec.priority       number
--   spec.sections       list                      the surface ids this dock carries
--   spec.sectionsAt     function -> list|nil      optional; re-asked at the build that
--                                                 turns sections into tabs
--   spec.statusTab      boolean                   a first tab for the host's own view
--   spec.ownSurfaces    boolean                   keep a private surface registry
--
-- The dock builds NOTHING until it is mounted.
local docks = {}

local Dock = {}
Dock.__index = Dock

local function surfaceEntry(dock, id)
    -- `UI.RegisterDockSurface` is the auction house's ONE door and it is gated on the
    -- auction-house section ids by design (Window.lua's `AH_SECTION`), so a
    -- dock over a merchant or a bank keeps its own list rather than having its
    -- surfaces spelled as auction-house sections to become dockable.
    if dock.spec.ownSurfaces then return dock.surfaces[id] end
    -- The dock's OWN surfaces first. See the scan section above for why the Forever
    -- scan tab is declared in this file rather than registered through the window's
    -- door: it has no sidebar row for that door to keep it in step with.
    local builtin = BUILTIN[id]
    if builtin ~= nil then return builtin end
    if DOCK_ONLY[id] ~= nil then return DOCK_ONLY[id] end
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
-- A surface entry may publish `layout(container, mode)` ("compact" or "wide"), with its
-- `contentWidth` / `contentHeight` answering for that mode. The companion is always
-- compact (its 380-px column), the embedded legacy well and the modern house's pane wide.
-- The mode is the MOUNT's, never the flavor's.
local function mountMode(dock)
    if dock.mode == "embedded" or dock.mode == "pane" then return "wide" end
    return "compact"
end

-- Lay one built section out for its mount: after the build, on every refit, and when a
-- tab is shown under a changed mode. A surface with no `layout` keeps its one layout;
-- its mode is still recorded.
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

-- The height the nav row really occupies, READ off the bar (a tab is as tall as the bar
-- made it); the theme row is the floor for a bar not built yet.
local function tabHeight(bar)
    local row = themeRow("header", 22)
    if type(bar) ~= "table" or type(bar.order) ~= "table" then return row end
    local tallest = row
    for i = 1, #bar.order do
        local button = bar.tabs[bar.order[i]]
        local height = button ~= nil and call(button, "GetHeight") or nil
        if type(height) == "number" and height > tallest then tallest = height end
    end
    -- A row folded into two is as tall as the bar says its rows came to.
    if type(bar.Rows) == "function" then
        local ok, _, height = pcall(bar.Rows, bar)
        if ok and type(height) == "number" and height > tallest then tallest = height end
    end
    return tallest
end

-- The padding a caption gets inside a press this file sizes by hand (the degraded close
-- button): Blizzard's own `TAB_SIDES_PADDING`.
UI.DOCK_NAV_TEXT_PADDING = 20
local NAV_TEXT_PADDING = UI.DOCK_NAV_TEXT_PADDING

-- Size every tab to ITS OWN CAPTION and answer what the row came to (the bar's fitted
-- layout, closing up round a hidden tab).
local function fitTabs(bar)
    if type(bar) ~= "table" or type(bar.Layout) ~= "function" then return 0 end
    local ok, width = pcall(bar.Layout, bar)
    if not ok or type(width) ~= "number" then return 0 end
    return width
end

-- What the laid-out nav row comes to: its shown tabs' widths and the bar's gap, a
-- READING (the bar re-fits itself on Refresh). The companion is never narrower than this
-- (`measureWidth`): a wider client font would otherwise push the last tab past its rule.
local function navRowWidth(bar)
    if type(bar) ~= "table" or type(bar.order) ~= "table" or type(bar.tabs) ~= "table" then
        return 0
    end
    -- A folded bar's widest row, not the sum of every tab it holds.
    if type(bar.Rows) == "function" then
        local ok, rows, _, widest = pcall(bar.Rows, bar)
        if ok and type(rows) == "number" and rows > 1 and type(widest) == "number" then
            return widest
        end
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

-- Which ground stands under the row and the panes. EMBEDDED: the well's, always. A
-- COMPANION in a Blizzard panel template: the chrome's, on the template's own ground
-- rect; in the theme's own panel (the ladder's last rung) none, since that panel already
-- is one; under a host skin (`skinDock`) the window's, over the whole chrome. A template
-- with an inset keeps its inset, which is already a recessed well.
local function groundsFor(dock)
    if dock.mode == "embedded" then return "well" end
    -- The pane stands on the well UI/AHPane.lua lays inside the house.
    if dock.mode == "pane" then return nil end
    local panel = dock.panel
    if panel == nil then return nil end
    if type(UI.NativeTemplate) ~= "function" or UI.NativeTemplate(panel) == nil then
        return nil
    end
    if dock.skinned then return "skin" end
    if frameOrNil(field(panel, "Inset")) ~= nil then return nil end
    return "template"
end

-- THE GROUND THE KIT STANDS ON INSIDE A CLIENT'S WINDOW (the companion's template, the
-- legacy well under the dock, the legacy status view): the panel's step in the hue of the
-- client frame round it (`frameHue`), lit from above under the theme's grain, under the
-- shade the host's frame throws on it from its top edge and inside the bevel the client's
-- panel templates frame their content with, so the body reads as the frame's own. A
-- client without the bevel keeps, where `opts.foot` asks, the light on the rim under the
-- ground. No outline of ours, since the host's frame is its edge. A build that cannot
-- make the surface draws the flat ground and line it always did.
-- `ground:SetGroundShown(shown)` takes the ground away and leaves the frame's children.
local GROUND_PARTS = { "grain", "shade", "bevel", "foot" }

-- Retail's own frames are grey steel, so a ground inside one is the slate; WoW Forever's
-- and the Classic family's are bronze and gold, so theirs is the stone. The client picks
-- that art by its game type alone (the same frame atlases draw the steel and Forever's
-- bronze), so the edition is what names it.
local function frameHue()
    if type(BBB.GetGameVersion) ~= "function" then return "stone" end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return (ok and version == "retail") and "slate" or "stone"
end

function UI.DockGround(parent, opts)
    if type(UI.Panel) ~= "function" then return nil end
    opts = type(opts) == "table" and opts or {}
    local ground = UI.Panel(parent, {
        material = frameHue(), level = opts.level, point = opts.point,
    })
    if ground == nil then return nil end
    local material = UI.Material
    if ground.surface ~= nil and type(material) == "table" then
        local function part(kind, spec)
            local builder = material[kind]
            if type(builder) ~= "function" then return nil end
            local ok, handle = pcall(builder, ground, spec)
            if not ok or type(handle) ~= "table" then return nil end
            return handle
        end
        ground.grain = part("grain")
        ground.shade = part("shade")
        local bevel = part("inset")
        if bevel ~= nil and not bevel.flat then ground.bevel = bevel end
        if opts.foot and ground.bevel == nil then
            ground.foot = part("lip", { token = "foot", edge = "bottom", offset = -1 })
        end
    end
    function ground:SetGroundShown(shown)
        shown = shown and true or false
        if self.surface ~= nil then
            pcall(self.surface.SetShown, self.surface, shown)
            for _, name in ipairs(GROUND_PARTS) do
                local part = self[name]
                if part ~= nil then pcall(part.SetShown, part, shown) end
            end
            return true
        end
        call(self.bgTexture, shown and "Show" or "Hide")
        local t = theme()
        if t ~= nil and type(t.paintBorder) == "function" then
            pcall(t.paintBorder, self, "line.hard", (not shown) and 0 or nil)
        end
        return true
    end
    return ground
end

local function showGrounds(dock)
    local which = groundsFor(dock)
    if dock.ground ~= nil then call(dock.ground, which == "well" and "Show" or "Hide") end
    if dock.chromeGround ~= nil then
        call(dock.chromeGround, which == "template" and "Show" or "Hide")
    end
    if dock.skinGround ~= nil then
        call(dock.skinGround, which == "skin" and "Show" or "Hide")
    end
    -- The chosen tab wears the ground it opens into: the window's under a host skin,
    -- the bar's own otherwise. A bar that cannot be told keeps its own.
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    if bar ~= nil and type(bar.SetGround) == "function" then
        pcall(bar.SetGround, bar, which == "skin" and "bg.window" or nil)
    end
    return which
end

-- A stack and a list take a new size a frame later (the wait is for a drag, which
-- resizes many times a frame), so a tab the player picks would draw at its old layout
-- first. This runs what the frames under the one shown are owed, now: `Flush` is a field
-- the kit puts on its own frames, never a client method. Parents first, since a stack's
-- reflow is what hands its list a size; the size is read before the flush because the
-- client works a frame's box out, and tells the frame, only when asked. A list's rows
-- hold no layout of their own, so the walk stops at a list. Answers whether anything ran.
local function flushLayout(ok, ...)
    local ran = false
    if not ok then return ran end
    for i = 1, select("#", ...) do
        local frame = select(i, ...)
        if type(frame) == "table" and call(frame, "IsShown") ~= false then
            local flush = rawget(frame, "Flush")
            if type(flush) == "function" then
                call(frame, "GetWidth")
                call(frame, "GetHeight")
                local fine, did = pcall(flush, frame)
                ran = (fine and did == true) or ran
            end
            if type(rawget(frame, "SetListSize")) ~= "function"
                and type(frame.GetChildren) == "function" then
                ran = flushLayout(pcall(frame.GetChildren, frame)) or ran
            end
        end
    end
    return ran
end

-- A child laid out may ask its stack for one more pass; the cap ends a pair that never
-- settles.
local FLUSH_PASSES = 3

local function flushSelected(dock)
    local frame = dock.frames ~= nil and dock.selected ~= nil and dock.frames[dock.selected]
        or nil
    if frame == nil then return false end
    for _ = 1, FLUSH_PASSES do
        if not flushLayout(true, frame) then break end
    end
    return true
end

-- A TAB THAT SAYS MORE THAN ITS NAME: what the auction dock's tabs were last told to read
-- and to wear, by id, kept from before the row is built. The Scan tab gives way first where a
-- narrow row cannot hold every widest word: it has its mark besides.
PANE.words, PANE.marks = {}, {}

function PANE.bar()
    local dock = docks.auction
    local bar = dock ~= nil and dock.content ~= nil and dock.content.tabBar or nil
    return type(bar) == "table" and type(bar.SetTabWords) == "function" and bar or nil
end

-- Tell the row, just built, all of it.
function PANE.dress(bar)
    if type(bar) ~= "table" or type(bar.SetTabWords) ~= "function" then return end
    for _, id in ipairs(bar.order) do
        local told = PANE.words[id]
        if told ~= nil then
            pcall(bar.SetTabWords, bar, id, told.words, told.widest, id == "scan")
        end
        if PANE.marks[id] ~= nil then pcall(bar.SetBadge, bar, id, PANE.marks[id]) end
    end
end

--- What the auction dock's tab `id` reads while its word changes ("Scan 42%", "Undercuts (6)"):
--- `words`, a resolver, or nil for the tab's own caption; `widest`, a resolver of the widest it
--- will ever read, told with the first call. The tab keeps that width whatever it reads, so no
--- other tab moves. Where the separate window's narrow row has no room to keep it, the tab
--- stays on its own caption and UI.DockTabHolds answers false. May be called before the row is
--- built, and as often as the word changes.
function UI.SetDockTabWord(id, words, widest)
    if type(id) ~= "string" then return false end
    local told = PANE.words[id]
    if told == nil then
        if type(widest) ~= "function" then return false end
        told = {}
        PANE.words[id] = told
    end
    told.words = words
    if type(widest) == "function" then told.widest = widest end
    local bar = PANE.bar()
    if bar == nil then return true end
    local ok, took = pcall(bar.SetTabWords, bar, id, words, told.widest, id == "scan")
    return ok and took ~= false
end

--- The mark beside that tab's word (UI.TabBar's SetBadge: "busy" turns, "paused" stands still,
--- a state such as "warn"), or none for nil. It takes no room.
function UI.SetDockTabMark(id, mark)
    if type(id) ~= "string" then return false end
    PANE.marks[id] = mark
    local bar = PANE.bar()
    if bar == nil then return true end
    local ok, took = pcall(bar.SetBadge, bar, id, mark)
    return ok and took == true
end

--- Whether that tab stands as wide as its widest word, so its changing word is drawn; nil
--- before the row is built.
function UI.DockTabHolds(id)
    local bar = PANE.bar()
    if bar == nil then return nil end
    local ok, holds = pcall(bar.HoldsWidest, bar, id)
    return ok and holds == true
end

-- Our tab in the house's own bottom row and the separate window's toggle, which takes its place:
-- both wear the mark, and one of them stands in the row.
function PANE.turnTab(dock)
    local api = UI.AHPane
    if dock == nil or dock.id ~= "auction" or type(api) ~= "table"
        or type(api.TurnTab) ~= "function" then
        return false
    end
    if dock.pane ~= nil then pcall(api.TurnTab, dock.pane.tab, PANE.owed == true) end
    if dock.toggle ~= nil then pcall(api.TurnTab, dock.toggle, PANE.owed == true) end
    return true
end

--- A mark that turns on our own tab in the game's row while `on`, for a player on one of the
--- game's pages. Kept for the tab a later mount puts there; the tab keeps its width.
function UI.SetHouseTabWaiting(on)
    PANE.owed = on == true
    return PANE.turnTab(docks.auction)
end

local function selectTab(dock, id)
    if dock.content == nil or dock.frames == nil then return false end
    dock.selected = id
    if dock.id == "auction" then PANE.tell("Picked", id) end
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
    -- The status tab is the SHIPPED PANEL'S content, which this file does not draw:
    -- selecting it takes our surface stack down and leaves the panel as it is.
    if dock.statusFrame ~= nil then
        if id == "status" then call(dock.statusFrame, "Show")
        else call(dock.statusFrame, "Hide") end
    end
    -- The ground is up under EVERY tab, Status included: the tab row and the pane stand
    -- on one ground (`groundsFor`).
    showGrounds(dock)
    if type(paintPanelTitle) == "function" then paintPanelTitle(dock) end
    -- Lazy-built tabs publish their sizing contract through the surface entry.
    -- Refit after painting so the selected surface's container is available.
    if type(dock.Refit) == "function" then dock:Refit() end
    flushSelected(dock)
    if id == "scan" and type(UI.ScanTab) == "table" then pcall(UI.ScanTab.Refresh) end
    return true
end

-- Re-ask a dock's section list ONCE, at the build that turns it into tabs. At OnEnable
-- `BBB:GetGameVersion()` may still read `classic-era` (the interface number is unread
-- until the client answers), `BBB:OnIdentitySettled` does not rebuild docks, and UI.Dock
-- memoises by id; the build is where the list stops being a question (`buildContent`
-- memoises, every other reader runs at or after it). This repairs the dock alone: the
-- same silent load also latches `BBB.IS_RETAIL`, which no runtime repair reaches.
local function resolveSections(dock)
    local resolver = dock.spec.sectionsAt
    if type(resolver) ~= "function" then return false end
    local ok, list = pcall(resolver)
    -- An empty or unreadable answer keeps the construction-time list.
    if not ok or type(list) ~= "table" or #list == 0 then return false end
    dock.spec.sections = list
    return true
end

-- The Settings group of an auction house tab, where it has one of its own.
PANE.SETTINGS_GROUPS = { auctioning = "auctioning", scan = "scan", watch = "deals" }

-- The cog at the end of a dock's first row (UI.SettingsCog), opening Settings at the dock's own
-- group (`spec.settings`), on Retail and WoW Forever. Beside tabs it shows on the pane alone,
-- and only where they leave it its place: there `inset` short of the row's end, which is the
-- house's own edge, so it ends with the page under it.
local function buildCog(dock, row, inset)
    if dock.spec.settings == nil or type(UI.SettingsCog) ~= "function" then return nil end
    return UI.SettingsCog(row, { tab = dock.spec.settings.tab, group = dock.spec.settings.group,
        size = tabHeight(), point = { "RIGHT", row, "RIGHT", -(inset or 0), 0 } })
end

local function placeCog(dock)
    local bar = dock.content.tabBar
    local cog = bar ~= nil and dock.content.settings or nil
    if cog == nil then return end
    local _, _, tabs = bar:Rows()
    local wide = PANE.read(bar, "GetWidth")
    call(cog, dock.mode == "pane" and type(wide) == "number"
        and tabs + themeSpace("sm", 4) + tabHeight() + UI.DOCK_WELL_INSET <= wide and "Show" or "Hide")
end

-- THE PANE: the tab row stands in the house's header row with its bottom on the well's
-- top (UI/AHPane.lua's `header`), and every surface `UI.DOCK_WELL_INSET` inside the well.
local function placePane(dock)
    local content, pane = dock.content, dock.pane
    local inset = UI.DOCK_WELL_INSET
    local bar = content.tabBar or content.heading
    -- Re-anchored only where they moved (`SCAN_ROWS.pin`): this runs at the build and at
    -- every show of the pane, and a section re-anchored in place lays out its tree again.
    if bar ~= nil then
        SCAN_ROWS.pin(bar, "BOTTOMLEFT", pane.header, "BOTTOMLEFT", 0, 0,
            "BOTTOMRIGHT", pane.header, "BOTTOMRIGHT", 0, 0)
        call(bar, "SetHeight", content.bare and 0 or tabHeight(bar))
    end
    placeCog(dock)
    for _, frame in pairs(dock.frames) do
        SCAN_ROWS.pin(frame, "TOPLEFT", pane.well, "TOPLEFT", inset, -inset,
            "BOTTOMRIGHT", pane.well, "BOTTOMRIGHT", -inset, inset)
    end
    return inset
end

-- Lay the tab row and the panes out for the mount and answer how far below the
-- content's top the panes start. COMPANION: the chrome pads the content, so the row
-- starts at its top-left and the panes `UI.DOCK_NAV_GAP` under its rule. EMBEDDED: the
-- legacy well is one ground with the row `md` from its top and every pane
-- `UI.DOCK_WELL_INSET` in from the other edges; the status slot is the pane's rect grown
-- by that inset, because the shipped status view keeps the inset inside its own frame.
local function placeWell(dock)
    local content = dock.content
    if content == nil or dock.frames == nil then return nil end
    -- A tree moved in or out of the pane's well repaints in the hue it now stands in.
    local t = theme()
    if t ~= nil and type(t.Rescope) == "function" then pcall(t.Rescope, content) end
    if dock.mode == "pane" and dock.pane ~= nil and dock.pane.well ~= nil then
        return placePane(dock)
    end
    local embedded = dock.mode == "embedded"
    local inset = embedded and UI.DOCK_WELL_INSET or 0
    local top = embedded and themeSpace("md", 8) or 0
    -- The tab row, or the heading a one-section dock stands in its place; none where the
    -- one surface heads its own pane (`headsItself`).
    local bar = content.tabBar or content.heading
    local row = content.bare and 0 or tabHeight(bar)
    if bar ~= nil then
        call(bar, "ClearAllPoints")
        call(bar, "SetPoint", "TOPLEFT", content, "TOPLEFT", inset, -top)
        call(bar, "SetPoint", "TOPRIGHT", content, "TOPRIGHT", -inset, -top)
        call(bar, "SetHeight", row)
    end
    placeCog(dock)
    local below = top + row + (embedded and UI.DOCK_WELL_INSET
        or (content.bare and 0 or UI.DOCK_NAV_GAP))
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

-- The row a one-section dock heads its pane with: the section's caption in the head face
-- and the heading ink, bounded to the row, on the tab row's height and over the rule
-- the tab bar stands on, so the pane under it does not move.
local function buildHeading(content, tab)
    local row = UI.Frame(content, { height = tabHeight() })
    if row == nil then return nil end
    row.title = UI.Label(row, {
        font = "head", color = "text.head", key = tab.key, fallback = tab.fallback,
        point = { { "LEFT", row, "LEFT", 0, 0 }, { "RIGHT", row, "RIGHT", 0, 0 } },
    })
    if type(UI.Divider) == "function" then
        row.rule = UI.Divider(row, { layer = "BORDER", color = "line.hard", point = {
            { "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0 },
            { "BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0 },
        } })
    end
    return row
end

local function buildContent(dock, parent)
    if dock.content ~= nil then return dock.content end
    resolveSections(dock)
    if type(UI.Frame) ~= "function" or type(UI.TabBar) ~= "function" then return nil end
    -- Parented to UIParent at first and re-parented by the mount. A frame has to be
    -- born somewhere, and UIParent is the parent the companion mount keeps — so the
    -- embedded mount is the one that moves it, which is the rarer of the two across
    -- the five clients. The pane builds it on its own well, so every frame in it takes
    -- its level from there.
    local content = UI.Frame(parent or _G.UIParent, {})
    if content == nil then return nil end
    call(content, "Hide")
    dock.content = content
    dock.frames = {}

    -- THE EMBEDDED WELL'S GROUND, under the tab row and every pane alike, on the
    -- EMBEDDED mount only (the companion's chrome holds its own, `ensurePanel`). Created
    -- FIRST so the bar and the section frames draw over it by creation order.
    dock.ground = UI.DockGround(content, {
        foot = true,
        point = {
            { "TOPLEFT", content, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if dock.ground ~= nil then
        call(dock.ground, "Hide")
        content.ground = dock.ground
    end

    -- The surface frames FIRST, so the tab bar's first selection (its onSelect fires as
    -- it is built) has something to select; a provisional anchor until `placeWell` runs,
    -- so no surface is laid out into a frame with no size.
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
            -- Also kept on the CONTENT frame by its id: every price fence is a frame walk
            -- over non-underscore handles, and a surface only in an inner table is one
            -- no fence sees.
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
    -- ONE SECTION IS A HEADING, NOT A TAB: a bar of one tab says there is somewhere else
    -- to go. The same words in the head face and the heading ink, on the row the bar
    -- would take, over the rule the bar stands on; `mount` selects the section itself.
    if #tabs == 1 then
        -- A surface whose own first row is its tabs takes the heading's row as well.
        local entry = surfaceEntry(dock, tabs[1].id)
        local asked, own = false, false
        if entry ~= nil and type(entry.headsItself) == "function" then
            asked, own = pcall(entry.headsItself)
        end
        if asked and own == true then
            content.bare = true
        else
            content.heading = buildHeading(content, tabs[1])
            content["tab_" .. tabs[1].id] = content.heading and content.heading.title or nil
            local cog = content.heading and buildCog(dock, content.heading) or nil
            if cog ~= nil then
                content.settings = cog
                local title = content.heading.title
                call(title, "ClearAllPoints")
                call(title, "SetPoint", "LEFT", content.heading, "LEFT", 0, 0)
                call(title, "SetPoint", "RIGHT", cog, "LEFT", -themeSpace("sm", 4), 0)
            end
        end
        placeWell(dock)
        return content
    end
    -- The theme's own tabs, fitted to their words, the strip every surface inside this
    -- dock speaks; Blizzard's art stays where it meets Blizzard's frame (the chrome and
    -- the toggle in Blizzard's row).
    content.tabBar = UI.TabBar(content, {
        tabs = tabs, fit = true, wrap = true,
        -- The companion's compact column: a row wider than it takes the bar's tight pass
        -- and then folds into a second row, so the companion keeps its width.
        room = function()
            if dock.mode == "embedded" or dock.mode == "pane" then return nil end
            return UI.DOCK_COMPACT_CONTENT_WIDTH
        end,
        onSelect = function(id) selectTab(dock, id) end,
    })
    -- Each tab button also gets a DIRECT handle on the content frame: the bar keeps its
    -- buttons in a plain table a frame walk cannot descend into.
    if content.tabBar ~= nil and type(content.tabBar.order) == "table" then
        for i = 1, #content.tabBar.order do
            local id = content.tabBar.order[i]
            content["tab_" .. id] = content.tabBar.tabs[id]
        end
    end
    if dock.id == "auction" then PANE.dress(content.tabBar) end
    if content.tabBar ~= nil then
        content.settings = buildCog(dock, content.tabBar, UI.DOCK_WELL_INSET)
    end
    placeWell(dock)
    return content
end

-- ── Geometry: where the companion mount goes ────────────────────────────────
--
-- THE LADDER (design section 2.8): right -> left -> below -> above -> overlap. The
-- legacy AuctionFrame is 832 px against the smallest supported 1024-wide UIParent and
-- the modern AuctionHouseFrame 800 placed at x 20, so a 380-px column fits beside the
-- modern house at 16:9 and scale 1 and beside neither at 4:3. A band above or below
-- hides nothing of the house; only where none of the four fits does the dock overlap,
-- inside UIParent's right edge, toplevel and raised. Every reading is feature-detected
-- and taken at the current effective scale in UIParent's units (`GetRight`, else
-- `GetLeft() + GetWidth()`); an unmeasurable host keeps the DEFAULT side.
local function scaleRatio(host)
    local hostScale = PANE.read(host, "GetEffectiveScale")
    local rootScale = PANE.read(_G.UIParent, "GetEffectiveScale")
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
    local left, right = axisEdges(PANE.read(host, "GetLeft"), PANE.read(host, "GetRight"),
        PANE.read(host, "GetWidth"))
    if left == nil then return nil end
    local bottom, top = axisEdges(PANE.read(host, "GetBottom"), PANE.read(host, "GetTop"),
        PANE.read(host, "GetHeight"))
    local ratio = scaleRatio(host) or 1
    return left * ratio, right * ratio, bottom and bottom * ratio, top and top * ratio
end

local function screenSize()
    local width, height = PANE.read(_G.UIParent, "GetWidth"), PANE.read(_G.UIParent, "GetHeight")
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
-- The companion is a WINDOW (a panel template's frame, border, ground and title bar),
-- never loose text on the game world. The chrome is a SEPARATE frame built at the first
-- companion mount, with the content tree moved inside it, because a template on the
-- content frame would follow it into the legacy panel and draw a second window there.
--
-- THE LADDER, each rung feature-detected (never chosen from the flavor) through the
-- `templates` option; `UI.NativeTemplate` says which answered.
--   DefaultPanelTemplate        the auction house's frame without the portrait (same
--                               nine-slice, ground and title bar); `needs = SetTitle`.
--   PortraitFrameFlatTemplate   the same family, flat, with its own CloseButton.
--   BasicFrameTemplateWithInset the older frame: the title is a bare `TitleText`
--                               region, hence `keys` rather than `needs`.
--   BackdropTemplate            NOT art: how a client that moved SetBackdrop off the
--                               frame lets `Theme.border` draw (the `fallbackTemplate`
--                               rung; the theme still draws).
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

-- The room each side of the content: one body padding from the chrome's edge. A
-- template's own ground starts further in on its left than on its right, so there the
-- same total is split to leave the content as far inside that ground on one side as on
-- the other.
local function bodySides(dock)
    local pad = UI.DOCK_BODY_PAD
    if groundsFor(dock) ~= "template" then return pad, pad end
    local rect = UI.DOCK_TEMPLATE_GROUND
    local lean = (rect.left + rect.right) / 2
    return pad + lean, pad - lean
end

-- Seat the content tree in the chrome: under the title bar, between the sides its ground
-- gives it. At the mount, and again when a host skin changes the ground under it.
local function placeContent(dock)
    local panel, content = dock.panel, dock.content
    if panel == nil or content == nil or dock.mode ~= "companion" then return false end
    local body = panelBody(panel)
    local left, right = bodySides(dock)
    call(content, "ClearAllPoints")
    call(content, "SetPoint", "TOPLEFT", body, "TOPLEFT", left, -panelTopInset(panel))
    call(content, "SetPoint", "BOTTOMRIGHT", body, "BOTTOMRIGHT", -right, UI.DOCK_BODY_PAD)
    return true
end

-- The title the panel's own bar carries: THE PRODUCT, on every tab, as the legacy
-- panel and the window say it. The tab names the surface; each surface's heading names
-- what is in it.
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

-- The close control is the TOGGLE'S OWN CODE PATH (`Dock:Toggle()` stores the player's
-- answer), so a window closed by its X stays closed at the next auctioneer. The
-- template's own CloseButton, else Blizzard's standalone close button, else the
-- catalog's captioned button: a panel that cannot be closed is worse than an unstyled X.
local function ensureClose(dock)
    local panel = dock.panel
    if panel == nil or dock.closeButton ~= nil then return dock.closeButton end
    local own = frameOrNil(field(panel, "CloseButton"))
    if own ~= nil then
        -- The host's own sound covers a dock that closes with it; closed alone by its X
        -- it makes the sound a closing window makes.
        call(own, "SetScript", "OnClick", function()
            if type(UI.Sound) == "function" then pcall(UI.Sound, "windowClose") end
            dock:Toggle()
        end)
        dock.closeButton = own
        return own
    end
    if type(UI.Button) ~= "function" then return nil end
    dock.closeButton = UI.Button(panel, {
        kind = "ghost", native = true, templates = { "UIPanelCloseButton" },
        caption = "CLOSE", sound = "windowClose",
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
        -- The degraded button needs a width (sized to its caption): a height alone draws
        -- a zero-wide control.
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

-- Build the chrome, once, at the first companion mount. A WINDOW, NOT A DECAL: both
-- houses are `toplevel` frames the client raises as it shows them, so the chrome is
-- toplevel too (raised when clicked and on every show, `showSurface`), takes the mouse
-- over its whole box so clicks never fall through, and is clamped to the screen. Each
-- call is feature-detected.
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
    -- THE PLAYER CAN MOVE IT: at a narrow UI no rung fits beside the house and the dock
    -- overlaps its right column. A drag on the dock's ground moves it (moving a frame is
    -- not protected), and the drop is kept as an offset from the host's top-right corner,
    -- so a refit or the next auctioneer honours it, and in the saved window state with that
    -- host's name, so the next session does (`PANE.keepPlace`).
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
            local _, right, _, top = hostEdges(dock.host)
            local left, panelTop = call(self, "GetLeft"), call(self, "GetTop")
            -- A host kept off the screen is no corner to keep an offset from: the edge stands.
            local beside = dock.side ~= "edge" and not PANE.parked(dock.host)
            if beside and type(right) == "number" and type(top) == "number"
                and type(left) == "number" and type(panelTop) == "number" then
                dock.moved = { x = left - right, y = panelTop - top }
                PANE.keepPlace(dock, dock.host, dock.moved)
            end
            pcall(dock.Refit, dock)
        end)
    end
    dock.panel = panel
    -- THE CHROME'S OWN GROUNDS (`groundsFor`), built with it and before its close
    -- button, at the chrome's own level as its nine-slice is: the title, the close button
    -- and the content tree all stand a level over them.
    local level = call(panel, "GetFrameLevel")
    if type(level) ~= "number" then level = nil end
    local rect = UI.DOCK_TEMPLATE_GROUND
    dock.chromeGround = UI.DockGround(panel, {
        level = level,
        point = {
            { "TOPLEFT", panel, "TOPLEFT", rect.left, rect.top },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", rect.right, rect.bottom },
        },
    })
    if dock.chromeGround ~= nil then
        call(dock.chromeGround, "Hide")
        panel.ground = dock.chromeGround
    end
    if dock.spec.hostSkin and type(UI.Frame) == "function" then
        dock.skinGround = UI.Frame(panel, {
            bg = "bg.window", border = "line.hard", level = level,
            point = {
                { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
                { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 },
            },
        })
        if dock.skinGround ~= nil then
            call(dock.skinGround, "Hide")
            panel.skinGround = dock.skinGround
        end
    end
    ensureClose(dock)
    return panel
end

-- ── Geometry: how tall the dock is ──────────────────────────────────────────
--
-- Measured content is sized to what it draws and clamped to the host; a fixed workflow
-- minimum may exceed the host rather than fold its own panes. A surface states its size
-- through `contentWidth(container, mode)` / `contentHeight(container, mode)` for this
-- mount's mode (an older surface ignores the mode). `contentMinimum = true` makes them
-- hard minimums; measured surfaces such as Scan stay host-clamped. The floor is a
-- missing surface's empty state.
local function sectionExtent(dock, id, member, floor)
    local entry = surfaceEntry(dock, id)
    local frame = dock.frames and dock.frames[id]
    local reader = entry ~= nil and entry[member] or nil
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
    local id = dock.selected or PANE.opening(dock)
    local height, declared = sectionHeight(dock, id)
    local top = dock.panel ~= nil and panelTopInset(dock.panel) or 0
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    local nav = (dock.content ~= nil and dock.content.bare) and 0
        or tabHeight(bar) + UI.DOCK_NAV_GAP
    return top + nav + height + UI.DOCK_BODY_PAD, declared
end

-- The companion's width: the compact column, or what the selected surface declared,
-- or what the dock's own nav row came to (`navRowWidth`), whichever is widest. The
-- row's claim stops at the screen less a gap on each side: a window wider than the
-- screen shows no more of its tabs, and the client's clamp would only move it.
local function measureWidth(dock)
    local id = dock.selected or PANE.opening(dock)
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

-- The screen's other residents in the corner the overlap rung uses: the minimap and the
-- launcher on its ring, which the player keeps using at the auction house. READ ONLY; a
-- hidden or unmeasurable one is no obstacle. The cluster first, where published.
local CORNER_FRAMES = { "MinimapCluster", "Minimap" }

-- The bottom of a visible frame whose x-range meets the dock's column, or nil.
local function bottomInColumn(frame, dockLeft, dockRight)
    if frame == nil or PANE.read(frame, "IsVisible") ~= true then return nil end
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

-- The host's own close control in its top-right corner: the modern house's
-- `CloseButton` or the legacy `AuctionFrameCloseButton`, measured where either answers;
-- a host with neither is given a HOST_CLOSE_ROW square (Blizzard's close art). READ
-- ONLY. Answers the button's bottom edge where its x-range meets the dock's column.
local HOST_CLOSE_ROW = 32

local function closeBottom(host, dockLeft, dockRight)
    local button = frameOrNil(PANE.field(host, "CloseButton"))
    if button == nil then
        local name = PANE.read(host, "GetName")
        if type(name) == "string" then button = frameOrNil(_G[name .. "CloseButton"]) end
    end
    if button ~= nil then
        -- A close button the host hides is nothing to keep clear of.
        if PANE.read(button, "IsVisible") ~= true then return nil end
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

-- The legacy house's ACTION ROW (Bid, Buyout, Cancel Auction), hung off each pane's
-- Close button, which Blizzard_AuctionUI.xml anchors BOTTOMRIGHT (66, 14) of a 758 x 447
-- pane: a 22-tall row whose top stands ACTION_ROW_RISE above the frame's bottom. At a
-- 1024-wide UI the overlap column meets it, and no key stands in for those buttons.
-- EVERY PANE COUNTS, SHOWN OR NOT (the dock does not move on a tab change); an
-- unmeasurable Close button is placed where the XML puts it. READ ONLY. Answers the
-- highest row top meeting the dock's column, or nil on the modern house.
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

-- Does the host's bottom tab row (Blizzard's tabs, and our toggle following it) reach
-- into the dock's column? Only then does the host's bottom edge limit the overlap rung.
-- An unmeasurable row is assumed to reach.
local function tabRowReaches(dock, host, dockLeft)
    local widest, measured = nil, false
    local function note(tab)
        tab = frameOrNil(tab)
        if tab == nil or PANE.read(tab, "IsShown") ~= true then return end
        local _, right = hostEdges(tab)
        if right == nil then return end
        measured = true
        if widest == nil or right > widest then widest = right end
    end
    local tabs = PANE.field(host, "Tabs")
    if type(tabs) == "table" then
        for i = 1, #tabs do note(tabs[i]) end
    end
    -- The legacy row is published by NAME, contiguously from 1; the first gap ends it.
    local name = PANE.read(host, "GetName")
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

-- The overlap rung's top edge, as the (negative) offset below UIParent's top. Clear of
-- the corner's controls FIRST: the dock starts below the lowest of the host's close
-- button, the minimap cluster and the launcher that meets its column, never above the
-- host's top, as long as it ends on screen, one gap above the legacy action row where
-- that meets its column, and within the host's height where the tab row reaches it.
-- Where that does not fit, it keeps the older placement (level with the host's top,
-- lowered past the minimap only where it still ends above the action row): over the X
-- is the lesser trade, since Escape stands in for it.
--
-- The readings are kept apart from the decision so `Dock:CornerRoom` publishes the same
-- arithmetic: `clear` is how far below the screen's top the dock starts, `floor` how far
-- down it may end; nil where the screen cannot be measured.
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

-- A column's vertical offset from the host's top: a column that must rise to keep its
-- bottom on screen rises (`riseToFit`); otherwise one meeting the minimap or the
-- launcher starts a gap below the lowest of them where it still ends on screen.
-- `left`/`right` are its edges in UIParent's units.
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

-- THE COLUMN'S TOP HOLDS FOR THE VISIT: the highest top any tab has needed (a tall one
-- rises to keep its foot on screen, a short one may start under the minimap) stays while
-- the house is open, so a tab switch grows or shrinks the column downward and its tab
-- row stays under the pointer. Kept per side and per frame the column stands against,
-- in UIParent's units, and let go when the house hides (`hostGone`). A column under a
-- held top still ends on screen: the held top was a taller tab's own.
local function heldTop(dock, side, against, top)
    local held = dock.heldTop
    if held ~= nil and held.side == side and held.against == against and held.top > top then
        return held.top
    end
    if held == nil then
        held = {}
        dock.heldTop = held
    end
    held.side, held.against, held.top = side, against, top
    return top
end

-- THE DOCK'S EDGES ON THE PIXEL GRID, applied and never stored: the offset that puts
-- the dock's own corner (`from` + `offset`, in UIParent's units) on a whole physical
-- pixel. The host sits at whatever phase its own anchor gives it, so an offset snapped
-- on its own would carry that phase over; the corner is what is snapped. Unchanged
-- where the theme or a reading is missing.
local function gridOffset(frame, from, offset)
    local t = theme()
    if t == nil or type(t.snap) ~= "function" or type(from) ~= "number"
        or type(offset) ~= "number" then
        return offset
    end
    local ok, edge = pcall(t.snap, frame, from + offset)
    if not ok or type(edge) ~= "number" or edge ~= edge then return offset end
    return edge - from
end

local function gridSize(frame, units)
    local t = theme()
    if t == nil or type(t.snap) ~= "function" or type(units) ~= "number" then
        return units
    end
    local ok, size = pcall(t.snap, frame, units)
    if not ok or type(size) ~= "number" or size ~= size or size <= 0 then return units end
    return size
end

-- THE SCREEN-EDGE RUNG (`PANE.edge`): inside UIParent's right edge, under the corner's
-- residents, at its own measured height less the room the toggle under it takes.
function PANE.placeAtEdge(dock, frame, width, height)
    local gap, drop = UI.DOCK_COMPANION_GAP, PANE.read(dock.toggle, "GetHeight")
    if type(drop) ~= "number" or drop ~= drop or drop <= 0 then drop = tabHeight() end
    local screenWidth, screenHeight = screenSize()
    local top = gap
    if screenWidth ~= nil and screenHeight ~= nil then
        local corner = cornerBottom(screenWidth - gap - width, screenWidth - gap)
        if corner ~= nil then top = math.max(top, screenHeight - corner + gap) end
        local room = screenHeight - top - gap - drop
        if height > room then
            top = gap
            height = math.max(UI.DOCK_COMPACT_MIN_HEIGHT or 0,
                math.min(height, screenHeight - 2 * gap - drop))
        end
    end
    width, height = gridSize(frame, width), gridSize(frame, height)
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPRIGHT", _G.UIParent, "TOPRIGHT",
        gridOffset(frame, screenWidth, -gap), gridOffset(frame, screenHeight, -top))
    call(frame, "SetWidth", width)
    call(frame, "SetHeight", height)
    dock.height, dock.width, dock.side = height, width, "edge"
    return "edge"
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
    applyLayout(dock, dock.selected or PANE.opening(dock))
    local width = measureWidth(dock)
    -- A measured surface is content-sized and host-clamped; a hard content minimum keeps
    -- at least the host viewport and may grow past it.
    local need, declaredHeight = measureContent(dock)
    if PANE.edge(dock, host) then return PANE.placeAtEdge(dock, frame, width, need) end
    local available = PANE.read(host, "GetHeight")
    if type(available) == "number" and available > 0 then
        available = available * (scaleRatio(host) or 1)
    else
        available = nil
    end
    local selected = surfaceEntry(dock, dock.selected or PANE.opening(dock))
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
    -- WHERE THE PLAYER PUT IT, ahead of the ladder: a dock dragged this session, else one
    -- with a place kept beside this host (`PANE.place`), keeps its offset from the host's
    -- corner (see `ensurePanel`), and the client's own clamp keeps it on screen. With
    -- nothing stored the ladder runs as it always has.
    local moved = dock.moved or dock.place
    if moved ~= nil and hostEdges(host) ~= nil then
        local _, right, _, top = hostEdges(host)
        width, height = gridSize(frame, width), gridSize(frame, height)
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", host, "TOPRIGHT",
            gridOffset(frame, right, moved.x), gridOffset(frame, top, moved.y))
        call(frame, "SetWidth", width)
        call(frame, "SetHeight", height)
        dock.height, dock.width, dock.side = height, width, "moved"
        return "moved"
    end
    -- A band has to hold what a hard minimum measured, never merely the floor.
    local side = UI.DockSide(host, width, hardMinimum and need or nil) or "right"
    local left, right, bottom, top = hostEdges(host)
    call(frame, "ClearAllPoints")
    if side == "below" or side == "above" then
        -- The HOST'S width and the band's own height: the dock stands under (or over)
        -- the window it serves and hides none of it.
        local _, screenHeight = screenSize()
        local below, above = bandRooms(bottom, top, screenHeight)
        width = right - left
        height = math.min(height, side == "below" and below or above)
        if side == "below" then
            call(frame, "SetPoint", "TOPLEFT", host, "BOTTOMLEFT", gridOffset(frame, left, 0),
                gridOffset(frame, bottom, -gap))
        else
            call(frame, "SetPoint", "BOTTOMLEFT", host, "TOPLEFT", gridOffset(frame, left, 0),
                gridOffset(frame, top, gap))
        end
    elseif side == "right" then
        local offset = columnOffset(host, right and (right + gap),
            right and (right + gap + width), height)
        if type(top) == "number" then
            offset = heldTop(dock, side, host, top + offset) - top
        end
        call(frame, "SetPoint", "TOPLEFT", host, "TOPRIGHT", gridOffset(frame, right, gap),
            gridOffset(frame, top, offset))
    elseif side == "left" then
        local offset = columnOffset(host, left and (left - gap - width),
            left and (left - gap), height)
        if type(top) == "number" then
            offset = heldTop(dock, side, host, top + offset) - top
        end
        call(frame, "SetPoint", "TOPRIGHT", host, "TOPLEFT", gridOffset(frame, left, -gap),
            gridOffset(frame, top, offset))
    else
        -- None fits: overlap, inside UIParent's right edge, toplevel and raised. A hard
        -- minimum is held at its own measure, since every extra row hides the house.
        if hardMinimum then height = need end
        local screenWidth, screenHeight = screenSize()
        call(frame, "SetPoint", "TOPRIGHT", _G.UIParent, "TOPRIGHT",
            gridOffset(frame, screenWidth, -gap),
            gridOffset(frame, screenHeight, clampOffset(dock, host, width, height)))
    end
    width, height = gridSize(frame, width), gridSize(frame, height)
    call(frame, "SetWidth", width)
    call(frame, "SetHeight", height)
    dock.height, dock.width, dock.side = height, width, side
    return side
end

-- The LAST of Blizzard's own bottom tabs, read only: `AuctionsTab` (the modern house's
-- parentKey for its third tab) or the generic `Tabs` array. READING either is a read;
-- the taint rule bans WRITING into `AuctionHouseFrame.Tabs`. Both arms go through
-- `frameOrNil` (SetPoint against a non-frame raises). THE ROW IS MEASURED BEFORE THE
-- NAME IS TRUSTED: another addon's tabs follow Blizzard's in `Tabs`, so the rightmost
-- SHOWN tab by measured edge is the one a fourth tab follows; the name, then the array's
-- order, answer only where no edge can be read.
local function rightmostShownTab(tabs)
    local best, bestRight = nil, nil
    for i = 1, #tabs do
        local tab = frameOrNil(tabs[i])
        if tab ~= nil and PANE.read(tab, "IsShown") == true then
            local right = PANE.read(tab, "GetRight")
            if type(right) == "number" and (bestRight == nil or right >= bestRight) then
                best, bestRight = tab, right
            end
        end
    end
    return best
end

-- A NAMED row: a host whose tab template carries no `parentArray` publishes no `Tabs`
-- array, only the globals `<name>Tab1..n` (the legacy `AuctionFrame`, ours among them;
-- the Classic merchant), contiguous from 1, the first gap ending the row — the
-- walk `tabRowReaches` already takes. READ ONLY, like every other reading of the host's
-- row. Answers the row as a list.
local function namedHostTabs(host)
    local name = PANE.read(host, "GetName")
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
    local tabs = PANE.field(host, "Tabs")
    if type(tabs) == "table" and rightmostShownTab(tabs) ~= nil then return tabs end
    return namedHostTabs(host) or tabs
end

-- The row as the player sees it: the host's own, then, on the auction house alone, the tabs
-- LibAHTab keeps in its own state after the house's last tab (UI/AHPane.lua reads them).
-- Those stay shown at their last edges while the house is closed, so no other window's row
-- takes them. Also answers the last of those shown, the row's end where no edge can be read.
function PANE.row(host)
    local tabs = hostTabRow(host)
    local api = UI.AHPane
    if host ~= HOSTS.auction() or type(api) ~= "table" or type(api.ForeignTabs) ~= "function" then
        return tabs
    end
    local ok, foreign = pcall(api.ForeignTabs)
    if not ok or type(foreign) ~= "table" or #foreign == 0 then return tabs end
    local row, last = {}, nil
    for i = 1, type(tabs) == "table" and #tabs or 0 do row[#row + 1] = tabs[i] end
    for i = 1, #foreign do
        row[#row + 1] = foreign[i]
        if PANE.read(foreign[i], "IsShown") == true then last = foreign[i] end
    end
    return row, last
end

-- The legacy auction house's named row, whose last tab is our own (AuctionTab.lua's). Asked
-- of the DOCK as well as the row: the Classic merchant's row is named too, and its
-- last tab is Blizzard's.
local function legacyAuctionRow(dock, host)
    return type(dock) == "table" and dock.id == "auction"
        and hostTabRow(host) ~= PANE.field(host, "Tabs")
end

local function lastHostTab(host)
    local tabs, foreignLast = PANE.row(host)
    if type(tabs) == "table" then
        local measured = rightmostShownTab(tabs)
        if measured ~= nil then return measured end
    end
    if foreignLast ~= nil then return foreignLast end
    local named = frameOrNil(PANE.field(host, "AuctionsTab"))
    if named ~= nil then return named end
    if type(tabs) ~= "table" then return nil end
    for i = #tabs, 1, -1 do
        local tab = frameOrNil(tabs[i])
        if tab ~= nil then return tab end
    end
    return nil
end

-- The rhythm the host's tab row is ACTUALLY drawn at, read off two of its own tabs: the
-- x offset a fourth tab takes off the last one's RIGHT edge (negative where the caps
-- overlap, Blizzard's Classic -15; positive on the modern family, gapped by 3). A
-- reading wider than a tab is refused, so the declared fallback stands.
local function tabRowGap(dock, host, last)
    local tabs = PANE.row(host)
    if type(tabs) ~= "table" then return nil end
    local index = nil
    for i = 1, #tabs do
        if frameOrNil(tabs[i]) == last then index = i break end
    end
    if index == nil or index < 2 then return nil end
    -- The tab before it, or past a hidden one whose edge the client does not report
    -- (our pane's tab under the separate window) to the next that does.
    local right = nil
    for i = index - 1, 1, -1 do
        local tab = frameOrNil(tabs[i])
        local edge = tab ~= nil and PANE.read(tab, "GetRight") or nil
        if type(edge) == "number" then right = edge break end
        if tab == nil or PANE.read(tab, "IsShown") == true then break end
    end
    local left = PANE.read(last, "GetLeft")
    if type(right) ~= "number" or type(left) ~= "number" then return nil end
    local gap = left - right
    local width = PANE.read(last, "GetWidth")
    if type(width) ~= "number" or width <= 0 then return nil end
    if gap < -width or gap > width then return nil end
    -- ON THE LEGACY AUCTION ROW THE LAST TAB IS OUR OWN (AuctionTab.lua's), so a toggle
    -- laid over its cap at the row's overlapping rhythm would take the clicks of a tab of
    -- ours for nothing: it stands at the tab's edge instead.
    if gap < 0 and legacyAuctionRow(dock, host) then return 0 end
    return gap
end

-- Strata and level, re-read from the HOST AND ITS ROW and re-applied on every mount: the
-- panel manager raises a window as it shows it. The ROW is the reference: Blizzard's tabs
-- sit at host + 1 and lift themselves four more (`PanelTabButtonMixin:OnLoad`), so one
-- above the LAST tab is where a fourth belongs; host + the declared lift is the floor.
local function liftToggle(dock, host, last)
    local strata = PANE.read(host, "GetFrameStrata")
    if type(strata) == "string" then call(dock.toggle, "SetFrameStrata", strata) end
    local wanted = nil
    local level = PANE.read(host, "GetFrameLevel")
    if type(level) == "number" then wanted = level + UI.DOCK_TOGGLE_LEVEL_LIFT end
    local row = last ~= nil and PANE.read(last, "GetFrameLevel") or nil
    if type(row) == "number" and (wanted == nil or row + 1 > wanted) then
        wanted = row + 1
    end
    if wanted ~= nil then call(dock.toggle, "SetFrameLevel", wanted) end
    return true
end

-- The Blizzard tab our toggle WEARS, as a ladder (never chosen from the flavor).
-- `PanelTabButtonTemplate` is the family the modern house's own tabs inherit
-- (`AuctionHouseFrameTabTemplate`), so the toggle is a fourth tab in that row.
-- `CharacterFrameTabButtonTemplate` is deliberately absent: the mainline-family clients
-- do not load it, and where it exists its scripts run `PanelTemplates_TabResize` and
-- `CharacterFrame:UpdateTabBounds()` from our frame, under our taint.
--
-- `PanelTabButtonTemplate` carries `parentArray="Tabs"`, so the client appends the
-- button to its PARENT's `Tabs` as it builds it. Parented to the auction house that is
-- exactly the forbidden write, so the toggle's parent is a holder frame of OURS
-- (`ensureToggleHolder`). A client with neither keeps the ghost button.
local TOGGLE_TEMPLATES = { "PanelTabButtonTemplate" }

-- The padding around the toggle's caption, deliberately ours (40), not Blizzard's text
-- + 20 (`TAB_SIDES_PADDING`): beside three one-word Blizzard tabs, "BootyBayBroker" at
-- their padding reads as crammed between the caps.
local TOGGLE_TEXT_PADDING = 40
-- The width a toggle keeps when its caption cannot be measured: the constant this
-- button carried before it was sized to its own word.
local TOGGLE_FALLBACK_WIDTH = 120

-- Size the toggle to its OWN CAPTION, the way every tab in Blizzard's row is sized.
-- A measurement this client refuses leaves the fallback width alone rather than
-- collapsing the tab to nothing — the rule every other reading in this file follows.
local function fitToggle(toggle)
    -- Where the pane's file loaded, by the house's own rule, which also lets go of the
    -- caption bound the template's first show left (UI/AHPane.lua `SizeTab`).
    local pane = UI.AHPane
    if type(pane) == "table" and type(pane.SizeTab) == "function" then
        local ok, width = pcall(pane.SizeTab, toggle)
        if ok and type(width) == "number" then return width end
    end
    if type(UI.TextWidth) ~= "function" then return nil end
    local caption = toggle.caption
    if caption == nil then return nil end
    local ok, measured = pcall(UI.TextWidth, caption, 0)
    if not ok or type(measured) ~= "number" or measured <= 0 then return nil end
    local width = measured + TOGGLE_TEXT_PADDING
    if not call(toggle, "SetWidth", width) then return nil end
    return width
end

-- The toggle's words: its name and, while a dock whose file counts what waits behind it
-- (`spec.waiting`, a BBB method) is closed, that count: "BootyBayBroker (8)".
local function captionToggle(dock, open)
    local toggle, pair = dock.toggle, CAPTION[dock.toggleCaption or "toggle"]
    local fn = dock.spec.waiting and BBB[dock.spec.waiting] or nil
    if toggle == nil or pair == nil or type(fn) ~= "function" then return false end
    local ok, count = false, 0
    if not open then ok, count = pcall(fn, BBB) end
    count = ok and tonumber(count) or 0
    if (dock.toggleCount or 0) == count then return false end
    dock.toggleCount = count
    if count > 0 then
        call(toggle, "SetWords", function()
            return BBB.FormatLabel("UI_DOCK_IN_AH_COUNT", "BootyBayBroker (%d)", count)
        end)
    else
        call(toggle, "SetKey", pair[1], pair[2])
    end
    fitToggle(toggle)
    return true
end

--- What waits behind dock `id` may have moved: its closed toggle counts it again. A dock switched off
--- in Settings has none.
function UI.DockWaitingMoved(id)
    local dock = docks[id]
    if dock == nil or dock.atHost ~= true or UI.DockSwitchedOff(id) then return false end
    return captionToggle(dock, dock.open == true)
end

-- The holder the toggle is parented to: it OWNS the `Tabs` array `PanelTabButtonTemplate`
-- grows, and draws nothing. It hangs off UIParent.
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

-- ── Under a host skin ───────────────────────────────────────────────────────
--
-- Where the player's skinning suite has flattened the auction house AND installed its
-- look as our host theme (UI/HostSkin.lua), the dock's gold-trimmed template would be
-- the one Blizzard-art panel on screen. Then the template's art is faded (alpha only,
-- never hidden), the window's own ground and edge stand in, and the close button and
-- the toggle go to the suite's own primitives: `S.Tab` is the only one that honours the
-- player's accent-bar setting, and it empties the tab's art until a reload, hence the
-- gate. The host's skinned state is READ, never written. No other primitive touches a
-- frame of ours; each call is type-checked, pcall'd and gated on the suite's own switch,
-- read at the call.
local function hostSkinFacade()
    local skin = UI.HostSkin
    if type(skin) ~= "table" or type(skin.facade) ~= "function" then return nil end
    local ok, facade = pcall(skin.facade)
    if not ok or type(facade) ~= "table" then return nil end
    local enabled = field(facade, "IsEnabled")
    if type(enabled) ~= "function" then return nil end
    local okOn, on = pcall(enabled)
    if not okOn or not on then return nil end
    return facade
end

local function skinCall(facade, name, ...)
    local fn = field(facade, name)
    if type(fn) ~= "function" then return false end
    return (pcall(fn, ...))
end

-- Blizzard's own selected art on the toggle where the rung ships a pair: a tab that never
-- looks selected while its window is open reads as inert. Both sets are on a button we
-- created (the same writes `UI.TabBar` makes for the nav row). Under a host skin the
-- suite draws the selection: its tab reads our own button's `isSelected`.
local function paintToggleState(dock, open)
    if dock.toggle == nil or type(UI.SetNativeTabSelected) ~= "function" then
        return false
    end
    if type(UI.NativeTemplate) ~= "function" or UI.NativeTemplate(dock.toggle) == nil then
        return false
    end
    if dock.skinned then
        local facade = hostSkinFacade()
        if facade ~= nil then
            dock.toggle.isSelected = open and true or false
            skinCall(facade, "Tab", dock.toggle)
        end
    end
    return UI.SetNativeTabSelected(dock.toggle, open) and true or false
end

-- Under a host skin the toggle takes its neighbour's MEASURED height (the suite trims
-- its own row), so it neither overhangs the row nor stands short of it.
local function matchRowHeight(dock, last)
    if not dock.skinned or dock.toggle == nil or last == nil then return nil end
    local height = PANE.read(last, "GetHeight")
    if type(height) ~= "number" or height ~= height or height <= 0 then return nil end
    call(dock.toggle, "SetHeight", height)
    return height
end

-- The tab-shaped toggle, the reason the modern mount is safe: a button of OURS, on a
-- holder of OURS, never in a Blizzard tab array, with no `PanelTemplates_` call on the
-- host. Anchored LEFT -> the last tab's RIGHT at the rhythm the row is drawn at
-- (`tabRowGap`; UI.DOCK_TAB_OVERLAP where it cannot be measured), where a fourth tab
-- goes; a host with no readable row gets its own bottom-RIGHT corner.
local function ensureToggle(dock, host)
    local pad = themeSpace("md", 8)
    local drop = tabHeight()
    if dock.toggle == nil then
        if type(UI.Button) ~= "function" then return nil end
        -- NO HOLDER, NO TOGGLE: falling back to UIParent would hand a Blizzard frame the
        -- `Tabs` write the holder exists to prevent.
        local holder = ensureToggleHolder(dock)
        if holder == nil then return nil end
        local key, fallback = CAPTION.toggle[1], CAPTION.toggle[2]
        dock.toggle = UI.Button(holder, {
            kind = "ghost", native = true, templates = TOGGLE_TEMPLATES,
            width = TOGGLE_FALLBACK_WIDTH,
            key = key, fallback = fallback,
            -- A tab in the host's own row, so it sounds as one.
            sound = "tab",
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
    -- The caption for the row it joins: on the legacy auction row the last tab is our own
    -- "BootyBay", so the toggle is named for what it opens (`TEXT.toggleLegacy`); on every
    -- other row it keeps the product name. Chosen on every mount.
    local legacyRow = legacyAuctionRow(dock, host)
    local captionId = legacyRow and "toggleLegacy" or "toggle"
    if dock.toggleCaption ~= captionId and type(dock.toggle.SetKey) == "function" then
        local pair = CAPTION[captionId]
        if pcall(dock.toggle.SetKey, dock.toggle, pair[1], pair[2]) then
            dock.toggleCaption = captionId
        end
    end
    -- Re-measured on every mount: a translation installed later reaches the caption.
    fitToggle(dock.toggle)
    call(dock.toggle, "ClearAllPoints")
    if PANE.edge(dock, host) and dock.panel ~= nil then
        -- Under the window at the screen's edge: the host's own row is out of sight.
        dock.toggleAfterTab = false
        call(dock.toggle, "SetPoint", "TOPRIGHT", dock.panel, "BOTTOMRIGHT", -pad, 0)
        liftToggle(dock, host, nil)
        call(dock.toggle, "Show")
        paintToggleState(dock, dock.open == true)
        return dock.toggle
    end
    local last = lastHostTab(host)
    dock.toggleAfterTab = last ~= nil
    if last ~= nil then
        -- MEASURED: the two families lay their rows out differently (`tabRowGap`).
        local gap = tabRowGap(dock, host, last)
        if type(gap) ~= "number" then
            -- The legacy auction row's last tab is our own (see `tabRowGap`), so an
            -- unmeasured row there gets the tab's edge rather than the overlap.
            gap = legacyRow and 0 or -UI.DOCK_TAB_OVERLAP
        end
        call(dock.toggle, "SetPoint", "LEFT", last, "RIGHT", gap, 0)
    else
        call(dock.toggle, "SetPoint", "TOPRIGHT", host, "BOTTOMRIGHT", -pad, 0)
    end
    liftToggle(dock, host, last)
    matchRowHeight(dock, last)
    call(dock.toggle, "Show")
    paintToggleState(dock, dock.open == true)
    PANE.turnTab(dock)
    return dock.toggle
end

-- The host is skinned where its own nine-slice stands at alpha 0: the suite fades it and
-- re-asserts that on every show. A read of the host; nothing is written to it.
local function hostShowsSkin(host)
    local nine = frameOrNil(PANE.field(host, "NineSlice"))
    if nine == nil then return false end
    return PANE.read(nine, "GetAlpha") == 0
end

local function hostThemed()
    local t = theme()
    if t == nil or type(t.HostTheme) ~= "function" then return false end
    local ok, spec = pcall(t.HostTheme)
    return ok and spec ~= nil
end

-- Hand the dock to the host skin, ONCE per dock, the first time a mount or a refit finds
-- every condition (see the section above); answers whether the dock is skinned. The
-- cheap reads go first, since a refit asks on every scan event.
local function skinDock(dock, host)
    if dock.skinned then return true end
    if not dock.spec.hostSkin or dock.mode ~= "companion" or dock.panel == nil then
        return false
    end
    if not hostShowsSkin(host) or not hostThemed() then return false end
    local facade = hostSkinFacade()
    if facade == nil then return false end
    local panel = dock.panel
    -- The template's art only: the theme's own panel (the ladder's last rung) carries
    -- our ground and edge as its direct regions, which a fade would take.
    if type(UI.NativeTemplate) == "function" and UI.NativeTemplate(panel) ~= nil then
        local nine = frameOrNil(field(panel, "NineSlice"))
        if nine ~= nil then skinCall(facade, "FadeNineSlice", nine) end
        skinCall(facade, "FadeRegions", panel)
    end
    local close = dock.closeButton
    if close ~= nil and (close == field(panel, "CloseButton")
        or (type(UI.NativeTemplate) == "function" and UI.NativeTemplate(close) ~= nil)) then
        skinCall(facade, "CloseButton", close)
    end
    dock.skinned = true
    showGrounds(dock)
    placeContent(dock)
    if dock.toggle ~= nil then
        matchRowHeight(dock, lastHostTab(host))
        paintToggleState(dock, dock.open == true)
    end
    return true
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

-- Show or hide everything the player sees of this dock: the content tree AND the chrome.
-- Both, because `IsShown` answers a frame's own flag, which the suite and `/bbb verify`
-- read.
local function showSurface(dock, shown)
    local method = shown and "Show" or "Hide"
    if dock.panel ~= nil and dock.mode ~= "embedded" then
        call(dock.panel, method)
        -- RAISED ON EVERY SHOW: the client lifts the host above everything as it shows,
        -- so a dock left where it was built draws under it.
        if shown then call(dock.panel, "Raise") end
    end
    if dock.content ~= nil then call(dock.content, method) end
    -- The toggle STAYS: it is the way back in, and a player who closed our window is
    -- still standing at the auctioneer. What it does change is how it looks — a tab
    -- whose window is open is a selected tab. The toggle goes away only when the HOST
    -- does (`hostGone`), because then there is no row left to be the fourth tab of.
    paintToggleState(dock, shown and true or false)
    captionToggle(dock, shown and true or false)
    return true
end

-- The host window is gone, so the toggle goes too: visibility follows the PARENT chain,
-- and a toggle on a UIParent holder would keep rendering at its anchor's last rect.
-- `ensureToggle` shows it again at the next mount.
local function hostGone(dock)
    dock.openThroughHide = nil
    PANE.unwatch(dock)
    PANE.closeOut(dock)
    -- The pane's visit bookkeeping; the pane frame itself comes down with the house.
    PANE.endVisit(dock)
    dock:Hide()
    if dock.toggle ~= nil then call(dock.toggle, "Hide") end
    dock.heldTop = nil
    return true
end

-- ONE zero-delay refit after the FIRST companion mount, a measurement guard:
-- `GetStringHeight` can answer 0 for a never-rendered string (`UI.TextHeight` then
-- floors it), so the first show of a session can budget a wrapping sentence one row. A
-- frame later the strings measure, and the scan surface's refresh repaints, re-stacks
-- and refits. Once per dock: the content tree is built once.
local function deferFirstRefit(dock)
    if dock.refitArmed then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    local armed = pcall(timer.After, 0, function()
        dock.refitRan = true
        pcall(UI.ScanSurfaceRefresh)
    end)
    if not armed then return false end
    dock.refitArmed = true
    return true
end

-- A scan view first built after that guard ran (its tab picked later in the session) takes
-- the same one re-measure a frame after its own build.
function PANE.remeasure(dock)
    if type(dock) ~= "table" or not dock.refitRan then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, 0, function() pcall(UI.ScanSurfaceRefresh) end))
end

-- The tab a visit opens on where no door named one: DockTabs.lua's answer for the auction
-- dock where it is on the list, else the list's first.
function PANE.opening(dock)
    local list = dock.spec.sections
    local id = dock.id == "auction" and PANE.tell("Opening", list) or nil
    if type(id) == "string" then
        for _, known in ipairs(list) do
            if known == id then return id end
        end
    end
    return list[1]
end

-- ── The pane mount (UI/AHPane.lua) ──────────────────────────────────────────
--
-- At the show edge the pane costs our tab in the house's row (LibAHTab-1-0's) and one
-- hook; the header row, the well and the content tree are built at the first open. The
-- pane opens and closes as the pane frame shows and hides: the library shows it as our
-- tab is selected and hides it as Blizzard sets any display mode. The house opens on our
-- pane on the first visit under it and then wherever the last visit ended
-- (`dockPaneOpen`). Any refusal on the way lands in the companion mount in the same
-- visit, recorded once (`Dock:PaneRefused`).

function PANE.wanted(dock)
    if dock.id ~= "auction" or dock.paneRefused ~= nil then return false end
    if type(UI.AHPane) ~= "table" or auctionGeneration() ~= "modern" then return false end
    -- Up, it stays: the library hid Blizzard's panes and only a Blizzard tab shows them
    -- again, so a separate window chosen meanwhile would leave the house empty under our
    -- tab. That choice takes the next visit.
    if storedMount() ~= "companion" and not PANE.gamepad() then return true end
    return dock.mode == "pane" and UI.AHPane.IsUp(dock)
end

-- THE GAME'S CONTROLLER INTERFACE, as the item lock reads it (ItemLockBags.lua): a tab an addon
-- opens inside the game's own window can leave the pad dead until a reload, so a visit under it
-- takes the separate window as if the player had chosen that, which opens unless they closed it.
function PANE.gamepad()
    local bags = BBB.ItemLockBags
    if type(bags) ~= "table" or type(bags.style) ~= "function" then return false end
    local ok, style = pcall(bags.style)
    return ok and style == "gamepad"
end

-- Whether a companion mounts closed: as the player left it, else by the edition's default, which
-- a visit under a controller passes over.
function PANE.mountsClosed(dock)
    if dock.quiet then return true end
    local state, key = windowState(), openField(dock)
    if state == nil or key == nil or state[key] ~= false then return false end
    if dock.id ~= "auction" or not PANE.gamepad() then return true end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    return ok and type(section) == "table" and section[key] == false
end

-- Our tab in the house's row exactly while the pane is the mount (UI/AHPane.lua).
function PANE.tab(dock, shown)
    local api, pane = UI.AHPane, dock.pane
    if type(api) ~= "table" or pane == nil then return false end
    return (pcall(shown and api.ShowTab or api.HideTab, pane))
end

function PANE.refuse(dock, reason)
    if dock.paneRefused == nil then dock.paneRefused = reason or "refused" end
    PANE.tab(dock, false)
    return nil
end

-- Store whether the visit stands on our pane, only when that changes it.
function PANE.store(onPane)
    local state = windowState()
    if state == nil or state.dockPaneOpen == onPane then return false end
    if type(UI.SaveWindowState) ~= "function" then return false end
    return (pcall(UI.SaveWindowState, { dockPaneOpen = onPane }, true))
end

-- The pane frame came on screen: build what it holds the first time, mount the content
-- tree there wide, and hold the window's sections while it stays up.
function PANE.shown(dock)
    -- Back from the whole interface hidden with the pane open through it: it stands as it was.
    if dock.openThroughHide then
        dock.openThroughHide = nil
        if dock.open == true and dock.mode == "pane" then return true end
    end
    -- Selected while the separate window holds the lists (our tab is out of the row then,
    -- but the library's selection is shared): Blizzard's panes are already hidden, so the
    -- lists come back into the pane for the rest of this visit.
    if dock.mode == "companion" and dock.paneRefused == nil and dock.host ~= nil then
        PANE.mount(dock, dock.host)
    end
    if dock.mode ~= "pane" then
        -- A pane refused this session: the separate window is where the lists are.
        if dock.mode == "companion" and dock.open ~= true then pcall(dock.Show, dock) end
        return false
    end
    dock.itemPage = nil
    -- Read before the first build, whose tab bar selects its own first tab as it is made.
    local asked = dock.selected
    local api, host = UI.AHPane, dock.host
    local okInside, holder = pcall(api.Inside, dock)
    if not okInside or holder == nil then return PANE.fallback(dock, host, "no well") end
    local content = buildContent(dock, holder)
    if content == nil then return PANE.fallback(dock, host, "no content") end
    if call(content, "GetParent") ~= holder then
        call(content, "SetParent", holder)
        local level = call(holder, "GetFrameLevel")
        if type(level) == "number" then pcall(api.Relevel, content, level + 1) end
    end
    call(content, "ClearAllPoints")
    call(content, "SetPoint", "TOPLEFT", holder, "TOPLEFT", 0, 0)
    call(content, "SetPoint", "BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
    relayoutTabs(content.tabBar, { status = true })
    placeWell(dock)
    dock.open = true
    local wanted = (asked ~= nil and asked ~= "status") and asked or PANE.opening(dock)
    if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
    selectTab(dock, wanted)
    call(content, "Show")
    flushSelected(dock)
    -- A house kept off the screen holds the window's lists only once it is back.
    handOff(dock, not PANE.parked(host))
    if dock.paneListened and PANE.hostUp(host) then PANE.store(true) end
    pcall(UI.ScanSurfaceRefresh)
    -- The companion's measurement guard: nothing else re-stacks the scan section a frame
    -- after its first build.
    deferFirstRefit(dock)
    return true
end

-- A RIGHT-CLICK IN THE BAGS IS NO CHOICE AGAINST OUR PAGE. The game changes the house's page
-- before it puts the item in its Sell slot (AuctionHouseFrameMixin:SetPostItem), so our page
-- goes, and stores that the player left it, inside that one call. UI/AHPane.lua's hook after
-- the call tells it from a click on a tab: a yield stored in the same frame is put back, and
-- the page the item stands on is kept as `itemPage`. A tab the player clicks from there is a
-- choice of theirs again: the page is read while the house stands open and as it closes.
function PANE.clock() return BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime"))) end

function PANE.itemTaken(dock)
    local now = PANE.clock()
    if dock.yieldedAt ~= nil and dock.yieldedAt == now then
        PANE.store(true)
        dock.itemPage = PANE.page(dock)
    elseif dock.itemPage ~= nil then
        -- Another item, which may stand on the game's other Sell page.
        dock.itemPage = PANE.page(dock)
    end
    dock.yieldedAt = nil
end

function PANE.leftItem(dock)
    if dock.itemPage == nil or PANE.page(dock) == dock.itemPage then return end
    dock.itemPage = nil
    PANE.store(false)
end

-- The pane frame went off screen: with the house still up it was a yield (a Blizzard
-- tab, a bag right-click, another addon's tab); with the house going away the visit
-- ended on our pane, and the frame's own shown flag is cleared so the next visit's show
-- edge finds it hidden. Off the pane mount (a refusal's fault view) the open state and
-- the hand-off are the separate window's.
function PANE.hidden(dock)
    local api = UI.AHPane
    if api.Settling(dock) then return false end
    -- The house hid with the whole interface: the pane keeps its lists for the return.
    if PANE.parking() and PANE.screenHidden() then
        dock.openThroughHide = dock.open == true or nil
        return false
    end
    if dock.mode ~= "pane" then
        if not PANE.hostUp(dock.host) then api.Settle(dock) end
        return false
    end
    dock.open = false
    handOff(dock, false)
    -- A page that took the house while it was off the screen stores nothing, and keeps the
    -- house when it is back.
    if PANE.hostUp(dock.host) then
        if PANE.store(false) then dock.yieldedAt = PANE.clock() end
    elseif not PANE.parked(dock.host) then
        PANE.store(true)
        api.Settle(dock)
    end
    return true
end

-- The handlers the pane frame and the house's OnShow hook call, once per dock.
function PANE.handlers(dock)
    if dock.paneHandlers ~= nil then return dock.paneHandlers end
    dock.paneHandlers = {
        shown = function() PANE.shown(dock) end,
        hidden = function() PANE.hidden(dock) end,
        itemTaken = function() PANE.itemTaken(dock) end,
        -- After the house's own OnShow, both of its SetDisplayMode calls done: a
        -- remembered open this visit's listener left waiting.
        hostShown = function()
            if dock.mode == "pane" and dock.panePending and dock.paneListened then
                dock.panePending = nil
                PANE.select(dock)
            end
        end,
    }
    return dock.paneHandlers
end

function PANE.mount(dock, host)
    local api = UI.AHPane
    local ok, why = pcall(api.Refusal, host)
    if not ok then return PANE.refuse(dock, "raise") end
    if why ~= nil then return PANE.refuse(dock, why) end
    local okMount, pane, mountWhy = pcall(api.Mount, dock, host, PANE.handlers(dock))
    if not okMount then return PANE.refuse(dock, "raise") end
    if pane == nil then return PANE.refuse(dock, mountWhy) end
    -- The separate window's chrome and its toggle belong to the other mount, and the
    -- window's sections are held only while the pane is up.
    if dock.mode ~= "pane" then
        if dock.panel ~= nil then call(dock.panel, "Hide") end
        if dock.toggle ~= nil then call(dock.toggle, "Hide") end
        if dock.content ~= nil and not api.IsUp(dock) then call(dock.content, "Hide") end
        dock.open = api.IsUp(dock)
        if not dock.open then handOff(dock, false) end
    end
    dock.mode, dock.host = "pane", host
    PANE.tab(dock, true)
    PANE.turnTab(dock)
    return dock.mode
end

-- Bring our pane up through the library, on `section` where one is named. Never over
-- Blizzard's own purchase or post in progress (`AHPane.Busy`): that asks nothing.
function PANE.select(dock, section)
    local api = UI.AHPane
    if dock.open ~= true and dock.mode == "pane" and api.Busy(dock.host) then return false end
    if type(section) == "string" then dock.selected = section end
    if dock.open == true then
        if type(section) == "string" and dock.content ~= nil then dock:Select(section) end
        return true
    end
    if dock.mode ~= "pane" then return false end
    -- Nothing is selected into a house kept off the screen: the open waits for it, and the
    -- watch reads the house as off the screen, so its return is heard however soon it comes.
    if PANE.parked(dock.host) then
        if dock.paneListened then PANE.pend(dock) end
        if dock.watchOn ~= nil then dock.watchOn = false end
        return false
    end
    if not api.Select(dock) then return PANE.fallback(dock, dock.host, "select refused") end
    return dock.open == true
end

-- A pane frame still shown as the house goes, which no hide reached (it went out of sight
-- with the house first): the visit ended on our pane, and its flag is cleared, as `PANE.hidden`
-- does for one that hid with the house, so the next show edge finds it hidden.
function PANE.closeOut(dock)
    local api, pane = UI.AHPane, dock.pane
    if dock.mode ~= "pane" or pane == nil or type(api) ~= "table" then return false end
    if PANE.flag(pane.frame) ~= true then return false end
    PANE.store(true)
    dock.open = false
    return api.Settle(dock)
end

-- The visit's end: the listener's bookkeeping goes; what is stored is the pane frame's.
function PANE.endVisit(dock)
    PANE.leftItem(dock)
    dock.paneListened, dock.panePending, dock.pendingPage = nil, nil, nil
    dock.itemPage, dock.yieldedAt = nil, nil
    return true
end

-- Another mount takes over from the pane: its frame comes down, and the content tree is
-- re-levelled under its new parent once the mount placed it (`PANE.settle`).
function PANE.leave(dock)
    local api = UI.AHPane
    if type(api) == "table" and dock.pane ~= nil then api.Settle(dock) end
    PANE.tab(dock, false)
    dock.open = false
    handOff(dock, false)
    dock.mode, dock.leftPane = nil, true
end

function PANE.settle(dock)
    if not dock.leftPane then return false end
    dock.leftPane = nil
    local api, content = UI.AHPane, dock.content
    local parent = content ~= nil and call(content, "GetParent") or nil
    local level = parent and call(parent, "GetFrameLevel")
    if type(level) ~= "number" or type(api) ~= "table" or type(api.Relevel) ~= "function" then
        return false
    end
    return (pcall(api.Relevel, content, level + 1))
end

local function mount(dock, host)
    if PANE.wanted(dock) then
        local mode = PANE.mount(dock, host)
        if mode ~= nil then return mode end
    end
    if dock.mode == "pane" then PANE.leave(dock) end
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
        -- The sub-tab the player last picked; Status only on the session's first visit.
        local wanted = dock.selected or "status"
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        call(content, "Show")
    else
        dock.mode = "companion"
        -- THE CHROME FIRST: everything below is measured against it. A client that
        -- builds none leaves `panel` nil and the dock is the bare frame, degraded, never
        -- absent.
        local panel = ensurePanel(dock)
        local body = panel ~= nil and panelBody(panel) or _G.UIParent
        call(content, "SetParent", body)
        call(content, "ClearAllPoints")
        if panel ~= nil then
            placeContent(dock)
            -- The chrome hangs off the content tree as well, so the price fence's
            -- derived walk — which follows non-underscore handles and starts at
            -- `Dock:Content()` — reaches the title bar. A number rendered into a
            -- window's own title is still a number the fence has to classify.
            content.chrome = panel
        end
        relayoutTabs(content.tabBar, { status = true })
        placeWell(dock)
        -- Ahead of the toggle, which takes the skinned row's height and selection.
        skinDock(dock, host)
        ensureToggle(dock, host)
        local wanted = (dock.selected ~= nil and dock.selected ~= "status")
            and dock.selected or PANE.opening(dock)
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        paintPanelTitle(dock)
        -- SIZED LAST: `selectTab` builds the surface's container, and until it runs every
        -- section answers its floor rather than its measured content.
        dock.place = PANE.place(dock, host)
        anchorCompanion(dock, host)
        deferFirstRefit(dock)
        -- The player's own last answer about THIS dock, and the reason the stored
        -- field exists: a companion frame the player closed stays closed on the next
        -- visit, with the toggle still there to open it. A visit with nothing to show
        -- (`dock.quiet`) mounts closed too, and stores nothing.
        if PANE.mountsClosed(dock) then
            showSurface(dock, false)
            dock.host, dock.mode = host, "companion"
            dock.open = false
            handOff(dock, false)
            PANE.settle(dock)
            return dock.mode
        end
        showSurface(dock, true)
    end
    -- The mount sized the dock after its tab was selected.
    flushSelected(dock)
    dock.host = host
    dock.open = true
    handOff(dock, true)
    PANE.settle(dock)
    return dock.mode
end

-- A pane that could not mount or rise: the companion, open, in the same visit.
function PANE.fallback(dock, host, reason)
    PANE.refuse(dock, reason)
    local api = UI.AHPane
    if type(api) == "table" and dock.pane ~= nil then api.Settle(dock) end
    dock.open, dock.quiet = false, nil
    if dock.mode == "pane" then dock.mode, dock.leftPane = nil, true end
    local mode = mount(dock, host)
    if mode == "companion" and dock.open ~= true then
        showSurface(dock, true)
        dock.open = true
        handOff(dock, true)
        PANE.settle(dock)
    end
    PANE.fault(dock)
    return mode ~= nil
end

-- The library hid Blizzard's pages before the pane failed, and our code may not show
-- one again: the pane frame stands there with the dock's error state rather than a
-- blank house, until a tab of the house's own takes it down.
function PANE.fault(dock)
    local api, pane = UI.AHPane, dock.pane
    if pane == nil or type(api) ~= "table" or not api.Bare(dock) then return false end
    if pane.fault == nil and type(UI.StateView) == "function" then
        local w = api.WELL
        local ok, view = pcall(UI.StateView, pane.well or pane.frame, {
            point = { { "TOPLEFT", pane.host, "TOPLEFT", w.left, w.top },
                      { "BOTTOMRIGHT", pane.host, "BOTTOMRIGHT", w.right, w.bottom } },
            placement = "center", variant = "error", model = stateModel(nil, "error"),
        })
        if ok then pane.fault = view end
    end
    if pane.fault == nil then return false end
    pane.frame.fault = pane.fault
    call(pane.fault, "Show")
    call(pane.frame, "Show")
    return true
end

-- The host's own hide, the edge beside the hide event (`Dock:Init`): the hooked handler
-- reads and writes NOTHING on the Blizzard frame; it hides OUR frame and returns.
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
    -- A host hidden by a parent keeps its own shown flag: off the screen, not gone.
    if not pcall(wire, host, "OnHide", function()
        if PANE.parking() and PANE.screenHidden() then return end
        if PANE.parked(host) then return PANE.left(dock) end
        hostGone(dock)
    end) then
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
    -- The suite may skin the house a frame after the show this dock mounted on.
    skinDock(self, self.host)
    return anchorCompanion(self, self.host) ~= nil
end

-- Let go of the dropped place, this session's and the kept one, and stand on the ladder
-- again (UI.ResetDockPosition, the Settings press): whether there was one to let go.
function Dock:ResetPosition()
    local changed = self.moved ~= nil or self.place ~= nil
    self.moved, self.place = nil, nil
    if PANE.forgetPlace(self) then changed = true end
    pcall(self.Refit, self)
    return changed
end
function Dock:Height() return self.height end
function Dock:Width() return self.width end
-- What the tab bar takes over one row of tabs (0 unless it folded), published for a
-- surface that holds its compact height under the screen by a chrome it does not measure.
function Dock:NavExtra()
    local bar = self.content ~= nil and self.content.tabBar or nil
    return math.max(0, tabHeight(bar) - tabHeight())
end
-- The tallest companion the overlap rung can start under the corner's controls, from
-- the rung's own readings (`overlapReadings`): one gap under the lowest of them down to
-- the floor. Published for a surface that holds its compact height under the corner. In
-- UIParent's units, chrome included; nil without a host or a measurable screen.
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
-- The tab in use, or between visits the one the last visit ended on.
function Dock:LeftOn() return self.selected or self.leftOn end
function Dock:Retries() return self.retries or 0 end
function Dock:HookRefused() return self.hookRefused == true end
-- Why the pane did not mount this session (a missing region, a refused hook, a raise),
-- or nil; recorded once, and the companion took its place.
function Dock:PaneRefused() return self.paneRefused end
-- The pane UI/AHPane.lua built (its frame, our tab, and from the first open its header
-- row and well), or nil.
function Dock:Pane() return self.pane end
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
    -- The pane comes down with the house itself (`PANE.hidden`); nothing here hides it.
    if self.mode == "pane" then
        handOff(self, false)
        return true
    end
    showSurface(self, false)
    self.open = false
    handOff(self, false)
    return true
end

-- `section` names the tab the pane opens on; the other mounts select it themselves.
function Dock:Show(section)
    local ok, host = pcall(self.spec.host)
    if not ok or host == nil then return false end
    -- Opened by hand: a visit that mounted quiet opens all the same.
    self.quiet = nil
    local mounted = mount(self, host) ~= nil
    if mounted and self.mode == "pane" then mounted = PANE.select(self, section) end
    -- Opened by hand: bring the scan section current and start its countdown.
    if mounted then UI.ScanSurfaceRefresh() end
    return mounted
end

-- The player's own toggle, and the ONE place in this file a dock's stored preference is
-- written, its own field alone: a restore is not a change the player made.
function Dock:Toggle()
    -- The pane's tab is the library's own; asked by hand, this brings the pane up and
    -- writes no companion preference.
    if self.mode == "pane" then return PANE.select(self) end
    local opening = not self:IsOpen()
    local key = openField(self)
    if key ~= nil and type(UI.SaveWindowState) == "function" then
        pcall(UI.SaveWindowState, { [key] = opening }, true)
    end
    if opening then return self:Show() end
    return self:Hide()
end

-- Whether the host is on the player's screen. A replacement window keeps Blizzard's
-- loaded and never shows it, so a frame that exists proves nothing.
local function hostOnScreen(host) return PANE.onScreen(host) end

-- A host still off screen a frame after the show edge takes the dock down and hands
-- the lists back; one shown and kept off the screen sends the dock aside until it is
-- back (`PANE.left`). Checked a frame later, not refused at the edge: the client may show
-- its window after this handler runs.
local function armHostCheck(dock)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, 0, function()
        local ok, host = pcall(dock.spec.host)
        if ok and host ~= nil and hostOnScreen(host) then return end
        if ok and PANE.parked(host) then return pcall(PANE.left, dock) end
        pcall(hostGone, dock)
    end))
end

-- The show edge, with the single bounded retry (rule 5). `deferred` marks the retry
-- so an absent host cannot arm an unbounded chain; `remount` is a Settings choice made
-- at the open house (UI/Window.lua), which never selects our pane over the house.
function Dock:Open(deferred, remount)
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
    local mode = mount(self, host)
    if mode == "pane" then PANE.visit(self, host, remount) end
    if mode ~= nil and not hostOnScreen(host) then armHostCheck(self) end
    if mode ~= nil then PANE.watch(self) end
    return mode
end

-- The house on screen, for the pane's steps declared above this reading.
function PANE.hostUp(host) return hostOnScreen(host) end

-- This visit's show edge on the pane. The remembered open (nothing stored yet, or the
-- last visit ended on our pane) is applied once both this listener has run and the
-- house's own OnShow has finished, in whichever order the two came: the house already on
-- screen opens it now, else the house's OnShow hook does (`PANE.handlers`). No timer
-- decides it. A Settings choice made at the house (`remount`) mounts the pane closed and
-- stores nothing: the player clicks our tab, as a separate window chosen over the pane
-- waits for the next visit.
function PANE.visit(dock, host, remount)
    dock.paneListened = true
    if dock.open == true or remount then return dock.open == true end
    local state = windowState()
    if state ~= nil and state.dockPaneOpen == false then return false end
    if hostOnScreen(host) then return PANE.select(dock) end
    PANE.pend(dock)
    return false
end

-- An open that waits for the house, and the page the house stood on as it began to wait.
function PANE.pend(dock)
    dock.panePending, dock.pendingPage = true, PANE.page(dock)
end

-- The page the house stands on: its own display mode, or false while another addon's page
-- is shown there.
function PANE.page(dock)
    local api, ours = UI.AHPane, PANE.field(dock.pane, "frame")
    local ok, tabs = false, nil
    if type(api) == "table" and type(api.ForeignTabs) == "function" then
        ok, tabs = pcall(api.ForeignTabs)
    end
    for _, tab in ipairs(ok and type(tabs) == "table" and tabs or {}) do
        local frame = PANE.field(tab, "frameRef")
        if frame ~= nil and frame ~= ours and PANE.flag(frame) == true then return false end
    end
    return PANE.field(dock.host, "displayMode")
end

-- The visit's watch (`PANE.parking`): `watchOn` is what the dock was last placed against,
-- the host on the screen at the mount or kept off it.
function PANE.watch(dock)
    if not PANE.parking() then return false end
    local frame = dock.parkWatch
    if frame == nil then
        local ok, made = pcall(_G.CreateFrame, "Frame")
        if not ok or type(made) ~= "table" or type(made.SetScript) ~= "function" then
            return false
        end
        frame, dock.parkWatch = made, made
    end
    dock.watchOn = not PANE.parked(dock.host)
    local waited = PANE.PARK_SECONDS
    return (pcall(frame.SetScript, frame, "OnUpdate", function(_, elapsed)
        waited = waited + (tonumber(elapsed) or 0)
        if waited < PANE.PARK_SECONDS then return end
        waited = 0
        pcall(PANE.tick, dock)
    end))
end

function PANE.unwatch(dock)
    local frame = dock.parkWatch
    if frame ~= nil then pcall(frame.SetScript, frame, "OnUpdate", nil) end
    dock.watchOn = nil
end

function PANE.tick(dock)
    local host = dock.host
    if host == nil or PANE.flag(host) == false then return PANE.unwatch(dock) end
    if PANE.screenHidden() then return end
    PANE.leftItem(dock)
    local on = hostOnScreen(host)
    -- A page chosen while the open waits ends the wait, whatever page stands later.
    if dock.panePending and not on and PANE.page(dock) ~= dock.pendingPage then
        dock.panePending = nil
    end
    if on == dock.watchOn then return end
    if on then return PANE.returned(dock) end
    return PANE.left(dock)
end

-- The host went off the screen: the window takes back the pane's lists (the pane stays
-- selected, and they come back with the house); a separate window stands down, as for a
-- host that hid, storing nothing; an `edge` dock moves to the screen's edge.
function PANE.left(dock)
    dock.watchOn = false
    if dock.mode == "pane" then
        if dock.open == true then handOff(dock, false) end
        return true
    end
    if dock.spec.edge == true then
        if dock.side == "edge" then return true end
        return PANE.remount(dock)
    end
    dock:Hide()
    if dock.toggle ~= nil then call(dock.toggle, "Hide") end
    return true
end

-- The host is back on the screen: the pane's lists, or the open it was waiting for; any
-- other dock mounts again, at its own show edge, by the player's stored answers.
function PANE.returned(dock)
    dock.watchOn = true
    if dock.mode == "pane" then
        if dock.open == true then
            dock.panePending = nil
            handOff(dock, true)
            if dock.paneListened then PANE.store(true) end
            return true
        end
        if dock.panePending and dock.paneListened then
            dock.panePending = nil
            -- Only onto the page that stood as the open began to wait: a page the player or
            -- another addon chose there meanwhile keeps the house.
            local page = PANE.page(dock)
            if page == false or page ~= dock.pendingPage then return false end
            return PANE.select(dock)
        end
        return false
    end
    return PANE.remount(dock)
end

function PANE.remount(dock)
    if dock.id ~= "auction" then
        -- A panel standing open stays open: a visit's quiet is its show edge's word alone.
        if dock.open == true then
            dock.quiet = nil
            local ok, mode = pcall(dock.Open, dock)
            return ok and mode ~= nil
        end
        local edge = BBB[dock.spec.showMethod]
        if type(edge) == "function" then return (pcall(edge, BBB)) end
    end
    local mode = dock:Open()
    pcall(UI.ScanSurfaceRefresh)
    return mode ~= nil
end

-- Wire the edges; nothing is built until a mount. The hide event is heard on every
-- flavor beside the host's OnHide hook, and `hostGone` is idempotent: the hook alone
-- misses a host that never showed, or one whose OnHide another addon replaced, which
-- drops every hook on it.
function Dock:Init()
    if not shellEnabled() then return false end
    local spec = self.spec
    -- A PRIVATE FRAME for the merchant and bank docks: their show events are held by
    -- bare AceEvent registrations (Inventory.lua's BANKFRAME_OPENED), and a fan-out
    -- registration would take the callback away from them. Our frame hears the event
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
        pcall(BBB.AddEventListener, BBB, spec.hideEvent, spec.hideMethod, spec.priority)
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
            priority = tonumber(spec.priority) or UI.DOCK_PRIORITY,
            sections = type(spec.sections) == "table" and spec.sections or {},
            sectionsAt = type(spec.sectionsAt) == "function" and spec.sectionsAt or nil,
            waiting = type(spec.waiting) == "string" and spec.waiting or nil,
            statusTab = spec.statusTab == true,
            ownSurfaces = spec.ownSurfaces == true,
            privateEvents = spec.privateEvents == true,
            hostSkin = spec.hostSkin == true,
            edge = spec.edge == true,
            settings = type(spec.settings) == "table" and spec.settings or nil,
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

-- Every dock this session built, by id, sorted (BBB._introspect.DockIds): the registry a
-- walk over the mounts reads rather than a copy of the ids.
BBB._seams.DockIds = function()
    local out = {}
    for id in pairs(docks) do out[#out + 1] = id end
    table.sort(out)
    return out
end

-- ── The three instances ─────────────────────────────────────────────────────
--
-- Merchant and bank share the auction house's contract. The taint rule is the auction
-- house's alone (no protected purchase path behind MerchantFrame or BankFrame), so they
-- take the ordinary companion mount and declare no embed.
function UI.AHDock()
    return UI.Dock("auction", {
        host = HOSTS.auction,
        embed = function() return panelRegion() end,
        showEvent = "AUCTION_HOUSE_SHOW",
        showMethod = "OnAuctionDockShow",
        hideEvent = "AUCTION_HOUSE_CLOSED",
        hideMethod = "OnAuctionDockClosed",
        priority = UI.DOCK_PRIORITY,
        -- Asked here (from `BBB:InitAHDock` at OnEnable), never at file scope, and asked
        -- AGAIN at the build through `sectionsAt`, since GetGameVersion() can still read
        -- `classic-era` at OnEnable and UI.Dock memoises the spec. The tab a visit opens
        -- on is `PANE.opening`'s.
        sections = ahSections(),
        sectionsAt = ahSections,
        statusTab = true,
        settings = { tab = "auction", group = function()
            return PANE.SETTINGS_GROUPS[docks.auction and docks.auction.selected or ""]
        end },
        -- A skinning suite flattens this host beside us (`skinDock`).
        hostSkin = true,
    })
end

-- The merchant's and bank's docks carry VendorHistory.lua's "this visit" and its warning
-- and Warehouse.lua's move list with its one press; both hear their windows on a private
-- frame (see `Dock:Init`).
function UI.MerchantDock()
    return UI.Dock("merchant", {
        host = HOSTS.merchant,
        showEvent = "MERCHANT_SHOW",
        showMethod = "OnMerchantDockShow",
        hideEvent = "MERCHANT_CLOSED",
        hideMethod = "OnMerchantDockClosed",
        priority = UI.DOCK_PRIORITY,
        sections = { "vendor" },
        waiting = "VendorDockWaiting",
        ownSurfaces = true,
        privateEvents = true,
        edge = true,
        hostSkin = true,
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
        settings = { group = "panels", tab = function()
            local info = type(BBB.PreferenceInfo) == "function" and BBB:PreferenceInfo("panel.bank")
            return type(info) == "table" and info.page or "game"
        end },
        hostSkin = true,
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
    -- Bring the scan section current at every visit: the second auctioneer of a session
    -- would otherwise show the last visit's verdict. A no-op where no scan view is
    -- mounted.
    UI.ScanSurfaceRefresh()
    -- The /bbb window, open on a list this house is for, steps off the house
    -- (UI/Window.lua); after the mount, which decides whether the dock is open.
    if type(UI.SlideWindowOffHouse) == "function" then pcall(UI.SlideWindowOffHouse) end
    return mode ~= nil
end

function BBB:OnAuctionDockClosed()
    local dock = UI.DockById("auction")
    if dock == nil then return false end
    local gone = hostGone(dock)
    -- The visit's end, never inside one: where DockTabs.lua answers the tab a visit opens on,
    -- it answers the next visit's afresh ("Where you left it" from the pick it stored).
    if type(BBB.DockTabs) == "table" then
        dock.leftOn, dock.selected = dock.selected or dock.leftOn, nil
    end
    return gone
end

-- The auction dock's tabs as its row has them, or will at its build: a fresh list, nil
-- where there is no auction dock.
function UI.DockTabIds()
    local dock = docks.auction
    if dock == nil then return nil end
    local list = dock.content ~= nil and dock.spec.sections or ahSections()
    local out = {}
    for i, id in ipairs(list) do out[i] = id end
    return out
end

-- The word the dock's row draws for a section, the registered surface's own first.
function UI.DockTabWord(id)
    local dock = docks.auction
    if dock == nil then return nil end
    local key, fallback = captionPair(dock, id)
    if key == nil then return nil end
    return label(key, fallback)
end

-- The row put in DockTabs.lua's order at once: the members the dock already has, Status
-- first, then the well and the window fitted to it. Before the build, the build takes it.
function UI.DockReorder()
    local dock = docks.auction
    if dock == nil then return false end
    local current = dock.spec.sections
    local list = PANE.tell("Order", current)
    if type(list) ~= "table" or #list ~= #current then return false end
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    if bar == nil or type(bar.SetOrder) ~= "function" then
        dock.spec.sections = list
        return true
    end
    local ids = {}
    if dock.spec.statusTab then ids[1] = "status" end
    for _, id in ipairs(list) do ids[#ids + 1] = id end
    local ok, moved = pcall(bar.SetOrder, bar, ids)
    if not ok or moved ~= true then return false end
    dock.spec.sections = list
    placeWell(dock)
    pcall(dock.Refit, dock)
    return true
end

-- The player's switch for each panel beside a Blizzard window: Core.lua's profile cells,
-- set from the Settings page (Preferences.lua). The auction house's dock has none: on
-- WoW Forever it is the only scan surface.
local PANEL_SWITCHES = { merchant = "merchantdock", bank = "bankdock" }

-- Off only on a stored `false`: an unreadable cell is not "off".
function UI.DockSwitchedOff(id)
    local section = PANEL_SWITCHES[id]
    if section == nil or type(BBB.ProfileTable) ~= "function" then return false end
    local ok, pref = pcall(BBB.ProfileTable, BBB, section)
    return ok and type(pref) == "table" and pref.enabled == false
end

-- Whether this install has the panel a switch is for: the dock `BBB:InitLogisticsDocks`
-- built, holding the surface its owning file published, with its show event wired.
function UI.DockOffered(id)
    local dock = PANEL_SWITCHES[id] ~= nil and docks[id] or nil
    if dock == nil or dock.wired ~= true or not shellEnabled() then return false end
    return dock.surfaces[dock.spec.sections[1]] ~= nil
end

-- Whether this merchant visit has nothing for the dock to list: VendorHistory.lua's own
-- answer (`BBB:VendorDockShouldShow`), feature-detected. Only a plain `false` keeps the
-- panel shut; a build without the answer, or one that raises, shows it as before. Second,
-- after how many seconds to ask it once more, or nil.
local function merchantQuiet()
    local fn = BBB.VendorDockShouldShow
    if type(fn) ~= "function" then return false end
    local ok, show, again = pcall(fn, BBB)
    return ok and show == false, ok and tonumber(again) or nil
end

-- A visit that mounted closed over greys alone, asked once more: the panel opens then unless they
-- were sold meanwhile. A panel the player opened or closed since is his (`quiet` is let go), and
-- one he closed at an earlier merchant stays closed (`mount`).
local function askMerchantAgain(dock, seconds)
    local timer, asked = _G.C_Timer, {}
    dock.asked = asked
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    pcall(timer.After, seconds, function()
        if dock.asked ~= asked or dock.atHost ~= true or not dock.quiet
            or UI.DockSwitchedOff("merchant") then
            return
        end
        local ok, show = pcall(BBB.VendorDockShouldShow, BBB, true)
        if not ok or show ~= true then return end
        dock.quiet = nil
        pcall(dock.Open, dock)
    end)
end

-- The panel beside a vendor appears when BBB:VendorDockShouldShow says the visit has
-- something for it: on every manifest a carried stack worth more at auction, a sold
-- stack's warning or a sale the history could not keep; on Retail and WoW Forever also a stack
-- a merchant is the better way out for, greys alone a second later where none was sold meanwhile.
-- Otherwise the visit mounts it closed, the toggle still there to open it by hand.
function BBB:OnMerchantDockShow()
    local dock = UI.DockById("merchant")
    if dock == nil then return false end
    dock.atHost = true
    if UI.DockSwitchedOff("merchant") then return false end
    local quiet, again = merchantQuiet()
    dock.quiet, dock.asked = quiet or nil, nil
    local opened = dock:Open() ~= nil
    if quiet and again ~= nil then askMerchantAgain(dock, again) end
    return opened
end

function BBB:OnMerchantDockClosed()
    local dock = UI.DockById("merchant")
    if dock == nil then return false end
    dock.atHost = nil
    return hostGone(dock)
end

function BBB:OnBankDockShow()
    local dock = UI.DockById("bank")
    if dock == nil then return false end
    dock.atHost = true
    if UI.DockSwitchedOff("bank") then return false end
    return dock:Open() ~= nil
end

function BBB:OnBankDockClosed()
    local dock = UI.DockById("bank")
    if dock == nil then return false end
    dock.atHost = nil
    return hostGone(dock)
end

-- A panel's switch moved (Preferences.lua's `apply`). Off takes a panel standing beside
-- its window down now, toggle and all, and the next visit's show edge leaves it down. On
-- mounts it now where its window is open, through that window's own show edge; otherwise
-- at the next visit.
function UI.DockSwitched(id, on)
    local dock = PANEL_SWITCHES[id] ~= nil and docks[id] or nil
    if dock == nil then return false end
    if not on then return (pcall(hostGone, dock)) end
    if dock.atHost ~= true or dock.open == true then return true end
    local ok, host = pcall(dock.spec.host)
    if not ok or host == nil or not (hostOnScreen(host) or PANE.edge(dock, host)) then
        return true
    end
    local edge = BBB[dock.spec.showMethod]
    if type(edge) == "function" then pcall(edge, BBB) end
    return true
end

-- Called once from Core:OnEnable, on every flavor. It joins the AUCTION_HOUSE_SHOW
-- fan-out at priority 40 everywhere; on Retail the first lane to register seeds the
-- (silent there) `OnAuctionHouseModernCue`, and the suite pins the list's order.
function BBB:InitAHDock()
    local dock = UI.AHDock()
    if dock == nil then return false end
    local wired = dock:Init()
    self:InitLogisticsDocks()
    return wired
end

-- The merchant and bank docks, each with the one surface its owning file builds.
-- Feature-detected: a build without VendorHistory.lua or Warehouse.lua mounts no dock
-- over that window, which is exactly what those windows had before. Answers how many
-- were wired.
function BBB:InitLogisticsDocks()
    local wired = 0
    for _, pair in ipairs({
        { dock = UI.MerchantDock, surface = "VendorDockSurface", id = "vendor" },
        { dock = UI.BankDock, surface = "WarehouseDockSurface", id = "warehouse" },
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
