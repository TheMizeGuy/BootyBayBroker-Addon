-- The dock: our surfaces beside or inside a Blizzard window (auction house, merchant, bank). It
-- writes into no frame it does not own and calls no `PanelTemplates_` function: a taint there
-- breaks the player's own protected purchases. What the pane does to the house is
-- `UI/AHPane.lua`'s.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

-- ── Named quantities ────────────────────────────────────────────────────────
-- The legacy `AuctionFrame` is 832 px wide and the smallest `UIParent` 1024, so a wider companion
-- could not stand beside it.
UI.DOCK_COMPANION_WIDTH = 380
UI.DOCK_COMPANION_GAP = 4
-- Last among the collectors that hear the auction house open (lower runs first).
UI.DOCK_PRIORITY = 40
-- Used only where the tab row cannot be measured (`tabRowGap`): Classic tabs overlap by this much,
-- modern ones stand 3 apart.
UI.DOCK_TAB_OVERLAP = 15
-- Used only where the tab row's level cannot be read (`liftToggle`); this is the least that clears
-- the host itself.
UI.DOCK_TOGGLE_LEVEL_LIFT = 2
-- The height Blizzard's panel templates keep for their title bar; a body that starts higher is
-- drawn through the title.
UI.DOCK_TITLE_BAR = 26
-- The rect of the `Bg` in Blizzard's `DefaultPanelBaseTemplate`; the companion's ground covers it
-- exactly.
UI.DOCK_TEMPLATE_GROUND = { left = 6, top = -21, right = -2, bottom = 2 }
UI.DOCK_BODY_PAD = 12
-- The dock's inset inside the legacy panel's 736 x 332 well.
UI.DOCK_WELL_INSET = 12
-- Between the tab row's rule and the pane under it, on the companion mount only.
UI.DOCK_NAV_GAP = 8
-- The height of a section that cannot measure itself: room for a `UI.StateView`.
UI.DOCK_SECTION_MIN_HEIGHT = 96
-- What a surface's `contentWidth(container, "compact")` should answer; more makes the companion too
-- wide to stand beside its host.
UI.DOCK_COMPACT_CONTENT_WIDTH = UI.DOCK_COMPANION_WIDTH - (2 * UI.DOCK_BODY_PAD)
-- With less height than this above or below the host, the dock overlaps it instead (`UI.DockSide`).
UI.DOCK_COMPACT_MIN_HEIGHT = 300

-- ── The dock's own vocabulary ───────────────────────────────────────────────
-- `test_locales` reads each literal key beside its fallback. A registered surface's own `tabKey`
-- and `tabFallback` win over these.
local TEXT = {
    status = function() return label("UI_DOCK_TAB_STATUS", "Status") end,
    scan = function() return label("UI_DOCK_TAB_SCAN", "Scan") end,
    shopping = function() return label("UI_DOCK_TAB_SHOPPING", "Shopping") end,
    auctioning = function() return label("UI_DOCK_TAB_AUCTIONING", "Auctioning") end,
    cancel = function() return label("UI_DOCK_TAB_CANCEL", "Cancel scan") end,
    watch = function() return label("UI_DOCK_TAB_WATCH", "Watch") end,
    deals = function() return label("UI_DOCK_TAB_DEALS", "Deals") end,
    upgrades = function() return label("UI_DOCK_TAB_UPGRADES", "Upgrades") end,
    toggle = function() return label("UI_DOCK_IN_AH", "BootyBayBroker") end,
    -- The legacy row already ends in our "BootyBay" tab, so this one is named for what it opens.
    toggleLegacy = function() return label("UI_DOCK_IN_AH_LEGACY", "Buying and selling") end,
}

-- The same words as (key, fallback) pairs for `UI.Button`; they must match `TEXT`.
local CAPTION = {
    status = { "UI_DOCK_TAB_STATUS", "Status" },
    scan = { "UI_DOCK_TAB_SCAN", "Scan" },
    shopping = { "UI_DOCK_TAB_SHOPPING", "Shopping" },
    auctioning = { "UI_DOCK_TAB_AUCTIONING", "Auctioning" },
    cancel = { "UI_DOCK_TAB_CANCEL", "Cancel scan" },
    watch = { "UI_DOCK_TAB_WATCH", "Watch" },
    deals = { "UI_DOCK_TAB_DEALS", "Deals" },
    upgrades = { "UI_DOCK_TAB_UPGRADES", "Upgrades" },
    toggle = { "UI_DOCK_IN_AH", "BootyBayBroker" },
    toggleLegacy = { "UI_DOCK_IN_AH_LEGACY", "Buying and selling" },
}

function UI.DockTabCaption(id)
    local resolver = TEXT[id]
    if type(resolver) ~= "function" then return nil end
    local ok, text = pcall(resolver)
    if not ok or type(text) ~= "string" then return nil end
    return text
end

-- ── Guarded client access ───────────────────────────────────────────────────

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- Contained because a foreign frame's `__index` may raise, which would end the auction house's show
-- event.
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

-- A global under a frame's name may be another addon's table, and `SetPoint` against one raises.
local function frameOrNil(value)
    if type(value) ~= "table" then return nil end
    if type(value.GetObjectType) ~= "function" then return nil end
    return value
end

-- `unknown` never embeds.
local function auctionGeneration()
    if type(BBB.AuctionGeneration) ~= "function" then return "unknown" end
    local ok, verdict = pcall(BBB.AuctionGeneration, BBB)
    if not ok or type(verdict) ~= "string" then return "unknown" end
    return verdict
end

-- ── The declared hosts ──────────────────────────────────────────────────────
-- Read at each call: the client creates these windows only when it first loads them.
local HOSTS = {
    auction = function()
        local generation = auctionGeneration()
        if generation == "legacy" then return frameOrNil(_G.AuctionFrame) end
        if generation == "modern" then return frameOrNil(_G.AuctionHouseFrame) end
        return frameOrNil(_G.AuctionHouseFrame) or frameOrNil(_G.AuctionFrame)
    end,
    merchant = function() return frameOrNil(_G.MerchantFrame) end,
    -- Not every client has both. The character bank comes first: it is the window a move task
    -- needs.
    bank = function()
        return frameOrNil(_G.BankFrame) or frameOrNil(_G.AccountBankPanel)
    end,
}

-- ── The reserved region on the legacy panel ─────────────────────────────────
local function panelRegion()
    if type(BBB.AuctionPanelDock) ~= "function" then return nil end
    local ok, region = pcall(BBB.AuctionPanelDock, BBB)
    if not ok then return nil end
    return frameOrNil(region)
end

-- ── The stored preference ───────────────────────────────────────────────────
-- Only the player's wish for a separate window is stored; where the dock embeds is up to the
-- client.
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

-- A table because this file is near Lua's limit of 200 locals.
local PANE = {}

-- A reading off a frame the client owns may be a secret value: `type` works on it, and any
-- comparison, arithmetic or truth test raises. So `issecretvalue` is asked before anything else
-- touches it.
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

-- Where the player dropped each dock, saved as `dockPlaces`: the offset of our top left from the
-- host's top right, used only beside the host it was dropped beside. Only these hosts are kept,
-- which bounds the table.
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

function PANE.offset(value)
    local limit = tonumber(UI.WINDOW_MAX_OFFSET) or 4096
    return math.max(-limit, math.min(limit, math.floor(value + 0.5)))
end

-- Every readable kept place by dock id, and whether `id` has a cell at all, a garbled one included.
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

-- nil too where a newer build wrote the table (`state.future`).
function PANE.place(dock, host)
    local name = PANE.placeHost(dock, host)
    local state = windowState()
    if name == nil or state == nil or state.future then return nil end
    local place = PANE.storedPlaces(dock.id)[dock.id]
    if place == nil or place.host ~= name then return nil end
    return place
end

-- Only the player's own drag may call this.
function PANE.keepPlace(dock, host, moved)
    local name = PANE.placeHost(dock, host)
    if name == nil or type(UI.SaveWindowState) ~= "function" then return false end
    local places = PANE.storedPlaces(dock.id)
    places[dock.id] = { host = name, x = PANE.offset(moved.x), y = PANE.offset(moved.y) }
    return (pcall(UI.SaveWindowState, { dockPlaces = places }, true))
end

function PANE.forgetPlace(dock)
    local places, held = PANE.storedPlaces(dock.id)
    if not held or type(UI.SaveWindowState) ~= "function" then return false end
    places[dock.id] = nil
    return (pcall(UI.SaveWindowState, { dockPlaces = places }, true))
end

-- A client that answers no shown reading keeps its dock.
function PANE.onScreen(host) return BBB.OnScreen(host, true) end

-- The saved field for whether this dock is open, or nil for a dock that keeps none.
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

local function stateModel(id, variant)
    if type(UI.StateModel) ~= "function" then return nil end
    local ok, model = pcall(UI.StateModel, variant or "empty", id)
    if not ok or type(model) ~= "table" then return nil end
    -- The surface's own name says more under its tab than the generic "Nothing here".
    if type(TEXT[id]) == "function" then model.titleResolver = TEXT[id] end
    return model
end

-- ── The scan section ────────────────────────────────────────────────────────
-- The only scan surface where the modern house runs: `AuctionTab.lua` serves the legacy window
-- alone. It is not registered because it has no sidebar row; `surfaceEntry` looks here first. Every
-- number in it is a count of listings, never a price.

local function foreverClient()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and version == "forever"
end

-- On these two the scan waits up to five minutes for an answer.
local function retailOrForeverClient()
    if type(BBB.GetGameVersion) ~= "function" then return false end
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    return ok and (version == "retail" or version == "forever")
end

-- ── A host kept off the screen ──────────────────────────────────────────────
-- Another addon may keep the host shown but out of sight. On Retail and WoW Forever the dock then
-- steps aside, stores nothing, and returns with the host. A dock with `spec.edge` (the merchant's,
-- which holds the only Sell press) moves to the screen edge instead. Our own frame reads the host
-- every `PARK_SECONDS`; nothing is hooked on the host.
PANE.PARK_SECONDS = 0.25

function PANE.parking() return retailOrForeverClient() end

-- The host's own shown flag, or nil where it cannot be read plainly.
function PANE.flag(host)
    local fn = field(host, "IsShown")
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, host)
    if not ok or PANE.secret(value) or type(value) ~= "boolean" then return nil end
    return value
end

-- Shown by its own flag, yet off the player's screen.
function PANE.parked(host)
    return host ~= nil and PANE.parking() and PANE.flag(host) == true
        and not PANE.onScreen(host)
end

function PANE.edge(dock, host) return dock.spec.edge == true and PANE.parked(host) end

-- With the whole interface hidden (Alt+Z, a cinematic) every host is off the screen, so nothing may
-- move, close or be stored until it returns.
function PANE.screenHidden() return PANE.flag(rawget(_G, "UIParent")) == false end

-- WoW Forever by edition, so that its Scan tab stays while the house is still unread.
local function replicateClient()
    if foreverClient() then return true end
    local fn = BBB.ReplicateLaneSupported
    if type(fn) ~= "function" then return false end
    local ok, supported = pcall(fn, BBB)
    return ok and supported == true
end

-- The order on Classic clients; Retail and WoW Forever show `DockTabs.lua`'s order (`ahSections`).
local AH_SECTIONS = { "shopping", "auctioning", "cancel" }
local AH_SECTIONS_SCAN = { "scan", "shopping", "auctioning", "cancel" }
local AH_SECTIONS_WATCH = { "scan", "shopping", "watch", "auctioning", "cancel" }

local DOCK_ONLY = {}
-- Those that stand after Shopping where their own file offers them (UI/HouseFeeds.lua).
local FEED_TABS = { "deals", "upgrades" }

