-- UI/AHPane.lua — the auction dock as a pane INSIDE Blizzard's modern AuctionHouseFrame
-- (Retail and WoW Forever; the Mainline manifest alone loads it), behind a tab of the
-- house's own bottom row made by the embedded LibAHTab-1-0. UI/AHDock.lua decides when
-- the pane mounts and opens; this file is what touches the house.
--
-- WHY THE LIBRARY. An overlay of ours in the house's strata cannot cover Blizzard's
-- panes: the favourite stars draw in HIGH strata, and the token help button, the post
-- dialog overlay, the buy dialog and the multisell overlay sit at levels 510 to 2000;
-- a covered pane also keeps its keyboard focus and its locked Sell item. LibAHTab hides
-- Blizzard's panes through Blizzard's own SetDisplayMode, and every addon embedding it
-- shares one tab row and one selection through LibStub.
--
-- THE TAINT CONTRACT. This file writes into no table the client owns and calls no
-- Blizzard function: it creates frames of ours (parenting one to the house or to our tab
-- in its row is not a write), reads, hooks the house's OnShow, listens after its
-- SetPostItem through hooksecurefunc, goes through the library's API (`CreateTab`,
-- `SetSelected`, `GetButton`, `DoesIDExist`), and shows, hides, sizes and places the tab
-- the library built for us (showing it runs the tab template's own OnShow, the resizer
-- the library's CreateTab already ran on it). The library, on our stack,
-- calls `AuctionHouseFrame:SetDisplayMode({})`, writes `AuctionHouseFrame.displayMode =
-- nil`, paints tabs with `PanelTemplates_DeselectTab` / `PanelTemplates_SelectTab`, sets
-- the title with `AuctionHouseFrame:SetTitle`, sizes its own tab with
-- `PanelTemplates_TabResize`, hooks `SetDisplayMode` securely, and parents its root frame
-- to the house and its tabs to that root.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local label = BBB.LocaleLabel

local Pane = {}
UI.AHPane = Pane

-- Our id in the library's shared registry: no player reads it.
Pane.TAB_ID = "BootyBayBroker"

-- ── Geometry, from Blizzard_AuctionHouseFrame.xml and PortraitFrameTemplate ──────
--
-- Host coordinates on the 800 x 538 frame: x from its left edge, y from its top
-- (negative) or, for a `bottom`, up from its bottom edge.

-- The well, where Blizzard's own panes stand: ItemSellFrame's left (4) and top (-69),
-- ItemSellList's right (-5), and 27 up, two above the money frame's border (6 + 19).
Pane.WELL = { left = 4, top = -69, right = -5, bottom = 27 }
-- The textured base's ground starts under the 20-tall title bar at y = -21.
Pane.TOP = -21
-- The header row starts clear of the portrait (x -5 to 57) and the ring drawn round it.
Pane.HEADER_LEFT = 68
-- `AuctionHouseFrameTabMixin:OnShow`'s own arguments for the house's bottom tabs.
Pane.TAB_PADDING = 20
Pane.TAB_MIN_WIDTH = 70
-- The width our hidden tab keeps: a frame of no width has no rectangle on a client, and
-- a tab another addon anchored to it would not be drawn.
Pane.HIDDEN_TAB_WIDTH = 1
-- The turning mark after our tab's word, in units: inside the 20 the resizer leaves beside the
-- word, so the tab is as wide with it as without.
Pane.TAB_MARK, Pane.TAB_MARK_GAP = 10, 4

-- ── Guarded reads ───────────────────────────────────────────────────────────
--
-- The client can hand addon code a SECRET in place of a value it reads off its own
-- frames: `type` answers its real type, and any comparison, arithmetic or truth test of
-- one raises. `issecretvalue` names one and is asked before anything else reads the
-- value, so a secret reading is an unreadable one: `call` refuses it as a raise, `field`
-- and `number` answer nil.

-- Whether any of the values is a secret; each is asked.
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

-- LibAHTab-1-0 through LibStub's silent form, or nil.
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

-- Every tab the library holds, ours and other addons', in its own order. Read only.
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

-- Size one of OUR tabs by the house's own rule (the companion's toggle). The template's
-- first show ran the resizer over an empty caption and left the caption region two caps
-- less 20 wide; the rule measures the word again, so it is never cut. A Blizzard function
-- on a frame of ours, touching only its widgets. Answers the width, or nil.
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

