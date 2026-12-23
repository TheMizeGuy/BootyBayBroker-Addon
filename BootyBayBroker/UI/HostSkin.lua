-- EllesmereUI's look, taken by tokens: where that suite skins this addon, its font, accent and
-- panel colour go to `Theme.SetHostTheme`. Never call the suite's frame primitives on a frame of
-- ours: they fade a frame's own textures, and fade them again later, which would erase our grounds,
-- edges and marks. They are only for the docks, which hand over the client's own template pieces.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local HostSkin = {}
UI.HostSkin = HostSkin

-- The name the suite lists in its options.
HostSkin.NAME = "BootyBayBroker"

-- A shortfall on one of these is the accent's fault, so our gold stays and the suite's font and
-- ground are still taken.
local ACCENT_TOKENS = {
    accent = true, ["select.mark"] = true, ["line.focus"] = true, ["accent.text"] = true,
    ["text.head"] = true,
}

-- `status`: "matching", "declined" or nil. `facade`: the suite's skin API while matching.
local state = { status = nil, facade = nil, registered = false, watching = false }

local function callable(value)
    return type(value) == "function"
end

-- An error-capture addon may replace the client's handler, and one that raises must cost only its
-- own report.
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

-- A getter missing in some build of the suite costs only that part of the look.
local function read(S, name)
    local fn = S[name]
    if not callable(fn) then return nil end
    return answers(pcall(fn))
end

-- The suite's panel colour is translucent and our grounds are opaque, so only its rgb is taken.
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

-- `Theme` drops a part it cannot read, so a theme in force may have taken nothing.
local function tookSomething(Theme)
    local installed = Theme.HostTheme()
    return installed ~= nil
        and (installed.font ~= nil or installed.accent ~= nil or installed.ground ~= nil)
end

local function repaint()
    if callable(UI.BroadcastThemeChange) then UI.BroadcastThemeChange() end
end

-- Contrast is measured on the grounds in force, the suite's included. If only the accent falls
-- short it is dropped; any other shortfall declines the whole look.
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

-- The suite calls this once a session: at its login, at once when registered later, or when the
-- player turns skinning on for us. Its looks event fires on an accent change only. After skinning
-- is turned off, what already ran stays until a reload, as with the suite's own skins.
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

-- The suite's skin API while its look is in force. A caller still checks each primitive's type and
-- `S.IsEnabled()` before every call.
function HostSkin.facade()
    if state.status ~= "matching" then return nil end
    return state.facade
end

function HostSkin.state()
    return state.status
end

function BBB:InitHostSkin()
    if state.registered or not UI.ShellEnabled() then return false end
    local host = rawget(_G, "EllesmereUI")
    if type(host) ~= "table" or not callable(host.RegisterSkin) then return false end
    state.registered = true
    local ok, accepted = pcall(host.RegisterSkin, HostSkin.NAME, HostSkin.Apply)
    return ok and accepted == true
end

function BBB:HostSkinStatusText()
    if state.status ~= "matching" then return nil end
    return BBB.LocaleLabel("CMD_STATUS_HOST_SKIN_MATCHING", "Matching EllesmereUI's look")
end