--- A dock tab with no sidebar row (WoW Forever's Watch, Deals, Upgrades): true, or false for any
--- other id, an entry without build/tabKey/tabFallback, or a second, different entry. An entry's
--- `offered(building)` says whether this character has the tab, asked with true as the row is built.
function UI.RegisterDockOnlySurface(id, entry)
    if id ~= "watch" and id ~= "deals" and id ~= "upgrades" then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function"
        or type(entry.tabKey) ~= "string" or type(entry.tabFallback) ~= "string" then
        return false
    end
    if DOCK_ONLY[id] ~= nil then return DOCK_ONLY[id] == entry end
    DOCK_ONLY[id] = entry
    return true
end

-- Asked at each call: a client that did not load Watch's engine has no Watch tab.
local function watchClient()
    return type(BBB.WatchState) == "function" and DOCK_ONLY.watch ~= nil
end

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
-- sections into tabs (`building`); see `resolveSections` for the window between them.
local function ahSections(building)
    local list = AH_SECTIONS
    if replicateClient() then
        list = watchClient() and AH_SECTIONS_WATCH or AH_SECTIONS_SCAN
    end
    local feeds = {}
    for _, id in ipairs(list ~= AH_SECTIONS and FEED_TABS or {}) do
        local entry = DOCK_ONLY[id]
        local ok, offered = false, false
        if entry ~= nil then ok, offered = pcall(entry.offered, building == true) end
        if ok and offered == true then feeds[#feeds + 1] = id end
    end
    if #feeds > 0 then
        local whole = {}
        for _, id in ipairs(list) do
            whole[#whole + 1] = id
            for _, feed in ipairs(id == "shopping" and feeds or {}) do whole[#whole + 1] = feed end
        end
        list = whole
    end
    local ordered = PANE.tell("Order", list)
    if type(ordered) == "table" and #ordered == #list then return ordered end
    return list
end

-- One contained read off the addon table: some editions do not load the file behind it, and a paint
-- must not raise.
local function ask(name, arg)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, arg)
    if not ok then return nil end
    return value
end

-- Seconds until the account may ask for a whole-market scan again, or nil when it may now.
local function replicateWait()
    local wait = tonumber(ask("ReplicateThrottleWait"))
    if wait == nil or wait ~= wait or wait <= 0 or wait == math.huge then return nil end
    return wait
end

-- Rounded up: "0 min" would read as "now" while a scan is still refused.
local function waitMinutes(wait)
    return math.max(1, math.ceil(wait / 60))
end

-- `UI.Button` needs (key, fallback) pairs, so `SCAN_PAIR` repeats some of these; the two must
-- match.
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
    -- Shown on hover over a live press; a greyed one gives `waitReason` instead.
    allowance = function()
        return label("UI_DOCK_SCAN_TIP_ALLOWANCE",
            "Your account can run one whole-market scan every 15 minutes.")
    end,
    -- The press runs `BBB:RequestSync`, which reloads the interface.
    save = function() return label("UI_DOCK_SCAN_SAVE", "Reload to save") end,
    saveTip = function()
        return label("UI_DOCK_SCAN_SAVE_TIP",
            "Reloads your interface to save this scan now.")
    end,
    combat = function()
        return label("UI_DOCK_SCAN_COMBAT", "In combat: reload once the fight ends.")
    end,
    -- Said only until this house has a finished scan (`paintScan`).
    rewardForever = function()
        return label("UI_DOCK_SCAN_REWARD_FOREVER",
            "When a scan finishes, your item tooltips and bags show this"
            .. " realm's prices right away.")
    end,
    -- The sentence `/bbb scan` prints in the same state.
    wait = function()
        local wait = replicateWait()
        if wait == nil then return nil end
        return BBB.FormatLabel("SCANMSG_REPLICATE_WAIT",
            "One whole-market scan every 15 min: the next in %d min.", waitMinutes(wait))
    end,
    -- The press's hover while Scan now reads the house page by page instead
    -- (`BBB:BrowseWalkOffered`): what this press reads, and when it scans the whole market again.
    tipWalk = function()
        return BBB.FormatLabel("UI_DOCK_SCAN_TIP_WALK", "Reads every item's min buyout page by"
            .. " page. A whole-market scan is available in %d min.", waitMinutes(replicateWait() or 0))
    end,
    items = function(n)
        local phrase = BBB.ItemCountPhrase and BBB:ItemCountPhrase(n)
        return phrase or tostring(tonumber(n) or 0)
    end,
    -- The same promise off WoW Forever, in the legacy panel's words.
    reward = function()
        return label("AH_TAB_SCAN_REWARD",
            "When a scan finishes, your item tooltips and bags show this"
            .. " realm's prices right away.")
    end,
    -- Without the minutes: the text is fixed when the player hovers, and the line above carries the
    -- count.
    waitReason = function()
        return label("UI_DOCK_SCAN_WAIT_REASON",
            "The auction house allows one whole-market scan every 15 minutes.")
    end,
    -- These two sentences name the Reload press that stands beside them.
    setup = function()
        -- An app never signed in waits for its sign-in, not for a sync.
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
    -- `/bbb status`'s sentence where scans are kept on this computer; it hovers over the state
    -- title. No Reload press stands here, so it names `/reload`.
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

-- The state line's titles; `scanVerdict` picks one.
local SCAN_STATE = {
    ready = function() return label("UI_DOCK_SCAN_STATE_READY", "Ready to scan") end,
    -- Stands over the line that says how fresh the delivered prices are.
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

-- nil when a scan may run here, else the refusal as (key, fallback) and its `SCAN_STATE` title. It
-- must ask what the scan itself asks (`beginVisit` in `ReplicateScan.lua`).
local function scanLaneShut()
    local region = ask("GetUploadRegionKey")
    if not region or ask("HasSweepLane", region) ~= true then
        return "STATUS_SCAN_UNSUPPORTED",
            "Auction scan sharing is not available for this game version or region",
            "unavailable"
    end
    if ask("ScanSweepAllowed", region) ~= true then
        -- An `AppData.lua` with no policy also closes the scan while the app is signed in, where
        -- "sign in" would be wrong advice.
        if ask("CollectionPolicyUnwritten") == true then
            if ask("AppNotSignedIn") == true then
                -- The chat sentence carries no full stop.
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

-- Whether this is a neutral house that is scanned as a market of its own.
local function neutralKeyed()
    return ask("NeutralHouseKeyed") == true
end

-- Whether this is a neutral house that is not scanned at all.
local function neutralHouse()
    return ask("IsNeutralAuctionHouse") == true and not neutralKeyed()
end

-- Whether this is a WoW Forever house the client's answers do not identify; it is not scanned
-- either.
local function unnamedHouse()
    return ask("IsUnidentifiedAuctionHouse") == true
end

-- The age of the newest delivered price where this install needs no scan, else nil. Not at a
-- neutral house: the delivered prices are the faction market's. A stamp slightly ahead of the clock
-- reads as now.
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

-- Whether updating the desktop app is all this neutral house's scan needs. The other conditions
-- must match `neutralHouseKeyed` in `ReplicateScan.lua`.
local function neutralWantsNewerApp()
    if not foreverClient() or ask("HelperNeutralHouseScans") == true then return false end
    if ask("IsStandalone") ~= false then return false end
    local faction = ask("GetUploadFaction")
    if faction ~= "Alliance" and faction ~= "Horde" then return false end
    local region = ask("GetUploadRegionKey")
    return type(region) == "string" and ask("LocalSweepOnlyMarket", region) == false
        and ask("SweepKeptHere", region) ~= true
end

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

local function neutralKeyedText()
    return label("SCANMSG_NEUTRAL_HOUSE_KEYED", "This is a neutral auction house. Its scan is saved"
        .. " separately from your faction's.")
end

-- The server time this visit began. The scan's own listener runs before the dock's show edge, so a
-- scan already running moves the stamp back to its own start.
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

-- Must be spelled as the scan's record spells it.
local function thisHouseKey()
    local region = ask("GetUploadRegionKey")
    local realm
    if neutralKeyed() then
        realm = ask("GetUploadRealmName")
        if type(realm) == "string" then realm = realm .. "-Neutral" end
    else
        -- No upload realm is named, so the key is the one our own scan is stored under.
        if type(BBB.OwnScanRealm) == "function" and ask("GetUploadRealmName") == nil then
            local own = ask("OwnScanKey")
            if type(own) == "string" then return own end
        end
        realm = ask("GetRealmKey")
    end
    if type(region) ~= "string" or type(realm) ~= "string" then return nil end
    return region .. "/" .. realm
end

-- Whether the last scan's verdict may be shown here. The record is account-wide and outlives the
-- session, so it counts only at its own house, and only from this visit or while the allowance it
-- spent is still closed. Another addon's scan spends that allowance too.
local function recordIsThisHouses(last)
    if type(last) ~= "table" then return false end
    local key = thisHouseKey()
    return key ~= nil and last.key == key
end

local function verdictIsThisVisits(last)
    if not recordIsThisHouses(last) then return false end
    local started = tonumber(last.visitStartedAt)
    if started ~= nil and visitSince ~= nil and started >= visitSince then return true end
    -- A record of another addon's answer read here is the answer that spent the allowance.
    return replicateWait() ~= nil
        and (ask("ReplicateWindowForeign") ~= true or last.origin == "foreign")
end

function UI.ScanVerdictStands(last) return verdictIsThisVisits(last) end

-- Whether this session holds a scan of this house that is not on disk yet, which a reload saves.
-- The last verdict cannot say: a refused scan may follow a stored one.
local function scanCaptured()
    local key = thisHouseKey()
    return key ~= nil and ask("ReplicateSweepUnsaved", key) == true
end

-- `PLAYER_REGEN_DISABLED` fires before `InCombatLockdown` answers true, so the event's flag is read
-- first.
local fighting = false

local function inCombat()
    if fighting then return true end
    return BBB.ActionKit.inCombat("open")
end

-- An unreadable preference counts as off.
local function priceLineShown(section)
    local preference = ask("ProfileTable", section)
    return type(preference) == "table" and preference.enabled and true or false
end

-- Which of the player's price lines the finished scan now feeds, or nil. A Retail scan keeps one
-- figure an item, so gear and battle pets are not priced from it.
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

-- A scan the store refused, because it holds a larger recent one, gets no sentence about prices.
function SCAN_TEXT.done(last)
    local priced = scanPricedText()
    if last.origin == "foreign" then
        local foreign = label("UI_DOCK_SCAN_FOREIGN",
            "Read from another addon's whole-market scan.")
        priced = priced and (priced .. " " .. foreign) or foreign
    end
    return priced
end

-- The sentence (nil where the title says it all), the tone, the title, and true for the delivered
-- prices' line. Tones: "muted" for a limit of the game or house, "warn" for what the player can
-- clear or wait out, "danger" for a refused or abandoned scan. Each key stands beside its fallback,
-- never in a table of pairs, because `test_locales` reads them here.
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
            local total = BBB.ListingPhrase and BBB:ListingPhrase(live.listingsSeen)
            -- A listing still waiting for its item's data is not counted as read yet.
            local answered = live.listingsRead
                and math.max(0, live.listingsRead - (tonumber(live.pending) or 0)) or live.rows
            local read = BBB.GroupDigits(("%.0f"):format(tonumber(answered) or 0))
            -- Between two parts of the list everything received is read, and the total is not known
            -- yet.
            if total and live.more == true then
                return BBB.FormatLabel("UI_DOCK_SCAN_READING_MORE", "Read %s so far. Keep the"
                    .. " auction house open until the scan finishes.",
                    BBB:ListingPhrase(tonumber(answered) or 0)), "info", SCAN_STATE.running
            end
            -- Closing the house now would lose listings, and Retail keeps a scan only whole.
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
        -- Name how long the last scan took, else how long the scan waits before it gives up
        -- (`answerDeadline` in `ReplicateScan.lua`), so that a long silence is expected.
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
    -- Waits between a walk's own pages (`gate`, `pace`) count as reading.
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
    -- Before the last verdict, which belongs to another house.
    if neutralHouse() then return neutralText(), "muted", SCAN_STATE.neutral end
    if unnamedHouse() then
        return label("SCANMSG_UNIDENTIFIED_HOUSE",
            "Can't tell which auction house this is. Use your faction's."),
            "muted", SCAN_STATE.unavailable
    end
    local last = ask("ReplicateLastVisit")
    -- How this visit's page-by-page read ended, unless a whole-market scan began here after it. Its
    -- min buyout appears only beside a price the item already has, and the lines say so.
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
    -- What was priced comes before why the scan stopped: a house larger than one upload is still
    -- priced whole.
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
        -- Blame the close only where it cut the read: a scan can also stop with the house still
        -- open.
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
        -- The allowance is spent all the same: a countdown stands under it, or Scan now reads
        -- the house page by page meanwhile.
        return label("UI_DOCK_SCAN_EMPTY", "The auction house answered with no listings."
            .. " It may not have been ready; scan again."),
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
        -- The sentence the scan prints in chat for the same timeout.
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
        return label("SCANMSG_LIST_GONE",
            "The auction house stopped answering, so the scan priced nothing."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-cut-short"
        or (reason == "replicate-unresolved" and ask("RetailOwnScanMarket") == true) then
        -- Retail prices nothing from a scan that is not whole.
        return label("UI_DOCK_SCAN_NOTHING_PRICED", "The scan could not read every listing,"
            .. " so nothing was priced."), "warn", SCAN_STATE.stopped
    elseif reason == "replicate-unresolved" then
        return label("UI_DOCK_SCAN_PARTIAL", "The game could not read some listings."),
            "warn", SCAN_STATE.partial
    elseif reason == "no-consent" then
        -- Sharing was switched off during the scan. One that ended before it was sent
        -- ("lane-moved") shows as no scan at all.
        return label("SCANMSG_SCAN_FAILED", "Scan failed, so nothing was saved."),
            "warn", SCAN_STATE.stopped
    elseif reason == "replicate-row-cap" then
        -- The store did not take a house larger than one upload: no item fitted whole, or it
        -- refused for a reason already said in chat.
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
    -- page meanwhile (`BBB:BrowseWalkOffered`) the press is live, and so is the title over it.
    if replicateWait() ~= nil then
        if ask("BrowseWalkOffered") == true then return nil, "info", SCAN_STATE.ready end
        return nil, "warn", SCAN_STATE.waiting
    end
    if ask("AutoscanEnabled") == false then
        local delivered = deliveredAgeText()
        if delivered ~= nil then
            return BBB.FormatLabel("UI_DOCK_SCAN_IDLE_DELIVERED", "Updated %s.",
                delivered), "info", SCAN_STATE.loaded, true
        end
        return label("UI_DOCK_SCAN_IDLE_MANUAL", "The automatic scan is off."), "info",
            SCAN_STATE.ready
    end
    return nil, "info", SCAN_STATE.ready
end

-- The last scan banked for this house, and true where there is one. Not worded as "saved": it
-- reaches the disk only at the next reload.
local function scanLastText()
    local at = ask("GetLastScanAt")
    -- The listings that scan read, which can be more than the rows it kept.
    local rows = ask("GetLastScanListings")
    if rows == nil then rows = ask("GetLastScanRows") end
    if at == nil or rows == nil then return nil end
    local age = ask("ScanAgeText", at)
    local phrase = BBB.ListingPhrase and BBB:ListingPhrase(rows)
    if type(age) ~= "string" or not phrase then return nil end
    return BBB.FormatLabel("UI_DOCK_SCAN_LAST", "Last scan: %s, %s", age, phrase), true
end

-- Under any title but "Scan complete" the scan to be saved is not the one the title describes, so
-- on Retail and WoW Forever the hover names it by its age.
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

-- ── The section's layout ────────────────────────────────────────────────────
-- The rows in stacking order. `gap` is a spacing token and `indent` hangs the row under the state
-- title; a hidden row takes no room. The wide layout centres the `group` rows in its well, with
-- `wideGap` and `wideFont`.
local SCAN_ROWS = {
    { key = "scanTitle", gap = nil },
    { key = "scanState", gap = "md", group = true },
    { key = "scanPhase", gap = "xs", indent = true, font = "small", group = true,
        wideGap = "sm", wideFont = "body" },
    { key = "scanBar", gap = "sm", indent = true, group = true, wideGap = "md" },
    { key = "scanWait", gap = "sm", indent = true, font = "small", group = true,
        wideGap = "md" },
    { key = "scanLast", gap = "lg", font = "small", group = true },
    -- Shown only where no last scan stands.
    { key = "scanReward", gap = "lg", font = "small", group = true },
    { key = "scanHint", gap = "md", font = "small", note = true },
    { key = "scanNow", gap = "lg", foot = true },
}

-- The wide layout stands on the pane: heading, a well with the status centred in it, then the
-- presses at the foot.
SCAN_ROWS.WIDE_MEASURE = 540
SCAN_ROWS.MARK = 14
SCAN_ROWS.FOOT_PRESSES = { "scanSave", "scanReload" }

local scanViews = {}

-- Whether Scan now reads the house page by page here and now, and whether such a read is under
-- way or still being saved (`BBB:BrowseWalkOffered`).
function SCAN_ROWS.pageRead()
    if type(BBB.BrowseWalkOffered) ~= "function" then return false, false end
    local ok, offered, word = pcall(BBB.BrowseWalkOffered, BBB)
    return ok and offered == true, ok and word == "running"
end

--- The dock as the page-by-page walk reads it (BrowseWalk.lua): `shown`, a mounted Scan
--- section in sight; `dock`, any of the dock's tabs in sight; `foreignTab`, another addon's
--- auction-house tab shown in front of the house. Each reading goes through BBB.PlainValue: a
--- secret one is not in sight, and is a tab in front.
function BBB:ScanSectionView()
    local shown = false
    for _, view in ipairs(scanViews) do
        if BBB.PlainValue(call(view.container, "IsVisible")) == true then shown = true end
    end
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    local open = type(dock) == "table" and dock.open == true
    -- The pane stands in the house: a house off the screen shows it to no one.
    if (shown or open) and type(dock) == "table" and dock.mode == "pane" and dock.host ~= nil
        and not PANE.onScreen(dock.host) then
        shown, open = false, false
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
    return { shown = shown, dock = open, foreignTab = foreign }
end

local function scanCellWidth()
    return UI.DOCK_COMPACT_CONTENT_WIDTH
end

-- The state badge's box; the lines under the state title hang in by it and one small gap.
local SCAN_BADGE_BOX = 16

local function scanIndent()
    return SCAN_BADGE_BOX + themeSpace("sm", 4)
end

-- The least height of a text cell: a string the client has not laid out yet answers 0.
-- `deferFirstRefit` measures again a frame later.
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

function SCAN_ROWS.at(frame, i, point, relativeTo, relativePoint, x, y)
    if type(frame.GetPoint) ~= "function" then return false end
    local ok, p, r, rp, px, py = pcall(frame.GetPoint, frame, i)
    return ok and p == point and r == relativeTo and rp == relativePoint and px == x
        and py == y
end

-- Does nothing where the frame already stands there: the client lays out a frame and all that hangs
-- from it on every re-anchor, and a running scan repaints often. Answers whether it moved.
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

-- Measures the wide layout's press row and, with `place`, places it. Answers its height.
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

function SCAN_ROWS.lines(cell, line)
    return math.floor(UI.TextHeight(cell, 0) / line + 0.5)
end

-- Narrows a centred sentence whose last line would hold only a word or two, by trying widths on the
-- client's own wrap. Answers the width set.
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

-- Measures the wide layout and, with `place`, places it. Answers the height its content needs.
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
    -- Kept on the view so that a repaint builds no table.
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
            -- The width first: a sentence must fold before it is measured.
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
            -- Under the container, and set again each time: the status lines are regions of the
            -- container and must draw over the well.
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

-- Sets the status texts' fonts and alignment for the wide or the compact mount.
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

-- One walk for both measuring and placing, so the two agree. Answers the total height.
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
        -- Room for the combat line is kept while Reload to save stands: the dock does not resize in
        -- a fight.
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

-- A hidden cell is given no text: `/bbb verify` and the tests read hidden regions too.
local function noText() return nil end

local function showCell(cell, resolver, shown)
    if cell == nil then return false end
    pcall(cell.SetResolver, cell, shown and resolver or noText)
    call(cell, shown and "Show" or "Hide")
    return shown and true or false
end

-- THE WINDOW'S ONE REPAINT: the allowance window closes on the server's clock with no event,
-- so one timer, armed by the paint inside it, fires when the countdown's minute changes (or
-- the window ends) and re-arms while the window is shut and the section on screen: the
-- countdown and the last scan's age both move by it.
local WAIT_TICK_SLACK = 0.5
local waitTick = nil

local function armWaitTick(view, wait)
    if waitTick ~= nil then return false end
    if call(view.container, "IsVisible") ~= true then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    -- The server clock counts whole seconds, so the timer waits half a second more.
    local delay = wait - (waitMinutes(wait) - 1) * 60
    local now = tonumber(ask("ServerNow"))
    local token = { due = now and (now + delay) or nil }
    local armed = pcall(timer.After, delay + WAIT_TICK_SLACK, function()
        if waitTick ~= token then return end
        waitTick = nil
        -- A timer that runs early must not repaint, or it would re-arm itself in a loop.
        local at = tonumber(ask("ServerNow"))
        if token.due ~= nil and at ~= nil and at < token.due then return end
        UI.ScanSurfaceRefresh()
    end)
    if armed then waitTick = token end
    return armed
end

function SCAN_ROWS.unanswered()
    local live = ask("ReplicateScanState")
    return type(live) == "table" and not live.read
end

-- A turning mark takes the badge's place on Retail and WoW Forever; a client that turns none keeps
-- the badge.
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

local function paintScan(view)
    if type(view) ~= "table" then return false end
    -- Every cell is refreshed, fixed texts included: a translation may be installed after the
    -- build.
    if view.title then pcall(view.title.Refresh, view.title) end
    if view.last then pcall(view.last.Refresh, view.last) end
    -- Read once, so that the sentence, the tone and the title describe one state.
    local detail, tone, title, delivered = scanVerdict()
    view.detail = detail
    local state = view.state
    if state ~= nil then
        if state.title then pcall(state.title.SetResolver, state.title, title) end
        if state.badge then pcall(state.badge.SetState, state.badge, tone) end
        SCAN_ROWS.turn(state, title == SCAN_STATE.running and SCAN_ROWS.unanswered())
        -- The title takes the mouse only where its hover has something to say.
        local hovers = SCAN_TEXT.kept() ~= nil
        if state._hovers ~= hovers then
            state._hovers = hovers
            if not call(state, "SetMouseMotionEnabled", hovers) then
                call(state, "EnableMouse", hovers)
            end
        end
    end
    showCell(view.phase, view.phaseResolver, detail ~= nil)
    -- The gates in the order the scan itself refuses, read once so that the button and the lines
    -- agree.
    local shutKey, shutFallback, shutRung = scanLaneShut()
    local liveState = shutKey == nil and ask("ReplicateScanState") or nil
    local live = type(liveState) == "table"
    local neutral = shutKey == nil and not live and neutralHouse()
    local unnamed = shutKey == nil and not live and not neutral and unnamedHouse()
    local standDown = neutral or unnamed
    -- The last scan is the faction house's, so at a neutral house this row says something else or
    -- nothing.
    local keyed = shutKey == nil and neutralKeyed()
    local finished = select(2, scanLastText()) == true
    if keyed then
        showCell(view.last, neutralKeyedText, true)
    else
        showCell(view.last, scanLastText, not standDown and finished)
    end
    local wait = nil
    if shutKey == nil and not live and not standDown then wait = replicateWait() end
    -- Over a spent allowance Scan now reads the house page by page, so nobody waits and no
    -- countdown stands: the press's hover names the next whole-market scan. A read under way,
    -- or one still being saved, is a scan running.
    local walking = shutKey == nil and not live and type(ask("BrowseWalkState")) == "table"
    local walkable, running, window = false, false, wait
    if wait ~= nil then walkable, running = SCAN_ROWS.pageRead() end
    walking = walking or running
    if walkable or walking then wait = nil end
    showCell(view.wait, SCAN_TEXT.wait, wait ~= nil)
    -- Drawn only where the total is known; on a first scan that arrives in parts the bar would fill
    -- at every part.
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
    -- What a scan does for the player: only while idle, and only until this house has a finished
    -- scan.
    local earns = BBB.IN_GAME_PRICE_DELIVERY_ENABLED and shutKey == nil and not standDown
        and not keyed and not live and title == SCAN_STATE.ready and not delivered
        and not finished and wait == nil and not walkable
    showCell(view.reward, foreverClient() and SCAN_TEXT.rewardForever or SCAN_TEXT.reward,
        earns and true or false)
    local captured = shutKey == nil and not live and not standDown and scanCaptured()
    view.saveNamesAge = title ~= SCAN_STATE.done
    -- The line stands in the row `stackScan` holds for it, because the dock does not resize in a
    -- fight.
    showCell(view.hint, SCAN_TEXT.combat, inCombat() and captured)
    if view.save ~= nil then
        if type(view.save.Refresh) == "function" then pcall(view.save.Refresh, view.save) end
        -- `RequestSync` refuses in combat.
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
    -- The press the shut lane's sentence names: the desktop app wrote its settings, and a reload
    -- reads them.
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
    -- Beside delivered prices no scan is needed, so Scan now stands as the plain press.
    if type(button) == "table" and type(button.SetKind) == "function" then
        pcall(button.SetKind, button, delivered and "secondary" or "primary")
    end
    if type(button) == "table" and type(button.SetReason) == "function" then
        -- Each reason is the sentence `/bbb scan` prints in the same state.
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
        elseif wait then
            pcall(button.SetReason, button, SCAN_PAIR.waitReason[1],
                SCAN_PAIR.waitReason[2])
        else
            pcall(button.SetReason, button, nil)
        end
    end
    if window then armWaitTick(view, window) end
    return true
end

-- Stack again after painting: the sentences change length as a scan runs.
local function repaintScan(view)
    if not paintScan(view) then return false end
    stackScan(view.container, true)
    return true
end

function UI.ScanSurfaceRefresh()
    if type(UI.ScanTab) == "table" then pcall(UI.ScanTab.Refresh) end
    for _, view in ipairs(scanViews) do pcall(repaintScan, view) end
    -- The dock was sized at mount, and a taller state would be clipped.
    local dock = type(UI.DockById) == "function" and UI.DockById("auction") or nil
    if dock ~= nil and type(dock.Refit) == "function" then pcall(dock.Refit, dock) end
    return #scanViews
end

-- `Scanner.lua` calls the one `BBB.OnScanStateChanged`, which `AuctionTab.lua` may own already.
-- Chain it at mount, once, whatever the load order.
local scanHookInstalled = false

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
    -- Set before the repaint reads it: inside this handler `InCombatLockdown` still answers false.
    frame:SetScript("OnEvent", function(_, event)
        fighting = event == "PLAYER_REGEN_DISABLED"
        for _, view in ipairs(scanViews) do
            if call(view.container, "IsVisible") == true then pcall(repaintScan, view) end
        end
    end)
    -- Apart, so that a client without one event still registers the other.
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

local SCAN_SURFACE = {
    tabKey = "UI_DOCK_TAB_SCAN",
    tabFallback = "Scan",
    contentHeight = function(container) return stackScan(container, false) end,
    contentWidth = function(_, mode)
        if mode == "wide" then return SCAN_ROWS.WIDE_MEASURE end
        return scanCellWidth()
    end,
    -- Called after the build and on every refit; only a change of mode restyles the cells.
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
                -- Decoration under the status lines, so it takes no mouse.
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
        -- `placeWide` sizes these cells itself.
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
        -- The presses' own heights are kept before the wide layout first changes them.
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
        -- A hidden cell must not keep an anchor the wide layout gave it.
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
        local view = { container = container, mode = "compact" }
        view.phaseResolver = function() return view.detail end

        -- A first anchor only: the stack places every cell after the build.
        local anchorTop = { { "TOPLEFT", container, "TOPLEFT", 0, 0 } }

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
            -- Centre the badge on the title's line, whatever that line's height.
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

        -- The longest sentence takes five lines in German; a lower cap would cut the instruction at
        -- its end.
        view.phase = UI.Label(container, {
            font = "small", color = "text.mid", width = width - indent, wrap = true,
            maxLines = 5, point = anchorTop,
        })

        if type(UI.ProgressBar) == "function" then
            view.bar = UI.ProgressBar(container, {
                width = width - indent, height = 6, point = anchorTop,
            })
            -- A `StatusBar` draws its fill from a texture, so a colour alone paints nothing.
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

        -- A translated line folds to three at this width.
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

        -- Four lines leave room for a translation in the widest typeface.
        view.reward = UI.Label(container, {
            font = "small", color = "text.mid", width = width, wrap = true,
            maxLines = 4, point = anchorTop,
        })
        if view.reward then call(view.reward, "Hide") end

        view.hint = UI.Label(container, {
            font = "small", color = "text.low", width = width, wrap = true,
            maxLines = 4, point = anchorTop,
        })
        if view.hint then call(view.hint, "Hide") end

        -- Through `StartScan`, never a direct `ReplicateItems`: it checks consent and the allowance
        -- and keeps the record.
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
        -- Where the press reads the house page by page, its hover says so: a hover of its own
        -- after the press's (its SetOwner wipes those lines), with the caption and a greyed
        -- press's reason, read as it opens. On Retail and WoW Forever a live press that asks
        -- for the whole market also says what it spends.
        if view.button and type(UI.AttachTooltip) == "function" then
            local press = view.button
            UI.AttachTooltip(press, {
                captionFn = function() return press:GetText() end,
                bodyFn = function()
                    local offered, running = SCAN_ROWS.pageRead()
                    if offered or running then return SCAN_TEXT.tipWalk() end
                    if BBB.FIRST_OPEN == true and press:Reason() == nil then
                        return SCAN_TEXT.tip() .. " " .. SCAN_TEXT.allowance()
                    end
                    return SCAN_TEXT.tip()
                end,
                reasonFn = function() return press:Reason() end,
            })
        end

        -- `ReloadUI` works only straight from the player's click, so it is never deferred, and
        -- `RequestSync` refuses in combat.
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
                -- Before the reload, which never returns.
                if type(BBB.ConsumeLiveSlot) == "function" then
                    pcall(BBB.ConsumeLiveSlot, BBB, "sync")
                end
                if type(BBB.RequestSync) == "function" then pcall(BBB.RequestSync, BBB) end
            end,
        })
        if view.save then call(view.save, "Hide") end
        -- Attached after the press's own hover, as Scan now's is.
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

        -- The tests' price checks walk frames by their handles without an underscore, so every text
        -- must be reachable from the container.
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
    -- There is no `activate`, because `paintSurface` never calls one. The section is repainted on
    -- the dock's show edge and here, as its tab comes up.
    shown = function(container)
        for _, view in ipairs(scanViews) do
            if view.container == container then return repaintScan(view) end
        end
        return false
    end,
}

local BUILTIN = { scan = SCAN_SURFACE }

-- ── The factory ─────────────────────────────────────────────────────────────
-- `UI.Dock(id, spec)` builds nothing until it is mounted. In `spec`:
-- - `host()` answers the Blizzard window or nil; `embed(host)` a reserved region in it, or nil
-- - `showEvent`/`showMethod`, `hideEvent`/`hideMethod`: the event, and the `BBB` method it calls
-- - `sections`: surface ids; `sectionsAt()` is asked again when the tabs are built
-- - `statusTab`: a first tab for the host's own view; `ownSurfaces`: a private surface registry
local docks = {}

local Dock = {}
Dock.__index = Dock

local function surfaceEntry(dock, id)
    -- `UI.RegisterDockSurface` takes only the auction house's sections, so a merchant or bank dock
    -- keeps its own list.
    if dock.spec.ownSurfaces then return dock.surfaces[id] end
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

-- ── The layout mode ─────────────────────────────────────────────────────────
-- Set by the mount, never by the edition: the companion is compact, the legacy well and the pane
-- are wide. A surface may answer `layout(container, mode)`.
local function mountMode(dock)
    if dock.mode == "embedded" or dock.mode == "pane" then return "wide" end
    return "compact"
end

-- Runs after the build, on every refit, and when a tab is shown under a changed mode.
local function applyLayout(dock, id)
    local frame = id ~= nil and dock.frames and dock.frames[id] or nil
    if frame == nil or frame.container == nil then return nil end
    local entry = surfaceEntry(dock, id)
    if entry == nil or frame._built ~= entry then return nil end
    local mode = mountMode(dock)
    dock.modes[id] = mode
    if type(entry.layout) == "function" then
        pcall(entry.layout, frame.container, mode)
    end
    return mode
end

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
            -- Marked before the call: a surface that raises must not be built again on every
            -- refresh.
            frame.container, frame._built = container, entry
            if pcall(entry.build, container, dock) then
                if frame.state then call(frame.state, "Hide") end
                call(container, "Show")
                applyLayout(dock, id)
                return true
            end
            -- Say so, rather than leave a blank frame that reads as an empty list.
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
        if dock.modes[id] ~= mountMode(dock) then applyLayout(dock, id) end
        -- Only the dock's own sections have `shown`; a registered surface is not told.
        if BUILTIN[id] == entry and type(entry.shown) == "function" then
            pcall(entry.shown, frame.container)
        end
        return true
    end
    if frame.container then call(frame.container, "Hide") end
    if frame.state then call(frame.state, "Show") end
    return false
end

local function tabHeight(bar)
    local row = themeRow("header", 22)
    if type(bar) ~= "table" or type(bar.order) ~= "table" then return row end
    local tallest = row
    for i = 1, #bar.order do
        local button = bar.tabs[bar.order[i]]
        local height = button ~= nil and call(button, "GetHeight") or nil
        if type(height) == "number" and height > tallest then tallest = height end
    end
    -- A row folded in two counts both of its lines.
    if type(bar.Rows) == "function" then
        local ok, _, height = pcall(bar.Rows, bar)
        if ok and type(height) == "number" and height > tallest then tallest = height end
    end
    return tallest
end

-- Blizzard's own `TAB_SIDES_PADDING`.
UI.DOCK_NAV_TEXT_PADDING = 20
local NAV_TEXT_PADDING = UI.DOCK_NAV_TEXT_PADDING

-- Size each tab to its own caption and answer the row's width.
local function fitTabs(bar)
    if type(bar) ~= "table" or type(bar.Layout) ~= "function" then return 0 end
    local ok, width = pcall(bar.Layout, bar)
    if not ok or type(width) ~= "number" then return 0 end
    return width
end

-- The companion is never narrower than this (`measureWidth`), or a wide client font would push the
-- last tab out.
local function navRowWidth(bar)
    if type(bar) ~= "table" or type(bar.order) ~= "table" or type(bar.tabs) ~= "table" then
        return 0
    end
    -- For a folded bar the widest row counts, not the sum of its tabs.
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
        -- A tab that cannot say whether it is shown counts, as in the bar's own layout.
        local hidden = false
        if type(button) == "table" and type(button.IsShown) == "function" then
            local ok, visible = pcall(button.IsShown, button)
            hidden = ok and visible == false
        end
        if type(button) == "table" and not hidden then
            local width = call(button, "GetWidth")
            -- `x ~= x` is NaN, which every comparison below would let through.
            if type(width) == "number" and width == width and width > 0 then
                if shown > 0 then total = total + gap end
                total = total + width
                shown = shown + 1
            end
        end
    end
    return total
end

-- The bar is built once with every tab; the mount decides which show. Answers how many.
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

local paintPanelTitle

-- Which ground stands under the tabs and the panes. A panel template with an inset, and the theme's
-- own panel, already are one.
local function groundsFor(dock)
    if dock.mode == "embedded" then return "well" end
    -- The pane stands on the well `UI/AHPane.lua` lays inside the house.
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

-- The ground our content stands on inside a client's window, made to look like part of that
-- window's frame. A client without the bevel art gets a light at the foot where `opts.foot` asks
-- for one.
local GROUND_PARTS = { "grain", "shade", "bevel", "foot" }

-- Retail's window frames are grey steel, the other editions' bronze. The client picks that art by
-- game version under the same atlas names, so the edition is what tells them apart.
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
    -- The chosen tab wears the ground it opens into.
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    if bar ~= nil and type(bar.SetGround) == "function" then
        pcall(bar.SetGround, bar, which == "skin" and "bg.window" or nil)
    end
    return which
end

-- Stacks and lists lay out a frame late, so a picked tab would first draw at its old size. This
-- runs what is owed now. Parents go first, because a stack hands its list a size, and the size is
-- read before the flush, because the client works out a frame's box only when asked.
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

-- Laying out a child may ask its stack for another pass; the cap ends a pair that never settles.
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

-- What each auction tab was last told to read (`words`) and to wear (`marks`), kept for a row that
-- is not built yet.
PANE.words, PANE.marks = {}, {}

function PANE.bar()
    local dock = docks.auction
    local bar = dock ~= nil and dock.content ~= nil and dock.content.tabBar or nil
    return type(bar) == "table" and type(bar.SetTabWords) == "function" and bar or nil
end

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

--- Sets what the tab `id` reads while its word changes ("Scan 42%"): `words` is a resolver, or nil
--- for the tab's own caption. `widest`, due with the first call, resolves the widest word it will
--- ever read; the tab keeps that width, so no other tab moves.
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

--- `mark` is "busy" (turns), "paused", a state such as "warn", or nil for none. It takes no room.
function UI.SetDockTabMark(id, mark)
    if type(id) ~= "string" then return false end
    PANE.marks[id] = mark
    local bar = PANE.bar()
    if bar == nil then return true end
    local ok, took = pcall(bar.SetBadge, bar, id, mark)
    return ok and took == true
end

--- Whether the tab is wide enough for its changing word to be drawn; nil before the row is built.
function UI.DockTabHolds(id)
    local bar = PANE.bar()
    if bar == nil then return nil end
    local ok, holds = pcall(bar.HoldsWidest, bar, id)
    return ok and holds == true
end

-- The house's tab row holds either our pane's tab or the separate window's toggle; both wear the
-- mark.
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

--- For a player on one of the game's own pages. Kept for a tab that is mounted later.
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
    -- The status tab's content is the legacy panel's own, which this file does not draw.
    if dock.statusFrame ~= nil then
        if id == "status" then call(dock.statusFrame, "Show")
        else call(dock.statusFrame, "Hide") end
    end
    showGrounds(dock)
    if type(paintPanelTitle) == "function" then paintPanelTitle(dock) end
    -- After painting, because a surface is built only as its tab is first shown.
    if type(dock.Refit) == "function" then dock:Refit() end
    flushSelected(dock)
    if id == "scan" and type(UI.ScanTab) == "table" then pcall(UI.ScanTab.Refresh) end
    return true
end

-- At `OnEnable` the client may not have answered its interface number yet, and the game version
-- then reads `classic-era`. So the section list is asked for again when the tabs are built.
local function resolveSections(dock)
    local resolver = dock.spec.sectionsAt
    if type(resolver) ~= "function" then return false end
    local ok, list = pcall(resolver)
    if not ok or type(list) ~= "table" or #list == 0 then return false end
    dock.spec.sections = list
    return true
end

PANE.SETTINGS_GROUPS = { auctioning = "auctioning", scan = "scan", watch = "deals", deals = "deals" }

-- The cog that opens Settings at this dock's group, on Retail and WoW Forever. Beside tabs it shows
-- only on the pane, and only where they leave it room.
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

-- What the pane's tab row has to hold its tabs in: the house's header row, nil while it has no width.
function PANE.room(dock)
    local wide = PANE.read(dock.pane ~= nil and dock.pane.header or nil, "GetWidth")
    return type(wide) == "number" and wide > 1 and wide or nil
end

local function placePane(dock)
    local content, pane = dock.content, dock.pane
    local inset = UI.DOCK_WELL_INSET
    local bar = content.tabBar or content.heading
    -- `pin` moves only what changed, because a re-anchored section lays out its whole tree again.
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

-- Lay the tab row and the panes out for the mount. Answers how far below the content's top the
-- panes start.
local function placeWell(dock)
    local content = dock.content
    if content == nil or dock.frames == nil then return nil end
    -- A tree moved into or out of the pane's well takes that ground's colours.
    local t = theme()
    if t ~= nil and type(t.Rescope) == "function" then pcall(t.Rescope, content) end
    if dock.mode == "pane" and dock.pane ~= nil and dock.pane.well ~= nil then
        return placePane(dock)
    end
    local embedded = dock.mode == "embedded"
    local inset = embedded and UI.DOCK_WELL_INSET or 0
    local top = embedded and themeSpace("md", 8) or 0
    -- A dock with one section has a heading here instead of tabs, or nothing where the surface
    -- heads itself.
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
    -- A frame in the pane must be created on the pane's well, because it takes its level from
    -- there.
    local content = UI.Frame(parent or _G.UIParent, {})
    if content == nil then return nil end
    call(content, "Hide")
    dock.content = content
    dock.frames = {}

    -- Shown on the embedded mount only. Created first, so that the bar and the panes draw over it.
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

    -- Before the tab bar, whose `onSelect` fires while it is built. The anchor stands until
    -- `placeWell`, so that no surface is laid out in a frame without a size.
    local provisional = {
        { "TOPLEFT", content, "TOPLEFT", 0, -(tabHeight() + UI.DOCK_NAV_GAP) },
        { "BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0 },
    }
    for _, id in ipairs(dock.spec.sections) do
        local frame = UI.Frame(content, { point = provisional })
        if frame ~= nil then
            call(frame, "Hide")
            frame.state = UI.StateView(frame, {
                point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                          { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 } },
                placement = "center",
                variant = "empty", model = stateModel(id, "empty"),
            })
            dock.frames[id] = frame
            -- On the content frame too, where the tests' price checks can reach it.
            content[id] = frame
        end
    end
    -- An empty frame the legacy panel moves its status view into.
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
    -- One section gets a heading: a single tab would say there is somewhere else to go.
    if #tabs == 1 then
        -- A surface whose own first row is its tabs takes the heading's row too.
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
    content.tabBar = UI.TabBar(content, {
        tabs = tabs, fit = true, wrap = true,
        -- The companion's compact column: a row wider than it takes the bar's tight pass
        -- and then folds into a second row, so the companion keeps its width. The pane's row
        -- is the house's own, which every language fits by the tight pass.
        room = function()
            if dock.mode == "embedded" then return nil end
            if dock.mode == "pane" then return PANE.room(dock) end
            return UI.DOCK_COMPACT_CONTENT_WIDTH
        end,
        onSelect = function(id) selectTab(dock, id) end,
    })
    -- A direct handle on each tab: the price checks cannot walk into the bar's plain table.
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
-- Right, left, below, above, and only then over the host. A 380 px column fits beside the modern
-- house at 16:9 and scale 1, and beside neither house at 4:3. Positions are in `UIParent`'s units.
local function scaleRatio(host)
    local hostScale = PANE.read(host, "GetEffectiveScale")
    local rootScale = PANE.read(_G.UIParent, "GetEffectiveScale")
    if type(hostScale) ~= "number" or type(rootScale) ~= "number" then return nil end
    -- `x ~= x` is NaN, which would run through into every anchor.
    if rootScale == 0 or hostScale ~= hostScale or rootScale ~= rootScale then
        return nil
    end
    return hostScale / rootScale
end

-- One axis of a frame's box from any two of low edge, high edge and extent, else nil.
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

-- Left, right, bottom and top in `UIParent`'s units; bottom and top may be nil on their own.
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

local function bandRooms(bottom, top, screenHeight)
    local gap = UI.DOCK_COMPANION_GAP
    local below = type(bottom) == "number" and (bottom - 2 * gap) or nil
    local above = nil
    if type(top) == "number" and type(screenHeight) == "number" then
        above = screenHeight - top - 2 * gap
    end
    return below, above
end

-- Which side of the host the dock takes; nil where the host cannot be measured. A band above or
-- below is as wide as the host, so a wider dock is never offered one.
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
-- A frame of its own with the content moved into it: a template on the content frame would follow
-- it into the legacy panel and draw a second window there. The first template the client has is
-- used; `BasicFrameTemplateWithInset` has no `SetTitle`, only a `TitleText` region.
local PANEL_TEMPLATES = {
    { name = "DefaultPanelTemplate", needs = { "SetTitle" } },
    { name = "PortraitFrameFlatTemplate", needs = { "SetTitle" } },
    { name = "BasicFrameTemplateWithInset", keys = { "TitleText" } },
}

local function panelBody(panel)
    return frameOrNil(field(panel, "Inset")) or panel
end

-- An inset already starts under the title bar.
local function panelTopInset(panel)
    if frameOrNil(field(panel, "Inset")) ~= nil then return UI.DOCK_BODY_PAD end
    return UI.DOCK_TITLE_BAR + UI.DOCK_BODY_PAD
end

-- The template's ground starts further in on the left than on the right, so the padding is shifted
-- to keep the content centred on it.
local function bodySides(dock)
    local pad = UI.DOCK_BODY_PAD
    if groundsFor(dock) ~= "template" then return pad, pad end
    local rect = UI.DOCK_TEMPLATE_GROUND
    local lean = (rect.left + rect.right) / 2
    return pad + lean, pad - lean
end

-- Also run when a host skin changes the ground under the content.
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

local function chromeTitle()
    return label("AH_TAB_TITLE", "BootyBayBroker")
end

paintPanelTitle = function(dock)
    if dock.panel == nil or type(UI.SetNativeTitle) ~= "function" then return nil end
    local text = chromeTitle()
    if type(text) ~= "string" then return nil end
    return UI.SetNativeTitle(dock.panel, text)
end

-- Closing goes through `Dock:Toggle`, which stores the player's answer, so a window closed by its X
-- stays closed at the next auctioneer.
local function ensureClose(dock)
    local panel = dock.panel
    if panel == nil or dock.closeButton ~= nil then return dock.closeButton end
    local own = frameOrNil(field(panel, "CloseButton"))
    if own ~= nil then
        -- Closed alone it needs its own sound; closed with the host, the host's is heard.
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
    -- Blizzard's close button is a picture, and a caption would be drawn across it.
    if dock.closeButton ~= nil and type(UI.NativeTemplate) == "function"
        and UI.NativeTemplate(dock.closeButton) ~= nil then
        pcall(dock.closeButton.SetCaption, dock.closeButton, nil)
    elseif dock.closeButton ~= nil then
        -- A plain button with only a height would be drawn with no width.
        local width = nil
        local caption = dock.closeButton.caption
        if caption ~= nil and type(UI.TextWidth) == "function" then
            local ok, measured = pcall(UI.TextWidth, caption, 0)
            if ok and type(measured) == "number" and measured > 0 then
                width = measured + NAV_TEXT_PADDING
            end
        end
        call(dock.closeButton, "SetWidth", width or 3 * NAV_TEXT_PADDING)
    end
    -- On the panel too, where the tests' price checks can reach it.
    panel.closeButton = dock.closeButton
    return dock.closeButton
end

-- Toplevel like both auction houses, so that a click raises it; it takes the mouse, so that no
-- click falls through to the world.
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
    -- The player can drag it, since on a narrow screen it covers part of the house. The drop is
    -- kept as an offset from the host's top right corner.
    if call(panel, "SetMovable", true) and type(panel.RegisterForDrag) == "function" then
        -- Called directly because the client rejects a nil mouse button.
        pcall(panel.RegisterForDrag, panel, "LeftButton")
        call(panel, "SetScript", "OnDragStart", function(self)
            pcall(self.StartMoving, self)
        end)
        call(panel, "SetScript", "OnDragStop", function(self)
            pcall(self.StopMovingOrSizing, self)
            -- Else the client may save the frame's place in its layout cache and restore it over
            -- our anchor at the next load.
            if type(self.SetUserPlaced) == "function" then
                pcall(self.SetUserPlaced, self, false)
            end
            local _, right, _, top = hostEdges(dock.host)
            local left, panelTop = call(self, "GetLeft"), call(self, "GetTop")
            -- A host kept off the screen has no corner to keep an offset from.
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
    -- At the panel's own level, so that the title, the close button and the content stand over the
    -- ground.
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
-- A surface answers `contentWidth` and `contentHeight` as `(container, mode)`. The dock is limited
-- to the host's size, unless the surface sets `contentMinimum = true`, which makes its answers hard
-- minimums.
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

-- Only the selected section counts, or Scan would inherit the height of Auctioning's queue.
local function measureContent(dock)
    local id = dock.selected or PANE.opening(dock)
    local height, declared = sectionHeight(dock, id)
    local top = dock.panel ~= nil and panelTopInset(dock.panel) or 0
    local bar = dock.content ~= nil and dock.content.tabBar or nil
    local nav = (dock.content ~= nil and dock.content.bare) and 0
        or tabHeight(bar) + UI.DOCK_NAV_GAP
    return top + nav + height + UI.DOCK_BODY_PAD, declared
end

-- The widest of the compact column, the surface's own width and the tab row; the tab row's claim
-- ends at the screen's width.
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

-- How far a column must rise to end on the screen, never past its top.
local function riseToFit(host, height)
    local _, _, _, top = hostEdges(host)
    local _, screenHeight = screenSize()
    if type(top) ~= "number" or screenHeight == nil then return 0 end
    local gap = UI.DOCK_COMPANION_GAP
    local bottom = top - height
    if bottom >= gap then return 0 end
    return math.max(0, math.min(gap - bottom, screenHeight - gap - top))
end

-- What else stands in the screen's top right corner; the first one that is published and visible
-- counts.
local CORNER_FRAMES = { "MinimapCluster", "Minimap" }

-- The bottom of a visible frame that meets the dock's column, or nil.
local function bottomInColumn(frame, dockLeft, dockRight)
    if frame == nil or PANE.read(frame, "IsVisible") ~= true then return nil end
    local left, right, bottom = hostEdges(frame)
    if left == nil or type(bottom) ~= "number" then return nil end
    if right <= dockLeft or left >= dockRight then return nil end
    return bottom
end

-- The lowest bottom edge in the dock's column: the minimap, or our launcher, which may be dragged
-- below it.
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

-- The bottom of the host's close button where it meets the dock's column. A host with no measurable
-- one is given a square of this size.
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

-- The legacy house's row of Bid, Buyout and Cancel Auction, found by the Close button of each of
-- its panes. The dock must not cover it. Panes that are hidden count too, because the dock does not
-- move on a tab change. The rise is the button's height and offset in `Blizzard_AuctionUI.xml`.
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

-- Whether the host's bottom tab row reaches into the dock's column. A row that cannot be measured
-- is assumed to.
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
    -- The legacy tabs are globals numbered from 1 without a gap.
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

-- Where the dock may stand when it overlaps the host, as distances below the screen's top: it
-- starts at `clear` (under the close button, the minimap and the launcher) and ends by `floor`
-- (above the action row and the tabs). Where it does not fit, it covers the close button, since
-- Escape closes the house too.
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

-- A column's offset from the host's top: up where it would end below the screen, else down past the
-- minimap where it still fits.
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

-- The highest top any tab needed is kept while the house is open, so that a tab change never moves
-- the tab row from under the pointer. `hostGone` lets go of it.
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

-- The dock's corner is put on a whole pixel, not its offset: the host may itself stand between two
-- pixels.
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

-- The open bag windows' rectangles (UI/BagSpaceFrame.lua, Retail and WoW Forever), and where they
-- stand as one word, for whether they moved.
function PANE.bagEdges()
    if type(UI.OpenBagEdges) ~= "function" then return {}, "" end
    local ok, rects = pcall(UI.OpenBagEdges)
    if not ok or type(rects) ~= "table" then return {}, "" end
    local parts = {}
    for i, rect in ipairs(rects) do
        parts[i] = ("%.0f,%.0f,%.0f,%.0f"):format(rect[1], rect[2], rect[3], rect[4])
    end
    return rects, table.concat(parts, "|")
end

-- The right edge of a panel `width` wide standing between `top` and `bottom` that keeps clear of `rects`:
-- `right`, or just left of the windows it would lie over there; `right` again where the screen has no
-- room beside them.
function PANE.clearRight(rects, right, width, top, bottom, gap)
    local at = right
    for _ = 0, #rects do
        local nearest = nil
        for _, rect in ipairs(rects) do
            if rect[1] < at and at - width < rect[2] and rect[4] < top and bottom < rect[3] then
                nearest = math.min(nearest or rect[1], rect[1])
            end
        end
        if nearest == nil then return at - width >= gap and at or right end
        at = nearest - gap
    end
    return right
end

-- THE SCREEN-EDGE RUNG (`PANE.edge`): inside UIParent's right edge, under the corner's
-- residents, clear of an open bag window, at its own measured height less the room the toggle under
-- it takes.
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
    local aside, rects, seen = -gap, PANE.bagEdges()
    dock.bagsSeen = seen
    if screenWidth ~= nil and screenHeight ~= nil then
        aside = PANE.clearRight(rects, screenWidth - gap, width, screenHeight - top,
            screenHeight - top - height - drop, gap) - screenWidth
    end
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPRIGHT", _G.UIParent, "TOPRIGHT",
        gridOffset(frame, screenWidth, aside), gridOffset(frame, screenHeight, -top))
    call(frame, "SetWidth", width)
    call(frame, "SetHeight", height)
    dock.height, dock.width, dock.side = height, width, "edge"
    return "edge"
end

local function anchorCompanion(dock, host)
    local frame = dock.panel or dock.content
    if frame == nil then return nil end
    local gap = UI.DOCK_COMPANION_GAP
    -- First, so that every measurement below is taken from the compact layout.
    applyLayout(dock, dock.selected or PANE.opening(dock))
    local width = measureWidth(dock)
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
            -- A surface without `contentHeight` gets the host's height, not the floor.
            height = math.max(need, available)
        elseif available < need then
            height = available
        end
    end
    -- Where the player dragged it comes before the ladder; the client's own clamp keeps it on the
    -- screen.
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
    -- A band must hold a hard minimum, not merely the floor.
    local side = UI.DockSide(host, width, hardMinimum and need or nil) or "right"
    local left, right, bottom, top = hostEdges(host)
    call(frame, "ClearAllPoints")
    if side == "below" or side == "above" then
        -- As wide as the host, so that it covers none of it.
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
        -- Nothing fits, so the dock overlaps the host, no taller than it must be.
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

-- Another addon's tabs may follow Blizzard's in the host's `Tabs`, so the row is measured before a
-- name is trusted. Reading `Tabs` is safe; writing into it taints the house.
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

-- A host without a `Tabs` array has its tabs as globals numbered from 1; the first gap ends the
-- row.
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

local function hostTabRow(host)
    local tabs = PANE.field(host, "Tabs")
    if type(tabs) == "table" and rightmostShownTab(tabs) ~= nil then return tabs end
    return namedHostTabs(host) or tabs
end

-- The host's row, and on the auction house also the tabs LibAHTab keeps after it, which report
-- themselves shown even while the house is closed. The second answer is the last of those shown.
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

-- Whether the row ends in our own tab, as the legacy auction house's does. The Classic merchant's
-- row is named too, but its last tab is Blizzard's.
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

-- The spacing the host's row is really drawn at: negative where the tabs overlap (Classic),
-- positive on the modern houses. nil where a reading is missing or cannot be right.
local function tabRowGap(dock, host, last)
    local tabs = PANE.row(host)
    if type(tabs) ~= "table" then return nil end
    local index = nil
    for i = 1, #tabs do
        if frameOrNil(tabs[i]) == last then index = i break end
    end
    if index == nil or index < 2 then return nil end
    -- A hidden tab may report no edge (our pane's, under the separate window), so look past it.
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
    -- The last tab is our own here, and an overlap would take its clicks.
    if gap < 0 and legacyAuctionRow(dock, host) then return 0 end
    return gap
end

-- Set again on every mount, because the client raises a window as it shows it. Blizzard lifts its
-- tabs above their frame, so ours goes one above the last tab.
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

-- The template the modern house's own tabs use. It appends the button to its parent's `Tabs` array,
-- and a write into the house's array taints it, so the toggle's parent must be a frame of ours.
-- `CharacterFrameTabButtonTemplate` stays out: its scripts call `CharacterFrame:UpdateTabBounds()`
-- under our taint.
local TOGGLE_TEMPLATES = { "PanelTabButtonTemplate" }

-- Wider than Blizzard's 20, at which our long caption looks crammed.
local TOGGLE_TEXT_PADDING = 40
-- Kept where the caption cannot be measured.
local TOGGLE_FALLBACK_WIDTH = 120

local function fitToggle(toggle)
    -- `UI/AHPane.lua` sizes a tab by the house's own rule where it is loaded.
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

-- A closed dock's toggle also shows what waits behind it (`spec.waiting` names the `BBB` method
-- that counts it).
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

--- Call it when the count behind dock `id` may have changed.
function UI.DockWaitingMoved(id)
    local dock = docks[id]
    if dock == nil or dock.atHost ~= true or UI.DockSwitchedOff(id) then return false end
    return captionToggle(dock, dock.open == true)
end

-- This frame of ours takes the `Tabs` array the toggle's template writes.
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
-- Where the player's skinning suite has flattened the auction house and our theme follows it
-- (`UI/HostSkin.lua`), our panel's gold art is faded and the suite's own functions dress the close
-- button and the toggle. `Tab` empties the tab's art until a reload, so it is called only while the
-- suite is on.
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

-- Without selected art the toggle looks dead while its window is open. Under a host skin the suite
-- draws it from `isSelected`.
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

-- The suite trims its own tab row, so the toggle takes its neighbour's height.
local function matchRowHeight(dock, last)
    if not dock.skinned or dock.toggle == nil or last == nil then return nil end
    local height = PANE.read(last, "GetHeight")
    if type(height) ~= "number" or height ~= height or height <= 0 then return nil end
    call(dock.toggle, "SetHeight", height)
    return height
end

-- Our own button beside the host's last tab, never one of the host's tabs, so nothing here can
-- taint the house. A host with no readable row gets it at its bottom right corner.
local function ensureToggle(dock, host)
    local pad = themeSpace("md", 8)
    local drop = tabHeight()
    if dock.toggle == nil then
        if type(UI.Button) ~= "function" then return nil end
        -- Never fall back to `UIParent`: the template would write its `Tabs` array there.
        local holder = ensureToggleHolder(dock)
        if holder == nil then return nil end
        local key, fallback = CAPTION.toggle[1], CAPTION.toggle[2]
        dock.toggle = UI.Button(holder, {
            kind = "ghost", native = true, templates = TOGGLE_TEMPLATES,
            width = TOGGLE_FALLBACK_WIDTH,
            key = key, fallback = fallback,
            sound = "tab",
            onClick = function() dock:Toggle() end,
        })
        if dock.toggle == nil then return nil end
        -- A Blizzard tab is as tall as its art, and another height would crop it.
        if type(UI.NativeTemplate) ~= "function" or UI.NativeTemplate(dock.toggle) == nil then
            call(dock.toggle, "SetHeight", drop)
        end
    end
    local legacyRow = legacyAuctionRow(dock, host)
    local captionId = legacyRow and "toggleLegacy" or "toggle"
    if dock.toggleCaption ~= captionId and type(dock.toggle.SetKey) == "function" then
        local pair = CAPTION[captionId]
        if pcall(dock.toggle.SetKey, dock.toggle, pair[1], pair[2]) then
            dock.toggleCaption = captionId
        end
    end
    -- On every mount, because a translation may arrive after the build.
    fitToggle(dock.toggle)
    call(dock.toggle, "ClearAllPoints")
    if PANE.edge(dock, host) and dock.panel ~= nil then
        -- The host's own row is out of sight here.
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
        local gap = tabRowGap(dock, host, last)
        if type(gap) ~= "number" then
            -- On the legacy row the last tab is our own, so it is never overlapped.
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

-- The suite fades the host's border to alpha 0 on every show.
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

-- Once a dock, at the first mount or refit where every condition holds. The cheap reads go first,
-- because every scan event asks.
local function skinDock(dock, host)
    if dock.skinned then return true end
    if not dock.spec.hostSkin or dock.mode ~= "companion" or dock.panel == nil then
        return false
    end
    if not hostShowsSkin(host) or not hostThemed() then return false end
    local facade = hostSkinFacade()
    if facade == nil then return false end
    local panel = dock.panel
    -- Not on the theme's own panel, whose ground and edge a fade would take.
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

-- The window's sidebar then says that these sections are open over here, instead of showing an
-- empty list.
local function handOff(dock, held)
    if dock.spec.ownSurfaces then return false end
    if type(UI.SetSectionHeldByDock) ~= "function" then return false end
    for _, id in ipairs(dock.spec.sections) do
        pcall(UI.SetSectionHeldByDock, id, held and true or false)
    end
    return true
end

-- ── The mount ───────────────────────────────────────────────────────────────

-- Both frames, because `/bbb verify` and the tests read each frame's own flag.
local function showSurface(dock, shown)
    local method = shown and "Show" or "Hide"
    if dock.panel ~= nil and dock.mode ~= "embedded" then
        call(dock.panel, method)
        -- The client lifts the host over everything as it shows it, so raise ours each time.
        if shown then call(dock.panel, "Raise") end
    end
    if dock.content ~= nil then call(dock.content, method) end
    -- The toggle stays, as the way back in; it goes only with the host (`hostGone`).
    paintToggleState(dock, shown and true or false)
    captionToggle(dock, shown and true or false)
    return true
end

-- The toggle hangs on a frame of ours, so it would stay on screen after the host has gone.
local function hostGone(dock)
    dock.openThroughHide = nil
    PANE.unwatch(dock)
    PANE.closeOut(dock)
    PANE.endVisit(dock)
    dock:Hide()
    if dock.toggle ~= nil then call(dock.toggle, "Hide") end
    dock.heldTop = nil
    return true
end

-- A text the client has never drawn may measure 0 high, so the first show can cut a wrapped
-- sentence. Measure again one frame later, once a dock.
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

-- The same for a scan view first built later in the session.
function PANE.remeasure(dock)
    if type(dock) ~= "table" or not dock.refitRan then return false end
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, 0, function() pcall(UI.ScanSurfaceRefresh) end))
end

