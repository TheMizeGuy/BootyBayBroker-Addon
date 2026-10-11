-- UI/Window.lua — the shell: ONE window, its chrome, its sidebar nav, its geometry,
-- the four ways a player opens it, and the twelve section shells the rest of the
-- suite mounts into. Nothing here renders a market number; the number inventory it
-- does render is a row count, a nav badge count and the player's own settings.
--
-- SIX RULES DECIDE EVERY SHAPE BELOW.
--
-- 1. ONE NEW GLOBAL EACH SIDE OF THE FENCE. `CreateFrame` publishes a NAMED frame
--    as a `_G` key, so exactly one frame here is named — BootyBayBrokerWindow, and
--    it is named because `UISpecialFrames` is a list of NAMES and Escape can close
--    nothing it cannot name. Every child is created with `nil`. The one deliberate
--    function global is `BBB_ToggleWindow`, published at FILE SCOPE on every load
--    (see its block at the foot of this file), following the shipped
--    `BBB_OnAddonCompartmentClick` precedent in Constants.lua.
--
-- 2. `db.profile.ui` IS OUTSIDE `DB_DEFAULTS`, AND EVERY FIELD IS BOUNDED ON READ.
--    Core.lua:241-245 records the reason in the codebase's own words — AceDB
--    deletes a stored scalar EQUAL to its default at logout, and `removeDefaults`
--    walks the DEFAULTS' own keys — so a `ui` table declared as a default would
--    have every field the running build agrees with stripped on the way out. The
--    table is therefore filled FIELD-WISE on read, created lazily on the first
--    write, and a corrupt cell costs that field alone.
--
-- 3. EVERY CLIENT CALL IS FEATURE-DETECTED AND pcall'd, AND EVERY DEGRADATION IS
--    LOCAL. No `UISpecialFrames` costs the Escape key, not the window; no
--    `SetResizeBounds` and no `SetMinResize` costs the resize grip, not the frame;
--    an unreadable `UIParent` costs the screen clamp, not the geometry. Each one is
--    stated on the Settings section rather than left as a silent difference.
--
-- 4. THE SHELL ARMS NO TIMER AND INSTALLS NO OnUpdate. A window is a thing the
--    player looks at, not a thing that polls: geometry is written on the drag's
--    END, on the resize's end, on a scale change and on a section change, never per
--    frame. The moving itself is `StartMoving`, which is the CLIENT following the
--    cursor — the addon installs no follow-the-mouse loop of its own here.
--
-- 5. COMBAT DISARMS THE COMMITS AND LEAVES THE WINDOW ALONE. The chrome creates no
--    secure frame and sets no secure attribute, so it is not in lockdown and stays
--    open, readable and scrollable in a fight — deliberately, because a window that
--    vanishes when a mob pulls is worse than one that cannot act. What changes is
--    that every UI.ConfirmButton under it is disarmed on PLAYER_REGEN_DISABLED and
--    re-armed with its own context on PLAYER_REGEN_ENABLED. Both events ride
--    Collectors' AddEventListener fan-out, never a bare RegisterEvent: AceEvent
--    binds ONE callback per (addon, event) and a bare registration silently
--    replaces another module's.
--
-- 6. A SECTION IS A REGISTRATION, NOT A BRANCH. The twelve sections' CONTENT is
--    written by seven other files that load after this one, so this file publishes
--    a seam (BBB.UI.RegisterSection / RegisterDockSurface) rather than twelve
--    hard-coded builders. The seam is order-tolerant in both directions and
--    last-wins on a repeat, because load order is the TOC's business and a
--    first-wins registry would make behaviour depend on it. A section's frames are
--    built on its FIRST selection and kept for the session — WoW frames cannot be
--    destroyed — and a section nobody has registered is not an error: its host
--    renders `unsupported`, muted, and badges nothing.
--
-- LOAD POSITION. After UI\List.lua and BEFORE Locales\enUS.lua in every TOC,
-- which is the block every UI file shares: a label captured at module load here
-- would be nil for the whole session and fail a test, rather than freezing English
-- silently on every translated client. Every string below resolves at CALL time.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time. See the load-position
-- note above; this is the shape every shipped file already uses.
local label = BBB.LocaleLabel

-- ── Constants ───────────────────────────────────────────────────────────────
--
-- The one NAMED frame. A constant rather than a literal at three call sites,
-- because the name is also the key `UISpecialFrames` matches on and the key
-- run.lua's `^BootyBayBroker` leak pattern reports: three spellings would be three
-- chances for the Escape registration to name a frame that does not exist.
UI.WINDOW_FRAME_NAME = "BootyBayBrokerWindow"

-- `db.profile.ui`'s own schema version. A stored `v` HIGHER than this means the
-- table was written by a newer build, so this build reads shipped defaults and
-- writes nothing back until the player changes something (rule 2, and the reason
-- the table is outside DB_DEFAULTS is what makes that promise observable).
UI.UI_STATE_VERSION = 1

