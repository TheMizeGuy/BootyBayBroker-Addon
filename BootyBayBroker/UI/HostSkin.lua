-- UI/HostSkin.lua — EllesmereUI's look, taken by tokens. Where that suite is installed and
-- its third-party skinning is on for this addon, its face, accent and panel ground are
-- read through its skin facade and handed to Theme.SetHostTheme, so every surface keeps
-- drawing through the tokens it already reads. None of the facade's frame primitives is
-- ever called on a frame of ours: they fade a frame's own textures and fade them again
-- later, which would erase our grounds, edges and marks. The facade is published only
-- for the docks beside the auction house, the merchant and the bank, which hand the suite
-- the client's own template pieces.
-- Where the suite is absent this costs one type check at login: no frame, no event.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local HostSkin = {}
UI.HostSkin = HostSkin

-- The name the suite lists in its options, one toggle per registered addon.
HostSkin.NAME = "BootyBayBroker"

-- The tokens a host accent stands in. A shortfall naming one of them is the accent's,
-- and the shipped gold stays rather than the host's ground and face being refused.
local ACCENT_TOKENS = {
    accent = true, ["select.mark"] = true, ["line.focus"] = true, ["accent.text"] = true,
    ["text.head"] = true,
}

-- status: "matching" | "declined" | nil; facade: the suite's S while matching.
local state = { status = nil, facade = nil, registered = false, watching = false }

local function callable(value)
    return type(value) == "function"
end

-- The client's error handler (an error-capture addon may replace it) hears the fault; a
-- handler that raises costs only its own report.
local function report(fault)
    local get = rawget(_G, "geterrorhandler")
    if callable(get) then
        local ok, handler = pcall(get)
        if ok and callable(handler) then pcall(handler, fault) end
    end
    return fault
end

local function answers(ok, ...)
    if not ok then return nil end
    return { ... }
end

-- One getter's answers as a list, or nil where the facade lacks it or it raises: the
-- suite's own drift (a getter missing in some build) costs only that part of the look.
local function read(S, name)
    local fn = S[name]
    if not callable(fn) then return nil end
    return answers(pcall(fn))
end

-- The suite's look as a host-theme spec. Its panel colour is a translucent constant; our
-- grounds are opaque, so only its rgb is taken.
local function hostSpec(S)
    local spec = {}
    local font = read(S, "GetFont")
    if font and type(font[1]) == "string" and font[1] ~= "" then
        spec.font = font[1]
        spec.fontFlag = type(font[2]) == "string" and font[2] or ""
    end
    local accent = read(S, "GetAccentColor")
    if accent then spec.accent = { accent[1], accent[2], accent[3] } end
    local panel = read(S, "GetPanelColor")
    if panel then spec.ground = { panel[1], panel[2], panel[3], 1 } end
    return spec
end

local function accentFallsShort(shortfalls)
    for i = 1, #shortfalls do
        if ACCENT_TOKENS[shortfalls[i].fg] then return true end
    end
    return false
end

-- Whether the theme in force took anything at all (Theme drops a part it cannot read).
local function tookSomething(Theme)
    local installed = Theme.HostTheme()
    return installed ~= nil
        and (installed.font ~= nil or installed.accent ~= nil or installed.ground ~= nil)
end

local function repaint()
    if callable(UI.BroadcastThemeChange) then UI.BroadcastThemeChange() end
end

-- The accent is measured on the grounds actually in force, the host's own included: it is
-- kept only where every accent pair clears its floor (3:1 as a mark on the window and the
-- selection ground among them). Any other shortfall declines the whole look.
local function install(S)
    local Theme = UI.Theme
    local spec = hostSpec(S)
    local shortfalls = Theme.SetHostTheme(spec)
    if type(shortfalls) == "table" and spec.accent ~= nil and accentFallsShort(shortfalls) then
        spec.accent = nil
        shortfalls = Theme.SetHostTheme(spec)
    end
    if type(shortfalls) == "table" and #shortfalls == 0 and tookSomething(Theme) then
        state.status, state.facade = "matching", S
    else
        Theme.SetHostTheme(nil)
        state.status, state.facade = "declined", nil
    end
    repaint()
end

local function apply(S)
    if xpcall(function() install(S) end, report) then return end
    if type(UI.Theme) == "table" then pcall(UI.Theme.SetHostTheme, nil) end
    state.status, state.facade = nil, nil
    pcall(repaint)
end

-- The callback the suite dispatches once per session: at its login drain, at once when
-- registered after it, or live when the player turns skinning on for us. The suite fires
-- its looks listeners on an accent change only; a player who has since turned skinning
-- off for us keeps what already ran until a reload, as the suite's own skins do.
function HostSkin.Apply(S)
    if type(S) ~= "table" then return end
    apply(S)
    if state.watching or not callable(S.OnLooksChanged) then return end
    state.watching = true
    pcall(S.OnLooksChanged, function()
        local enabled = read(S, "IsEnabled")
        if enabled and enabled[1] == false then return end
        apply(S)
    end)
end

-- The suite's facade while its look is in force, else nil. A caller still checks each
-- primitive's type and S.IsEnabled() before every call it makes.
function HostSkin.facade()
    if state.status ~= "matching" then return nil end
    return state.facade
end

function HostSkin.state()
    return state.status
end

-- Registration, once per session. True only when the suite accepted it.
function BBB:InitHostSkin()
    if state.registered or not UI.ShellEnabled() then return false end
    local host = rawget(_G, "EllesmereUI")
    if type(host) ~= "table" or not callable(host.RegisterSkin) then return false end
    state.registered = true
    local ok, accepted = pcall(host.RegisterSkin, HostSkin.NAME, HostSkin.Apply)
    return ok and accepted == true
end

-- The `/bbb status` row: one line while a suite's look is matched, nothing otherwise.
function BBB:HostSkinStatusText()
    if state.status ~= "matching" then return nil end
    return BBB.LocaleLabel("CMD_STATUS_HOST_SKIN_MATCHING", "Matching EllesmereUI's look")
end