-- The tab a visit opens on where nothing named one.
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

-- ── The pane mount (`UI/AHPane.lua`) ─────────────────────────────────────────
-- The library LibAHTab shows our pane as our tab is selected and hides it as Blizzard picks a page
-- of its own. The show edge adds only the tab; the rest is built at the first open. If anything is
-- refused, the separate window opens in the same visit.

function PANE.wanted(dock)
    if dock.id ~= "auction" or dock.paneRefused ~= nil then return false end
    if type(UI.AHPane) ~= "table" or auctionGeneration() ~= "modern" then return false end
    -- A pane that is up stays: the library hid Blizzard's pages, and only a Blizzard tab brings
    -- them back, so the house would stand empty. A choice of the separate window counts from the
    -- next visit.
    if storedMount() ~= "companion" and not PANE.gamepad() then return true end
    return dock.mode == "pane" and UI.AHPane.IsUp(dock)
end

-- Under the game's controller interface, a tab an addon opens inside the game's window can leave
-- the pad dead until a reload, so such a visit uses the separate window.
function PANE.gamepad()
    local bags = BBB.ItemLockBags
    if type(bags) ~= "table" or type(bags.style) ~= "function" then return false end
    local ok, style = pcall(bags.style)
    return ok and style == "gamepad"
end