-- nil where the house and the library are there, else the first piece missing, in
-- words for the record.
function Pane.Refusal(host)
    if frameOrNil(host) == nil then return "no host" end
    if type(field(host, "HookScript")) ~= "function" then return "no HookScript" end
    -- What the library hooks, and the tab it anchors its row after.
    if type(field(host, "SetDisplayMode")) ~= "function" then return "no SetDisplayMode" end
    local tabs = field(host, "Tabs")
    if type(tabs) ~= "table" or frameOrNil(tabs[#tabs]) == nil then return "no tab row" end
    if Pane.Library() == nil then return "no LibAHTab" end
    return nil
end

-- ── The pane frame and our tab ──────────────────────────────────────────────

-- The words on our tab (the companion toggle's) and the house's title while it is
-- selected (the product, as the companion's chrome says it).
local function caption() return label("UI_DOCK_IN_AH", "BootyBayBroker") end
local function header() return label("AH_TAB_TITLE", "BootyBayBroker") end

-- The pane frame, our tab and the house's two hooks, once per session. `on.shown` and
-- `on.hidden` are the frame's OnShow and OnHide (the library shows it as our tab is
-- selected and hides it from its own SetDisplayMode hook); `on.hostShown` runs after
-- the house's own OnShow, and `on.itemTaken` after its SetPostItem (a right-click in the
-- bags), which a client without one never calls. Answers the pane, or nil and why.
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
    -- The hook before the tab: the library cannot take a tab out, so nothing joins the
    -- house's row unless the rest of the mount stands. A hook with no tab does nothing.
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
        -- A raise partway can still have built the tab: it stays out of sight.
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
    -- The pane's text renders at the house's scale, a window mover's included.
    local theme = UI.Theme
    if type(theme) == "table" and type(theme.SetScaleHolder) == "function" then
        pcall(theme.SetScaleHolder, frame, true)
    end
    return pane
end

-- ── Our tab under a host skin ───────────────────────────────────────────────
--
-- Where the player's skinning suite has flattened the house and its look is our host theme
-- (UI/HostSkin.lua), the house's own tabs wear the suite's look, so ours goes to the suite's
-- own tab primitive, which reads the button's `isSelected` and empties its art until a
-- reload. Hence the gate, as on the separate window's toggle: the house's nine-slice
-- faded, our host theme in force and the suite's own switch on, each read at the call.
-- One field on the button the library made for us, then the suite's own call on it.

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

-- Paint our tab as the suite paints the house's, selected or not. Answers whether it did.
function Pane.SkinTab(pane, selected)
    local tab = type(pane) == "table" and frameOrNil(pane.tab) or nil
    local facade = tab ~= nil and skinFacade() or nil
    if facade == nil or not hostThemed() or not houseSkinned(pane.host) then return false end
    tab.isSelected = selected and true or false
    return (pcall(field(facade, "Tab"), tab))
end

-- ── Our tab in or out of the row ────────────────────────────────────────────
--
-- The library keeps a tab for the session, so ours stands in the row exactly while the
-- pane is the dock's mount, and the companion's toggle takes its place under the
-- separate window: never two tabs of one name, and no click on our tab while the pane
-- cannot take the house. Widget calls on the button the library made for us, nothing
-- else: another addon's tab anchors to our right edge at the row's rhythm, so a hidden
-- tab of ours narrows to `HIDDEN_TAB_WIDTH` with that edge on the point it hangs from,
-- and the row closes up as if it were not there. Shown again, the tab's own OnShow sizes
-- it by Blizzard's rule.

-- Whether our tab stands in the row: its own shown flag, or where the client does not
-- answer that plainly, whether this file last took it out (`tabOut`), so an unread flag
-- never leaves it beside the separate window's toggle.
local function tabInRow(pane)
    local fn = field(pane.tab, "IsShown")
    if type(fn) == "function" then
        local ok, shown = pcall(fn, pane.tab)
        if ok and not secret(shown) and type(shown) == "boolean" then return shown end
    end
    return not pane.tabOut
end

function Pane.HideTab(pane)
    local tab = pane.tab
    if tab == nil or not tabInRow(pane) then return false end
    pane.tabOut = true
    call(tab, "Hide")
    local width = number(call(tab, "GetWidth"))
    local ok, point, relativeTo, relativePoint, x, y = pcall(tab.GetPoint, tab, 1)
    -- Each answer is compared or set again below, so one secret leaves the point unread.
    if secret(point, relativeTo, relativePoint, x, y) then ok = false end
    local single = number(call(tab, "GetNumPoints")) == 1
    if ok and single and point == "TOPLEFT" and relativeTo ~= nil and number(x) ~= nil then
        pane.tabPoint = { point, relativeTo, relativePoint, x, number(y) or 0 }
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", point, relativeTo, relativePoint, -Pane.HIDDEN_TAB_WIDTH,
            pane.tabPoint[5])
    end
    pane.tabWidth = width
    call(tab, "SetWidth", Pane.HIDDEN_TAB_WIDTH)
    return true
end

function Pane.ShowTab(pane)
    local tab = pane.tab
    if tab == nil or tabInRow(pane) then return false end
    pane.tabOut = nil
    local at = pane.tabPoint
    if at ~= nil then
        call(tab, "ClearAllPoints")
        call(tab, "SetPoint", at[1], at[2], at[3], at[4], at[5])
        pane.tabPoint = nil
    end
    if pane.tabWidth ~= nil then call(tab, "SetWidth", pane.tabWidth) end
    pane.tabWidth = nil
    call(tab, "Show")
    return true
end

-- A tab of ours in the row -> the frame of ours its mark turns in, or false where the client
-- turns none: a mark that stands still would say nothing on a tab of the game's row.
local marks = {}

-- Turn a mark after the word of `tab`, our tab in the house's row or the separate window's toggle
-- in its place, or put it away. No field is written on the tab.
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

-- Whether Blizzard's own buy dialog, its dialog overlay or the multisell progress frame
-- is up: a select from our code would close them on our stack, mid-purchase or mid-post.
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

-- Whether the house shows none of its own pages and no other addon's: a select that
-- hid Blizzard's and then raised, or a pane frame shown with nothing to hold.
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

-- The header row and the well inside the pane frame, at its first open: right of the
-- portrait, the row's bottom edge on the well's top, the well on the inset recipe the
-- legacy well and the companion's ground use. Answers the frame the dock builds on.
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
    -- Everything the dock draws in the well wears the ladder of the hue its ground names.
    local theme, ground = UI.Theme, pane.well.surface
    if ground ~= nil and type(theme) == "table" and type(theme.SetHueScope) == "function" then
        pcall(theme.SetHueScope, pane.well, ground.name)
    end
    -- Hung on the frame for every walk that follows non-underscore handles.
    frame.header, frame.well = pane.header, pane.well
    pane.holder = pane.well
    return pane.holder
end

-- Select our tab through the library: it hides Blizzard's panes and every other
-- addon's, paints the row and the title, and shows the pane frame. The dock asks
-- `Busy` first.
function Pane.Select(dock)
    local lib = Pane.Library()
    if lib == nil or dock.pane == nil then return false end
    return (pcall(lib.SetSelected, lib, Pane.TAB_ID))
end

-- Whether the pane frame is on screen.
function Pane.IsUp(dock)
    local pane = dock.pane
    return pane ~= nil and call(pane.frame, "IsVisible") == true
end

-- Clear the pane frame's own shown flag without hearing it (the house took it off screen,
-- or another mount takes over).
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

-- Re-level one tree of OURS by its relative offsets, read before any of it moves: the
-- content tree moved between the pane and the companion keeps its inner order.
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