-- 880 x 720 against the smallest supported client: at 1024 x 768 with UI scale 1.0
-- UIParent is 1024 x 768 UI units, so the window occupies 86% x 94% and the screen
-- clamp (UI.WINDOW_SCREEN_MARGIN, 40) still never fires on a default install.
--
-- THE HEIGHT IS A CONTENT BUDGET, NOT A TASTE. 560 left the content host 486 units
-- (560 - 28 title - 22 status - 2 x 12 padding), and the Dashboard's status column
-- alone measures ~560 units empty and ~810 full: at the shipped default the section
-- painted its lower half straight onto the game world, because the window clips
-- nothing. The owner's WoW Forever screenshot shows the bottom two panels below the
-- frame's own edge (2026-09-18). 720 carries the empty case and the ordinary one on
-- a 768-unit UIParent; a FULL Dashboard on a small client still exceeds it, which is
-- a section-scrolling decision this file does not take on its own.
UI.WINDOW_DEFAULT_WIDTH = 880
UI.WINDOW_DEFAULT_HEIGHT = 720
UI.WINDOW_MIN_WIDTH = 720
UI.WINDOW_MIN_HEIGHT = 440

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
-- Twelve sections in five groups; group headers are not selectable. The ORDER is
-- the contract — a player learns where a section is by where it sits — so it lives
-- in one array read by the builder, the walker and the tests alike.
--
-- Every label is a RESOLVER FUNCTION holding its literal key and its literal
-- fallback, which is the only shape test_locales' scanner can read: a key handed
-- through a table field would leave the key orphaned and the fallback unchecked
-- against the shipped enUS value.
local NAV = {
    { id = "dashboard", icon = "dashboard",
      text = function() return label("UI_NAV_DASHBOARD", "Dashboard") end },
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
    { group = "production",
      text = function() return label("UI_GROUP_PRODUCTION", "Production") end },
    { id = "crafting", icon = "crafting",
      text = function() return label("UI_NAV_CRAFTING", "Crafting") end },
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

-- ── The chrome's own strings ────────────────────────────────────────────────
--
-- One resolver per string, each holding its LITERAL key and its LITERAL fallback,
-- for the reason the nav labels above take the same shape: a key handed to a widget
-- through a table field is invisible to test_locales' scanner, which would leave the
-- key orphaned and its fallback unchecked against the shipped enUS value. Every
-- widget below is therefore fed a RESOLVER, never a (key, fallback) pair.
local TEXT = {
    title = function() return label("UI_WINDOW_TITLE", "BootyBayBroker") end,
    settingsWindow = function() return label("UI_SETTINGS_WINDOW", "Window") end,
    scale = function() return label("UI_SETTINGS_SCALE", "Scale") end,
    scaleDown = function() return label("UI_SETTINGS_SCALE_DOWN", "-") end,
    scaleUp = function() return label("UI_SETTINGS_SCALE_UP", "+") end,
    density = function() return label("UI_SETTINGS_DENSITY", "Row height") end,
    densityRegular = function() return label("UI_SETTINGS_DENSITY_REGULAR", "Regular") end,
    densityCompact = function() return label("UI_SETTINGS_DENSITY_COMPACT", "Compact") end,
    sidebar = function()
        return label("UI_SETTINGS_SIDEBAR", "Keep the sidebar expanded")
    end,
    colour = function() return label("UI_SETTINGS_COLOUR", "Colour vision") end,
    colourOff = function() return label("UI_SETTINGS_COLOUR_OFF", "Standard") end,
    colourDeuter = function() return label("UI_SETTINGS_COLOUR_DEUTER", "Deuteranopia") end,
    colourProtan = function() return label("UI_SETTINGS_COLOUR_PROTAN", "Protanopia") end,
    colourTritan = function() return label("UI_SETTINGS_COLOUR_TRITAN", "Tritanopia") end,
    access = function()
        return label("UI_SETTINGS_ACCESS",
            "Every state also carries a glyph, so none of these settings is needed"
            .. " to read one.")
    end,
    minimap = function() return label("UI_SETTINGS_MINIMAP", "Show the minimap button") end,
    dock = function() return label("UI_SETTINGS_DOCK", "Auction house") end,
    dockAuto = function()
        return label("UI_SETTINGS_DOCK_AUTO", "Dock into the auction house")
    end,
    dockCompanion = function()
        return label("UI_SETTINGS_DOCK_COMPANION", "Keep a separate window")
    end,
    help = function() return label("UI_SETTINGS_HELP", "Help") end,
    diagnostics = function()
        return label("UI_SETTINGS_DIAG", "What this version of WoW does without")
    end,
    auctionHouse = function()
        return label("UI_SETTINGS_AH",
            "The shopping, auctioning and cancel lists move to the auction house"
            .. " while it is open.")
    end,
    slash = function()
        return label("UI_SETTINGS_SLASH",
            "/bbb opens this window; /bbb help lists every command.")
    end,
    keybinding = function()
        return label("UI_SETTINGS_KEYBINDING",
            "Assign a key in the game menu's Key Bindings panel, under BootyBayBroker.")
    end,
    probe = function()
        return label("UI_SETTINGS_PROBE",
            "/bbb probe reports what the game can and cannot do.")
    end,
    noEscape = function()
        return label("UI_SETTINGS_NO_ESC",
            "this version of WoW has no Escape list, so the Close button is the only"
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
}

-- The twelve ids in nav order, and the closed set a stored `section` is checked
-- against. Derived from NAV rather than typed twice: a section added to one and not
-- the other is a nav row that cannot be selected, or a selection with no row.
local SECTIONS, SECTION_SET, NAV_BY_ID = {}, {}, {}
for i = 1, #NAV do
    local entry = NAV[i]
    if entry.id then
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

-- The shipped default for `dockOpen`, and the ONE field in this table whose default
-- is not the same on every client (decision D43).
--
-- On WoW Forever the auction-house dock is the only in-window scan surface there is:
-- `AuctionTab.lua` hooks the LEGACY auction house and does not ship on that flavor, so
-- the dock's scan section is the whole of what a Forever player can press at an
-- auctioneer. A dock that starts closed hides it behind a ghost toggle under the
-- auction house window's bottom-left corner, which is exactly where the owner could
-- not find it. So a Forever install with NO STORED PREFERENCE opens.
--
-- ABSENT IS NOT FALSE, and `boolField` above already draws that line: a stored `false`
-- is returned as `false`. So this changes the default and nothing else — a player who
-- closes the dock stays closed, and one who opens it stays open, on Forever exactly as
-- everywhere else.
--
-- MOP CLASSIC ON ITS MODERN HOUSE OPENS TOO, for the same reason. 5.5.4 runs the
-- modern auction house, its scan is the replicate lane, and Blizzard's legacy
-- AuctionFrame — which AuctionTab.lua attaches to — is never created there, so the
-- dock carries that client's only scan surface as well. Asked through the lane's own
-- predicate (`BBB:ReplicateLaneSupported`, the one place the lane decides which
-- clients it runs on) rather than through a second flavor test here.
--
-- EVERY OTHER CLIENT KEEPS `false`. There the dock is a SECOND surface beside the
-- shipped panel, and opening it unasked would put a 380 px frame beside a window the
-- player came to use for something else.
--
-- Asked at CALL time, never latched: `Constants.lua` re-reads the interface number
-- until the client answers one, so a flavor read while this file loads is the wrong
-- answer for the first seconds of a session.
local function dockOpenDefault()
    if type(BBB.GetGameVersion) == "function" then
        local ok, version = pcall(BBB.GetGameVersion, BBB)
        if ok and version == "forever" then return true end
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

-- The whole persisted table, resolved. NEVER nil: a client with no readable
-- profile still opens a window, at the shipped numbers, which is the difference
-- between a degraded surface and an absent one.
function UI.WindowState()
    local future = fromFutureBuild()
    local scale = future and 1.0 or clampScale(storedField("scale"))
    local maxW, maxH = sizeCeiling(scale)
    local function pick(name, resolver, shipped)
        if future then return shipped end
        return resolver(storedField(name), shipped)
    end
    local width = clampSize(pick("width", boundedInt, UI.WINDOW_DEFAULT_WIDTH),
        UI.WINDOW_MIN_WIDTH, maxW)
    local height = clampSize(pick("height", boundedInt, UI.WINDOW_DEFAULT_HEIGHT),
        UI.WINDOW_MIN_HEIGHT, maxH)
    return {
        v = storedVersion(),
        future = future,
        section = future and DEFAULT_SECTION
            or enumField(storedField("section"), SECTION_SET, DEFAULT_SECTION),
        width = width,
        height = height,
        point = future and "CENTER"
            or enumField(storedField("point"), ANCHOR_POINTS, "CENTER"),
        relPoint = future and "CENTER"
            or enumField(storedField("relPoint"), ANCHOR_POINTS, "CENTER"),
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
        -- NO `future and ... or ...` prefix, unlike its neighbours, and the omission
        -- changes nothing at run time: that idiom is INERT for a `false` default —
        -- `future and false` is false, so the `or` arm runs and the stored field is
        -- read anyway — which is what this line already did. It would be actively
        -- wrong for a default of `true`, so the field is written plainly instead.
        -- Only the shipped default has moved (see `dockOpenDefault`).
        dockOpen = boolField(storedField("dockOpen"), dockOpenDefault()),
        minimapHide = future and false or boolField(storedField("minimapHide"), false),
        minimapAngle = future and 220 or (function()
            local angle = boundedNumber(storedField("minimapAngle"), 220)
            angle = angle % 360
            if angle < 0 then angle = angle + 360 end
            return angle
        end)(),
    }
end

-- The lazy creation rule, in one place. `db.profile.ui` is created on the FIRST
-- WRITE and never seeded from DB_DEFAULTS (rule 2), so this is the only function in
-- the file that may put a table there — and it refuses while the stored table was
-- written by a newer build, because that is what "byte-unchanged" means.
--
-- `player` is the whole of that gate: restoring the section a previous session
-- stored is not a change the player made, and a shell that wrote on open would have
-- rewritten a newer build's table before the player touched anything.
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

-- A flat colour cue drawn as a TEXTURE ON the frame, never as a child frame.
--
-- A child frame's regions draw ABOVE every region of its parent whatever draw layer
-- they carry — frame level beats draw layer across frames — so a "fill" built as a
-- child `UI.Frame` paints out the icon and the label of the very row it is meant to
-- highlight. That is what the owner's WoW Forever screenshot caught in the nav: the
-- selected row is a solid block of bg.active with nothing in it, while every
-- unselected row (whose fill is hidden) renders its icon and its word. On
-- BACKGROUND, under the row's own regions, the cue shows and the label survives.
--
-- Hidden on creation, exactly as the frames it replaces were: a cue is a SELECTION
-- state and `paintNav` is the one thing that may show it.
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

function UI.EscapeRegistration() return escapeState end
function UI.EscapeUnavailable() return diagnosticsNoEscape end

-- Every UI.ConfirmButton under a frame, found by the SHAPE the confirmation
-- contract publishes rather than by a registry somebody has to remember to write
-- to — a registry is a list a section can forget to join, and a button that
-- forgot is a button that stays armed in a fight.
--
-- The walk follows the handles the addon itself kept, exactly as the harness's own
-- text walk does, so it cannot climb out into Blizzard's frames; underscore keys
-- are bookkeeping and are skipped, and PLAIN tables are descended into because a
-- section legitimately holds its rows in one.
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

local function paintNav(win)
    if not win or type(win.navRows) ~= "table" then return end
    for id, row in pairs(win.navRows) do
        local active = (id == win._section)
        if row.accent then
            if active then call(row.accent, "Show") else call(row.accent, "Hide") end
        end
        if row.fill then
            if active then call(row.fill, "Show") else call(row.fill, "Hide") end
        end
    end
end

-- ── The state vocabulary the twelve sections share ──────────────────────────
--
-- FIVE VARIANTS, ONE COMPONENT. UI.StateView (UI/Widgets.lua) owns the rendering
-- and the variant NAMES; this file owns the sentences a section shows in each one.
-- The names are consumed rather than re-declared, because two vocabularies for one
-- component is how a section comes to ask for a variant the widget has never heard
-- of and gets a silent no-op.
--
-- `unsupported` has no `next` and never will: the row is muted because the client
-- cannot do the thing at all, and a next step there would be offering the player
-- something to do about a call their client does not publish. `refused` reuses the
-- confirmation half's own two lines rather than minting a parallel pair — a
-- refusal reads the same whether it happened inside a section or under a button.
UI.SECTION_STATE_VARIANTS = { "empty", "loading", "error", "unsupported", "refused" }

local function refusedTitle()
    local fn = UI.RefusedTitle
    if type(fn) == "function" then
        local ok, text = pcall(fn)
        if ok and type(text) == "string" then return text end
    end
    return label("UI_STATE_ERROR_TITLE", "That could not be read")
end

local function refusedNext()
    local fn = UI.RefusedNext
    if type(fn) == "function" then
        local ok, text = pcall(fn)
        if ok and type(text) == "string" then return text end
    end
    return nil
end

-- `empty` HAS NO SHARED NEXT STEP. The only step every section could share was "lists
-- are built on the site", and no menu sends the player to the site to build something
-- (owner 2026-09-25): a section with an in-game next step passes its own.
local STATE_TEXT = {
    empty = {
        title = function() return label("UI_STATE_EMPTY_TITLE", "Nothing here yet") end,
        because = function()
            return label("UI_STATE_EMPTY_BECAUSE", "There is nothing on this list.")
        end,
    },
    loading = {
        title = function() return label("UI_STATE_LOADING_TITLE", "Reading") end,
        because = function()
            return label("UI_STATE_LOADING_BECAUSE",
                "This is being read from what the game already knows.")
        end,
        next = function()
            return label("UI_STATE_LOADING_NEXT",
                "It gives up on its own if it takes too long.")
        end,
    },
    error = {
        title = function() return label("UI_STATE_ERROR_TITLE", "That could not be read") end,
        because = function()
            return label("UI_STATE_ERROR_BECAUSE", "The addon could not read what it needed.")
        end,
        next = function()
            -- A standalone install (Bridge.lua `BBB:IsStandalone`) has no app to sync from.
            local fn = BBB.IsStandalone
            if type(fn) == "function" then
                local ok, standalone = pcall(fn, BBB)
                if ok and standalone == true then
                    return label("UI_STATE_ERROR_NEXT_STANDALONE",
                        "Type /reload to read it again.")
                end
            end
            return label("UI_STATE_ERROR_NEXT", "Sync from the app, then /reload.")
        end,
    },
    unsupported = {
        title = function()
            return label("UI_STATE_UNSUPPORTED_TITLE", "Not available in this version of WoW")
        end,
        because = function()
            return label("UI_STATE_UNSUPPORTED_BECAUSE",
                "This version of WoW does not offer what this needs, or the addon does"
                .. " not ship it yet.")
        end,
    },
    refused = { title = refusedTitle, next = refusedNext },
}

-- WHERE THE SECTION'S CONTENT WENT, said in the section's own words. One sentence
-- per section rather than one generic "nothing here": a player looking at an empty
-- Cancel scan and an empty Crafting queue is looking at two different facts about
-- their own account, and a shared sentence would describe neither.
--
-- Each is a resolver holding its literal key and its literal fallback, the only
-- shape test_locales' scanner can read.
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
    crafting = function()
        return label("UI_SECTION_EMPTY_CRAFTING", "Nothing is in the craft queue.")
    end,
    mail = function()
        return label("UI_SECTION_EMPTY_MAIL",
            "Your mailbox has nothing this list is waiting for.")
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

-- How the auction house dock is mounted right now: "embedded" in our tab of the
-- legacy AuctionFrame, "companion" as its own window beside the house, or nil where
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

-- The hand-off sentence, and it is this file's rather than the dock's: the dock
-- names its own tab, this names the hole the tab left behind in the window. It says
-- WHERE the list is, in the words on the thing the player clicks to reach it — our
-- tab's caption on the legacy house, the dock toggle's on the modern one — because a
-- player looking at Blizzard's Browse tab is not looking at the list, and "open in
-- the auction house" alone named no place they could find it.
local function heldByDockText()
    local mount = heldMount()
    if mount == "embedded" then
        return BBB.FormatLabel("UI_STATE_HELD_TAB",
            "This list is open on the %s tab of the auction house.",
            label("AH_TAB_LABEL", "BootyBay"))
    elseif mount == "companion" then
        return BBB.FormatLabel("UI_STATE_HELD_WINDOW",
            "This list is open in the %s window beside the auction house.",
            label("UI_DOCK_IN_AH", "BootyBayBroker"))
    end
    return label("UI_STATE_EMPTY_IN_AH",
        "this list is open in the auction house window right now.")
end

-- ── The registration seam ───────────────────────────────────────────────────
--
-- The published API four sibling specs mount into. It is deliberately a REGISTRY
-- rather than a set of twelve hard-coded section builders: `UI/Shopping.lua`,
-- `UI/Auctioning.lua`, `UI/CancelScan.lua`, `Crafting.lua`, `Logistics.lua` and the
-- two ledger views are written by other stories, load AFTER this file, and must be
-- able to arrive in any order at all.
--
-- FOUR CLAUSES, and each of them is a failure somebody would otherwise hit in game:
--
--   * ORDER-TOLERANT IN BOTH DIRECTIONS. A registration before the host builds is
--     held and applied when the section is first opened; one after it builds is
--     applied at once. Load order is the TOC's business, not a section author's.
--   * IDEMPOTENT, LAST-WINS. A repeat for the same id REPLACES the entry, for the
--     reason Collectors.lua:592-601 gives about AceEvent dedupe: a silent first-wins
--     makes behaviour depend on which file the client happened to load first.
--   * `nil` UNDER THE KILL SWITCH, so a consumer can degrade rather than raise —
--     and `nil` rather than `false`, because "the shell is severed" and "you handed
--     me something I cannot use" are different facts with different fixes.
--   * AN UNREGISTERED SECTION IS NOT AN ERROR. Its row renders `unsupported`,
--     muted, naming the feature and the build. A gap in a build is not a fault in
--     a client.
local sectionEntries = {}
local dockEntries = {}
local dockHeld = {}

-- The three sections the auction house dock takes over while it is open. They exist
-- ONCE, not twice: two instances would mean two UI.ConfirmButtons able to hold the
-- same taskUid, which is a double-execution path through the one component the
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
    }
    if variant == "empty" then
        if dockHeld[sectionId] then
            -- The list is not empty, it is somewhere else: the section's own word as
            -- the title, rather than "Nothing here yet" over a sentence saying the
            -- list is open.
            if NAV_BY_ID[sectionId] then model.titleResolver = NAV_BY_ID[sectionId].text end
            model.becauseResolver = heldByDockText
        elseif SECTION_EMPTY[sectionId] then
            model.becauseResolver = SECTION_EMPTY[sectionId]
        end
    elseif variant == "unsupported" and NAV_BY_ID[sectionId] then
        -- The nav row's own word for the feature, rather than a thirteenth key
        -- saying the same thing in a second place.
        model.titleResolver = NAV_BY_ID[sectionId].text
    end
    return model
end

function UI.Section(id) return sectionEntries[id] end
function UI.DockSurface(id) return dockEntries[id] end
function UI.SectionHeldByDock(id) return dockHeld[id] == true end

-- ── Section records ─────────────────────────────────────────────────────────
--
-- One record per section the player has actually opened. `host` is the section's
-- own frame inside the content well; `container` is the frame the registered entry
-- was handed and owns. They are two frames rather than one because a REPLACED
-- registration cannot be given the frames its predecessor already filled — WoW
-- frames cannot be destroyed, so the predecessor's container is stood down and the
-- successor gets its own.
--
-- THE HANDLE IS KEPT ON THE CONTENT WELL, not only in `_sectionRecords`. Every
-- price fence in this program is a DERIVED frame walk (support/ui.lua's walkText,
-- and test_auction_tab.lua's own comment about why a hand-named region list cannot
-- notice the NEXT region), and that walk follows non-underscore handles: a section
-- tree reachable only through `_sectionRecords` would be invisible to every fence
-- the sibling specs run over this window. The `section:` prefix cannot collide with
-- a frame method, which a bare id one day might.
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
    record.view = UI.StateView(record.host, {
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
    if record.container then call(record.container, "Hide") end
    call(view, "Show")
    return true
end

local function hideState(record)
    if record.view then call(record.view, "Hide") end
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

local function buildSection(win, record)
    local entry = sectionEntries[record.id]
    if entry == nil then return false end
    if record.built == entry then return true end
    if record.container then call(record.container, "Hide") end
    -- PINNED ONCE THE BUILD IS DONE, the order UI.List keeps for its own frame: a
    -- size script the section installs while it builds is in place before the
    -- container has a size, so the first layout reaches it. Pinned first, the
    -- container had its size before anything could hear it, and a section that lays
    -- itself out from its container's script kept an unmeasured canvas until the
    -- window moved. Nothing is lost by the wait: a frame sized by anchors has no size
    -- to read until that first layout, whenever the anchors land.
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
-- Built on the first answer and not before: a badge frame on all twelve rows for
-- the whole time no section has anything to say is twelve frames and a row of
-- dashes, both of them noise. An `unsupported` section badges NOTHING — the muted
-- register is a statement that the client cannot do the thing, and a badge is a
-- call for attention the player could not act on.

-- Whether the sidebar is showing its labels. Read off the window rather than off
-- the stored table: the two agree once the window is built, and the window is what
-- is on screen.
local function sidebarExpanded(win)
    return type(win) ~= "table" or win._sidebarExpanded ~= false
end

-- Where a row's badge sits in the sidebar's current state (spec 2026-09-22 section
-- 2.7): at the row's right edge beside the label, or — with the label gone and the
-- row 36 units wide — on the icon's top-right corner as a dot, still inside its own
-- row. The count beside it needs the room the label had, so it shows only while the
-- sidebar is expanded.
local function placeBadge(row)
    local badge = row.badge
    if badge == nil then return end
    local expanded = sidebarExpanded(row._window)
    call(badge, "ClearAllPoints")
    if expanded then
        call(badge, "SetPoint", "RIGHT", row, "RIGHT", -4, 0)
    else
        call(badge, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", -2, -2)
    end
    if row.badgeCount ~= nil then
        if expanded and row._badgeCounted then
            call(row.badgeCount, "Show")
        else
            call(row.badgeCount, "Hide")
        end
    end
end

local function ensureBadge(row)
    if row.badge ~= nil then return row.badge end
    row.badge = UI.Badge(row, { width = 14 })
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
    if state == nil then
        row._badgeCounted = nil
        if row.badge then call(row.badge, "Hide") end
        if row.badgeCount then call(row.badgeCount, "Hide") end
        return nil
    end
    local badge = ensureBadge(row)
    if badge == nil then return nil end
    badge:SetState(state, nil, nil)
    call(badge, "Show")
    row._badgeCounted = count ~= nil or nil
    if count ~= nil then
        if row.badgeCount == nil then
            row.badgeCount = UI.Value(row, {
                font = "small", color = "text.mid", justify = "RIGHT", width = 28,
                point = { "RIGHT", badge, "LEFT", -2, 0 },
            })
        end
        if row.badgeCount then row.badgeCount:SetNumber(count) end
    end
    -- The count's visibility is the sidebar's to decide, not the answer's alone.
    placeBadge(row)
    return state, count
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
    if type(id) ~= "string" or not SECTION_SET[id] then return false end
    if type(entry) ~= "table" or type(entry.build) ~= "function" then return false end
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

-- What a section's nav badge says, READ-ONLY: `state, count` exactly as the sidebar
-- would draw them, or nil for a section with nothing to say (or none registered).
-- The Dashboard's to-do card reads every section through here, so the card and the
-- badges beside the section names can never disagree (the overhaul spec's
-- dashboard map). It builds no badge, touches no row and needs no open window; a
-- section the shell pins `unsupported` answers nothing, the rule refreshBadge keeps.
function UI.SectionBadgeState(id)
    if type(id) ~= "string" or not SECTION_SET[id] then return nil end
    local entry = sectionEntries[id]
    if entry == nil or type(entry.badge) ~= "function" then return nil end
    if window ~= nil and shownVariant(sectionRecord(window, id, false)) == "unsupported" then
        return nil
    end
    local ok, state, count = pcall(entry.badge)
    if not ok or type(state) ~= "string" then return nil end
    return state, tonumber(count)
end

-- A section's own count or state changed without a selection changing. No timer
-- polls for this: the section that knows says so.
function UI.RefreshSectionBadge(id)
    if window == nil then return nil end
    return refreshBadge(window, id)
end

-- ── The chrome ──────────────────────────────────────────────────────────────

local function buildTitleBar(win)
    local pad = themeSpace("md", 8)
    win.titleBar = UI.Frame(win, {
        height = UI.WINDOW_TITLE_BAR_HEIGHT, bg = "bg.panel",
        point = {
            { "TOPLEFT", win, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", win, "TOPRIGHT", 0, 0 },
        },
    })
    if not win.titleBar then return end
    win.title = UI.Label(win.titleBar, {
        font = "title", color = "text.hi",
        point = { "LEFT", win.titleBar, "LEFT", pad, 0 },
    })
    if win.title then win.title:SetResolver(TEXT.title) end
    -- AT THE HIT-TARGET FLOOR, not at the compact row: at 16 units the one press that
    -- always closes the window was a strip a player misses, and the 28-unit bar has
    -- the room for 20.
    win.close = UI.Button(win.titleBar, {
        kind = "ghost", caption = "CLOSE", width = 60,
        height = UI.WINDOW_HIT_TARGET,
        point = { "RIGHT", win.titleBar, "RIGHT", -pad, 0 },
        onClick = function() BBB:HideUIWindow() end,
    })
    UI.Divider(win.titleBar, { color = "line.hard",
        point = { { "BOTTOMLEFT", win.titleBar, "BOTTOMLEFT", 0, 0 },
                  { "BOTTOMRIGHT", win.titleBar, "BOTTOMRIGHT", 0, 0 } } })
end

local function buildStatusBar(win)
    local pad = themeSpace("md", 8)
    win.statusBar = UI.Frame(win, {
        height = UI.WINDOW_STATUS_BAR_HEIGHT, bg = "bg.panel",
        point = {
            { "BOTTOMLEFT", win, "BOTTOMLEFT", 0, 0 },
            { "BOTTOMRIGHT", win, "BOTTOMRIGHT", 0, 0 },
        },
    })
    if not win.statusBar then return end
    win.status = UI.Label(win.statusBar, {
        font = "small", color = "text.mid",
        point = { "LEFT", win.statusBar, "LEFT", pad, 0 },
    })
end

-- ── The sidebar's two widths (spec 2026-09-22 section 2.7, A8-8) ────────────
--
-- ONE FUNCTION PLACES BOTH STATES, and the build calls it too. The collapse used to
-- move the sidebar's width and nothing else: every nav row stayed 160 units wide, the
-- group headers and the badge counts stayed up, and all of it drew over the content
-- well the collapse had just widened — a click there could switch section. And the
-- build never read the stored state, so a /reload brought the labels back while
-- Settings still said collapsed. The rows, the headers and the badges now move with
-- the width, from the same call, in both directions.

-- The collapsed row's hover: its word, since the label that carried it is hidden.
-- Nothing while expanded — the label is on screen, and a tooltip would only repeat
-- it. Drawn and dismissed OURS-ONLY, as every hover in the toolkit is: the shared
-- GameTooltip may be carrying another addon's content when the pointer leaves.
local function navHoverEnter(row)
    if sidebarExpanded(row._window) then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    local resolver = row._navText
    if type(resolver) ~= "function" then return end
    local ok, word = pcall(resolver)
    if not ok or type(word) ~= "string" or word == "" then return end
    local r, g, b = 1, 1, 1
    local t = theme()
    if t and type(t.color) == "function" then
        local fine, cr, cg, cb = pcall(t.color, "text.hi")
        if fine and type(cr) == "number" then r, g, b = cr, cg, cb end
    end
    pcall(tip.SetOwner, tip, row, "ANCHOR_RIGHT")
    pcall(tip.AddLine, tip, word, r, g, b)
    pcall(tip.Show, tip)
    row._navTipShown = true
end

local function navHoverLeave(row)
    if not row._navTipShown then return end
    row._navTipShown = nil
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, owner = pcall(tip.GetOwner, tip)
        if ok and owner ~= nil and owner ~= row then return end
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
            placeBadge(row)
            -- A tooltip the collapsed row put up does not outlive the collapse.
            if expanded then navHoverLeave(row) end
        end
    end
    -- The headers' slots stay: an empty 24-unit gap between groups is the grouping,
    -- read without the words.
    if type(win.navGroups) == "table" then
        for _, header in pairs(win.navGroups) do
            call(header, expanded and "Show" or "Hide")
        end
    end
    -- The well takes back what the sidebar gave up (124 units), in the same call.
    if anchorContent then anchorContent(win) end
    return win._sidebarExpanded
end

local function buildSidebar(win)
    local pad = themeSpace("sm", 4)
    win.sidebar = UI.Frame(win, {
        width = UI.WINDOW_SIDEBAR_WIDTH, bg = "bg.panel",
        point = {
            { "TOPLEFT", win, "TOPLEFT", 0, -UI.WINDOW_TITLE_BAR_HEIGHT },
            { "BOTTOMLEFT", win, "BOTTOMLEFT", 0, UI.WINDOW_STATUS_BAR_HEIGHT },
        },
    })
    if not win.sidebar then return end
    win.navRows, win.navGroups = {}, {}
    local rowHeight = themeRow("nav", 24)
    local offset = pad
    for i = 1, #NAV do
        local entry = NAV[i]
        if entry.group then
            -- AT THE FOOT OF ITS SLOT, `xs` over the first row it names: a header is a
            -- caption for the rows below it, and anchored at the slot's top it sat
            -- flush under the row above and read as that row's caption.
            local header = UI.Label(win.sidebar, {
                font = "small", color = "text.low",
                point = { "BOTTOMLEFT", win.sidebar, "TOPLEFT", pad,
                    -(offset + rowHeight - themeSpace("xs", 2)) },
            })
            if header then
                header:SetResolver(entry.text)
                win.navGroups[entry.group] = header
            end
            offset = offset + rowHeight
        else
            local row = UI.Button(win.sidebar, {
                kind = "ghost", height = rowHeight,
                width = UI.WINDOW_NAV_ROW_WIDTH,
                point = { "TOPLEFT", win.sidebar, "TOPLEFT", pad, -offset },
                onClick = function() win:Select(entry.id, true) end,
            })
            if row then
                row._window, row._navText = win, entry.text
                -- Hooked rather than set where the client can hook, so a script the
                -- button's own template carries is kept rather than replaced.
                local hook = type(row.HookScript) == "function" and "HookScript"
                    or "SetScript"
                call(row, hook, "OnEnter", navHoverEnter)
                call(row, hook, "OnLeave", navHoverLeave)
                -- TWO cues on the active row, never colour alone: a 3 px accent bar
                -- on the leading edge AND a fill, because the state colours in this
                -- toolkit are held to exactly that rule. Both are textures on the
                -- row itself — see cueTexture for why a child frame is the wrong
                -- shape here, and what it cost in game.
                row.accent = cueTexture(row, "accent", {
                    { "TOPLEFT", row, "TOPLEFT", 0, 0 },
                    { "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0 },
                    { "TOPRIGHT", row, "TOPLEFT", 3, 0 },
                })
                row.fill = cueTexture(row, "bg.active", {
                    { "TOPLEFT", row, "TOPLEFT", 3, 0 },
                    { "BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0 },
                })
                row.text = UI.Label(row, {
                    font = "body", color = "text.hi",
                    point = { "LEFT", row, "LEFT", rowHeight, 0 },
                })
                if row.text then row.text:SetResolver(entry.text) end
                -- The icon is the CLIENT'S own atlas path behind a theme token, and
                -- a client whose path does not resolve loses the picture and keeps
                -- the row: the label is what carries the meaning, so nothing here
                -- depends on the texture landing.
                local path = themeIcon(entry.icon)
                if path and type(row.CreateTexture) == "function" then
                    local ok, texture = pcall(row.CreateTexture, row, nil, "ARTWORK")
                    if ok and type(texture) == "table" then
                        call(texture, "SetTexture", path)
                        call(texture, "SetPoint", "LEFT", row, "LEFT", 4, 0)
                        call(texture, "SetWidth", rowHeight - 8)
                        call(texture, "SetHeight", rowHeight - 8)
                        row.iconTexture = texture
                    end
                end
                -- NO BADGE IS BUILT HERE. A row's badge is a count or a state its
                -- SECTION owns, and a badge built now would render the muted glyph
                -- on all twelve rows for the whole time no section has anything to
                -- say — twelve frames and a row of dashes, both of them noise.
                win.navRows[entry.id] = row
            end
            offset = offset + rowHeight
        end
    end
    UI.Divider(win.sidebar, { orientation = "V", color = "line.hard",
        point = { { "TOPRIGHT", win.sidebar, "TOPRIGHT", 0, 0 },
                  { "BOTTOMRIGHT", win.sidebar, "BOTTOMRIGHT", 0, 0 } } })
    -- The stored state, applied at build: the half of A8-8 a /reload exposed.
    applySidebar(win, UI.WindowState().sidebar)
end

-- The content well: beside the sidebar where there is one, and against the window's
-- own left edge where the sidebar refused to build — anchoring to the sidebar's
-- right edge in that case would have nothing to anchor to, which is a worse answer
-- than a nav-less window.
--
-- BOTH ANCHORS NAME THE WINDOW, with the sidebar's current width in the left offset,
-- rather than one naming the sidebar and one the window. The rectangle is the same
-- either way, and the collapse re-anchors it (the well widens by exactly what the
-- sidebar gave up). What changes is that the well's size is decided by ONE frame's
-- edges, so it is a size every section below it can be told: a UI.Stack or a list
-- that follows its frame hears it through OnSizeChanged from the first layout,
-- where a well pinned between two different frames left every section in it
-- unmeasured until something else moved.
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

-- The resize grip, and the one client divergence this file cannot hide.
-- SetMinResize was RETIRED when SetResizeBounds arrived, so BOTH are real client
-- shapes and a client with neither is a real third: there the window ships fixed
-- size with the grip hidden rather than offering a handle that raises.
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
    grip.art = gripTexture(grip, "ARTWORK", GRIP_ART.up)
    grip.hover = gripTexture(grip, "HIGHLIGHT", GRIP_ART.highlight)
    local function pressed(down)
        if grip.art then call(grip.art, "SetTexture", down and GRIP_ART.down or GRIP_ART.up) end
    end
    call(grip, "SetScript", "OnMouseDown", function() pressed(true) end)
    call(grip, "SetScript", "OnMouseUp", function() pressed(false) end)
    call(grip, "RegisterForDrag", "LeftButton")
    call(grip, "SetScript", "OnDragStart", function()
        pcall(win.StartSizing, win, "BOTTOMRIGHT")
    end)
    call(grip, "SetScript", "OnDragStop", function()
        pressed(false)
        pcall(win.StopMovingOrSizing, win)
        win:PersistGeometry(true)
    end)
end

-- ── The Settings section (spec 2026-09-22 section 3.12, A8-7) ───────────────
--
-- Built LAZILY, on the first selection, for the reason every section is: WoW frames
-- cannot be destroyed, so twelve trees created up front is twelve trees a player
-- who only ever opens the Dashboard pays for.
--
-- NO PRICE CONTROL EVER APPEARS HERE, and that is a product boundary rather than an
-- omission. In-game price display is an ENTITLEMENT, and the two player-facing
-- display toggles over it are `/bbb tooltip` and `/bbb bags`; a third switch on this
-- surface would turn a gate into a preference.
--
-- EVERY POSITION IS MEASURED. The section used to be typed: a Window panel nine rows
-- tall with its rows running to eleven, so the dock choice and the Reset press drew
-- across the diagnostics panel's heading; and a choice row that stepped its options
-- 150 units apart whatever their captions measured, so a second box sat on the first
-- option's caption. Now the section is a scrolling UI.Stack of two panels, each as
-- tall as the rows it lays out, and a choice row places each option after the one
-- before it has ended — wrapping under its label when the well runs out.

-- The check box drawn inside a Settings press, at the hit-target floor.
local SETTINGS_CHECK_BOX = UI.WINDOW_HIT_TARGET

-- A titled panel: UI.Panel's own title takes a (key, fallback) pair, which is
-- invisible to the locale scanner, so the heading is a Label of ours fed a resolver.
-- Unanchored: the section's stack places the panel and the panel's layout places the
-- heading.
local function titledPanel(parent, resolver)
    local panel = UI.Panel(parent, {})
    if not panel then return nil end
    panel.heading = UI.Label(panel, { font = "head", color = "text.mid" })
    if panel.heading then panel.heading:SetResolver(resolver) end
    return panel
end

-- ONE PRESS PER CHOICE, AS WIDE AS ITS BOX AND ITS CAPTION TOGETHER. The catalog's
-- UI.CheckBox is a box whose caption hangs outside it, so the control a player aimed
-- at was the box alone — 18 units, under the hit-target floor — and the caption drew
-- past its own frame's edge. Here the box is the catalog's, drawn at the floor with
-- its mouse off, and the press is a row-high Button spanning the box and a caption of
-- ours: a click anywhere on the words ticks the box, and nothing sits outside the
-- frame that owns it.
local function checkControl(parent, resolver, checked, onToggle)
    local press = UI.Frame(parent, { kind = "Button", height = themeRow("nav", 24) })
    if not press then return nil end
    call(press, "RegisterForClicks", "LeftButtonUp")
    press.box = UI.CheckBox(press, {
        size = SETTINGS_CHECK_BOX, checked = checked,
        point = { "LEFT", press, "LEFT", 0, 0 },
    })
    local gap = themeSpace("sm", 4)
    if press.box then
        call(press.box, "EnableMouse", false)
        -- The box's own caption slot hangs outside the box; this press carries the
        -- caption, so the slot is put away rather than left empty past the box's edge.
        if press.box.text then call(press.box.text, "Hide") end
    end
    press.text = UI.Label(press, {
        font = "body", color = "text.hi",
        point = { "LEFT", press.box or press, press.box and "RIGHT" or "LEFT", gap, 0 },
    })
    if press.text then press.text:SetResolver(resolver) end
    press._checked = checked and true or false

    function press:GetChecked()
        if self.box then return self.box:GetChecked() end
        return self._checked
    end

    function press:SetChecked(on)
        self._checked = on and true or false
        if self.box then self.box:SetChecked(self._checked) end
        return self._checked
    end

    -- The width the press needs: the box, the gap and the caption as it measures now.
    function press:Measure()
        local caption = self.text and UI.TextWidth(self.text, 0) or 0
        return SETTINGS_CHECK_BOX + gap + caption + gap
    end

    call(press, "SetScript", "OnClick", function(self)
        local nextState = not self:GetChecked()
        self:SetChecked(nextState)
        if type(onToggle) == "function" then pcall(onToggle, nextState) end
    end)
    return press
end

-- ONE CHOICE OUT OF A CLOSED SET, rendered as a row of check presses rather than as a
-- dropdown. Three of this section's settings are closed sets of two to four members;
-- a dropdown hides the members behind a click, and the members here are exactly what
-- a player is choosing between. Ticking one unticks the others, which is what makes
-- it a choice rather than four independent switches.
--
-- Every press is also kept as a HANDLE on the panel, under a key no frame method can
-- collide with: the derived frame walk every fence runs follows handles, and a press
-- reachable only through this plain table would be invisible to it.
local function choiceRow(panel, name, labelResolver, options, current, onChoose)
    local row = { boxes = {} }
    row.label = UI.Label(panel, { font = "body", color = "text.mid" })
    if row.label then row.label:SetResolver(labelResolver) end
    for i = 1, #options do
        local option = options[i]
        local box = checkControl(panel, option.text, option.id == current, function()
            row:Choose(option.id)
            if type(onChoose) == "function" then onChoose(option.id) end
        end)
        if box then
            box._optionId = option.id
            row.boxes[#row.boxes + 1] = box
            panel["choice:" .. name .. ":" .. option.id] = box
        end
    end

    function row:Choose(id)
        for i = 1, #self.boxes do
            local box = self.boxes[i]
            box:SetChecked(box._optionId == id)
        end
        self._chosen = id
        return id
    end

    function row:Chosen() return self._chosen end

    row._chosen = current
    return row
end

-- A STEPPER RATHER THAN A SLIDER. The widget catalog ships no slider factory, and
-- the offered range is fifteen discrete steps of 0.05 — so two buttons and a readout
-- express exactly what the control can produce, where a slider would imply a
-- continuum the clamp does not offer. Each button's caption is a LABEL OF OURS
-- rather than the button's own (key, fallback) caption, for the reason titledPanel
-- states.
local function stepper(panel, resolver, onClick)
    local button = UI.Button(panel, {
        kind = "secondary", width = 24, height = UI.WINDOW_HIT_TARGET,
        onClick = onClick,
    })
    if not button then return nil end
    button.glyph = UI.Label(button, {
        font = "body", color = "text.hi", justify = "CENTER",
        point = { "CENTER", button, "CENTER", 0, 0 },
    })
    if button.glyph then button.glyph:SetResolver(resolver) end
    return button
end

-- WHETHER THE AUCTION-HOUSE CHOICE MEANS ANYTHING HERE. The dock embeds only into
-- our tab of the LEGACY AuctionFrame (AuctionTab.lua's reserved region), so where that
-- tab does not ship (Retail, WoW Forever) or the realm runs the modern house (MoP
-- Classic 5.5.4, where Blizzard never creates the legacy frame), both answers give the
-- same separate window and the row would be a switch wired to nothing. Asked at build
-- time through the one generation discriminator every UI consumer inherits.
local function dockChoiceOffered()
    if type(BBB.AuctionPanelDock) ~= "function" then return false end
    if type(BBB.AuctionGeneration) ~= "function" then return false end
    local ok, generation = pcall(BBB.AuctionGeneration, BBB)
    return ok and generation == "legacy"
end

-- A dock choice made while the auction house is open reaches the dock NOW rather than
-- at the next visit: the dock re-mounts through its own show edge, which reads the
-- stored choice. Away from the house there is nothing mounted to move, and the choice
-- waits in the profile.
local function remountOpenDock()
    if type(UI.DockById) ~= "function" then return false end
    local ok, dock = pcall(UI.DockById, "auction")
    if not ok or type(dock) ~= "table" or type(dock.Host) ~= "function"
        or type(dock.Open) ~= "function" then
        return false
    end
    local okHost, host = pcall(dock.Host, dock)
    if not okHost or call(host, "IsVisible") ~= true then return false end
    return (pcall(dock.Open, dock))
end

-- A sentence in a panel: a bounded, wrapping block (UI.TextBlock) whose width is the
-- panel's, so it folds inside the panel rather than running past it (A8-16).
local function sentence(panel, resolver, color)
    local block = UI.TextBlock(panel, { maxLines = 2, font = "small", color = color })
    if block and resolver then block:SetResolver(resolver) end
    return block
end

-- Pin a region at a point measured from its panel's top-left, `y` downward.
local function placeAt(region, point, panel, x, y)
    if region == nil then return end
    call(region, "ClearAllPoints")
    call(region, "SetPoint", point, panel, "TOPLEFT", x, -y)
end

-- The width both panels are laid out at: the section's own, less the scrollbar band
-- the stack reserves beside its canvas. Taken from the SECTION rather than from a
-- panel, because the stack asks a panel for its height before it has placed it.
local function settingsWidth(section)
    local width = type(section.Width) == "function" and section:Width() or nil
    width = tonumber(width) or 0
    width = width - (UI.SCROLLBAR_WIDTH or 12)
    if width < 0 then width = 0 end
    return width
end

-- Lay the Window panel's rows out for `width` and answer the height they take.
local function layoutWindowPanel(section, width)
    local panel = section.window
    local pad = themeSpace("md", 8)
    local gapX = themeSpace("lg", 12)
    local gapY = themeSpace("sm", 4)
    local rowH = themeRow("nav", 24)
    local right = width - pad

    -- The label column: every labelled row starts its controls at the same x, which
    -- is the longest label's measured end plus a gutter.
    local labelWidth = 0
    for _, region in ipairs({ section.scaleLabel, section.density and section.density.label,
        section.colour and section.colour.label, section.dock and section.dock.label }) do
        if region then
            local w = UI.TextWidth(region, 0)
            if w > labelWidth then labelWidth = w end
        end
    end
    local column = pad + labelWidth + gapX

    local function choices(row, y)
        if row == nil then return y end
        placeAt(row.label, "LEFT", panel, pad, y + rowH / 2)
        local x, line = column, y
        for i = 1, #row.boxes do
            local box = row.boxes[i]
            local w = box:Measure()
            call(box, "SetWidth", w)
            -- An option that would pass the panel's edge wraps to a fresh line in the
            -- same column, under the ones before it.
            if x > column and x + w > right then
                line = line + rowH
                x = column
            end
            placeAt(box, "TOPLEFT", panel, x, line)
            call(box, "SetHeight", rowH)
            x = x + w + gapX
        end
        return line + rowH
    end

    local function check(press, y)
        if press == nil then return y end
        call(press, "SetWidth", press:Measure())
        call(press, "SetHeight", rowH)
        placeAt(press, "TOPLEFT", panel, pad, y)
        return y + rowH
    end

    local y = pad
    placeAt(panel.heading, "LEFT", panel, pad, y + rowH / 2)
    y = y + rowH

    placeAt(section.scaleLabel, "LEFT", panel, pad, y + rowH / 2)
    local x = column
    placeAt(section.scaleDown, "LEFT", panel, x, y + rowH / 2)
    x = x + 24 + gapY
    placeAt(section.scaleValue, "LEFT", panel, x, y + rowH / 2)
    x = x + 40 + gapY
    placeAt(section.scaleUp, "LEFT", panel, x, y + rowH / 2)
    y = y + rowH

    y = choices(section.density, y)
    y = check(section.sidebar, y)
    y = choices(section.colour, y)

    local access = section.access
    if access then
        access:SetTextWidth(width - 2 * pad)
        call(access, "ClearAllPoints")
        call(access, "SetPoint", "TOPLEFT", panel, "TOPLEFT", pad, -y)
        call(access, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -pad, -y)
        local h = access:ContentHeight()
        if h > 0 then y = y + h + gapY end
    end

    y = check(section.minimap, y)
    y = choices(section.dock, y)

    if section.reset then
        placeAt(section.reset, "LEFT", panel, pad, y + rowH / 2)
        y = y + rowH
    end
    return y + pad
end

-- The Auctioning panel: its heading, one sentence and the press that opens the
-- posting rules where they are edited.
local function layoutAuctioningPanel(section, width)
    local panel = section.auctioning
    local pad = themeSpace("md", 8)
    local gapY = themeSpace("sm", 4)
    local rowH = themeRow("nav", 24)
    local y = pad
    placeAt(panel.heading, "LEFT", panel, pad, y + rowH / 2)
    y = y + rowH
    local note = panel.note
    if note then
        note:SetTextWidth(width - 2 * pad)
        call(note, "ClearAllPoints")
        call(note, "SetPoint", "TOPLEFT", panel, "TOPLEFT", pad, -y)
        call(note, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -pad, -y)
        local h = note:ContentHeight()
        if h > 0 then y = y + h + gapY end
    end
    local open = panel.rules
    if open then
        local caption = open.glyph and UI.TextWidth(open.glyph, 0) or 0
        local w = math.ceil(caption + 2 * pad)
        if w < 140 then w = 140 end
        call(open, "SetWidth", w)
        placeAt(open, "LEFT", panel, pad, y + rowH / 2)
        y = y + rowH
    end
    return y + pad
end

-- The help lines, in the order they read: how to reach the window and what it does,
-- true on every client.
local HELP_LINES = { "ah", "slash", "binding", "probe" }
-- Statements about THIS client, each shown only while true, under their own
-- "does without" heading that shows only while one of them does.
local WITHOUT_LINES = { "noEscape", "noMinimap", "themeNotes" }

-- The theme notes a player can actually see. The border note is not one: where the
-- client moved the frame backdrop onto BackdropTemplate the theme draws the same
-- one-pixel edge as four strips, identical on screen (UI/Theme.lua's `Theme.border`),
-- so reporting it told every modern client it was missing something it was not.
local UNSEEN_THEME_NOTES = { UI_THEME_FALLBACK_BORDER = true }

local function layoutHelpPanel(section, width)
    local panel = section.help
    local pad = themeSpace("md", 8)
    local gapY = themeSpace("sm", 4)
    local rowH = themeRow("nav", 24)
    local y = pad
    local function lines(names)
        for _, name in ipairs(names) do
            local block = panel[name]
            if block and call(block, "IsShown") == true then
                block:SetTextWidth(width - 2 * pad)
                call(block, "ClearAllPoints")
                call(block, "SetPoint", "TOPLEFT", panel, "TOPLEFT", pad, -y)
                call(block, "SetPoint", "TOPRIGHT", panel, "TOPRIGHT", -pad, -y)
                local h = block:ContentHeight()
                if h > 0 then y = y + h + gapY end
            end
        end
    end
    placeAt(panel.heading, "LEFT", panel, pad, y + rowH / 2)
    y = y + rowH
    lines(HELP_LINES)
    if panel.without and call(panel.without, "IsShown") == true then
        placeAt(panel.without, "LEFT", panel, pad, y + rowH / 2)
        y = y + rowH
        lines(WITHOUT_LINES)
    end
    return y + pad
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
    local noEscape = UI.EscapeUnavailable() and true or false
    local noMinimap = UI.LauncherUnavailable() and true or false
    toggle(help.noEscape, noEscape, TEXT.noEscape)
    toggle(help.noMinimap, noMinimap, UI.LauncherUnavailableText)
    local themeText
    if help.themeNotes then
        -- The theme's own record of which degraded arm this client took, less the
        -- arms a player cannot see. Already a resolved locale string, and routed
        -- through the untrusted setter anyway: it is the one string on this surface
        -- this file did not author.
        local t = theme()
        if t and type(t.diagnostics) == "function" then
            local ok, notes = pcall(t.diagnostics)
            if ok and type(notes) == "table" then
                for i = 1, #notes do
                    local note = notes[i]
                    if type(note) == "table" and not UNSEEN_THEME_NOTES[note.key]
                        and type(note.text) == "string" then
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

local function buildSettings(win, host)
    local state = UI.WindowState()
    local section = UI.Stack(host, {
        scroll = true, gap = "md",
        point = { { "TOPLEFT", host, "TOPLEFT", 0, 0 },
                  { "BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0 } },
    })
    if not section then return nil end
    -- The scroll frame shows its canvas through a window the size of the section;
    -- asked to clip, so a canvas taller than the well is cut at the well's edge on
    -- every client rather than on the ones that clip scroll children by default.
    if section.scrollFrame then call(section.scrollFrame, "SetClipsChildren", true) end
    local canvas = section:Host()

    -- ── The Window panel ─────────────────────────────────────────────────
    local panel = titledPanel(canvas, TEXT.settingsWindow)
    if not panel then return nil end
    section.window = panel

    section.scaleLabel = UI.Label(panel, { font = "body", color = "text.mid" })
    if section.scaleLabel then section.scaleLabel:SetResolver(TEXT.scale) end
    -- Each press names itself, so the window keeps it under the pointer that pressed
    -- it (win:NudgeScale).
    section.scaleDown = stepper(panel, TEXT.scaleDown,
        function() win:NudgeScale(-UI.WINDOW_SCALE_STEP, section.scaleDown) end)
    -- Rendered as a PERCENTAGE of the shipped size: 1.15 is a number a player has to
    -- interpret and 115 is one they can compare against the client's own UI scale
    -- slider.
    section.scaleValue = UI.Value(panel, {
        font = "num", color = "text.hi", justify = "CENTER", width = 40,
    })
    section.scaleUp = stepper(panel, TEXT.scaleUp,
        function() win:NudgeScale(UI.WINDOW_SCALE_STEP, section.scaleUp) end)

    section.density = choiceRow(panel, "density", TEXT.density, {
        { id = "regular", text = TEXT.densityRegular },
        { id = "compact", text = TEXT.densityCompact },
    }, state.density, function(id) win:SetDensity(id) end)

    section.sidebar = checkControl(panel, TEXT.sidebar, sidebarExpanded(win),
        function(on) win:SetSidebarExpanded(on) end)

    section.colour = choiceRow(panel, "colour", TEXT.colour, {
        { id = "off", text = TEXT.colourOff },
        { id = "deuter", text = TEXT.colourDeuter },
        { id = "protan", text = TEXT.colourProtan },
        { id = "tritan", text = TEXT.colourTritan },
    }, state.colorblind, function(id) win:SetColorVision(id) end)

    section.access = sentence(panel, TEXT.access, "text.low")

    section.minimap = checkControl(panel, TEXT.minimap, not state.minimapHide,
        function(on) win:SetMinimapShown(on) end)

    if dockChoiceOffered() then
        section.dock = choiceRow(panel, "dock", TEXT.dock, {
            { id = "auto", text = TEXT.dockAuto },
            { id = "companion", text = TEXT.dockCompanion },
        }, state.dockMount, function(id) win:SetDockMount(id) end)
    end

    section.reset = UI.Button(panel, {
        kind = "secondary", caption = "RESET_POSITION", width = 140,
        height = UI.WINDOW_HIT_TARGET,
        onClick = function() win:ResetPosition() end,
    })

    -- ── The Auctioning panel: the door to the posting rules. The rules are
    -- edited in ONE place, the Auctioning section's own panel, which reads and
    -- writes them through the lane; this press opens the section with them open,
    -- rather than a second copy of eight controls that could disagree with it.
    local auctioning = titledPanel(canvas, TEXT.auctioning)
    if auctioning then
        auctioning.note = sentence(auctioning, TEXT.auctioningNote, "text.mid")
        auctioning.rules = UI.Button(auctioning, {
            kind = "secondary", width = 140, height = UI.WINDOW_HIT_TARGET,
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
            end,
        })
        if auctioning.rules then
            auctioning.rules.glyph = UI.Label(auctioning.rules, {
                font = "body", color = "text.hi", justify = "CENTER",
                point = { "CENTER", auctioning.rules, "CENTER", 0, 0 },
            })
            if auctioning.rules.glyph then
                auctioning.rules.glyph:SetResolver(TEXT.auctioningRules)
            end
        end
    end
    section.auctioning = auctioning

    -- ── The help panel: how to reach this window, and what this client does
    -- without. Every line is a locale key, because a shell that wrote a literal here
    -- would be a shell nobody could translate. Titled as help, because that is what
    -- its four standing lines are; the does-without heading is its own, over the
    -- client's differences, and shows only while there is one.
    local help = titledPanel(canvas, TEXT.help)
    if help then
        help.ah = sentence(help, TEXT.auctionHouse, "text.mid")
        help.slash = sentence(help, TEXT.slash, "text.mid")
        help.binding = sentence(help, TEXT.keybinding, "text.mid")
        help.probe = sentence(help, TEXT.probe, "text.mid")
        help.without = UI.Label(help, { font = "body", color = "text.mid" })
        -- STATED, NOT SILENT. A client with no UISpecialFrames closes this window by
        -- its button alone, a client with no `Minimap` has no minimap button, and a
        -- difference the player cannot see is a difference they will report as a bug.
        help.noEscape = sentence(help, nil, "text.low")
        help.noMinimap = sentence(help, nil, "text.low")
        help.themeNotes = sentence(help, nil, "text.low")
    end
    section.help = help

    -- Each panel is MEASURED by the stack: its height is whatever its rows take at the
    -- width the section is laid out at.
    function panel:ContentHeight() return layoutWindowPanel(section, settingsWidth(section)) end
    section:Add(panel, { measure = true })
    if auctioning then
        function auctioning:ContentHeight()
            return layoutAuctioningPanel(section, settingsWidth(section))
        end
        section:Add(auctioning, { measure = true })
    end
    if help then
        function help:ContentHeight() return layoutHelpPanel(section, settingsWidth(section)) end
        section:Add(help, { measure = true })
    end

    -- A font that moved (the scale stepper's own legibility floor, a locale arriving)
    -- moves every caption's measured width, so the section re-lays itself.
    function section:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self:Reflow()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(section) end

    refreshHelp(section)
    section:Reflow()
    return section
end

-- THE SHELL'S OWN SECTION, REGISTERED THROUGH THE SHELL'S OWN SEAM. It is not
-- privileged and it is not special-cased in Select: one registry, one code path,
-- and the seam is exercised by the shipped build on every client rather than only
-- by whichever sibling spec lands first. A consumer that registers "settings" wins,
-- because last-wins is last-wins.
--
-- Registered at FILE SCOPE, through the internal door rather than the public one:
-- the public door answers nil under the kill switch, and a shell severed at load
-- and re-armed by a test would otherwise be left with no Settings section at all.
holdSection("settings", {
    build = function(container, win)
        win = win or window
        if win == nil then return nil end
        local panel = buildSettings(win, container)
        win._sections.settings = panel or false
        -- And as a handle on the container, so T-W9's price-token walk actually
        -- reads this section's cells: `_sections` is underscore-prefixed and the
        -- derived walk skips it by design.
        container.panel = panel
        win:RefreshSettings()
        return panel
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
-- by its effective scale; the anchor points stay the ones the window already had.
local function keepOnScreen(win, region, x0, y0)
    local x1, y1 = screenCenter(region)
    if x1 == nil then return false end
    local dx, dy = x0 - x1, y0 - y1
    if dx == 0 and dy == 0 then return false end
    if type(win.GetPoint) ~= "function" or (tonumber(call(win, "GetNumPoints")) or 0) < 1 then
        return false
    end
    local ok, point, _, relPoint, x, y = pcall(win.GetPoint, win, 1)
    if not ok or not ANCHOR_POINTS[point] then return false end
    local scale = effectiveScaleOf(win)
    call(win, "ClearAllPoints")
    call(win, "SetPoint", point, _G.UIParent, ANCHOR_POINTS[relPoint] and relPoint or point,
        (tonumber(x) or 0) + dx / scale, (tonumber(y) or 0) + dy / scale)
    return win:PersistGeometry(true)
end

-- ── Building the window ─────────────────────────────────────────────────────

local function buildWindow()
    if not UI.ShellEnabled() then return nil end
    if not widgets() then return nil end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local state = UI.WindowState()
    local win = UI.Frame(_G.UIParent, {
        name = UI.WINDOW_FRAME_NAME,
        width = state.width, height = state.height,
        bg = "bg.window", border = "line.hard", strata = "MEDIUM",
    })
    if not win then return nil end
    call(win, "Hide")
    call(win, "EnableMouse", true)
    call(win, "SetMovable", true)
    call(win, "SetClampedToScreen", true)
    -- TOPLEVEL (spec 2026-09-22 section 2.8): a click anywhere on the window brings it
    -- above the other frames of its strata, so a window opened beside the auction
    -- house or the dock does not stay drawn under the frame the player last touched.
    -- Every show also raises it (BBB:ShowUIWindow).
    call(win, "SetToplevel", true)
    call(win, "RegisterForDrag", "LeftButton")
    call(win, "SetScript", "OnDragStart", function(self)
        pcall(self.StartMoving, self)
    end)
    call(win, "SetScript", "OnDragStop", function(self)
        pcall(self.StopMovingOrSizing, self)
        self:PersistGeometry(true)
    end)

    win._sections = {}
    -- The twelve section shells, keyed by id. Separate from `_sections` above, which
    -- holds what a section's BUILD produced (the Settings panel, today): one is the
    -- shell's bookkeeping and the other is the section's own handle, and merging
    -- them would make `RefreshSettings` read a record rather than a panel.
    win._sectionRecords = {}

    -- ── The published surface ───────────────────────────────────────────
    --
    -- Every method takes `player` where a write can follow, and that argument is
    -- the whole of rule 2's "until the player changes something": restoring a
    -- stored section on open is not a change, and a shell that wrote on open would
    -- rewrite a newer build's table before the player touched anything.

    function win:Section() return self._section end
    function win:NavRow(id) return self.navRows and self.navRows[id] or nil end

    function win:ApplyGeometry()
        local st = UI.WindowState()
        call(self, "SetScale", st.scale)
        call(self, "ClearAllPoints")
        -- ANCHORED TO UIParent ONLY. A saved anchor naming a foreign frame — an
        -- addon the player has since uninstalled — would leave this window
        -- unreachable, so the relative frame is never persisted and never read.
        call(self, "SetPoint", st.point, _G.UIParent, st.relPoint, st.x, st.y)
        call(self, "SetSize", st.width, st.height)
        return st
    end

    function win:PersistGeometry(player)
        local fields = {}
        local width = BBB.StoredBound(call(self, "GetWidth"), nil)
        local height = BBB.StoredBound(call(self, "GetHeight"), nil)
        local st = UI.WindowState()
        local maxW, maxH = sizeCeiling(st.scale)
        if width then
            fields.width = clampSize(math.floor(width + 0.5),
                UI.WINDOW_MIN_WIDTH, maxW)
        end
        if height then
            fields.height = clampSize(math.floor(height + 0.5),
                UI.WINDOW_MIN_HEIGHT, maxH)
        end
        if type(self.GetPoint) == "function" and (call(self, "GetNumPoints") or 0) > 0 then
            local ok, point, _, relPoint, x, y = pcall(self.GetPoint, self, 1)
            if ok and ANCHOR_POINTS[point] then
                fields.point = point
                fields.relPoint = ANCHOR_POINTS[relPoint] and relPoint or point
                fields.x = clampOffset(x)
                fields.y = clampOffset(y)
            end
        end
        return UI.SaveWindowState(fields, player)
    end

    -- LAZILY, ONCE. A section's host is created on its first selection and kept for
    -- the session: WoW frames cannot be destroyed, so twelve trees built at open are
    -- twelve trees a player who only ever looks at the Dashboard pays for. Leaving a
    -- section stands its own timers down through `deactivate`; arriving runs
    -- `activate`. Neither edge fires for a re-selection of the section already open.
    function win:Select(id, player)
        local wanted = SECTION_SET[id] and id or DEFAULT_SECTION
        local previous = self._section
        if previous ~= nil and previous ~= wanted then
            local leaving = sectionRecord(self, previous, false)
            if leaving ~= nil then deactivateSection(leaving) end
        end
        self._section = wanted
        paintNav(self)
        if self.status and NAV_BY_ID[wanted] then
            self.status:SetResolver(NAV_BY_ID[wanted].text)
        end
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
        -- find out. Twelve guarded reads on a click, and no timer anywhere.
        self:RefreshBadges()
        if player == true then
            UI.SaveWindowState({ section = wanted }, true)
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

    -- ── The settings, each persisted and then BROADCAST (A8-17) ───────────
    --
    -- A setting that only persisted reached the frames built AFTER it: a list built
    -- before a density change kept the old row height until /reload while a section
    -- opened later used the new one, and a colour-vision change repainted the nav
    -- and nothing else. Each setter now tells every mounted widget through the
    -- theme's one broadcast (UI.BroadcastThemeChange), which re-dresses fonts on a
    -- scale change, re-pools lists on a density change and repaints badges, state
    -- views and action bars on a colour change.
    local function broadcast(kind)
        local fn = UI.BroadcastThemeChange
        if type(fn) ~= "function" then return 0 end
        local ok, reached = pcall(fn, kind)
        return ok and reached or 0
    end

    -- Always a PLAYER write: nothing restores a stored scale through here (that is
    -- ApplyGeometry's job), so every call to this method is a change the player
    -- made and the future-build latch must yield to it.
    function win:SetWindowScale(value)
        local scale = clampScale(value)
        call(self, "SetScale", scale)
        -- RE-CLAMPED IN THE SAME CALL. A scale that pushes the frame past the
        -- screen bound would otherwise strand it, and the drag handle goes with it.
        local maxW, maxH = sizeCeiling(scale)
        local width = clampSize(BBB.StoredBound(call(self, "GetWidth"),
            UI.WINDOW_DEFAULT_WIDTH), UI.WINDOW_MIN_WIDTH, maxW)
        local height = clampSize(BBB.StoredBound(call(self, "GetHeight"),
            UI.WINDOW_DEFAULT_HEIGHT), UI.WINDOW_MIN_HEIGHT, maxH)
        call(self, "SetSize", width, height)
        UI.SaveWindowState({ scale = scale, width = width, height = height }, true)
        -- The legibility floor is measured against this scale, so a step can rise or
        -- fall with it: every dressed region is re-dressed before anything re-measures.
        broadcast("scale")
        self:RefreshSettings()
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
        expanded = applySidebar(self, expanded)
        UI.SaveWindowState({ sidebar = expanded }, true)
        self:RefreshSettings()
        return expanded
    end

    function win:SetDensity(id)
        local density = enumField(id, DENSITIES, "regular")
        UI.SaveWindowState({ density = density }, true)
        broadcast("density")
        self:RefreshSettings()
        return density
    end

    function win:SetColorVision(id)
        local mode = enumField(id, COLOR_VISION, "off")
        UI.SaveWindowState({ colorblind = mode }, true)
        paintNav(self)
        broadcast("colour")
        self:RefreshSettings()
        return mode
    end

    function win:SetDockMount(id)
        local mount = enumField(id, DOCK_MOUNTS, "auto")
        UI.SaveWindowState({ dockMount = mount }, true)
        remountOpenDock()
        self:RefreshSettings()
        return mount
    end

    function win:SetMinimapShown(shown)
        local hide = not (shown and true or false)
        UI.SaveWindowState({ minimapHide = hide }, true)
        -- This row is the launcher's only visibility edge. Without the apply, the
        -- switch would persist a preference nothing acted on until the next /reload.
        UI.ApplyLauncherVisibility()
        self:RefreshSettings()
        return not hide
    end

    function win:ResetPosition()
        UI.SaveWindowState({
            point = "CENTER", relPoint = "CENTER", x = 0, y = 0,
            width = UI.WINDOW_DEFAULT_WIDTH, height = UI.WINDOW_DEFAULT_HEIGHT,
        }, true)
        return self:ApplyGeometry()
    end

    -- Every Settings control reads what is IN FORCE, whoever changed it: the sidebar
    -- switch follows a collapse made anywhere, and the choice rows follow the stored
    -- cells. Then the section re-lays itself, since a caption that moved changes the
    -- width everything after it is placed from.
    function win:RefreshSettings()
        local panel = self._sections and self._sections.settings
        if type(panel) ~= "table" then return false end
        local st = UI.WindowState()
        if panel.scaleValue then panel.scaleValue:SetNumber(st.scale * 100 + 0.5) end
        if panel.sidebar then panel.sidebar:SetChecked(sidebarExpanded(self)) end
        if panel.minimap then panel.minimap:SetChecked(not st.minimapHide) end
        if panel.density then panel.density:Choose(st.density) end
        if panel.colour then panel.colour:Choose(st.colorblind) end
        if panel.dock then panel.dock:Choose(st.dockMount) end
        refreshHelp(panel)
        if type(panel.Reflow) == "function" then panel:Reflow() end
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

    -- THE WINDOW'S OWN SHOW AND HIDE ARE SECTION EDGES TOO. Escape, the Close press,
    -- `/bbb` and the launcher close and reopen the window without a section change, so
    -- a section that refreshes in its `activate` (the Dashboard's figures, the Ledger's
    -- rows) reopened on the numbers of its last selection until the player clicked a
    -- nav row. Closing stands the open section down; reopening activates it again and
    -- re-reads every badge, because a count moves while nobody is looking. The
    -- `activated` latch makes both idempotent: the build's own selection is followed
    -- by a show that finds the section already active, and a redundant show fires
    -- nothing. Hooked where the client can hook, so no script of the frame's own is
    -- replaced.
    --
    -- ONLY THE WINDOW'S OWN HIDE IS A CLOSE. The client fires OnHide on every shown
    -- descendant of a frame that hides, so Alt+Z, a cinematic and the barber shop
    -- (UIParent hiding) reach this hook with the window still open — its own shown
    -- flag still set — and standing the section down there cost Crafting its
    -- selected task and armed queue, Logistics its row, the Ledger its drill-down.
    -- The window comes back on UIParent's show exactly as it was, and the OnShow
    -- below is already a no-op for a section that was never stood down.
    local hook = type(win.HookScript) == "function" and "HookScript" or "SetScript"
    call(win, hook, "OnHide", function(self)
        if self:IsShown() then return end
        local record = sectionRecord(self, self._section, false)
        if record ~= nil then deactivateSection(record) end
    end)
    call(win, hook, "OnShow", function(self)
        local record = sectionRecord(self, self._section, false)
        if record ~= nil then activateSection(record) end
        self:RefreshBadges()
    end)

    buildTitleBar(win)
    buildStatusBar(win)
    buildSidebar(win)
    buildContent(win)
    buildGrip(win)
    win:ApplyGeometry()
    -- BEFORE the first selection: a restored Settings section builds inside it and
    -- states whether Escape works, which is this registration's answer.
    registerEscape()
    win:Select(UI.WindowState().section)
    return win
end

-- ── Combat ──────────────────────────────────────────────────────────────────
--
-- WHAT WE DISARMED, and what it was holding. Two facts, one table: a button that
-- held a context is re-armed by RE-RUNNING its SetContext (never by guessing), and
-- one that held nothing has only its reason cleared.
--
-- Keyed by the button rather than re-walked on the way out, because the set that
-- leaves combat must be the set that entered it: a button BUILT during the fight
-- disarms itself (UI.ConfirmButton asks InCombatLockdown in its own SetContext), and
-- a button greyed for some other reason before the fight must not be handed back
-- enabled by us.
local combatHeld = nil

function BBB:OnUIWindowCombatStart()
    if not window then return false end
    combatHeld = {}
    for _, button in ipairs(window:ConfirmButtons()) do
        local ok, ctx = pcall(button.Context, button)
        combatHeld[button] = (ok and type(ctx) == "table") and ctx or true
        pcall(button.Disarm, button, "IN_COMBAT")
    end
    return true
end

function BBB:OnUIWindowCombatEnd()
    local held = combatHeld
    combatHeld = nil
    if not window or not held then return false end
    for button, ctx in pairs(held) do
        if type(ctx) == "table" then
            pcall(button.SetContext, button, ctx)
        else
            pcall(button.SetReason, button, nil)
        end
    end
    return true
end

-- The client changed the size of the world the window is anchored in. Geometry is
-- re-read rather than left where it was: the stored size and offsets are bounded
-- against UIParent on READ (see the clamps above), so a player who drops from a
-- 2560-wide display to a 1024-wide one finds the window on screen instead of off
-- the right-hand edge with its drag handle out of reach.
function BBB:OnUIWindowDisplayChanged()
    if not window then return false end
    window:ApplyGeometry()
    return true
end

-- ── The addon-facing surface ────────────────────────────────────────────────

-- The four edges the shell listens on, and the method each one runs. A table
-- because the wiring below is four identical lines otherwise, and a divergence
-- between four copies is exactly the kind nobody reads.
local SHELL_EVENTS = {
    { "PLAYER_REGEN_DISABLED", "OnUIWindowCombatStart" },
    { "PLAYER_REGEN_ENABLED", "OnUIWindowCombatEnd" },
    { "UI_SCALE_CHANGED", "OnUIWindowDisplayChanged" },
    { "DISPLAY_SIZE_CHANGED", "OnUIWindowDisplayChanged" },
}

-- Called once from Core:OnEnable. It wires the four edges and NOTHING else: the
-- frame tree is built on the first open, because a player who never opens the
-- window should not pay for one.
function BBB:InitUIWindow()
    if not UI.ShellEnabled() then return false end
    -- The minimap button is a way IN to the window, so it is built HERE rather than
    -- by the window itself: a player who has never typed /bbb still needs a door,
    -- and the window's own tree stays lazy. One frame, no timer, no event.
    UI.BuildLauncher()
    if type(self.AddEventListener) ~= "function" then return false end
    -- Through the fan-out, never a bare RegisterEvent (rule 5), and each in its own
    -- pcall: AddEventListener ends in a bare AceEvent registration, which RAISES on
    -- an event the client does not publish — and a client missing one of the four
    -- must not cost the other three.
    for i = 1, #SHELL_EVENTS do
        pcall(self.AddEventListener, self, SHELL_EVENTS[i][1], SHELL_EVENTS[i][2])
    end
    return true
end

function UI.WindowFrame() return window end

function BBB:ShowUIWindow()
    if not UI.ShellEnabled() then return false end
    if window == nil then window = buildWindow() end
    if window == nil then return false end
    window:ApplyGeometry()
    local shown = (call(window, "Show")) and true or false
    -- Above whatever the player was last using in the window's strata: opening it is
    -- asking to see it (spec 2026-09-22 section 2.8).
    if shown then call(window, "Raise") end
    return shown
end

function BBB:HideUIWindow()
    if window == nil then return false end
    return (call(window, "Hide")) and true or false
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
    return self:ShowUIWindow()
end

-- ── The minimap launcher ────────────────────────────────────────────────────
--
-- A NATIVE BUTTON RATHER THAN LibDBIcon-1.0. That library has no canonical
-- immutable GitHub source — only unofficial mirrors — and `addon/.pkgmeta` states
-- the rule in the file's own words: an external listed there is fetched into a
-- shipped addon and EXECUTED by WoW, so every one is pinned to an immutable commit.
-- A launcher is a circle, an angle and a drag; it does not justify an unpinnable
-- dependency. Nothing below adds a `.pkgmeta` external, a `REQUIRED_LIBS` row, a
-- `Libs\` TOC line, or a library double in the harness.
--
-- FIVE RULES DECIDE THE SHAPE, and each is pinned by a case in
-- addon/tests/test_ui_launcher.lua that goes red when it is broken.
--
-- 1. THE BUTTON IS UNNAMED. `CreateFrame` publishes a NAMED frame as a `_G` key,
--    and rule 1 at the head of this file is the strongest claim it makes. Passing
--    `nil` is what keeps "exactly one `^BootyBayBroker` global" true with the
--    launcher built, which is a state T-W1 never reaches on its own.
--
-- 2. NO `Minimap`, NO BUTTON — AND NO RAISE. `Minimap` is a FrameXML global every
--    shipping client has carried since 1.0, but "has always been there" is not a
--    feature detection: it is probed by name AND by the frame methods this block
--    reads through it. Absent, and nothing is built, nothing raises, and the
--    Settings section names the difference — `/bbb`, the key binding and (on
--    Retail) the addon compartment are still three other ways in.
--
-- 3. THE RING CENTRE IS DERIVED, NEVER ASKED FOR. The obvious implementation reads
--    `Minimap:GetCenter()`; this one does not. Spec 01 section 10 carries
--    `Minimap:GetWidth/GetHeight` off that frame and nothing else, and a drag begins
--    with the cursor ON the button, whose offset from the ring centre this file has
--    just computed itself — so `centre = cursor - offset` is exact, costs no extra
--    client method, and preserves the grab point rather than snapping the button
--    under the cursor on the first tick.
--
-- 4. ONE OnUpdate, ARMED BY A DRAG AND STOOD DOWN BY ITS END. It is the only
--    OnUpdate in the shell — rule 4 at the head of this file bans idle polling — it
--    is installed in `OnDragStart` and cleared in `OnDragStop`, and a client that
--    will not answer `GetCursorPosition` never arms it at all, because a drag that
--    cannot read the cursor is a drag that cannot move anything.
--
-- 5. THE ANGLE IS THE ONLY PERSISTED CELL, and it is written on the drag's END.
--    `db.profile.ui.minimapAngle` is bounded on read like every other field
--    (`UI.WindowState`), so a hand-edited or corrupt value costs the angle alone.

-- 31 x 31 is the footprint the client's own minimap buttons occupy, so ours does
-- not read as a foreign object on the ring.
UI.LAUNCHER_SIZE = 31

-- The ring: the minimap's own half-width plus a small margin puts the button just
-- outside the circle, where every client's own buttons sit. 80 describes the
-- default 140-wide minimap and is what carries a client that will not answer a
-- width at all.
UI.LAUNCHER_RING_MARGIN = 5
UI.LAUNCHER_FALLBACK_RADIUS = 80

-- Keep the client's tracking border around the shipped BB brand texture.
local LAUNCHER_BORDER = "Interface\\Minimap\\MiniMap-TrackingBorder"
local LAUNCHER_ICON = "Interface\\AddOns\\BootyBayBroker\\Media\\MinimapIcon.tga"

-- The two hover sentences. Resolvers holding their literal keys and their literal
-- fallbacks, for the reason the TEXT table above takes the same shape.
local LAUNCHER_TEXT = {
    open = function()
        return label("UI_LAUNCHER_HINT_OPEN", "Left-click to open the BootyBayBroker window.")
    end,
    more = function()
        return label("UI_LAUNCHER_HINT_MORE",
            "Right-click for its settings, and drag it around the minimap.")
    end,
}

local launcher = nil
local launcherUnavailable = false

-- BOTH HINTS IN ONE REGION, joined by a newline that a FontString renders as a line
-- break, through `UI.AttachTooltip`'s BODY resolver: what a click does is the body,
-- drawn white, never the reason slot, whose orange says why a control is greyed. A
-- resolver rather than the (key, fallback) pair, which is the shape the TEXT table's
-- note above explains the locale scanner cannot read: a key handed through that pair
-- would ship orphaned with its fallback unchecked against the shipped value.
local function launcherHints()
    return LAUNCHER_TEXT.open() .. "\n" .. LAUNCHER_TEXT.more()
end

-- What the Settings section says about a client with no minimap. Published rather
-- than held in TEXT because it is the launcher's own claim, and the diagnostics
-- block reads it at build time through this door.
function UI.LauncherUnavailableText()
    return label("UI_SETTINGS_NO_MINIMAP",
        "this version of WoW has no minimap frame, so there is no minimap button;"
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
    if not ok or type(value) ~= "number" or value <= 0 or value ~= value then return nil end
    return value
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
local function ringOffset(angle, radius)
    local rad = angle * math.pi / 180
    return radius * math.cos(rad), radius * math.sin(rad)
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
    local x, y = ringOffset(angle, radius)
    button._angle, button._radius = angle, radius
    call(button, "ClearAllPoints")
    return (call(button, "SetPoint", "CENTER", button._ring, "CENTER", x, y))
end

local function effectiveScale(parent)
    if type(parent) ~= "table" or type(parent.GetEffectiveScale) ~= "function" then
        return 1
    end
    local ok, value = pcall(parent.GetEffectiveScale, parent)
    if not ok or type(value) ~= "number" or value <= 0 or value ~= value then return 1 end
    return value
end

-- The cursor in UI UNITS. `GetCursorPosition` answers screen PIXELS and the ring
-- offset it is measured against is in UI units, so an undivided reading would
-- subtract one coordinate system from another: at any scale but 1.0 the derived
-- centre lands somewhere the minimap is not, and the angle is wrong by more the
-- further the minimap sits from the screen's origin.
local function cursorPoint(map)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x, y = pcall(fn)
    if not ok or type(x) ~= "number" or type(y) ~= "number" then return nil end
    local scale = effectiveScale(map)
    return x / scale, y / scale
end

local function dragTick(self)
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
    local cx, cy = cursorPoint(self._ring)
    if cx == nil then return false end
    -- `_angle` and `_radius` are whatever the last placement put there, and the
    -- build places the button before anything can drag it.
    local x, y = ringOffset(self._angle, self._radius)
    -- Rule 3, in one line: the centre, derived from the grab rather than asked for.
    self._ringX, self._ringY = cx - x, cy - y
    return (call(self, "SetScript", "OnUpdate", dragTick))
end

local function dragStop(self)
    call(self, "SetScript", "OnUpdate", nil)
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

local function buildLauncherButton(map)
    if type(_G.CreateFrame) ~= "function" then return nil end
    -- UNNAMED (rule 1), and pcall'd like every create in this toolkit: the real one
    -- RAISES on a frame type the client does not know.
    local ok, button = pcall(_G.CreateFrame, "Button", nil, map)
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
    -- Above the minimap's own overlay children, which sit at its level plus one.
    call(button, "SetFrameLevel", 8)
    -- Both buttons, because the right one opens Settings. A client whose Button
    -- surface has no RegisterForClicks keeps the left click, which is its default.
    call(button, "RegisterForClicks", "LeftButtonUp", "RightButtonUp")
    call(button, "RegisterForDrag", "LeftButton")

    -- The icon first, the ring over it. 17 x 17 centred in a 31 x 31 button leaves
    -- the border art its room; the border is drawn at 53 x 53 offset (11, -12),
    -- which is where the circle inside that 64 x 64 texture lands when its own
    -- top-left sits on the button's. Pixels are the one thing no Lua harness can
    -- check, so checklist step U4-8 is what confirms them in a client.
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

    call(button, "SetScript", "OnClick", launcherClick)
    call(button, "SetScript", "OnDragStart", dragStart)
    call(button, "SetScript", "OnDragStop", dragStop)
    -- The one widget-catalog call the launcher makes, and it is callability-checked
    -- like every other cross-file read here: a build whose UI files failed to load
    -- keeps the button and the two clicks, and loses only the hover.
    if type(UI.AttachTooltip) == "function" then
        UI.AttachTooltip(button, { captionFn = TEXT.title, bodyFn = launcherHints })
    end
    return button
end

-- Whether the player asked for it, re-read rather than remembered: the Settings row
-- writes the preference and calls this, and a launcher built while the preference
-- said hide must start hidden.
function UI.ApplyLauncherVisibility()
    if launcher == nil then return nil end
    local shown = UI.WindowState().minimapHide ~= true
    call(launcher, shown and "Show" or "Hide")
    return shown
end

-- Built ONCE per session and latched, because WoW frames cannot be destroyed and a
-- second button would be a second door onto the same window.
function UI.BuildLauncher()
    if not UI.ShellEnabled() then return nil end
    if launcher ~= nil then return launcher end
    local map = minimapFrame()
    if map == nil then
        -- STATED, NOT SILENT — the same rule the Escape registration follows: a
        -- difference the player cannot see is one they will report as a bug.
        launcherUnavailable = true
        return nil
    end
    local button = buildLauncherButton(map)
    if button == nil then
        launcherUnavailable = true
        return nil
    end
    launcher = button
    placeLauncher(button, UI.WindowState().minimapAngle)
    UI.ApplyLauncherVisibility()
    return button
end

function UI.LauncherFrame() return launcher end

-- TRUE ONLY WHERE THE CLIENT IS THE REASON. A severed shell builds no launcher
-- either, and the Settings line must not tell the player their client cannot do
-- something this build simply did not offer.
function UI.LauncherUnavailable() return launcherUnavailable end

-- ── The one function global ─────────────────────────────────────────────────
--
-- PUBLISHED AT FILE SCOPE ON EVERY LOAD, unconditionally — including under the kill
-- switch, where it answers false. Two things rest on that:
--
--   * Bindings.xml is loaded by the CLIENT from the addon's folder root whether or
--     not this file reached its own publication, and its body is guarded on this
--     name;
--   * run.lua's leak net matches `^BBB_` and exempts this name beside
--     COMPARTMENT_GLOBAL. That exemption is sound ONLY because the global is
--     republished by every load, which is the same condition the compartment
--     global's own comment states.
--
-- Named `BBB_ToggleWindow` rather than under the addon's `BootyBayBroker` prefix
-- for the same reason BBB_OnAddonCompartmentClick is: it is an entry point the
-- CLIENT calls, and it is short enough for a player to read in a macro.
function _G.BBB_ToggleWindow()
    if type(BBB.ToggleUIWindow) ~= "function" then return false end
    local ok, shown = pcall(BBB.ToggleUIWindow, BBB)
    if not ok then return false end
    return shown and true or false
end