-- As the player left it, else the edition's default; under a controller only the player's own close
-- counts.
function PANE.mountsClosed(dock)
    if dock.quiet then return true end
    local state, key = windowState(), openField(dock)
    if state == nil or key == nil or state[key] ~= false then return false end
    if dock.id ~= "auction" or not PANE.gamepad() then return true end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    return ok and type(section) == "table" and section[key] == false
end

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

function PANE.store(onPane)
    local state = windowState()
    if state == nil or state.dockPaneOpen == onPane then return false end
    if type(UI.SaveWindowState) ~= "function" then return false end
    return (pcall(UI.SaveWindowState, { dockPaneOpen = onPane }, true))
end

function PANE.shown(dock)
    -- Back from a hidden interface with the pane still open: nothing to do.
    if dock.openThroughHide then
        dock.openThroughHide = nil
        if dock.open == true and dock.mode == "pane" then return true end
    end
    -- Our tab is hidden while the separate window holds the lists, yet the library's selection is
    -- shared and can still pick it. Blizzard's pages are hidden by then, so the lists return to the
    -- pane for this visit.
    if dock.mode == "companion" and dock.paneRefused == nil and dock.host ~= nil then
        PANE.mount(dock, dock.host)
    end
    if dock.mode ~= "pane" then
        -- The pane was refused this session, so the lists are in the separate window.
        if dock.mode == "companion" and dock.open ~= true then pcall(dock.Show, dock) end
        return false
    end
    dock.itemPage = nil
    -- Read before the build, whose tab bar selects its first tab as it is made.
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
    -- A house kept off the screen holds the sections only once it is back.
    handOff(dock, not PANE.parked(host))
    if dock.paneListened and PANE.hostUp(host) then PANE.store(true) end
    pcall(UI.ScanSurfaceRefresh)
    deferFirstRefit(dock)
    return true
