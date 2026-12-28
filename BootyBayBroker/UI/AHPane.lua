-- The dock as a pane inside the modern auction house, behind a tab made by the embedded LibAHTab.
-- An overlay of ours could not cover the house: its stars and dialogs draw above it, and a covered
-- pane keeps its keyboard focus and its locked Sell item. The library hides those panes through
-- `SetDisplayMode`, and every addon that embeds it shares one tab row. To avoid taint this file
-- writes into no table the client owns and calls nothing that changes the client's frames: it makes
-- frames of ours, reads, hooks, and uses the library's API.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local Pane = {}
UI.AHPane = Pane

-- Our id in the library's shared registry; no player sees it.
Pane.TAB_ID = "BootyBayBroker"

-- ── Geometry, from Blizzard_AuctionHouseFrame.xml and PortraitFrameTemplate ──────
--
-- On the 800 x 538 frame: x from its left or right edge, y down from its top (negative), and
-- `bottom` up from its bottom edge.

-- Where Blizzard's own panes stand, down to just above the money frame.
Pane.WELL = { left = 4, top = -69, right = -5, bottom = 27 }
-- The house's own ground starts here, under its title bar.
Pane.TOP = -21
-- Clear of the portrait and the ring round it.
Pane.HEADER_LEFT = 68
-- The arguments `AuctionHouseFrameTabMixin:OnShow` gives the house's own bottom tabs.
Pane.TAB_PADDING = 20
Pane.TAB_MIN_WIDTH = 70
-- A frame without width has no rectangle on the client, and a tab another addon anchored to it
-- would not draw.
Pane.HIDDEN_TAB_WIDTH = 1
-- The turning mark after our tab's word fits in the 20 units the resizer leaves there, so it never
-- widens the tab.
Pane.TAB_MARK, Pane.TAB_MARK_GAP = 10, 4

-- ── Guarded reads ───────────────────────────────────────────────────────────
--
-- The client can hand addon code a secret in place of a value it reads off the client's frames, and
-- any comparison, arithmetic or truth test of one raises. Here a secret counts as unreadable.

local function secret(...)
    local test = rawget(_G, "issecretvalue")
    if type(test) ~= "function" then return false end
    local found = false
    for i = 1, select("#", ...) do
        local ok, answer = pcall(test, (select(i, ...)))
        if not ok or answer then found = true end
    end
    return found
end

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok or secret(value) then return false end
    if value == nil then return true end
    return value
end

local function field(object, name)
    if type(object) ~= "table" then return nil end
    local ok, value = pcall(function() return object[name] end)
    if not ok or secret(value) then return nil end
    return value
end

local function frameOrNil(value)
    if secret(value) or type(value) ~= "table" then return nil end
    if type(field(value, "GetObjectType")) ~= "function" then return nil end
    return value
end

local function number(value)
    if secret(value) or type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- ── The library ─────────────────────────────────────────────────────────────

local LIBRARY_API = { "CreateTab", "SetSelected", "GetButton", "DoesIDExist" }

function Pane.Library()
    local stub = _G.LibStub
    if stub == nil then return nil end
    local ok, lib = pcall(stub, "LibAHTab-1-0", true)
    if not ok or type(lib) ~= "table" then return nil end
    for _, name in ipairs(LIBRARY_API) do
        if type(field(lib, name)) ~= "function" then return nil end
    end
    return lib
end

