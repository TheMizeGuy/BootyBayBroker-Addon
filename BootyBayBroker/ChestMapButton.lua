-- ChestMapButton.lua — WoW Forever only: the chest marks' button on the world map, in the
-- column of the map's own corner buttons, and its game menu; off the map while Farms is off
-- (Farms.lua's BBB:FarmsOn). It writes the Settings page's store and no field of a Blizzard
-- frame.
local _, BBB = ...

local label = BBB.LocaleLabel
local floor = math.floor
local type, rawget, pcall, ipairs = type, rawget, pcall, ipairs

-- The column: buttons SIZE square, STEP apart from TOP under the map canvas's top right, X in
-- from its right edge; a button of the column is one anchored there less than COLUMN in.
local C = { SIZE = 32, X = -4, TOP = -2, STEP = 32, COLUMN = -36, SLOTS = 12,
    ICON_ATLAS = "VignetteLoot", ICON_FILE = "Interface\\Icons\\INV_Box_02",
    BACK = "Interface\\Minimap\\UI-Minimap-Background",
    RING = "Interface\\Minimap\\MiniMap-TrackingBorder",
    GLOW = "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight",
    DIM = { 0.55, 0.55, 0.55 } }

local S = { button = nil, icon = nil, waiting = nil }
local F = {}

local function callable(v) return type(v) == "function" end

local function plain(v) return BBB.PlainValue(v) end

local function member(space, name)
    local t = rawget(_G, space)
    local v = type(t) == "table" and rawget(t, name) or nil
    return callable(v) and v or nil
end

-- `object`'s method `name`, indexed under pcall; nil where there is none, with true where the
-- index raised.
local function method(object, name)
    if type(object) ~= "table" then return nil, false end
    local ok, fn = pcall(function() return object[name] end)
    if not ok then return nil, true end
    return callable(fn) and fn or nil, false
end

local function call(object, name, ...)
    local fn = method(object, name)
    if fn == nil then return false end
    return pcall(fn, object, ...)
end

local function field(t, key)
    local ok, v = pcall(function() return t[key] end)
    return ok and plain(v) or nil
end

-- The world map and the canvas its corner buttons stand on; nil where either is missing.
function F.map()
    local map = plain(rawget(_G, "WorldMapFrame"))
    if type(map) ~= "table" then return nil end
    local canvas = field(map, "ScrollContainer")
    if type(canvas) ~= "table" then return nil end
    return map, canvas
end

-- How the menu opens: on the game's own dropdown button where the client has the intrinsic,
-- else as a context menu at the button; nil where it has neither.
function F.menuKind()
    local mixin = rawget(_G, "DropdownButtonMixin")
    if type(mixin) == "table" and callable(rawget(mixin, "SetupMenu")) then return "dropdown" end
    if member("MenuUtil", "CreateContextMenu") ~= nil then return "context" end
    return nil
end

-- ── The menu ────────────────────────────────────────────────────────────────

-- Every read and write the menu makes is guarded, so nothing raises into the game's menu.
local function preference(id)
    if not callable(BBB.Preference) then return nil end
    local ok, value = pcall(BBB.Preference, BBB, id)
    return ok and value or nil
end

local function setPreference(id, value)
    if callable(BBB.SetPreference) then pcall(BBB.SetPreference, BBB, id, value) end
end

function F.marksOn() return preference("chests") == true end

function F.lockedOn() return F.marksOn() and preference("chests.locked") == true end

function F.setMarks() setPreference("chests", not F.marksOn()) end

function F.setLocked() setPreference("chests.locked", not F.lockedOn()) end

function F.kindShown(name, locked)
    if not callable(BBB.ChestKindShown) then return true end
    local ok, shown = pcall(BBB.ChestKindShown, BBB, name, locked)
    return not ok or shown ~= false
end

function F.setKind(name, locked)
    if callable(BBB.SetChestKindShown) then
        pcall(BBB.SetChestKindShown, BBB, name, not F.kindShown(name, locked), locked)
    end
end

-- Whether Farms is on (Farms.lua): off, or with the farm off list taking the page down
-- (BBB:FarmsWithheld), the button is not on the map.
function F.farmsOn()
    if callable(BBB.FarmsWithheld) then
        local ok, withheld = pcall(BBB.FarmsWithheld, BBB)
        if ok and withheld == true then return false end
    end
    if not callable(BBB.FarmsOn) then return true end
    local ok, on = pcall(BBB.FarmsOn, BBB)
    return not ok or on ~= false
end

-- Whether the Settings store the menu writes can be read and written here.
function F.storeReady()
    if not (callable(BBB.Preference) and callable(BBB.SetPreference) and callable(BBB.ProfileTable)) then
        return false
    end
    local ok, t = pcall(BBB.ProfileTable, BBB, "chests")
    return ok and type(t) == "table"
end

-- One checkbox under `parent`, enabled while `enabled` answers true; nil where the client's
-- description cannot make one.
function F.checkbox(parent, text, isOn, toggle, enabled)
    local ok, box = call(parent, "CreateCheckbox", text, isOn, toggle)
    if not ok or type(box) ~= "table" then return nil end
    if enabled ~= nil then call(box, "SetEnabled", enabled) end
    return box
end

function F.kindBox(parent, kind, enabled)
    local name, locked = kind.name, kind.locked
    return F.checkbox(parent, name, function() return F.kindShown(name, locked) end,
        function() F.setKind(name, locked) end, enabled)
end

-- The menu's contents, built afresh at each opening: the kinds the data holds now.
function F.generate(_, root)
    if type(root) ~= "table" then return end
    call(root, "CreateTitle", label("PREF_CHESTS_LABEL", "Chests"))
    local okK, kinds = pcall(BBB.ChestMarkKinds, BBB)
    if not (okK and type(kinds) == "table") then kinds = {} end
    local open = F.checkbox(root, label("PREF_CHESTS", "On the map"), F.marksOn, F.setMarks)
    local locked
    for _, kind in ipairs(kinds) do
        if not kind.locked then
            if open ~= nil then F.kindBox(open, kind, F.marksOn) end
        else
            locked = locked or F.checkbox(root, label("PREF_CHESTS_LOCKED_LABEL", "Locked chests"),
                F.lockedOn, F.setLocked, F.marksOn)
            if locked ~= nil then F.kindBox(locked, kind, F.lockedOn) end
        end
    end
end

-- ── The button ──────────────────────────────────────────────────────────────

-- The column place another shown button of the map holds, counted from the top, or nil.
function F.slotOf(kid, canvas)
    kid = plain(kid)
    if type(kid) ~= "table" or kid == S.button then return nil end
    -- A child whose forbidden state cannot be read, or reads forbidden, is passed.
    local isForbidden, raised = method(kid, "IsForbidden")
    if raised then return nil end
    if isForbidden ~= nil then
        local ok, forbidden = pcall(isForbidden, kid)
        if not ok then return nil end
        local barred = plain(forbidden)
        if barred == true or (barred == nil and type(forbidden) ~= "nil") then return nil end
    end
    local okS, shown = call(kid, "IsShown")
    if not (okS and plain(shown) == true) then return nil end
    local ok, point, rel, relPoint, x, y = call(kid, "GetPoint", 1)
    point, rel, relPoint, x, y = plain(point), plain(rel), plain(relPoint), plain(x), plain(y)
    if not (ok and point == "TOPRIGHT" and relPoint == "TOPRIGHT" and rel == canvas and type(x) == "number"
        and type(y) == "number") or x ~= x or y ~= y or x <= C.COLUMN or x > 0 then
        return nil
    end
    local okL, level = call(kid, "GetFrameLevel")
    level = okL and plain(level) or nil
    return floor((C.TOP - y) / C.STEP + 0.5), type(level) == "number" and level or nil
end

-- The first place in the column no other shown button holds, the map's own or another
-- addon's: a button that goes under the column's last keeps going there, and this one keeps
-- its place.
function F.place()
    local button = S.button
    local map, canvas = F.map()
    if button == nil or map == nil then return end
    local taken, top = {}, nil
    local children = method(map, "GetChildren")
    local ok, kids = false, nil
    if children ~= nil then ok, kids = pcall(function() return { children(map) } end) end
    for _, kid in ipairs(ok and kids or {}) do
        local slot, level = F.slotOf(kid, canvas)
        if slot ~= nil then taken[slot] = true end
        if level ~= nil and (top == nil or level > top) then top = level end
    end
    local slot = 0
    while taken[slot] and slot < C.SLOTS do slot = slot + 1 end
    call(button, "ClearAllPoints")
    call(button, "SetPoint", "TOPRIGHT", canvas, "TOPRIGHT", C.X, C.TOP - slot * C.STEP)
    -- On the level the map's own corner buttons stand at, so nothing of the map covers it.
    if top ~= nil then call(button, "SetFrameLevel", top) end
end

-- The icon full while the marks are on, dimmed and grey while they are off.
function F.paint()
    local icon = S.icon
    if icon == nil then return end
    local on = F.marksOn()
    call(icon, "SetDesaturated", not on)
    if on then
        call(icon, "SetVertexColor", 1, 1, 1)
    else
        call(icon, "SetVertexColor", C.DIM[1], C.DIM[2], C.DIM[3])
    end
end

function F.art(button, drawLayer, sub, size, x, y)
    local ok, tex = call(button, "CreateTexture", nil, drawLayer, nil, sub)
    if not ok or type(tex) ~= "table" then return nil end
    call(tex, "SetSize", size, size)
    call(tex, "SetPoint", "TOPLEFT", button, "TOPLEFT", x, y)
    return tex
end

-- The chest the map draws for a treasure where the client has that art, else a chest's icon.
function F.icon(button)
    local tex = F.art(button, "ARTWORK", 0, 20, 7, -6)
    if tex == nil then return nil end
    local info = member("C_Texture", "GetAtlasInfo")
    local okInfo, found = false, nil
    if info ~= nil then okInfo, found = pcall(info, C.ICON_ATLAS) end
    local drawn = false
    if okInfo and type(plain(found)) == "table" then
        local ok, answer = call(tex, "SetAtlas", C.ICON_ATLAS)
        drawn = ok and plain(answer) ~= false
    end
    if not drawn then call(tex, "SetTexture", C.ICON_FILE) end
    return tex
end

-- The button and how its menu opens: the dropdown intrinsic where it builds and takes the
-- menu, else a plain press opening the context menu where the client has that.
function F.create(map, kind)
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return nil end
    local context = member("MenuUtil", "CreateContextMenu") ~= nil
    if kind == "dropdown" then
        local ok, button = pcall(create, "DropdownButton", nil, map)
        if ok and type(button) == "table" then
            if call(button, "SetupMenu", F.generate) then return button, "dropdown" end
            if context then return button, "context" end
            call(button, "Hide")
            return nil
        end
        if not context then return nil end
    end
    local ok, button = pcall(create, "Button", nil, map)
    if not ok or type(button) ~= "table" then return nil end
    return button, "context"
end

-- Built once, the first time the marks are offered with Farms on and the map stands.
function F.build()
    if S.button ~= nil then return true end
    if not (BBB:ChestMarksOffered() and F.storeReady() and F.farmsOn()) then return false end
    local map = F.map()
    local kind = F.menuKind()
    if map == nil or kind == nil then return false end
    local button
    button, kind = F.create(map, kind)
    if button == nil then return false end
    S.button = button
    call(button, "SetSize", C.SIZE, C.SIZE)
    call(button, "SetFrameStrata", "HIGH")
    local back = F.art(button, "BACKGROUND", 0, 25, 3, -4)
    if back ~= nil then call(back, "SetTexture", C.BACK) end
    S.icon = F.icon(button)
    -- The ring's file is wider than the button, its edge drawn inside it as the map's own.
    local ring = F.art(button, "OVERLAY", 1, 54, 0, 0)
    if ring ~= nil then
        call(ring, "SetTexture", C.RING)
        ring._decoration = true
    end
    call(button, "SetHighlightTexture", C.GLOW, "ADD")
    if kind == "context" then
        call(button, "RegisterForClicks", "LeftButtonUp")
        call(button, "SetScript", "OnClick", function(self)
            local menu = member("MenuUtil", "CreateContextMenu")
            if menu ~= nil then pcall(menu, self, F.generate) end
        end)
    end
    call(button, "SetScript", "OnShow", function() pcall(F.place) end)
    -- The game shows and hides its own corner buttons as the map changes while it is open.
    local hook = rawget(_G, "hooksecurefunc")
    if callable(hook) then
        for _, name in ipairs({ "RefreshOverlayFrames", "OnMapChanged" }) do
            if method(map, name) ~= nil then pcall(hook, map, name, function() pcall(F.place) end) end
        end
    end
    local UI = BBB.UI
    if type(UI) == "table" and callable(UI.AttachTooltip) then
        pcall(UI.AttachTooltip, button, {
            captionFn = function() return label("PREF_CHESTS_LABEL", "Chests") end,
            bodyFn = function()
                return label("PREF_CHESTS_HINT", "Places where players have found chests; one is not always there.")
            end,
        })
    end
    pcall(F.place)
    F.paint()
    return true
end

-- The map loads with the game on the clients this ships to; where it has not, the button is
-- built when it does.
function F.wait()
    if S.waiting ~= nil then return end
    local create = rawget(_G, "CreateFrame")
    if not callable(create) then return end
    local ok, frame = pcall(create, "Frame")
    if not (ok and type(frame) == "table") then return end
    S.waiting = frame
    call(frame, "SetScript", "OnEvent", function(self, _, name)
        if plain(name) == "Blizzard_WorldMap" then
            call(self, "UnregisterEvent", "ADDON_LOADED")
            call(self, "SetScript", "OnEvent", nil)
            F.build()
        end
    end)
    call(frame, "RegisterEvent", "ADDON_LOADED")
end

--- The map's chest button, for the suites and the pictures; nil where none was built.
function BBB._chestMapButton() return S.button end

-- The button as Farms stands: built the first time it is wanted, hidden while Farms is off or
-- the marks are no longer offered (a Hardcore reading after login).
function F.stand()
    if not (F.farmsOn() and BBB:ChestMarksOffered()) then
        if S.button ~= nil then call(S.button, "Hide") end
        return
    end
    if S.button == nil then
        if not F.build() and F.map() == nil then F.wait() end
        return
    end
    call(S.button, "Show")
    F.paint()
end

if callable(BBB.ChestMarksListen) then
    pcall(BBB.ChestMarksListen, BBB, function(what)
        if what == "offered" or what == "changed" then F.stand() end
    end)
end