end

-- A right-click on an item in the bags is no choice against our page. The game changes the house's
-- page before it fills the Sell slot, so our pane hides and stores that the player left it, all in
-- one call. The hook after the call undoes that when it falls in the same frame; `itemPage` keeps
-- the page the item stands on, so a tab clicked from there counts as a choice again.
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

-- With the house still up, the player went to another tab. With the house closing, the visit ended
-- on our pane, and `Settle` clears the frame's shown flag so that the next visit finds it hidden.
function PANE.hidden(dock)
    local api = UI.AHPane
    if api.Settling(dock) then return false end
    -- The whole interface was hidden: the pane keeps its lists for the return.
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
    -- A page that took a house off the screen stores nothing.
    if PANE.hostUp(dock.host) then
        if PANE.store(false) then dock.yieldedAt = PANE.clock() end
    elseif not PANE.parked(dock.host) then
        PANE.store(true)
        api.Settle(dock)
    end
    return true
end

function PANE.handlers(dock)
    if dock.paneHandlers ~= nil then return dock.paneHandlers end
    dock.paneHandlers = {
        shown = function() PANE.shown(dock) end,
        hidden = function() PANE.hidden(dock) end,
        itemTaken = function() PANE.itemTaken(dock) end,
        -- Runs after the house's own `OnShow`, which sets its page twice; an open left waiting is
        -- done here.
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

-- Whether Blizzard's own purchase or post in progress keeps our pane off the house now.
function PANE.heldOff(dock)
    return dock.open ~= true and dock.mode == "pane" and UI.AHPane.Busy(dock.host) == true
end

-- Bring our pane up through the library, on `section` where one is named. Never over
-- Blizzard's own purchase or post in progress (`PANE.heldOff`): that asks nothing.
function PANE.select(dock, section)
    local api = UI.AHPane
    if PANE.heldOff(dock) then return false end
    if type(section) == "string" then dock.selected = section end
    if dock.open == true then
        if type(section) == "string" and dock.content ~= nil then dock:Select(section) end
        return true
    end
    if dock.mode ~= "pane" then return false end
    -- The open waits for the house to come back. `watchOn` is set to off the screen so that even a
    -- quick return is noticed.
    if PANE.parked(dock.host) then
        if dock.paneListened then PANE.pend(dock) end
        if dock.watchOn ~= nil then dock.watchOn = false end
        return false
    end
    if not api.Select(dock) then return PANE.fallback(dock, dock.host, "select refused") end
    return dock.open == true
end

-- For a pane that went out of sight before the house did, so that no hide reached it.
function PANE.closeOut(dock)
    local api, pane = UI.AHPane, dock.pane
    if dock.mode ~= "pane" or pane == nil or type(api) ~= "table" then return false end
    if PANE.flag(pane.frame) ~= true then return false end
    PANE.store(true)
    dock.open = false
    return api.Settle(dock)
end

function PANE.endVisit(dock)
    PANE.leftItem(dock)
    dock.paneListened, dock.panePending, dock.pendingPage = nil, nil, nil
    dock.itemPage, dock.yieldedAt = nil, nil
    return true
end

-- Another mount takes over; `PANE.settle` sets the content's levels once that mount has placed it.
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
        -- Hung on the region too, so that a frame walk over the panel reaches the dock's texts.
        region.content = content
        relayoutTabs(content.tabBar, nil)
        placeWell(dock)
        if dock.toggle then call(dock.toggle, "Hide") end
        -- The separate window's frame may stand from earlier in the session; it must not show
        -- around the embedded dock.
        if dock.panel then call(dock.panel, "Hide") end
        local wanted = dock.selected or "status"
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        call(content, "Show")
    else
        dock.mode = "companion"
        -- First, because everything below is measured against it. A client that builds none gets
        -- the bare content.
        local panel = ensurePanel(dock)
        local body = panel ~= nil and panelBody(panel) or _G.UIParent
        call(content, "SetParent", body)
        call(content, "ClearAllPoints")
        if panel ~= nil then
            placeContent(dock)
            -- Lets the tests' walk from the content frame reach the title bar.
            content.chrome = panel
        end
        relayoutTabs(content.tabBar, { status = true })
        placeWell(dock)
        -- Before the toggle, which takes the skinned row's height.
        skinDock(dock, host)
        ensureToggle(dock, host)
        local wanted = (dock.selected ~= nil and dock.selected ~= "status")
            and dock.selected or PANE.opening(dock)
        if content.tabBar then pcall(content.tabBar.Select, content.tabBar, wanted) end
        selectTab(dock, wanted)
        paintPanelTitle(dock)
        -- Sized last: until `selectTab` has built the surface, every section answers its floor.
        dock.place = PANE.place(dock, host)
        anchorCompanion(dock, host)
        deferFirstRefit(dock)
        -- A window the player closed stays closed on the next visit; its toggle is there to open
        -- it.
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
    flushSelected(dock)
    dock.host = host
    dock.open = true
    handOff(dock, true)
    PANE.settle(dock)
    return dock.mode
end

-- A pane that could not mount or come up: open the separate window in the same visit.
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

-- The library has already hidden Blizzard's pages and our code may not show one again, so the pane
-- frame shows an error instead of an empty house.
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

-- The hook touches only our own frames, never the host.
local function hookHost(dock, host)
    if dock.hooked == host then return true end
    local wire = host.HookScript
    if type(wire) ~= "function" then
        dock.hookRefused = true
        return false
    end
    -- A host hidden through its parent keeps its own shown flag: it is off the screen, not closed.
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
function Dock:ToggleHolder() return self.toggleHolder end
function Dock:Panel() return self.panel end
function Dock:Refit()
    if self.mode ~= "companion" or self.host == nil then return false end
    -- The suite may skin the house a frame after the dock mounted.
    skinDock(self, self.host)
    return anchorCompanion(self, self.host) ~= nil
end

-- Forgets the place the player dropped the dock at, for this session and the next. Answers whether
-- there was one.
function Dock:ResetPosition()
    local changed = self.moved ~= nil or self.place ~= nil
    self.moved, self.place = nil, nil
    if PANE.forgetPlace(self) then changed = true end
    pcall(self.Refit, self)
    return changed
end
function Dock:Height() return self.height end
function Dock:Width() return self.width end
-- What a folded tab bar takes beyond one row.
function Dock:NavExtra()
    local bar = self.content ~= nil and self.content.tabBar or nil
    return math.max(0, tabHeight(bar) - tabHeight())
end
-- The height the overlap position has free under the corner's controls, in `UIParent`'s units and
-- with our frame included; nil where it cannot be measured.
function Dock:CornerRoom(width)
    if self.host == nil then return nil end
    local w = tonumber(width) or tonumber(self.width) or UI.DOCK_COMPANION_WIDTH
    local read = overlapReadings(self, self.host, w)
    if read == nil then return nil end
    local room = read.floor - read.clear
    if room < 0 then room = 0 end
    return room
end
-- "compact" or "wide", or nil before the section is built.
function Dock:LayoutMode(id) return self.modes[id] end
function Dock:CloseButton() return self.closeButton end
-- Lets a surface leave out a title the window already shows.
function Dock:HasTitleBar()
    if self.panel == nil or type(UI.NativeTitleRegion) ~= "function" then return false end
    return UI.NativeTitleRegion(self.panel) ~= nil
end
function Dock:ToggleFollowsTabRow() return self.toggleAfterTab == true end
function Dock:IsOpen() return self.open == true end
function Dock:Selected() return self.selected end
-- Between visits, the tab the last visit ended on.
function Dock:LeftOn() return self.selected or self.leftOn end
function Dock:Retries() return self.retries or 0 end
function Dock:HookRefused() return self.hookRefused == true end
-- Why the pane did not mount this session, or nil.
function Dock:PaneRefused() return self.paneRefused end
function Dock:Pane() return self.pane end
function Dock:IsWired() return self.wired == true end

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
    -- The pane comes down with the house itself, so nothing here hides it.
    if self.mode == "pane" then
        handOff(self, false)
        return true
    end
    showSurface(self, false)
    self.open = false
    handOff(self, false)
    return true
end

-- Whether Show would bring nothing up now, for a press that waits for it to say so.
function Dock:HeldOff() return PANE.heldOff(self) end

function Dock:Show(section)
    local ok, host = pcall(self.spec.host)
    if not ok or host == nil then return false end
    -- Opened by hand, so a visit that mounted closed opens all the same.
    self.quiet = nil
    local mounted = mount(self, host) ~= nil
    if mounted and self.mode == "pane" then mounted = PANE.select(self, section) end
    if mounted then UI.ScanSurfaceRefresh() end
    return mounted
end

-- Only the player's own toggle stores whether the dock is open.
function Dock:Toggle()
    -- On the pane this only brings it up and stores nothing about the separate window.
    if self.mode == "pane" then return PANE.select(self) end
    local opening = not self:IsOpen()
    local key = openField(self)
    if key ~= nil and type(UI.SaveWindowState) == "function" then
        pcall(UI.SaveWindowState, { [key] = opening }, true)
    end
    if opening then return self:Show() end
    return self:Hide()
end

-- Another addon's window may keep Blizzard's loaded and never show it, so a frame that exists
-- proves nothing.
local function hostOnScreen(host) return PANE.onScreen(host) end

-- Checked one frame late, because the client may show its window after this handler has run.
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

-- `deferred` marks the one retry, so that a missing host cannot start a chain of them. `remount` is
-- a Settings choice made at the open house, which never brings up our pane over it.
function Dock:Open(deferred, remount)
    if not shellEnabled() then return nil end
    local ok, host = pcall(self.spec.host)
    if not ok then return nil end
    if host == nil then
        if deferred or self.retryArmed then return nil end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then return nil end
        -- Set after the call: if `After` raised, a flag set earlier would lose the session's only
        -- retry.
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

function PANE.hostUp(host) return hostOnScreen(host) end

-- The pane opens again where the last visit ended on it, once this listener and the house's own
-- `OnShow` have both run, in either order. After a Settings choice (`remount`) it stays closed
-- until the player clicks our tab.
function PANE.visit(dock, host, remount)
    dock.paneListened = true
    if dock.open == true or remount then return dock.open == true end
    local state = windowState()
    if state ~= nil and state.dockPaneOpen == false then return false end
    if hostOnScreen(host) then return PANE.select(dock) end
    PANE.pend(dock)
    return false
end

-- An open that waits for the house remembers which page stood there.
function PANE.pend(dock)
    dock.panePending, dock.pendingPage = true, PANE.page(dock)
end

-- The house's own display mode, or false while another addon's page is shown there.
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

-- `watchOn` is whether the host was on the screen when the dock was last placed.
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
    -- A page chosen while the open waits ends the wait.
    if dock.panePending and not on and PANE.page(dock) ~= dock.pendingPage then
        dock.panePending = nil
    end
    if on == dock.watchOn then return PANE.besideBags(dock) end
    if on then return PANE.returned(dock) end
    return PANE.left(dock)
end

-- A bag window opened, closed or moved: the panel at the screen's edge stands clear of it again, once
-- the pointer is off the panel.
function PANE.besideBags(dock)
    if dock.side ~= "edge" or dock.open ~= true or dock.panel == nil then return end
    if select(2, PANE.bagEdges()) == dock.bagsSeen then return end
    local over = PANE.field(dock.panel, "IsMouseOver")
    local ok, hovered = pcall(over, dock.panel)
    if ok and BBB.PlainValue(hovered) == true then return end
    dock:Refit()
end

-- The host went off the screen: the window takes the pane's lists back, a separate window hides and
-- stores nothing, an `edge` dock moves to the screen's edge.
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
            -- A page the player or another addon chose meanwhile keeps the house.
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
        -- A panel that stands open stays open; `quiet` belongs to the start of a visit.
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

-- The hide event is needed beside the host's `OnHide` hook: another addon that replaces that script
-- drops every hook on it. Running `hostGone` twice is harmless.
function Dock:Init()
    if not shellEnabled() then return false end
    local spec = self.spec
    -- AceEvent keeps one callback per addon and event, and other files of ours hold these events,
    -- so the merchant and bank docks listen on a frame of their own.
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
    -- Apart, because registering an event the client does not have raises, and the show event must
    -- not be lost with the hide event.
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
        modes = {},
        retries = 0,
    }, Dock)
    docks[id] = dock
    return dock