-- Every tab the library holds, other addons' included. Read only.
function Pane.ForeignTabs()
    local out = {}
    local lib = Pane.Library()
    local tabs = field(field(lib, "internalState"), "Tabs")
    if type(tabs) ~= "table" then return out end
    for i = 1, #tabs do
        local tab = frameOrNil(tabs[i])
        if tab ~= nil then out[#out + 1] = tab end
    end
    return out
end

-- The template's first show sized the tab over an empty caption, which would cut the word, so it is
-- measured again. This Blizzard function is safe here: the frame is ours, and it touches only that
-- frame's widgets.
function Pane.SizeTab(button)
    local fn = _G.PanelTemplates_TabResize
    if type(fn) ~= "function" or frameOrNil(button) == nil then return nil end
    if frameOrNil(field(button, "Text")) == nil or frameOrNil(field(button, "Left")) == nil
        or frameOrNil(field(button, "Right")) == nil then
        return nil
    end
    if not pcall(fn, button, Pane.TAB_PADDING, nil, Pane.TAB_MIN_WIDTH) then return nil end
    return number(call(button, "GetWidth"))
end

-- ── Can the pane mount here ─────────────────────────────────────────────────

-- Nil where the pane can mount, else the first piece missing.
function Pane.Refusal(host)
    if frameOrNil(host) == nil then return "no host" end
    if type(field(host, "HookScript")) ~= "function" then return "no HookScript" end
    -- The library hooks `SetDisplayMode` and anchors its row after the last of `Tabs`.
    if type(field(host, "SetDisplayMode")) ~= "function" then return "no SetDisplayMode" end
    local tabs = field(host, "Tabs")
    if type(tabs) ~= "table" or frameOrNil(tabs[#tabs]) == nil then return "no tab row" end
    if Pane.Library() == nil then return "no LibAHTab" end
    return nil
end

-- ── The pane frame and our tab ──────────────────────────────────────────────

-- `header` is the house's title while our tab is selected.
local function caption() return label("UI_DOCK_IN_AH", "BootyBayBroker") end
local function header() return label("AH_TAB_TITLE", "BootyBayBroker") end

-- Once a session. `on.shown` and `on.hidden` follow the pane frame, `on.hostShown` the house's own
-- `OnShow`, and `on.itemTaken` its `SetPostItem` (a right-click in the bags), which some clients
-- lack. Returns the pane, or nil and why.
function Pane.Mount(dock, host, on)
    local pane = dock.pane
    if pane ~= nil then
        if pane.host == host then return pane end
        return nil, "another host"
    end
    local lib = Pane.Library()
    if lib == nil then return nil, "no LibAHTab" end
    local taken = lib:DoesIDExist(Pane.TAB_ID)
    if secret(taken) or taken then return nil, "tab id taken" end
    if type(UI.Frame) ~= "function" then return nil, "no kit" end
    local w = Pane.WELL
    local frame = UI.Frame(host, { point = {
        { "TOPLEFT", host, "TOPLEFT", w.left, Pane.TOP },
        { "BOTTOMRIGHT", host, "BOTTOMRIGHT", w.right, w.bottom },
    } })
    if frame == nil then return nil, "no frame" end
    call(frame, "Hide")
    -- The library cannot take a tab out, so the hook comes first and no tab joins the row unless
    -- the rest of the mount stands. A hook with no tab does nothing.
    if not pcall(host.HookScript, host, "OnShow", function() pcall(on.hostShown) end) then
        return nil, "show hook refused"
    end
    local after = rawget(_G, "hooksecurefunc")
    if type(after) == "function" and type(field(host, "SetPostItem")) == "function" then
        pcall(after, host, "SetPostItem", function() pcall(on.itemTaken) end)
    end
    local created = pcall(lib.CreateTab, lib, Pane.TAB_ID, frame, caption(), header())
    local okTab, tab = pcall(lib.GetButton, lib, Pane.TAB_ID)
    tab = okTab and frameOrNil(tab) or nil
    if not created then
        -- A raise partway can still have built the tab, so it is hidden.
        if tab ~= nil then Pane.HideTab({ tab = tab }) end
        return nil, "CreateTab refused"
    end
    call(frame, "SetScript", "OnShow", function()
        pcall(on.shown)
        pcall(Pane.SkinTab, pane, true)
    end)
    call(frame, "SetScript", "OnHide", function()
        pcall(on.hidden)
        pcall(Pane.SkinTab, pane, false)
    end)
    pane = { host = host, frame = frame, tab = tab }
    dock.pane = pane
    -- Text renders at the house's scale, which a window-moving addon may have changed.
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.SetScaleHolder) == "function" then
        pcall(theme.SetScaleHolder, frame, true)
    end
    return pane
end

-- ── Our tab under a host skin ───────────────────────────────────────────────
--
-- Where the player's skinning suite has flattened the house and its look is our theme
-- (UI/HostSkin.lua), our tab goes to the suite's own tab primitive to match the house's tabs. That
-- primitive empties the tab's art until a reload, so all three conditions are read at each call.

local function skinFacade()
    local skin = UI.HostSkin
    if type(skin) ~= "table" or type(skin.facade) ~= "function" then return nil end
    local ok, facade = pcall(skin.facade)
    if not ok or type(facade) ~= "table" then return nil end
    local enabled = field(facade, "IsEnabled")
    if type(enabled) ~= "function" or type(field(facade, "Tab")) ~= "function" then return nil end
    local okOn, on = pcall(enabled)
    if not okOn or secret(on) or not on then return nil end
    return facade
end

local function houseSkinned(host)
    local nine = frameOrNil(field(host, "NineSlice"))
    return nine ~= nil and number(call(nine, "GetAlpha")) == 0
end

local function hostThemed()
    local theme = UI.Theme
    if type(theme) ~= "table" or type(theme.HostTheme) ~= "function" then return false end
    local ok, spec = pcall(theme.HostTheme)
    return ok and spec ~= nil
end

-- The suite's primitive reads `isSelected` off the button.
function Pane.SkinTab(pane, selected)
    local tab = type(pane) == "table" and frameOrNil(pane.tab) or nil
    local facade = tab ~= nil and skinFacade() or nil
    if facade == nil or not hostThemed() or not houseSkinned(pane.host) then return false end
    tab.isSelected = selected and true or false
    return (pcall(field(facade, "Tab"), tab))
end

-- ── Our tab in or out of the row ────────────────────────────────────────────
--
-- The library keeps a tab for the session, so ours is hidden while the pane is not the dock's
-- mount: never two tabs of one name. Another addon's tab anchors to our right edge, so a hidden tab
-- narrows to `HIDDEN_TAB_WIDTH` with that edge moved to where the row closes up. Only widget calls
-- on our own button.

-- Its shown flag, or what this file last did where the client gives no plain answer, so our tab
-- never stands beside the separate window's toggle.
local function tabInRow(pane)
    local fn = field(pane.tab, "IsShown")
    if type(fn) == "function" then
        local ok, shown = pcall(fn, pane.tab)
        if ok and not secret(shown) and type(shown) == "boolean" then return shown end
    end
    return not pane.tabOut
end

local function tabPoint(tab)
    if number(call(tab, "GetNumPoints")) ~= 1 then return nil end
    local ok, point, relativeTo, relativePoint, x, y = pcall(tab.GetPoint, tab, 1)
    if not ok or secret(point, relativeTo, relativePoint, x, y) then return nil end
    if point ~= "TOPLEFT" or relativeTo == nil or number(x) == nil then return nil end
    return { point, relativeTo, relativePoint, x, number(y) or 0 }
end

-- The library starts its row at Bids even while that controller tab is hidden. Only the
-- first button can skip it. Leave the shared parent and every other addon's anchors alone.
local function skipHiddenBids(pane)
    local host, tab = pane.host, pane.tab
    local bids = frameOrNil(field(host, "BidsTab"))
    if bids == nil or BBB:GetGameVersion() ~= "retail" then return end
    local ok, shown = pcall(field(bids, "IsShown"), bids)
    local tabs, auctions = field(host, "Tabs"), frameOrNil(field(host, "AuctionsTab"))
    local skip = ok and BBB.PlainValue(shown) == false and type(tabs) == "table"
        and field(tabs, #tabs) == bids and field(tabs, #tabs - 1) == auctions
        and call(auctions, "IsShown") == true
    if skip and not pane.libraryPoint then
        local at = tabPoint(tab)
        local root = frameOrNil(call(tab, "GetParent"))
        if not at or at[2] ~= root or at[3] ~= "TOPLEFT" then return end
        local start = tabPoint(root)
        if not start or start[2] ~= bids or start[3] ~= "TOPRIGHT" then return end
        pane.libraryPoint = at
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", "TOPLEFT", auctions, "TOPRIGHT", at[4], at[5])
    elseif not skip and pane.libraryPoint then
        local at = pane.libraryPoint
        pane.libraryPoint = nil
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", at[1], at[2], at[3], at[4], at[5])
    end
end

function Pane.HideTab(pane)
    local tab = pane.tab
    if tab == nil or not tabInRow(pane) then return false end
    pane.tabOut = true
    call(tab, "Hide")
    local width = number(call(tab, "GetWidth"))
    local at = pane.libraryPoint or tabPoint(tab)
    pane.libraryPoint = nil
    if at then
        pane.tabPoint = at
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", at[1], at[2], at[3], -Pane.HIDDEN_TAB_WIDTH, at[5])
    end
    pane.tabWidth = width
    call(tab, "SetWidth", Pane.HIDDEN_TAB_WIDTH)
    return true
end

function Pane.ShowTab(pane)
    local tab = pane.tab
    if tab == nil then return false end
    if tabInRow(pane) then
        skipHiddenBids(pane)
        return false
    end
    pane.tabOut = nil
    local at = pane.tabPoint
    if at ~= nil then
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", at[1], at[2], at[3], at[4], at[5])
        pane.tabPoint = nil
    end
    if pane.tabWidth ~= nil then call(tab, "SetWidth", pane.tabWidth) end
    pane.tabWidth = nil
    skipHiddenBids(pane)
    call(tab, "Show")
    return true
end

-- Per tab, the frame its mark turns in, or false where the client cannot animate it: a mark that
-- stands still would say nothing.
local marks = {}

-- `tab` is ours in the house's row, or the separate window's toggle in its place. No field is
-- written on it.
function Pane.TurnTab(tab, on)
    if frameOrNil(tab) == nil then return false end
    if marks[tab] == nil and on then
        local material, size = UI.Material, Pane.TAB_MARK
        local word = field(tab, "Text") or field(tab, "caption")
        local holder = word ~= nil and UI.Frame(tab, { width = size, height = size,
            point = { "LEFT", word, "RIGHT", Pane.TAB_MARK_GAP, 0 } }) or nil
        local ok, spinner = false, nil
        if holder ~= nil and type(material) == "table" and type(material.spinner) == "function" then
            ok, spinner = pcall(material.spinner, holder, { size = size, token = "accent" })
        end
        marks[tab] = ok and type(spinner) == "table" and spinner.group ~= nil and holder or false
        if holder ~= nil and not marks[tab] then call(holder, "Hide") end
    end
    if not marks[tab] then return false end
    call(marks[tab], on and "Show" or "Hide")
    return true
end

-- Selecting our tab would close the house's buy dialog, its overlay or the multisell progress
-- frame, on our stack and mid-purchase or mid-post.
function Pane.Busy(host)
    local frames = { field(host, "BuyDialog"), field(host, "DialogOverlay"),
        field(_G, "AuctionHouseMultisellProgressFrame") }
    for i = 1, 3 do
        local shown = frameOrNil(frames[i]) ~= nil and field(frames[i], "IsShown") or nil
        if type(shown) == "function" then
            local ok, up = pcall(shown, frames[i])
            -- A secret flag may stand for a dialog that is up, so it counts as up.
            if ok and (secret(up) or up == true or up == nil) then return true end
        end
    end
    return false
end

-- Whether the house shows no page at all, its own or another addon's, as after a select that raised
-- halfway.
function Pane.Bare(dock)
    local pane = dock.pane
    if pane == nil then return false end
    local mode = field(pane.host, "displayMode")
    if mode ~= nil and (type(mode) ~= "table" or field(mode, 1) ~= nil) then return false end
    for _, tab in ipairs(Pane.ForeignTabs()) do
        local frame = frameOrNil(field(tab, "frameRef"))
        if frame ~= nil and frame ~= pane.frame and call(frame, "IsShown") == true then
            return false
        end
    end
    return true
end

-- Built at the first open. Returns the frame the dock builds on.
function Pane.Inside(dock)
    local pane = dock.pane
    if pane == nil then return nil end
    if pane.holder ~= nil then return pane.holder end
    local host, frame, w = pane.host, pane.frame, Pane.WELL
    pane.header = UI.Frame(frame, { point = {
        { "TOPLEFT", host, "TOPLEFT", Pane.HEADER_LEFT, Pane.TOP },
        { "BOTTOMRIGHT", host, "TOPRIGHT", w.right, w.top },
    } })
    local points = {
        { "TOPLEFT", host, "TOPLEFT", w.left, w.top },
        { "BOTTOMRIGHT", host, "BOTTOMRIGHT", w.right, w.bottom },
    }
    if type(UI.DockGround) == "function" then
        pane.well = UI.DockGround(frame, { point = points })
    end
    if pane.well == nil then pane.well = UI.Frame(frame, { bg = "bg.panel", point = points }) end
    if pane.header == nil or pane.well == nil then return nil end
    -- Everything drawn in the well takes the colours of its ground's hue.
    local theme, ground = UI.Theme, pane.well.surface
    if ground ~= nil and type(theme) == "table" and type(theme.SetHueScope) == "function" then
        pcall(theme.SetHueScope, pane.well, ground.name)
    end
    -- Plain fields, because the price tests find drawn text by walking a frame's named fields.
    frame.header, frame.well = pane.header, pane.well
    pane.holder = pane.well
    return pane.holder
end

-- Through the library, which hides every other pane, paints the row and the title, and shows ours.
-- Ask `Busy` first.
function Pane.Select(dock)
    local lib = Pane.Library()
    if lib == nil or dock.pane == nil then return false end
    return (pcall(lib.SetSelected, lib, Pane.TAB_ID))
end

function Pane.IsUp(dock)
    local pane = dock.pane
    return pane ~= nil and call(pane.frame, "IsVisible") == true
end

-- Hides the pane frame with `settling` set, so the dock does not take this `OnHide` for the pane
-- being closed.
function Pane.Settle(dock)
    local pane = dock.pane
    if pane == nil then return false end
    pane.settling = true
    call(pane.frame, "Hide")
    pane.settling = nil
    return true
end

function Pane.Settling(dock)
    return dock.pane ~= nil and dock.pane.settling == true
end

-- Moves a tree of our own frames to `level` and keeps the offsets inside it, for content that
-- changes between the pane and the separate window.
function Pane.Relevel(frame, level)
    local plan = {}
    local function read(node, depth)
        if depth > 64 then return end
        local own = number(call(node, "GetFrameLevel")) or 0
        local kids = {}
        if type(field(node, "GetChildren")) == "function" then
            local ok, packed = pcall(function() return { node:GetChildren() } end)
            if ok then kids = packed end
        end
        for _, kid in ipairs(kids) do
            local at = number(call(kid, "GetFrameLevel")) or own + 1
            plan[#plan + 1] = { frame = kid, parent = node, offset = math.max(1, at - own) }
            read(kid, depth + 1)
        end
    end
    read(frame, 0)
    call(frame, "SetFrameLevel", level)
    local placed = { [frame] = level }
    for _, step in ipairs(plan) do
        local base = placed[step.parent] or level
        placed[step.frame] = base + step.offset
        call(step.frame, "SetFrameLevel", placed[step.frame])
    end
    return level
end