end

function UI.DockById(id) return docks[id] end

-- Every dock built this session, for a check that walks them all.
BBB._seams.DockIds = function()
    local out = {}
    for id in pairs(docks) do out[#out + 1] = id end
    table.sort(out)
    return out
end

-- ── The three instances ─────────────────────────────────────────────────────
function UI.AHDock()
    return UI.Dock("auction", {
        host = HOSTS.auction,
        embed = function() return panelRegion() end,
        showEvent = "AUCTION_HOUSE_SHOW",
        showMethod = "OnAuctionDockShow",
        hideEvent = "AUCTION_HOUSE_CLOSED",
        hideMethod = "OnAuctionDockClosed",
        priority = UI.DOCK_PRIORITY,
        -- Asked again at the build through `sectionsAt`, because the game version may not be known
        -- yet here.
        sections = ahSections(),
        sectionsAt = function() return ahSections(true) end,
        statusTab = true,
        settings = { tab = "auction", group = function()
            return PANE.SETTINGS_GROUPS[docks.auction and docks.auction.selected or ""]
        end },
        hostSkin = true,
    })
end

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

function BBB:OnAuctionDockShow()
    local dock = UI.AHDock()
    if dock == nil then return false end
    -- Before the mount, whose first paint already asks when the visit began.
    markVisit()
    local mode = dock:Open()
    -- Else a second visit would show the last one's verdict.
    UI.ScanSurfaceRefresh()
    -- The `/bbb` window moves off the house; after the mount, which decides whether the dock is
    -- open.
    if type(UI.SlideWindowOffHouse) == "function" then pcall(UI.SlideWindowOffHouse) end
    return mode ~= nil
end

function BBB:OnAuctionDockClosed()
    local dock = UI.DockById("auction")
    if dock == nil then return false end
    local gone = hostGone(dock)
    -- At the visit's end, so that the next one asks `DockTabs.lua` again which tab to open on.
    if type(BBB.DockTabs) == "table" then
        dock.leftOn, dock.selected = dock.selected or dock.leftOn, nil
    end
    return gone
end

-- The auction dock's tabs in order, or nil where there is no auction dock.
function UI.DockTabIds()
    local dock = docks.auction
    if dock == nil then return nil end
    local list = dock.content ~= nil and dock.spec.sections or ahSections()
    local out = {}
    for i, id in ipairs(list) do out[i] = id end
    return out
end

function UI.DockTabWord(id)
    local dock = docks.auction
    if dock == nil then return nil end
    local key, fallback = captionPair(dock, id)
    if key == nil then return nil end
    return label(key, fallback)
end

-- Put the tabs in `DockTabs.lua`'s order now; before the build, the build does it.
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

-- The player's switches for the panels. The auction house's dock has none: on WoW Forever it is the
-- only place to scan from.
local PANEL_SWITCHES = { merchant = "merchantdock", bank = "bankdock" }

-- Off only on a stored `false`; an unreadable setting is not "off".
function UI.DockSwitchedOff(id)
    local section = PANEL_SWITCHES[id]
    if section == nil or type(BBB.ProfileTable) ~= "function" then return false end
    local ok, pref = pcall(BBB.ProfileTable, BBB, section)
    return ok and type(pref) == "table" and pref.enabled == false
end

-- Whether this install has the panel at all, so that Settings can offer its switch.
function UI.DockOffered(id)
    local dock = PANEL_SWITCHES[id] ~= nil and docks[id] or nil
    if dock == nil or dock.wired ~= true or not shellEnabled() then return false end
    return dock.surfaces[dock.spec.sections[1]] ~= nil
end

-- Whether this visit has nothing for the panel to list; only a plain `false` keeps it shut. The
-- second answer is after how many seconds to ask once more, or nil.
local function merchantQuiet()
    local fn = BBB.VendorDockShouldShow
    if type(fn) ~= "function" then return false end
    local ok, show, again = pcall(fn, BBB)
    return ok and show == false, ok and tonumber(again) or nil
end

-- For a visit that has only greys: open the panel after a moment unless they were sold meanwhile.
-- `quiet` is cleared once the player opens it, and one he closed at an earlier merchant stays
-- closed.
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

-- A visit with nothing to list mounts the panel closed, with its toggle there to open it.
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

-- Off takes the panel down now; on mounts it now where its window is open, else at the next visit.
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

function BBB:InitAHDock()
    local dock = UI.AHDock()
    if dock == nil then return false end
    local wired = dock:Init()
    self:InitLogisticsDocks()
    return wired
end

-- A build without `VendorHistory.lua` or `Warehouse.lua` gets no dock at that window. Answers how
-- many were wired.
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
