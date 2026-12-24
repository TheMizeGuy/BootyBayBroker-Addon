-- UI/Widgets.lua: the kit's widgets, built on the theme. A factory takes `(parent, opts)` and
-- answers its frame, or nil where the client refused to build it; it never raises. Updates are
-- latched on the last value, so binding a row again allocates nothing.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- A function, resolved at each call: this file loads before the locale files.
local label = BBB.LocaleLabel

-- ── The design system ─────────────────────────────────────────────────────────
--
-- Read at call time, so a build whose Theme.lua failed still draws plain widgets that work.
local function themeTable()
    local theme = UI.Theme
    if type(theme) ~= "table" then return nil end
    return theme
end

-- `region` is what will be painted: inside a hue scope it takes that hue's version of the token.
local function themeColor(token, region)
    local theme = UI.Theme
    local color = type(theme) == "table" and theme.color or nil
    if type(color) ~= "function" then return nil end
    return color(token, region)
end

local function themeSpace(token, fallback)
    local theme = themeTable()
    if not theme or type(theme.space) ~= "function" then return fallback end
    local ok, step = pcall(theme.space, token)
    if not ok or type(step) ~= "number" then return fallback end
    return step
end

local function themeRow(density, fallback)
    local theme = themeTable()
    if not theme or type(theme.row) ~= "function" then return fallback end
    local ok, height = pcall(theme.row, density)
    if not ok or type(height) ~= "number" then return fallback end
    return height
end

-- `Theme.state` builds a table per call, so update paths read this only behind a change latch.
local function themeState(id)
    local theme = themeTable()
    if not theme or type(theme.state) ~= "function" then return nil end
    local ok, state = pcall(theme.state, id)
    if not ok or type(state) ~= "table" then return nil end
    return state
end

-- The hyphen stands in without a theme: a blank cell and a refused one must not look alike.
local MUTED_GLYPH = "-"

local function stateGlyph(id)
    local state = themeState(id)
    if state and type(state.glyphText) == "string" and state.glyphText ~= "" then
        return state.glyphText
    end
    return MUTED_GLYPH
end

local function applyThemeFont(region, token)
    local theme = themeTable()
    if not theme or type(theme.applyFont) ~= "function" then return nil end
    local ok, arm = pcall(theme.applyFont, region, token)
    if not ok then return nil end
    return arm
end

local function applyThemeBorder(frame, token)
    local theme = themeTable()
    if not theme or type(theme.border) ~= "function" then return nil end
    local ok, arm = pcall(theme.border, frame, token)
    if not ok then return nil end
    return arm
end

-- Lua allows a chunk 200 locals and this file is close to that, so the kit's private helpers live
-- in this table.
local ctl = {}
-- In this order: a current client answers `GetStringWidth` with the width a bounded text was cut
-- to.
ctl.WIDTH_READS = { "GetUnboundedStringWidth", "GetStringWidth" }

-- A secret value raises on any comparison, so this is asked before the value is read. A check that
-- raises counts as secret.
function ctl.secret(value)
    local predicate = rawget(_G, "issecretvalue")
    if type(predicate) ~= "function" then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

-- Recolours the edge `applyThemeBorder` drew; a frame that has none is left alone.
function ctl.paintBorder(frame, token, alpha)
    local theme = themeTable()
    if not theme or type(theme.paintBorder) ~= "function" then return nil end
    local ok, arm = pcall(theme.paintBorder, frame, token, alpha)
    if not ok then return nil end
    return arm
end

function ctl.control(size, fallback)
    local theme = themeTable()
    if not theme or type(theme.control) ~= "function" then return fallback end
    local ok, height = pcall(theme.control, size)
    if not ok or type(height) ~= "number" then return fallback end
    return height
end

function ctl.mark(fallback)
    local theme = themeTable()
    if not theme or type(theme.mark) ~= "function" then return fallback end
    local ok, units = pcall(theme.mark, "select")
    if not ok or type(units) ~= "number" then return fallback end
    return units
end

-- `key` may be a resolver instead of a locale key.
function ctl.setWord(region, key, fallback)
    if type(key) == "function" then return region:SetResolver(key) end
    return region:SetKey(key, fallback)
end

-- ── The one text sink ─────────────────────────────────────────────────────────
--
-- All text in this file goes through `applyText`; a test fails any other `SetText` here. The
-- pattern holds the lead bytes of the scripts the shipped face cannot draw (Greek, Cyrillic,
-- Hebrew, Arabic and most three-byte characters): such text is set in the client's own face.
local FOREIGN_SCRIPT = "[\206-\223\224\227-\239]"

function ctl.followScript(region, foreign)
    if (region._clientFace == true) == foreign then return end
    region._clientFace = foreign or nil
    local theme = themeTable()
    if theme and type(theme.SetClientFace) == "function" then
        pcall(theme.SetClientFace, region, foreign)
    end
end

local function applyText(region, text)
    if type(region) ~= "table" then return false end
    local setter = region.SetText
    if type(setter) ~= "function" then return false end
    local ok = pcall(setter, region, text)
    if ok then
        local foreign = type(text) == "string" and text:find(FOREIGN_SCRIPT) ~= nil
        if (region._clientFace == true) ~= foreign then ctl.followScript(region, foreign) end
    end
    return ok
end

-- The client composes the text itself, so a repaint builds no string. Only this file's own formats,
-- checked locale values and numbers may come here: nothing from disk may reach the escape parser.
-- False where the client cannot do it; the caller then uses `applyText`.
local function applyFormatted(region, fmt, ...)
    local setter = region.SetFormattedText
    if type(setter) ~= "function" then return false end
    local ok = pcall(setter, region, fmt, ...)
    if ok then ctl.followScript(region, fmt:find(FOREIGN_SCRIPT) ~= nil) end
    return ok
end

-- Mirrors `MAX_WORKFLOW_TITLE_BYTES` in WorkflowPlan.lua: a smaller cap would cut valid multibyte
-- titles.
UI.UNTRUSTED_DEFAULT_BYTES = 480

-- `value` as `echo` makes it safe for `region`. In a box of many lines the line breaks and the tabs
-- between cells stay, each cell made safe on its own, and one that is refused refuses the whole.
function ctl.echoed(region, echo, value, maxBytes)
    if not region._multiLine then return echo(value, maxBytes) end
    return (tostring(value or ""):gsub("[^\n\t]+", function(cell)
        local safe = echo(cell, maxBytes)
        if type(safe) ~= "string" then error("refused", 0) end
        return safe
    end))
end

-- The only way a string from disk reaches the screen. A refused value is cleared and hidden, since
-- a stale title under a new task is worse than an empty cell. An edit box passes `hideOnRefusal =
-- false`: it is the player's only way to replace the value.
local function applyUntrusted(region, value, maxBytes, hideOnRefusal)
    if type(region) ~= "table" then return false end
    local echo = BBB.SafeEcho
    local safe
    if type(echo) == "function" then
        local ok, result = pcall(ctl.echoed, region, echo, value, maxBytes or UI.UNTRUSTED_DEFAULT_BYTES)
        if ok and type(result) == "string" then safe = result end
    end
    if safe == nil then
        applyText(region, nil)
        if hideOnRefusal ~= false and type(region.Hide) == "function" then
            pcall(region.Hide, region)
        end
        return false
    end
    if hideOnRefusal ~= false and type(region.Show) == "function" then
        pcall(region.Show, region)
    end
    return applyText(region, safe)
end

-- ── The shared words ──────────────────────────────────────────────────────────
--
-- Each entry is a function with its literal key beside its literal fallback: nothing may be
-- resolved at load, and test_locales reads only that shape.

local COLUMN_LABELS = {
    ITEM = function() return label("UI_COL_ITEM", "Item") end,
    QTY = function() return label("UI_COL_QTY", "Qty") end,
    NEED = function() return label("UI_COL_NEED", "Need") end,
    HAVE = function() return label("UI_COL_HAVE", "Have") end,
    CAP = function() return label("UI_COL_CAP", "Max price") end,
    STATUS = function() return label("UI_COL_STATUS", "Status") end,
    TIME_LEFT = function() return label("UI_COL_TIME_LEFT", "Time left") end,
    REASON = function() return label("UI_COL_REASON", "Reason") end,
    RECIPE = function() return label("UI_COL_RECIPE", "Recipe") end,
    MAKE = function() return label("UI_COL_MAKE", "Make") end,
    HAVE_MATS = function() return label("UI_COL_HAVE_MATS", "Have mats") end,
    FROM = function() return label("UI_COL_FROM", "From") end,
    TO = function() return label("UI_COL_TO", "To") end,
    BECAUSE = function() return label("UI_COL_BECAUSE", "Because") end,
    WHEN = function() return label("UI_COL_WHEN", "When") end,
    WHAT = function() return label("UI_COL_WHAT", "What") end,
    AMOUNT = function() return label("UI_COL_AMOUNT", "Amount") end,
    KIND = function() return label("UI_COL_KIND", "Kind") end,
    MONEY = function() return label("UI_COL_MONEY", "Money") end,
    ACTION = function() return label("UI_COL_ACTION", "Action") end,
    PROGRESS = function() return label("UI_COL_PROGRESS", "Progress") end,
    VENDOR_VALUE = function() return label("UI_COL_VENDOR_VALUE", "Vendor value") end,
    FOR = function() return label("UI_COL_FOR", "For") end,
    STATE = function() return label("UI_COL_STATE", "State") end,
    TASK = function() return label("UI_COL_TASK", "Task") end,
    NUM = function() return label("UI_COL_NUM", "No.") end,
    -- A short head; `COLUMN_HINTS` holds the full term.
    SOLD = function() return label("UI_COL_SOLD", "Sold/day") end,
}

-- The full term behind a short column head, for its hover.
local COLUMN_HINTS = {
    SOLD = function()
        return UI.OpenOnCapital(label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"))
    end,
}

-- Nil for an unknown id, so a typo shows no header rather than the id itself.
function UI.ColumnLabel(id)
    local entry = type(id) == "string" and COLUMN_LABELS[id] or nil
    if not entry then return nil end
    return entry()
end

function UI.ColumnHint(id)
    return type(id) == "string" and COLUMN_HINTS[id] or nil
end

local BUTTON_CAPTIONS = {
    CLOSE = function() return label("UI_BTN_CLOSE", "Close") end,
    RESET_POSITION = function() return label("UI_BTN_RESET_POSITION", "Reset position") end,
    SEND_TO_LIST = function() return label("UI_BTN_SEND_TO_LIST", "Send to list") end,
    SKIP = function() return label("UI_BTN_SKIP", "Skip") end,
    RESCAN = function() return label("UI_BTN_RESCAN", "Rescan") end,
    ACKNOWLEDGE = function() return label("UI_BTN_ACKNOWLEDGE", "Acknowledge") end,
    BACK = function() return label("UI_BTN_BACK", "Back") end,
}

function UI.ButtonCaption(id)
    local entry = type(id) == "string" and BUTTON_CAPTIONS[id] or nil
    if not entry then return nil end
    return entry()
end

-- Sentence fragments, written to follow "because"; a hover opens them on a capital.
local REASON_TEXTS = {
    ADAPTER_OFF = function()
        return label("UI_REASON_ADAPTER_OFF", "this action is switched off in the addon.")
    end,
    -- The website can switch an action off for one release of the addon
    -- (`BBB:ActionFamilyReleaseOff`).
    RELEASE_OFF = function()
        return label("ACTION_REASON_RELEASE_OFF",
            "this is paused for now; do it in the game's own window meanwhile.")
    end,
    ADAPTER_UNBUILT = function()
        return label("UI_REASON_ADAPTER_UNBUILT",
            "this version of WoW does not offer what that action needs.")
    end,
    IN_COMBAT = function()
        return label("UI_REASON_IN_COMBAT", "not while you are in combat.")
    end,
    NOT_BUILT = function()
        return label("UI_REASON_NOT_BUILT", "the game would not build this control.")
    end,
    STEPPER_AT_MIN = function()
        return label("UI_REASON_STEPPER_AT_MIN", "as low as it goes.")
    end,
    STEPPER_AT_MAX = function()
        return label("UI_REASON_STEPPER_AT_MAX", "as high as it goes.")
    end,
}

function UI.ReasonText(id)
    local entry = type(id) == "string" and REASON_TEXTS[id] or nil
    if not entry then return nil end
    return entry()
end

function UI.SearchPlaceholder()
    return label("UI_SEARCH_PLACEHOLDER", "Search, or shift-click an item link")
end

-- For a box too narrow for the sentence, which then moves to the box's hover.
function UI.SearchShortPlaceholder()
    return label("UI_SEARCH_PLACEHOLDER_SHORT", "Search")
end

function UI.TimedOutText()
    return label("UI_STATE_TIMED_OUT",
        "This took too long to answer, so the addon stopped waiting.")
end

-- The replaced view's title still says it is reading, so a view that timed out has its own.
function UI.TimedOutTitle()
    return label("UI_STATE_TIMED_OUT_TITLE", "No answer in time")
end

function UI.TimedOutNext()
    return label("UI_STATE_TIMED_OUT_NEXT", "Close this and open it again to try once more.")
end

-- ── Frame construction ──────────────────────────────────────────────────────

-- `CreateFrame` raises on a frame type or template the client does not know.
local function createFrame(kind, parent, template, name)
    if type(_G.CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(_G.CreateFrame, kind or "Frame", name, parent, template)
    if not ok or type(frame) ~= "table" then return nil end
    return frame
end

local function createFontString(parent, layer, inherits)
    if type(parent) ~= "table" or type(parent.CreateFontString) ~= "function" then
        return nil
    end
    local ok, region = pcall(parent.CreateFontString, parent, nil,
        layer or "OVERLAY", inherits)
    if not ok or type(region) ~= "table" then return nil end
    return region
end

local function createTexture(parent, layer)
    if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function" then
        return nil
    end
    local ok, texture = pcall(parent.CreateTexture, parent, nil, layer or "ARTWORK")
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

-- Builds no table, so it is safe on an update path.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

-- Makes a run of calls under one `pcall`, as `guarded` in Material.lua does. The run numbers its
-- calls, sets `reached` to a call's number before making it, and makes only those past `from`. So a
-- call that raises, or that the client lacks, is skipped and the rest are still made.
local reached = 0

local function guarded(run, ...)
    local outer, from = reached, 0
    reached = 0
    while not pcall(run, from, ...) and reached > from do from = reached end
    reached = outer
end

-- Every texture painted from a token, so `UI.RepaintAll` can follow a palette change. Weak-keyed,
-- and an entry is rewritten in place, so a repaint allocates nothing. `vertex` marks a glyph, which
-- is tinted rather than filled; `state` one in a state's hue.
ctl.paints = setmetatable({}, { __mode = "k" })
UI._paints = ctl.paints

function ctl.recordPaint(texture, token, alpha, vertex, state)
    local entry = ctl.paints[texture]
    if entry == nil then
        entry = {}
        ctl.paints[texture] = entry
    end
    entry.token, entry.alpha, entry.vertex, entry.state = token, alpha, vertex, state
end

local function paintTexture(texture, token, alpha)
    local r, g, b, a = themeColor(token, texture)
    if r == nil then return false end
    local ok = call(texture, "SetColorTexture", r, g, b, alpha or a)
    if ok then ctl.recordPaint(texture, token, alpha) end
    return ok
end

-- Out of the registry too, or the next repaint would light it again.
function ctl.clearPaint(texture)
    ctl.paints[texture] = nil
    return (call(texture, "SetColorTexture", 0, 0, 0, 0))
end

function UI.RepaintAll()
    local count = 0
    for texture, entry in pairs(ctl.paints) do
        local r, g, b, a
        if entry.state ~= nil then
            local hue = themeState(entry.state)
            if hue ~= nil then r, g, b, a = hue.r, hue.g, hue.b, 1 end
        else
            r, g, b, a = themeColor(entry.token, texture)
        end
        if r ~= nil then
            local method = entry.vertex and "SetVertexColor" or "SetColorTexture"
            if call(texture, method, r, g, b, entry.alpha or a) then count = count + 1 end
        end
    end
    return count
end

-- Held here: the theme's listener registry is weak-keyed.
ctl.paintListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "colour" then UI.RepaintAll() end
    end,
}
if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(ctl.paintListener) end

-- `pixels` physical pixels on `axis` ("h", the default, or "w"), kept whole through every scale
-- change by the theme's grid. Without the grid, the same number of units.
function ctl.pixelSize(region, pixels, axis)
    local theme = themeTable()
    if theme and type(theme.SetPixelSize) == "function" then
        local ok, size = pcall(theme.SetPixelSize, region, pixels, axis)
        if ok and size ~= nil then return size end
    end
    call(region, axis == "w" and "SetWidth" or "SetHeight", pixels)
    return pixels
end

-- One physical pixel of `frame`, in the frame's own units.
function ctl.onePixel(frame)
    local theme = themeTable()
    if theme and type(theme.px) == "function" then
        local ok, size = pcall(theme.px, frame, 1)
        if ok and type(size) == "number" and size > 0 then return size end
    end
    return 1
end

-- A line `pixels` (default 1) physical pixels thick on `axis`; the caller anchors it.
function ctl.rule(parent, layer, token, axis, pixels)
    local texture = createTexture(parent, layer)
    if not texture then return nil end
    if token ~= nil then paintTexture(texture, token) end
    ctl.pixelSize(texture, pixels or 1, axis)
    return texture
end

local function paintText(region, token)
    local r, g, b, a = themeColor(token)
    if r == nil then return false end
    return (call(region, "SetTextColor", r, g, b, a))
end

local function fillBackground(frame, token)
    if token == nil then return nil end
    local texture = createTexture(frame, "BACKGROUND")
    if not texture then return nil end
    call(texture, "SetAllPoints", frame)
    paintTexture(texture, token)
    return texture
end

-- `point` is one anchor or a list of them. `SetPoint` raises on a nil point name, so a malformed
-- anchor is skipped.
local function anchor(frame, point)
    if type(point) ~= "table" then return 0 end
    local placed = 0
    if type(point[1]) == "string" then
        if call(frame, "SetPoint", point[1], point[2], point[3], point[4], point[5]) then
            placed = 1
        end
        return placed
    end
    for i = 1, #point do
        local one = point[i]
        if type(one) == "table" and type(one[1]) == "string" then
            if call(frame, "SetPoint", one[1], one[2], one[3], one[4], one[5]) then
                placed = placed + 1
            end
        end
    end
    return placed
end

local function sizeFrame(frame, width, height)
    if type(width) == "number" then call(frame, "SetWidth", width) end
    if type(height) == "number" then call(frame, "SetHeight", height) end
end

local function options(opts)
    if type(opts) == "table" then return opts end
    return nil
end

-- ── UI.TextHeight ─────────────────────────────────────────────────────────────
--
-- 0 means the region holds no text. The client can also answer 0 for a string it has not laid out
-- yet, so a region with text never answers less than `minimum`.
function UI.TextHeight(region, minimum)
    local floor = tonumber(minimum) or 0
    if floor ~= floor or floor < 0 then floor = 0 end
    if type(region) ~= "table" then return 0 end
    local text
    if type(region.GetText) == "function" then
        local ok, value = pcall(region.GetText, region)
        if ok then text = value end
    end
    if type(text) ~= "string" or text == "" then return 0 end
    local measured
    if type(region.GetStringHeight) == "function" then
        local ok, value = pcall(region.GetStringHeight, region)
        if ok and type(value) == "number" and value == value then measured = value end
    end
    if measured == nil or measured < floor then return floor end
    return measured
end

-- ── Blizzard templates ────────────────────────────────────────────────────────
--
-- `opts.templates` is an ordered list of names or `{ name, needs, keys }`: the first that builds
-- and has those methods and fields wins. With `opts.native` the theme draws nothing over the
-- template's own art. A rejected candidate leaks one frame, since WoW never frees one.
local function templateCandidates(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, #list do
        local entry = list[i]
        if type(entry) == "string" then
            out[#out + 1] = { name = entry }
        elseif type(entry) == "table" and type(entry.name) == "string" then
            out[#out + 1] = entry
        end
    end
    if #out == 0 then return nil end
    return out
end

local function carries(frame, candidate)
    local needs = candidate.needs
    if type(needs) == "table" then
        for i = 1, #needs do
            if type(frame[needs[i]]) ~= "function" then return false end
        end
    end
    local keys = candidate.keys
    if type(keys) == "table" then
        for i = 1, #keys do
            if frame[keys[i]] == nil then return false end
        end
    end
    return true
end

-- Answers the frame and the template that built it. A lone `opts.template` has no fallback: it
-- builds, or the frame is nil.
local function createNative(kind, parent, opts)
    local candidates = templateCandidates(opts.templates)
    if candidates == nil then
        return createFrame(kind, parent, opts.template, opts.name), nil
    end
    for i = 1, #candidates do
        local candidate = candidates[i]
        local frame = createFrame(kind, parent, candidate.name, opts.name)
        if frame ~= nil then
            if carries(frame, candidate) then
                frame._nativeTemplate = candidate.name
                return frame, candidate.name
            end
            call(frame, "Hide")
        end
    end
    -- `fallbackTemplate` brings a capability, not art (`BackdropTemplate`, where `SetBackdrop` left
    -- the frame), so no template name is answered and the theme still draws.
    if type(opts.fallbackTemplate) == "string" then
        local frame = createFrame(kind, parent, opts.fallbackTemplate, opts.name)
        if frame ~= nil then return frame, nil end
    end
    return createFrame(kind, parent, opts.template, opts.name), nil
end

-- ── A template's scripts ──────────────────────────────────────────────────────
--
-- A template's scripts run on our frame: Blizzard's tabs resize the button on every show, and the
-- Classic tab writes into `CharacterFrame`, which taints it. So `OnShow`, `OnEvent` and the events
-- are cleared; `OnLoad` has already run.
local TEMPLATE_SCRIPTS = { "OnShow", "OnEvent" }

local function clearTemplateScripts(frame)
    for i = 1, #TEMPLATE_SCRIPTS do
        call(frame, "SetScript", TEMPLATE_SCRIPTS[i], nil)
    end
    call(frame, "UnregisterAllEvents")
    return true
end

-- Shows the template's own selected art directly, never through `PanelTemplates_SetTab`. False
-- where the template has none: the caller draws its own.
local paintNativeTab

function UI.SetNativeTabSelected(button, active)
    if type(button) ~= "table" then return false end
    return paintNativeTab(button, active and true or false)
end

function UI.NativeTemplate(frame)
    if type(frame) ~= "table" then return nil end
    local name = frame._nativeTemplate
    if type(name) ~= "string" then return nil end
    return name
end

-- ── UI.TextWidth ──────────────────────────────────────────────────────────────
--
-- The test client over-estimates widths on purpose, so a width read there is a ceiling.
function UI.TextWidth(region, minimum)
    local floor = tonumber(minimum) or 0
    if floor ~= floor or floor < 0 then floor = 0 end
    if type(region) ~= "table" then return 0 end
    local text
    local read = region.GetText
    if type(read) == "function" then
        local ok, value = pcall(read, region)
        if ok and not ctl.secret(value) then text = value end
    end
    if type(text) ~= "string" or text == "" then return 0 end
    for i = 1, #ctl.WIDTH_READS do
        read = region[ctl.WIDTH_READS[i]]
        if read ~= nil and type(read) == "function" then
            local ok, value = pcall(read, region)
            if ok and not ctl.secret(value) and type(value) == "number"
                and value == value and value >= 0 then
                return value < floor and floor or value
            end
        end
    end
    return floor
end

-- The room a word keeps past its measured width: a client that cannot load the shipped face draws
-- its own, wider one.
UI.FACE_ROOM = 0.06

function UI.FaceRoom(width)
    width = tonumber(width)
    if width == nil or width ~= width or width <= 0 then return 0 end
    return math.ceil(width * UI.FACE_ROOM) + 1
end

-- A Blizzard panel's title: `TitleContainer.TitleText`, or `TitleText` on the older templates.
-- Write it through `applyText`, never the mixin's `SetTitle`.
function UI.NativeTitleRegion(frame)
    if type(frame) ~= "table" then return nil end
    local container = frame.TitleContainer
    local region = type(container) == "table" and container.TitleText or nil
    if region == nil then region = frame.TitleText end
    if type(region) ~= "table" then return nil end
    -- No check for the setter: `applyText` refuses a region without one, and a test allows this
    -- file only one `SetText`.
    return region
end

function UI.SetNativeTitle(frame, text)
    local region = UI.NativeTitleRegion(frame)
    if region == nil then return nil end
    if type(text) ~= "string" then return nil end
    if not applyText(region, text) then return nil end
    return region
end

-- ── Materials ─────────────────────────────────────────────────────────────────
--
-- Nil where this build has no material module or no such surface; the caller then draws flat.
function ctl.surface(frame, name, opts)
    local material = UI.Material
    if type(material) ~= "table" or type(material.surface) ~= "function" then return nil end
    local ok, surface = pcall(material.surface, frame, name, opts)
    if not ok or type(surface) ~= "table" then return nil end
    return surface
end

-- `builder` names a `UI.Material` function: "fill", "ring", "pill", "lip", "wash" or "spinner".
function ctl.piece(builder, frame, opts)
    local material = UI.Material
    local build = type(material) == "table" and material[builder] or nil
    if type(build) ~= "function" then return nil end
    local ok, handle = pcall(build, frame, opts)
    if not ok or type(handle) ~= "table" then return nil end
    return handle
end

function ctl.recipe(name)
    local theme = themeTable()
    if not theme or type(theme.material) ~= "function" then return nil end
    local ok, recipe = pcall(theme.material, name)
    if not ok or type(recipe) ~= "table" then return nil end
    return recipe
end

-- Dark ink on a light plate casts no shadow.
function ctl.textShadow(region, on)
    local theme = themeTable()
    if not theme or type(theme.SetTextShadow) ~= "function" then return false end
    return (pcall(theme.SetTextShadow, region, on))
end

-- `bgTexture` and `borderArm` are for callers that only ask whether the frame has a ground or an
-- edge, however it was drawn.
function ctl.wear(frame, name)
    local surface = ctl.surface(frame, name)
    if surface == nil then return nil end
    frame.surface, frame._material = surface, name
    local fill = surface.parts.fill
    frame.bgTexture = fill and fill.regions[1] or nil
    frame.borderArm = frame._borderPath or (surface.parts.edge ~= nil and "ring") or nil
    return surface
end

-- ── UI.Frame ──────────────────────────────────────────────────────────────────
--
-- A named frame becomes a global, so pass `name` only where something looks the frame up.
-- `opts.material` names a theme surface; `opts.bg` and `opts.border` are the flat ground and edge
-- drawn without one.
function UI.Frame(parent, opts)
    opts = options(opts) or {}
    local frame, template = createNative(opts.kind or "Frame", parent, opts)
    if not frame then return nil end
    sizeFrame(frame, opts.width, opts.height)
    anchor(frame, opts.point)
    if type(opts.level) == "number" then call(frame, "SetFrameLevel", opts.level) end
    if type(opts.strata) == "string" then call(frame, "SetFrameStrata", opts.strata) end
    -- A frame in Blizzard's art already has its ground and edge.
    if not (opts.native and template ~= nil) then
        local surface = type(opts.material) == "string" and ctl.wear(frame, opts.material)
            or nil
        if surface == nil then
            frame.bgTexture = fillBackground(frame, opts.bg)
            if opts.border then
                frame.borderArm = applyThemeBorder(frame,
                    opts.border ~= true and opts.border or nil)
            end
        end
    end
    return frame
end

-- ── UI.Label ──────────────────────────────────────────────────────────────────
--
-- `SetKey` and `SetResolver` take trusted locale words; anything from disk goes through
-- `SetUntrusted`, which sanitizes it or shows nothing. A wrapping or untrusted label needs a
-- `width` or two horizontal anchors, or it runs over the game world.
local DEFAULT_WRAP_LINES = 2

-- Without an answer from the client, 1.2 times the type size.
local function lineHeightOf(region, token)
    local ok, height = call(region, "GetLineHeight")
    if ok and type(height) == "number" and height > 0 then return height end
    local theme = themeTable()
    local size = 12
    if theme and type(theme.font) == "function" then
        local fine, descriptor = pcall(theme.font, token or "body")
        if fine and type(descriptor) == "table" and type(descriptor.size) == "number" then
            size = descriptor.size
        end
    end
    return size * 1.2
end

local function capLines(region, lines, token)
    region._lineCap = lines
    if call(region, "SetMaxLines", lines) then return "maxLines" end
    call(region, "SetHeight", lines * lineHeightOf(region, token))
    call(region, "SetNonSpaceWrap", false)
    return "height"
end

-- Shared by every label: the state is on the region, so a label carries no closure of its own.

-- A refused untrusted value hides the cell, so every other setter has to show it again.
local function labelRevive(self)
    if not self._untrustedHidden then return false end
    self._untrustedHidden = nil
    return (call(self, "Show"))
end

local function labelRefresh(self)
    if self._resolver ~= nil then
        local ok, text = pcall(self._resolver)
        if not ok then return false end
        return applyText(self, text)
    end
    if self._key == nil then return false end
    return applyText(self, label(self._key, self._fallback))
end

local function labelSetKey(self, key, fallback)
    self._key, self._fallback, self._resolver = key, fallback, nil
    self._content = "label"
    self:Revive()
    return self:Refresh()
end

local function labelSetResolver(self, fn)
    self._resolver = type(fn) == "function" and fn or nil
    self._key, self._fallback = nil, nil
    self._content = "label"
    self:Revive()
    return self:Refresh()
end

-- Latched on what is on screen, not only on the last argument: a recycled cell that drew a number
-- in between must draw the same title again.
local function labelSetUntrusted(self, value, maxBytes)
    if self._content == "untrusted" and self._untrusted == value
        and self._untrustedBytes == maxBytes then
        return self._untrustedOk == true
    end
    self._untrusted, self._untrustedBytes = value, maxBytes
    self._key, self._resolver = nil, nil
    self._content = "untrusted"
    local ok = applyUntrusted(self, value, maxBytes, self._hideOnRefusal)
    self._untrustedOk = ok
    self._untrustedHidden = (not ok) and self._hideOnRefusal ~= false or nil
    return ok
end

-- Forgets the latch too, so the same string handed over after a clear is drawn.
local function labelClear(self)
    self._key, self._fallback, self._resolver = nil, nil, nil
    self._untrusted, self._untrustedBytes, self._untrustedOk = nil, nil, nil
    self._content = nil
    return applyText(self, nil)
end

local function labelRun(from, region, justify, width, wrap, r, g, b, a)
    if from < 1 and r ~= nil then
        reached = 1
        region:SetTextColor(r, g, b, a)
    end
    if from < 2 then
        reached = 2
        region:SetJustifyH(justify)
    end
    if from < 3 and width ~= nil then
        reached = 3
        region:SetWidth(width)
    end
    if from < 4 then
        reached = 4
        region:SetWordWrap(wrap)
    end
end

function UI.Label(parent, opts)
    opts = options(opts) or {}
    local region = createFontString(parent, opts.layer, opts.inherits)
    if not region then return nil end
    applyThemeFont(region, opts.font or "body")
    guarded(labelRun, region, opts.justify or "LEFT",
        type(opts.width) == "number" and opts.width or nil, opts.wrap and true or false,
        themeColor(opts.color or "text.hi"))
    if opts.wrap then
        local lines = tonumber(opts.maxLines) or DEFAULT_WRAP_LINES
        if lines < 1 then lines = 1 end
        capLines(region, math.floor(lines), opts.font or "body")
    end
    anchor(region, opts.point)

    region._key, region._fallback = opts.key, opts.fallback
    region._hideOnRefusal = opts.hideOnRefusal
    region.Revive, region.SetKey, region.SetResolver = labelRevive, labelSetKey, labelSetResolver
    region.Refresh, region.SetUntrusted, region.Clear = labelRefresh, labelSetUntrusted, labelClear
    -- A list's text cell changes its ink by row and lifts on a raised one.
    if opts.cell then
        region._inkToken = opts.color or "text.hi"
        region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised
    end

    if opts.key ~= nil then region:Refresh() end
    return region
end

-- ── UI.Panel ──────────────────────────────────────────────────────────────────
--
-- A `card` surface unless `opts.material` names another. A caller that states `bg` or `border` gets
-- that flat pair instead, and `false` means none.
function UI.Panel(parent, opts)
    opts = options(opts) or {}
    local bg, border, material = opts.bg, opts.border, opts.material
    if type(material) ~= "string" then
        material = (material == nil and bg == nil and not border) and "card" or nil
    end
    -- A build without the material module draws this flat pair.
    if bg == nil then bg = "bg.panel" end
    if border == nil and material ~= nil then border = "line.hard" end
    local frame = UI.Frame(parent, {
        kind = opts.kind, template = opts.template,
        width = opts.width, height = opts.height, point = opts.point,
        material = material, bg = bg or nil, border = border or nil,
        level = opts.level, strata = opts.strata,
    })
    if not frame then return nil end
    frame.padding = type(opts.padding) == "number" and opts.padding
        or themeSpace("md", 8)
    if opts.title ~= nil or opts.titleFallback ~= nil then
        frame.title = UI.Label(frame, {
            key = opts.title, fallback = opts.titleFallback,
            font = "head", color = "text.head",
            point = { "TOPLEFT", frame, "TOPLEFT", frame.padding, -frame.padding },
        })
    end

    function frame:SetTitle(key, fallback)
        if not self.title then return false end
        return self.title:SetKey(key, fallback)
    end

    return frame
end

-- ── UI.Value ──────────────────────────────────────────────────────────────────
--
-- A numeric cell. Money goes in a `UI.MoneyText`.
function UI.Value(parent, opts)
    opts = options(opts) or {}
    local region = UI.Label(parent, {
        layer = opts.layer, inherits = opts.inherits,
        font = opts.font or "num", color = opts.color or "text.hi",
        justify = opts.justify or "RIGHT", width = opts.width, point = opts.point,
    })
    if not region then return nil end

    -- A refused number shows the missing mark, never 0: "none" and "unreadable" are different
    -- facts.
    function region:SetNumber(value)
        if self._content == "number" and self._value == value then
            return self._valueOk == true
        end
        self._value = value
        self._content = "number"
        self:Revive()
        local number = tonumber(value)
        if number == nil or number ~= number then
            -- Drawing the mark is not success: the caller must not take a refusal for a value.
            self._valueOk = false
            applyText(self, UI.MONEY_MISSING)
            ctl.markMuted(self, true)
            return false
        end
        self._valueOk = true
        ctl.markMuted(self, false)
        -- `%.0f`, because `%d` goes through a 32-bit long on the Windows client. The second line
        -- drops the sign of a negative zero.
        local floored = math.floor(number)
        if floored == 0 then floored = 0 end
        return applyText(self, ("%.0f"):format(floored))
    end

    function region:SetRaw(value, maxBytes)
        ctl.markMuted(self, false)
        return self:SetUntrusted(value, maxBytes)
    end

    region.BindCount = ctl.bindCount
    region._inkToken = opts.color or "text.hi"
    region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised

    return region
end

-- ── UI.MoneyText ──────────────────────────────────────────────────────────────
--
-- Always full precision: a dropped coin can decide an undercut. Mode "table" is `UI.CompactMoney`'s
-- form, which lines up in a column.

-- Must match the coin escape that Bridge.lua's `coin` writes, with the space after every coin but
-- the last.
local LINE_COIN_TAIL = ":0:0:2:0|t ?"
local sizedTails = {}

local function numberFaceSize()
    local theme = themeTable()
    if theme and type(theme.font) == "function" then
        local ok, descriptor = pcall(theme.font, "num")
        if ok and type(descriptor) == "table" and type(descriptor.size) == "number" then
            return descriptor.size
        end
    end
    return 12
end

-- With the client's separator: "1.234" in German, "1234" in French.
local function groupGold(text)
    if type(BBB.GroupDigits) ~= "function" then return text end
    return BBB.GroupDigits(text)
end

-- A one-digit silver or copper count that follows a higher coin.
local LONE_LOWER_DIGIT = "|t(%d)|TInterface\\MoneyFrame\\"
local PADDED_LOWER_DIGIT = "|t0%1|TInterface\\MoneyFrame\\"
local COIN_THEN_DIGIT, SPACED_COIN_DIGIT = "|t(%d)", "|t %1"

-- A line money string in table form. A count after a higher coin takes two digits ("8g 05s 00c"),
-- so a column lines up. `unpadded` keeps the short form for a lone figure; `tight` sets each coin
-- against the next figure, for a narrow cell.
function UI.CompactMoney(text, size, unpadded, tight)
    if type(text) ~= "string" then return nil end
    if not text:find("|TInterface\\MoneyFrame\\", 1, true) then return text end
    local px = math.floor(tonumber(size) or numberFaceSize())
    local tail = sizedTails[px]
    if tail == nil then
        tail = (":%d:%d:2:0|t"):format(px, px)
        sizedTails[px] = tail
    end
    local out = text:gsub(LINE_COIN_TAIL, tail)
    if unpadded ~= true then out = out:gsub(LONE_LOWER_DIGIT, PADDED_LOWER_DIGIT) end
    if tight ~= true then out = out:gsub(COIN_THEN_DIGIT, SPACED_COIN_DIGIT) end
    -- The leading digits are the gold whenever a gold coin is present.
    if out:find("^%d%d%d%d") and out:find("GoldIcon", 1, true) then
        out = groupGold(out)
    end
    return out
end

-- The money column's width is measured from the most it must hold, 99,999g 99s 99c, in the number
-- face. Kept until the scale changes, which can change the face.
UI.MONEY_COLUMN_FLOOR = 96
local WORST_CASE_COPPER = 999999999
-- One entry per form (tight or not), beside the face it was measured in.
local moneyColumns = { [true] = {}, [false] = {} }
local moneyProbe = nil

-- Held here: the theme's listener registry is weak-keyed.
local moneyWidthListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "scale" then
            moneyColumns[true].width, moneyColumns[false].width = nil, nil
        end
    end,
}

-- A broadcast dresses every region before it tells any listener, so this already answers the new
-- face when a listener asks.
local function moneyProbeFace()
    if not moneyProbe or type(moneyProbe.GetFont) ~= "function" then return nil, nil end
    local ok, path, size = pcall(moneyProbe.GetFont, moneyProbe)
    if not ok then return nil, nil end
    return path, size
end

function UI.MoneyColumnWidth(tight)
    tight = tight == true
    -- Listeners hear a broadcast in no fixed order. One that lays itself out before the cache is
    -- dropped would keep the old face's width all session, so the cache answers only for the face
    -- it was measured in.
    local entry = moneyColumns[tight]
    if entry.width ~= nil then
        local path, size = moneyProbeFace()
        if path == entry.path and size == entry.size then return entry.width end
        entry.width = nil
    end
    local floorWidth = UI.MONEY_COLUMN_FLOOR
    if type(BBB.FormatMoneyIcons) ~= "function" then return floorWidth end
    if moneyProbe == nil then
        local host = createFrame("Frame")
        moneyProbe = host and createFontString(host, "OVERLAY") or false
        if moneyProbe then call(host, "Hide") end
    end
    if not moneyProbe then return floorWidth end
    applyThemeFont(moneyProbe, "num")
    local ok, line = pcall(BBB.FormatMoneyIcons, BBB, WORST_CASE_COPPER)
    if not ok or type(line) ~= "string" then return floorWidth end
    applyText(moneyProbe, UI.CompactMoney(line, nil, nil, tight))
    local measured = UI.TextWidth(moneyProbe, 0) + 2 * themeSpace("sm", 4)
    local width = math.ceil(measured)
    if width < floorWidth then width = floorWidth end
    entry.width = width
    entry.path, entry.size = moneyProbeFace()
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(moneyWidthListener) end
    return width
end

-- `FormatMoney` is also the validator: nil means the amount was refused.
function ctl.moneyString(region, copper)
    local text
    if region._icons and type(BBB.FormatMoneyIcons) == "function" then
        local ok, result = pcall(BBB.FormatMoneyIcons, BBB, copper)
        if ok and type(result) == "string" then text = result end
    end
    if text == nil and type(BBB.FormatMoney) == "function" then
        local ok, result = pcall(BBB.FormatMoney, BBB, copper)
        if ok and type(result) == "string" then text = result end
    end
    if text == nil then return nil end
    if region._moneyMode == "table" then
        text = UI.CompactMoney(text, ctl.coinSize(region), region._unpadded, region._tight)
            or text
    end
    return text
end

-- Never over the number face's size: a client drew coins named at the headline size about a third
-- too large, into the line under them.
function UI.CoinSize(size)
    -- Builds nothing: a bound cell asks on every bind.
    local theme = themeTable()
    local ok, cap = false, nil
    if theme and type(theme.fontSize) == "function" then ok, cap = pcall(theme.fontSize, "num") end
    if not ok or type(cap) ~= "number" then cap = numberFaceSize() end
    cap = math.floor(cap + 0.5)
    size = tonumber(size)
    if size == nil or size ~= size or size <= 0 then return cap end
    size = math.floor(size + 0.5)
    return size > cap and cap or size
end

-- Nil, for the number face's size, where the region cannot say its own.
function ctl.coinSize(region)
    local getFont = type(region) == "table" and region.GetFont or nil
    if type(getFont) ~= "function" then return nil end
    local ok, _, size = pcall(getFont, region)
    size = ok and tonumber(size) or nil
    if size == nil or size ~= size or size <= 0 then return nil end
    return UI.CoinSize(size)
end

function UI.MoneyText(parent, opts)
    opts = options(opts) or {}
    local region = UI.Label(parent, {
        layer = opts.layer, inherits = opts.inherits,
        font = opts.font or "num", color = opts.color or "text.hi",
        justify = opts.justify or "RIGHT", width = opts.width, point = opts.point,
    })
    if not region then return nil end
    region._icons = opts.icons ~= false
    region._moneyMode = opts.mode == "table" and "table" or "line"
    region._unpadded = opts.pad == false or nil
    region._tight = opts.tight == true or nil

    function region:SetCopper(copper)
        if self._content == "money" and self._copper == copper then
            return self._copperOk == true
        end
        self._copper = copper
        self._content = "money"
        self:Revive()
        local text = ctl.moneyString(self, copper)
        if text == nil then
            self._copperOk = false
            ctl.moneyMissing(self)
            return false
        end
        self._copperOk = true
        ctl.markMuted(self, false)
        return applyText(self, text)
    end

    -- A craft's profit can be a loss. The minus says so without help from a colour.
    function region:SetSignedCopper(copper)
        local n = tonumber(copper)
        if n == nil or n ~= n or n >= 0 then return self:SetCopper(copper) end
        if self._content == "signed" and self._copper == copper then
            return self._copperOk == true
        end
        self._content, self._copper = "signed", copper
        self:Revive()
        local text = ctl.moneyString(self, -n)
        if text == nil then
            self._copperOk = false
            ctl.moneyMissing(self)
            return false
        end
        self._copperOk = true
        ctl.markMuted(self, false)
        return applyText(self, "-" .. text)
    end

    function region:MoneyMode() return self._moneyMode end

    function region:SetTight(tight)
        tight = tight == true or nil
        if self._tight == tight then return false end
        self._tight = tight
        local content, copper = self._content, self._copper
        if content == "money" then
            self._content = nil
            self:SetCopper(copper)
        elseif content == "signed" then
            self._content = nil
            self:SetSignedCopper(copper)
        elseif content == "boundMoney" then
            self._content = nil
            self:BindCopper(copper)
        end
        return true
    end

    region.BindCopper = ctl.bindCopper
    region.SetUntrusted = ctl.moneyWords
    region._inkToken = opts.color or "text.hi"
    region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised

    return region
end

-- ── Binders that build no string ──────────────────────────────────────────────
--
-- For lists that repaint hundreds of figures a second: the client fills a constant format with
-- integers, so a changed value allocates nothing. Each falls back to its setter's string where
-- there is no `SetFormattedText`.

-- Kept, because `Theme.state` builds a table per call.
function ctl.mutedGlyph()
    local glyph = ctl.mutedGlyphText
    if glyph == nil then
        glyph = stateGlyph("muted")
        ctl.mutedGlyphText = glyph
    end
    return glyph
end

-- `text.low` is too faint on a raised (hovered or selected) row, so it lifts to `text.mid` there.
-- Only the change into or out of muted paints, so a colour the caller laid on a figure stands.
function ctl.cellInk(region)
    local token = region._muted and "text.low" or (region._inkToken or "text.hi")
    if token == "text.low" and region._raised then return "text.mid" end
    return token
end

function ctl.markMuted(region, muted)
    if (region._muted == true) == muted then return end
    region._muted = muted or nil
    paintText(region, ctl.cellInk(region))
end

-- The em dash every table shows for a figure that is missing or refused, never a zero. State marks
-- keep their ASCII hyphen.
UI.MONEY_MISSING = "\226\128\148"

function ctl.moneyMissing(region)
    applyText(region, UI.MONEY_MISSING)
    ctl.markMuted(region, true)
end

-- Words in a figure's place take the cell's own ink, whatever it drew before.
function ctl.moneyWords(self, value, maxBytes)
    ctl.markMuted(self, false)
    return labelSetUntrusted(self, value, maxBytes)
end

function ctl.cellSetInk(self, token)
    self._inkToken = type(token) == "string" and token or "text.hi"
    return paintText(self, ctl.cellInk(self))
end

-- Like `cellSetInk` for the first `count` of `cells`, which must already carry their `_inkToken`.
local function inkRun(from, cells, count)
    local token, r, g, b, a = nil, nil, nil, nil, nil
    for i = from + 1, count do
        local cell = cells[i]
        local own = ctl.cellInk(cell)
        if own ~= token then
            token = own
            r, g, b, a = themeColor(own)
        end
        reached = i
        if r ~= nil then cell:SetTextColor(r, g, b, a) end
    end
end

function UI.InkCells(cells, count)
    guarded(inkRun, cells, count)
end

-- `raised` means the row under the cell is hovered or selected.
function ctl.cellSetRaised(self, raised)
    raised = raised and true or nil
    if self._raised == raised then return false end
    self._raised = raised
    if self._muted or self._inkToken == "text.low" then paintText(self, ctl.cellInk(self)) end
    return true
end

-- Must draw exactly what `UI.CompactMoney(FormatMoneyIcons(c))` draws. One format per shape: copper
-- only, silver first, gold ungrouped, grouped once and grouped twice. An empty separator groups
-- nothing. A list that binds before `ctl.binderListener` hears a theme change keeps the old coin
-- size until it binds again.
ctl.MAX_COPPER = 10 ^ 12

function ctl.moneyFormatSet(size)
    local separator = BBB.DigitGroupSeparator()
    size = tonumber(size)
    local sets = ctl.moneyFormats
    if sets == nil then
        sets = {}
        ctl.moneyFormats = sets
    end
    local key = size and math.floor(size) or "num"
    local set = sets[key]
    if set ~= nil and set.separator == separator then return set end
    local px = size and math.floor(size) or math.floor(numberFaceSize())
    local function coinTail(denomination)
        return ("|TInterface\\MoneyFrame\\UI-%sIcon:%d:%d:2:0|t"):format(denomination, px, px)
    end
    local gold, silver, copper = coinTail("Gold"), coinTail("Silver"), coinTail("Copper")
    local group = separator:gsub("%%", "%%%%") .. "%.3d"
    local function shapes(lower, gap)
        lower = gap .. lower
        local tail = gold .. lower .. silver .. lower .. copper
        return {
            copper = "%d" .. copper,
            silver = "%d" .. silver .. lower .. copper,
            gold = "%d" .. tail,
            gold2 = "%d" .. group .. tail,
            gold3 = "%d" .. group .. group .. tail,
        }
    end
    set = { separator = separator, grouped = separator ~= "",
        padded = shapes("%.2d", " "), short = shapes("%d", " "),
        tightPadded = shapes("%.2d", ""), tightShort = shapes("%d", "") }
    sets[key] = set
    return set
end

-- Draws what `SetCopper` draws without building a string, and falls back to it where it cannot.
function ctl.bindCopper(self, copper)
    if self._moneyMode ~= "table" or not self._icons
        or type(BBB.FormatMoneyIcons) ~= "function" or type(BBB.GroupDigits) ~= "function"
        or type(BBB.DigitGroupSeparator) ~= "function" then
        return self:SetCopper(copper)
    end
    local set = ctl.moneyFormatSet(ctl.coinSize(self))
    if self._content == "boundMoney" and self._copper == copper and self._moneySet == set then
        return self._copperOk == true
    end
    self:Revive()
    local n = tonumber(copper)
    if n == nil or n ~= n or n < 0 or n > ctl.MAX_COPPER then
        self._content, self._copper, self._moneySet, self._copperOk =
            "boundMoney", copper, set, false
        ctl.moneyMissing(self)
        return false
    end
    ctl.markMuted(self, false)
    n = math.floor(n)
    local g = math.floor(n / 10000)
    local s = math.floor((n % 10000) / 100)
    local c = n % 100
    local shape
    if self._tight then
        shape = self._unpadded and set.tightShort or set.tightPadded
    else
        shape = self._unpadded and set.short or set.padded
    end
    local ok
    if g > 0 then
        if not set.grouped or g < 1000 then
            ok = applyFormatted(self, shape.gold, g, s, c)
        elseif g < 1000000 then
            ok = applyFormatted(self, shape.gold2, math.floor(g / 1000), g % 1000, s, c)
        else
            ok = applyFormatted(self, shape.gold3, math.floor(g / 1000000),
                math.floor(g / 1000) % 1000, g % 1000, s, c)
        end
    elseif s > 0 then
        ok = applyFormatted(self, shape.silver, s, c)
    else
        ok = applyFormatted(self, shape.copper, c)
    end
    if not ok then return self:SetCopper(copper) end
    self._content, self._copper, self._moneySet, self._copperOk = "boundMoney", copper, set, true
    return true
end

-- Four groups cover every count the client's 32-bit `%d` can print.
ctl.COUNT_LIMIT = 2 ^ 31

function ctl.countFormatSet()
    local separator = ""
    if type(BBB.GroupDigits) == "function" and type(BBB.DigitGroupSeparator) == "function" then
        separator = BBB.DigitGroupSeparator()
    end
    local set = ctl.countFormats
    if set ~= nil and set.separator == separator then return set end
    local group = separator:gsub("%%", "%%%%") .. "%.3d"
    set = { separator = separator, grouped = separator ~= "",
        "%d", "%d" .. group, "%d" .. group .. group, "%d" .. group .. group .. group }
    ctl.countFormats = set
    return set
end

function ctl.bindCount(self, value)
    local set = ctl.countFormatSet()
    if self._content == "count" and self._value == value and self._countSet == set then
        return self._valueOk == true
    end
    self:Revive()
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= ctl.COUNT_LIMIT then
        self._content, self._value, self._countSet, self._valueOk = "count", value, set, false
        applyText(self, UI.MONEY_MISSING)
        ctl.markMuted(self, true)
        return false
    end
    ctl.markMuted(self, false)
    n = math.floor(n)
    local ok
    if not set.grouped or n < 1000 then
        ok = applyFormatted(self, set[1], n)
    elseif n < 1000000 then
        ok = applyFormatted(self, set[2], math.floor(n / 1000), n % 1000)
    elseif n < 1000000000 then
        ok = applyFormatted(self, set[3], math.floor(n / 1000000),
            math.floor(n / 1000) % 1000, n % 1000)
    else
        ok = applyFormatted(self, set[4], math.floor(n / 1000000000),
            math.floor(n / 1000000) % 1000, math.floor(n / 1000) % 1000, n % 1000)
    end
    if not ok then
        local digits = ("%d"):format(n)
        if set.grouped then digits = BBB.GroupDigits(digits) end
        ok = applyText(self, digits)
    end
    self._content, self._value, self._countSet, self._valueOk = "count", value, set, ok
    return ok
end

-- A translation is used only while it holds exactly one conversion, `%d`: the formatter gets one
-- number.
function ctl.itemFallbackFormat()
    local fmt = label("UI_DASH_ITEM_FALLBACK", "Item %d")
    if ctl.itemFallbackSeen ~= fmt then
        ctl.itemFallbackSeen = fmt
        local conversions, plainD = 0, 0
        for conversion in fmt:gmatch("%%(.)") do
            if conversion ~= "%" then
                conversions = conversions + 1
                if conversion == "d" then plainD = plainD + 1 end
            end
        end
        ctl.itemFallbackOk = conversions == 1 and plainD == 1
    end
    if ctl.itemFallbackOk then return fmt end
    return nil
end

-- Held here: the theme's listener registry is weak-keyed.
ctl.binderListener = {
    OnThemeChanged = function()
        ctl.moneyFormats, ctl.mutedGlyphText = nil, nil
        ctl.qualityInks = {}
    end,
}
if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(ctl.binderListener) end

-- ── UI.AttachTooltip ──────────────────────────────────────────────────────────
--
-- `reasonFn` is a function, so a greyed control gives its reason of now, not of when it was built.
-- Leaving hides only our own tooltip: the shared `GameTooltip` may hold another addon's. The inks
-- below are the game's own for a control's tooltip, for a build without a theme.
ctl.TIP_TITLE = { 1, 1, 1 }
ctl.TIP_LINE = { 1, 0.82, 0 }
ctl.TIP_REASON = { 0.878, 0.639, 0.243 }
ctl.TIP_REFUSAL = { 1, 0.125, 0.125 }

function ctl.tipColor(token, floor)
    local r, g, b = themeColor(token)
    if r == nil then return floor[1], floor[2], floor[3] end
    return r, g, b
end

function ctl.tipRefused(owner)
    if type(owner) ~= "table" then return false end
    if owner._uiEnabled ~= nil then return owner._uiEnabled == false end
    local ok, enabled = call(owner, "IsEnabled")
    return ok and enabled == false
end

-- The shared reasons are fragments written to follow "because", so one that stands as its own line
-- needs a capital. Raises ASCII, accented Latin-1 and Cyrillic letters by their UTF-8 bytes and
-- leaves anything else.
function ctl.openOnCapital(text)
    local first, second = text:byte(1, 2)
    if first == nil then return text end
    if first >= 97 and first <= 122 then
        return string.char(first - 32) .. text:sub(2)
    end
    if second == nil then return text end
    if first == 0xC3 and second >= 0xA0 and second <= 0xBE and second ~= 0xB7 then
        return string.char(0xC3, second - 0x20) .. text:sub(3)
    end
    if first == 0xD0 and second >= 0xB0 and second <= 0xBF then
        return string.char(0xD0, second - 0x20) .. text:sub(3)
    end
    if first == 0xD1 and second >= 0x80 and second <= 0x8F then
        return string.char(0xD0, second + 0x20) .. text:sub(3)
    end
    if first == 0xD1 and second == 0x91 then
        return string.char(0xD0, 0x81) .. text:sub(3)
    end
    return text
end

function UI.OpenOnCapital(text)
    if type(text) ~= "string" then return nil end
    return ctl.openOnCapital(text)
end

-- Every tooltip line of ours is written here by role, so all of them wear the game's inks: `title`
-- white, `line` gold, `refusal` (why a control is greyed) red. `pair` is a label with a figure,
-- `note` adds to the line above it, and `reason` is a warning on a live control.
ctl.TIP_INDENT = "  "
ctl.TIP_ROLES = {
    title = { "tip.body", ctl.TIP_TITLE },
    line = { "tip.head", ctl.TIP_LINE },
    pair = { "text.mid", { 0.73, 0.71, 0.66 } },
    note = { "text.low", { 0.58, 0.56, 0.52 } },
    reason = { "tip.reason", ctl.TIP_REASON },
    refusal = { "tip.refusal", ctl.TIP_REFUSAL },
}

function UI.TooltipLine(tip, role, text, figure, indent)
    local ink = ctl.TIP_ROLES[role]
    if ink == nil or type(tip) ~= "table" or type(text) ~= "string" or text == "" then
        return false
    end
    if indent then text = ctl.TIP_INDENT .. text end
    local r, g, b = ctl.tipColor(ink[1], ink[2])
    if type(figure) == "string" and figure ~= "" and type(tip.AddDoubleLine) == "function" then
        local fr, fg, fb = ctl.tipColor("tip.body", ctl.TIP_TITLE)
        return (pcall(tip.AddDoubleLine, tip, text, figure, r, g, b, fr, fg, fb))
    end
    if type(tip.AddLine) ~= "function" then return false end
    return (pcall(tip.AddLine, tip, text, r, g, b, true))
end

-- `anchorFn(tip, owner)` places the tooltip and answers true; otherwise it opens to the owner's
-- right.
local function drawTooltip(tip, owner, caption, body, reasonFn, anchorFn)
    local placed = false
    if anchorFn ~= nil then
        local ok, done = pcall(anchorFn, tip, owner)
        placed = ok and done == true
    end
    if not placed then tip:SetOwner(owner, "ANCHOR_RIGHT") end
    UI.TooltipLine(tip, "title", caption)
    UI.TooltipLine(tip, "line", body)
    local why = reasonFn and reasonFn()
    if type(why) == "string" and why ~= "" then
        UI.TooltipLine(tip, ctl.tipRefused(owner) and "refusal" or "reason",
            ctl.openOnCapital(why))
    end
    tip:Show()
end

-- Hidden at once, as the client does for a control; its `FadeOut` is for the world cursor's
-- tooltip.
local function hideOurTooltip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        -- An owner the client keeps secret is not ours to hide.
        if ok and current ~= nil then
            current = BBB.PlainValue(current)
            if current == nil or current ~= owner then return end
        end
    end
    pcall(tip.Hide, tip)
end

function ctl.ownsTip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.GetOwner) ~= "function"
        or type(tip.IsShown) ~= "function" then
        return false
    end
    local okShown, shown = pcall(tip.IsShown, tip)
    if not okShown or BBB.PlainValue(shown) ~= true then return false end
    local ok, current = pcall(tip.GetOwner, tip)
    return ok and BBB.PlainValue(current) == owner
end

-- By its link where one is held, since an id names no particular version. Answers whether the
-- client took it.
function ctl.itemTip(owner, id, link)
    local tip = _G.GameTooltip
    if id == nil or type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return false end
    pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
    local shown = false
    if link ~= nil and type(tip.SetHyperlink) == "function" then
        shown = pcall(tip.SetHyperlink, tip, link)
    end
    if not shown and type(tip.SetItemByID) == "function" then
        shown = pcall(tip.SetItemByID, tip, id)
    end
    if not shown then return false end
    if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    return true
end

function UI.AttachTooltip(frame, opts)
    opts = options(opts)
    if type(frame) ~= "table" or not opts then return false end
    local wire = frame.HookScript or frame.SetScript
    if type(wire) ~= "function" then return false end
    local caption = opts.caption
    local captionKey, captionFallback = opts.captionKey, opts.captionFallback
    -- Resolved on each hover, because a control's caption can change.
    local captionFn = type(opts.captionFn) == "function" and opts.captionFn or nil
    -- The words on the control where `captionFn` heads the hover with others: said while they are cut.
    local wordsFn = type(opts.wordsFn) == "function" and opts.wordsFn or nil
    local bodyKey, bodyFallback = opts.bodyKey, opts.bodyFallback
    -- The locale scanner can read a resolver with its literal key inside, but not a key and
    -- fallback pair passed here.
    local bodyFn = type(opts.bodyFn) == "function" and opts.bodyFn or nil
    local reasonFn = type(opts.reasonFn) == "function" and opts.reasonFn or nil
    -- For a control near a screen edge.
    local anchorFn = type(opts.anchorFn) == "function" and opts.anchorFn or nil
    -- Draws nothing while there is no reason to give: it would only repeat the caption.
    local reasonOnly = opts.reasonOnly == true and reasonFn ~= nil
    local function show(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.SetOwner) ~= "function" or type(tip.AddLine) ~= "function"
            or type(tip.Show) ~= "function" then
            return
        end
        -- Even then, a press whose caption the client cut says it whole.
        local body
        if bodyFn ~= nil then
            local resolved, text = pcall(bodyFn)
            if resolved and type(text) == "string" then body = text end
        end
        if reasonOnly and (body == nil or body == "") and not ctl.captionCut(self) then
            local fine, why = pcall(reasonFn)
            if not fine or type(why) ~= "string" or why == "" then return end
        end
        local head = caption
        local cut = wordsFn ~= nil and self.caption ~= nil and ctl.pastWidth(self.caption)
        local headFn = cut and wordsFn or captionFn
        if head == nil and headFn ~= nil then
            local resolved, text = pcall(headFn)
            if resolved and type(text) == "string" then head = text end
        end
        if head == nil and captionKey ~= nil then
            head = label(captionKey, captionFallback)
        end
        if body == nil and (bodyKey ~= nil or bodyFallback ~= nil) then
            body = label(bodyKey, bodyFallback)
        end
        pcall(drawTooltip, tip, self, head, body, reasonFn, anchorFn)
    end
    local ok = pcall(wire, frame, "OnEnter", show)
    if not ok then return false end
    ctl.tooltipShow = ctl.tooltipShow or setmetatable({}, { __mode = "k" })
    ctl.tooltipShow[frame] = show
    return (pcall(wire, frame, "OnLeave", hideOurTooltip))
end

--- Draws `frame`'s open hover again after a press changed what it says. `under` draws it even where
--- the hover had nothing to say on entry.
function UI.RefreshTooltip(frame, under)
    local show = ctl.tooltipShow and ctl.tooltipShow[frame]
    local tip = _G.GameTooltip
    if show == nil or type(tip) ~= "table" then return false end
    local owned = false
    if type(tip.IsOwned) == "function" then
        local ok, answer = pcall(tip.IsOwned, tip, frame)
        owned = ok and BBB.PlainValue(answer) == true
    elseif type(tip.GetOwner) == "function" then
        local ok, owner = pcall(tip.GetOwner, tip)
        owned = ok and owner ~= nil and BBB.PlainValue(owner) == frame
    end
    if not owned and under ~= true then return false end
    return (pcall(show, frame))
end

-- ── UI.Button ─────────────────────────────────────────────────────────────────
--
-- The kinds are looks: primary, secondary and danger stand on a plate, ghost gets one under the
-- pointer, flat has only square grounds. `opts.material` names another surface, or false for none;
-- `border = false` makes a ghost a row its caller grounds. A caller that sets `OnClick` itself
-- plays `button:Sound()`.

local BUTTON_FILL = { primary = true, secondary = true, danger = true }

local BUTTON_TEXT = {
    primary = "accent.text",
    secondary = "text.hi",
    danger = "text.hi",
    ghost = "text.mid",
    flat = "text.mid",
}

ctl.KINDS = { primary = true, secondary = true, danger = true, ghost = true,
    flat = true }

ctl.PLATE = {
    primary = "plate.primary",
    secondary = "plate.secondary",
    danger = "plate.danger",
    ghost = "plate.ghost",
}

-- The greyed edge of a flat press whose builder drew it one (a dropdown's field).
ctl.EDGE_OFF = { flat = "line.soft" }

ctl.OFF_FILL = "fill.disabled"
ctl.OFF_TEXT = "text.disabled"
ctl.OFF_ALPHA = 0.7
-- A greyed ghost or flat press has no ground to step down to, so it fades whole. On Retail and WoW
-- Forever a greyed secondary or danger one fades too, or it would read brighter than the ghost
-- beside it. The primary never fades: it marks where the next action lands.
ctl.RECEDES = { ghost = true, flat = true }
ctl.RECEDES_FILLED = { secondary = true, danger = true }

function ctl.recedes(kind)
    return ctl.RECEDES[kind] == true
        or (BBB.FIRST_OPEN == true and ctl.RECEDES_FILLED[kind] == true)
end

-- `was` is the kind the press just left, which may have faded it.
function ctl.recedeGreyed(press, was)
    local recedes = ctl.recedes(press._kind)
    if not recedes and not (was ~= nil and ctl.recedes(was)) then return end
    call(press, "SetAlpha", (recedes and press._uiEnabled == false) and ctl.OFF_ALPHA or 1)
end

-- Both under sublevel 0, where callers draw selection marks, so a selected row under the pointer
-- keeps them.
local BUTTON_HOVER = { token = "bg.hover", sublevel = -2 }
ctl.PRESS = { token = "bg.active", sublevel = -1 }

ctl.OPEN_FADE_SECONDS = 0.12

-- Nil where the client makes no animation group; the region then appears at once.
function ctl.fadeIn(region, seconds)
    local ok, group = call(region, "CreateAnimationGroup")
    if not ok or type(group) ~= "table" then return nil end
    local made, alpha = call(group, "CreateAnimation", "Alpha")
    if not made or type(alpha) ~= "table" then return nil end
    call(alpha, "SetFromAlpha", 0)
    call(alpha, "SetToAlpha", 1)
    call(alpha, "SetDuration", seconds)
    call(alpha, "SetSmoothing", "OUT")
    call(group, "SetToFinalAlpha", true)
    return group
end

function ctl.playFade(region)
    local fade = region._fade
    if fade == nil then return end
    call(fade, "Stop")
    call(fade, "Play")
end

function ctl.sound(key)
    local play = UI.Sound
    if type(play) ~= "function" then return false end
    local ok, played = pcall(play, key)
    return ok and played == true
end

-- A press with no click shows no hover. Read at the pointer, because a click can be bound or taken
-- away after the build.
function ctl.clickable(button)
    local ok, click = call(button, "GetScript", "OnClick")
    return ok and click ~= nil
end

function ctl.pressState(self)
    if self._uiEnabled == false then return "disabled" end
    if self._held then return "press" end
    if self._hovered then return "hover" end
    return nil
end

-- The greyed ink wins, then the caller's own, then the one the surface names. The press's marks
-- follow its caption.
function ctl.inkPress(self)
    if self._native then return end
    local token, shadow = nil, true
    if self._uiEnabled == false then
        token = ctl.OFF_TEXT
    elseif not self._ownInk and self.surface ~= nil then
        token, shadow = self.surface:Ink()
    end
    token = token or self._textToken
    local caption = self.caption
    if caption ~= nil then
        if self._ink ~= token then
            self._ink = token
            paintText(caption, token)
        end
        if self._inkShadow ~= shadow then
            self._inkShadow = shadow
            ctl.textShadow(caption, shadow)
        end
    end
    local marks = self._marks
    if marks ~= nil then
        local markToken = self._uiEnabled ~= false and self._markToken or token
        if self._markInk ~= markToken then
            self._markInk = markToken
            for i = 1, #marks do ctl.inkMark(marks[i], markToken) end
        end
    end
end

function ctl.paintPress(self)
    local state = ctl.pressState(self)
    if self.surface ~= nil then
        self.surface:SetState(state)
    else
        local hover, press = self.hoverTexture, self.pressTexture
        if hover ~= nil then
            call(hover, (state == "hover" or state == "press") and "Show" or "Hide")
        end
        if press ~= nil then call(press, state == "press" and "Show" or "Hide") end
    end
    ctl.inkPress(self)
end

-- A control built on a press, such as a tab, sets its own painter.
function ctl.repaintPress(self)
    local paint = self._painter or ctl.paintPress
    paint(self)
end

-- One unit down and right while held, as the client's buttons do. A press with nothing to click, or
-- the chosen tab (`_pressStill`), stands still.
function ctl.pressOffset(self, clickable)
    local moves = clickable and not self._pressStill
    if self._pressMoves ~= moves then
        self._pressMoves = moves
        call(self, "SetPushedTextOffset", moves and 1 or 0, moves and -1 or 0)
    end
end

local function buttonHoverEnter(self)
    local clickable = ctl.clickable(self)
    ctl.pressOffset(self, clickable)
    self._hovered = (clickable and self:IsUIEnabled()) or nil
    ctl.repaintPress(self)
end

local function buttonHoverLeave(self)
    self._hovered, self._held = nil, nil
    ctl.repaintPress(self)
end

function ctl.pressDown(self)
    if not (ctl.clickable(self) and self:IsUIEnabled()) then return end
    self._held = true
    ctl.repaintPress(self)
end

function ctl.pressUp(self)
    if not self._held then return end
    self._held = nil
    ctl.repaintPress(self)
end

-- Made after the fill and before any caller's mark, so a client that draws by creation order agrees
-- with the sublevels.
function ctl.stateGround(frame, token, alpha, sublevel)
    local texture = createTexture(frame, "BACKGROUND")
    if not texture then return nil end
    call(texture, "SetDrawLayer", "BACKGROUND", sublevel)
    call(texture, "SetAllPoints", frame)
    if token ~= nil then paintTexture(texture, token, alpha) end
    call(texture, "Hide")
    return texture
end

local function hoverGround(frame)
    local texture = ctl.stateGround(frame, BUTTON_HOVER.token, nil, BUTTON_HOVER.sublevel)
    if not texture then return nil end
    frame.pressTexture = ctl.stateGround(frame, ctl.PRESS.token, nil, ctl.PRESS.sublevel)
    return texture
end

-- No mouse-up or leave reaches a hidden frame, so hiding puts a press back at rest.
function ctl.pressRest(self)
    if self._held == nil and self._hovered == nil then return end
    self._held, self._hovered = nil, nil
    ctl.repaintPress(self)
end

-- Hooked, so a caller's own scripts stay.
function ctl.wirePress(frame)
    local wire = type(frame.HookScript) == "function" and "HookScript" or "SetScript"
    call(frame, wire, "OnEnter", buttonHoverEnter)
    call(frame, wire, "OnLeave", buttonHoverLeave)
    call(frame, wire, "OnMouseDown", ctl.pressDown)
    call(frame, wire, "OnMouseUp", ctl.pressUp)
    call(frame, wire, "OnHide", ctl.pressRest)
end

-- A filled press without the material module: the flat ground and edge its plate's recipe names.
function ctl.flatPlate(frame, kind)
    local recipe = ctl.recipe(ctl.PLATE[kind])
    if recipe == nil then return end
    local greyed = frame._uiEnabled == false
    local off = (recipe.states or {}).disabled or {}
    local ground = greyed and (off.ground or ctl.OFF_FILL) or recipe.ground
    local edge = greyed and (off.flatEdge or recipe.flatEdge) or recipe.flatEdge
    if frame.bgTexture == nil then
        frame.bgTexture = fillBackground(frame, ground)
    else
        paintTexture(frame.bgTexture, ground)
    end
    if edge ~= nil then
        if frame.borderArm == nil then
            frame.borderArm = applyThemeBorder(frame, edge)
        else
            ctl.paintBorder(frame, edge)
        end
    end
end

local DEFAULT_BUTTON_HEIGHT = 22

-- The narrowest an `opts.fit` press gets.
UI.BUTTON_FIT_FLOOR = 64

-- The one text inset of every field and every off-centre caption, so their words line up.
function ctl.fieldInset()
    return themeSpace("md", 8)
end

-- `_captionRight` is room for something at the right edge, such as a dropdown's chevron.
function ctl.placeCaption(frame, region)
    local justify = frame._justify
    if justify ~= "LEFT" and justify ~= "RIGHT" then return false end
    local inset = ctl.fieldInset()
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "LEFT", frame, "LEFT", frame._captionLeft or inset, 0)
    local right = inset + (frame._captionRight or 0)
    call(region, "SetPoint", "RIGHT", frame, "RIGHT", -right, 0)
    call(region, "SetJustifyH", justify)
    return true
end

function UI.Button(parent, opts)
    opts = options(opts) or {}
    local frame, template = createNative("Button", parent, opts)
    if not frame then return nil end
    -- Before anything is measured: the template's own `OnShow` would resize the button.
    if template ~= nil then clearTemplateScripts(frame) end
    local kind = (type(opts.kind) == "string" and ctl.KINDS[opts.kind]) and opts.kind
        or "secondary"
    frame._kind = kind
    -- A native button keeps its art's height (32 for tabs, 22 for panel buttons): another height
    -- would crop the art, not resize it.
    local native = opts.native == true and template ~= nil
    frame._native = native
    -- `opts.size` is "sm", "md" or "lg".
    local height = opts.height
    if height == nil and type(opts.size) == "string" then
        height = ctl.control(opts.size, nil)
    end
    if native and height == nil then
        sizeFrame(frame, opts.width, nil)
    else
        sizeFrame(frame, opts.width, height or ctl.control("md", DEFAULT_BUTTON_HEIGHT))
    end
    anchor(frame, opts.point)
    frame._justify = type(opts.justify) == "string" and opts.justify or nil
    frame._captionLeft = tonumber(opts.captionLeft)
    frame._captionRight = tonumber(opts.captionRight) or 0
    -- A press that is a row of content names its own ink and font.
    frame._ownInk = type(opts.textColor) == "string"
    frame._textToken = (frame._ownInk and opts.textColor) or BUTTON_TEXT[kind] or "text.hi"
    frame._font = type(opts.font) == "string" and opts.font or "body"
    frame._filled = BUTTON_FILL[kind] == true
    if opts.sound == nil then
        frame._sound = "press"
    else
        frame._sound = type(opts.sound) == "string" and opts.sound or nil
    end
    if not native then
        -- A ghost with `border = false` is a row its caller grounds, so it gets no plate.
        local material = opts.material
        if material == nil and not (kind == "ghost" and opts.border == false) then
            material = ctl.PLATE[kind]
        end
        if type(material) == "string" and ctl.wear(frame, material) ~= nil
            and not frame._filled then
            frame.bgTexture = nil
        end
        if frame.surface == nil and material ~= false then
            -- No plate could be made: a filled kind keeps its recipe's flat ground and edge.
            if frame._filled then ctl.flatPlate(frame, kind) end
            frame.hoverTexture = hoverGround(frame)
        end
        ctl.wirePress(frame)
        -- The caption moves while held, as in every client button; a native template has its own
        -- offset.
        call(frame, "SetPushedTextOffset", 1, -1)
        frame._pressMoves = true
    end

    local caption = nil
    if type(frame.GetFontString) == "function" then
        local ok, region = pcall(frame.GetFontString, frame)
        if ok and type(region) == "table" then caption = region end
    end
    -- Blizzard's tab art is drawn for its own font and gold text, so a native caption keeps both.
    if caption and not native then
        applyThemeFont(caption, frame._font)
        ctl.placeCaption(frame, caption)
    end
    frame.caption = caption
    ctl.inkPress(frame)

    -- A button without a template has no caption region, and its `SetText` draws nothing, so one is
    -- made at the first word, which can come after the build. `_ownCaption` is for a client without
    -- `SetFontString`, where the word is written to the region itself.
    local function ensureCaption()
        if frame.caption ~= nil then return frame.caption end
        local region = createFontString(frame, "OVERLAY", nil)
        if region == nil then return nil end
        call(region, "SetJustifyH", "CENTER")
        call(region, "SetWordWrap", false)
        call(region, "SetPoint", "CENTER", frame, "CENTER", 0, 0)
        ctl.placeCaption(frame, region)
        -- A native button gets here only where its template had no font string, so there is no
        -- Blizzard font to keep. A word that arrives while the press is greyed is drawn greyed.
        applyThemeFont(region, frame._font)
        if not call(frame, "SetFontString", region) then
            frame._ownCaption = region
        end
        frame.caption = region
        if frame._native then
            paintText(region, frame._uiEnabled == false and ctl.OFF_TEXT or frame._textToken)
        else
            frame._ink, frame._inkShadow = nil, nil
            ctl.inkPress(frame)
        end
        return region
    end

    -- For UI/Confirm.lua, which writes its stage words through `applyText` rather than `Refresh`.
    function frame:EnsureCaption()
        if self.caption ~= nil then return self.caption end
        return ensureCaption()
    end

    frame._key, frame._fallback = opts.key, opts.fallback
    frame._captionId = opts.caption

    -- A button's own captions first; a sortable column head uses a column's id.
    function frame:Refresh()
        local text
        if self._captionId ~= nil then
            text = UI.ButtonCaption(self._captionId) or UI.ColumnLabel(self._captionId)
        end
        if text == nil and self._key ~= nil then
            text = label(self._key, self._fallback)
        end
        -- A resolver that raises or answers no string draws no word.
        if text == nil and self._wordsFn ~= nil then
            local ok, resolved = pcall(self._wordsFn)
            if ok and type(resolved) == "string" then text = resolved end
        end
        -- Words from disk or the client: a refused one draws no word, but the press stays on
        -- screen.
        if text == nil and self._untrustedText ~= nil then
            ensureCaption()
            local ok = applyUntrusted(self, self._untrustedText, self._untrustedBytes,
                false)
            if self._ownCaption ~= nil then
                applyUntrusted(self._ownCaption, self._untrustedText,
                    self._untrustedBytes, false)
            end
            if self._fit then self:FitWidth() end
            return ok
        end
        -- A press told it has no word must not keep its old one.
        if text == nil then
            if self.caption ~= nil then
                applyText(self, nil)
                if self._ownCaption ~= nil then applyText(self._ownCaption, nil) end
            end
            return false
        end
        ensureCaption()
        local placed = applyText(self, text)
        -- Without `SetFontString` the region was never joined to the button, so it needs the word
        -- too.
        if self._ownCaption ~= nil then
            placed = applyText(self._ownCaption, text)
        end
        if self._fit then self:FitWidth() end
        return placed
    end

    -- Any caller may ask for the width; only a `fit` press is resized.
    frame._fit = opts.fit == true
    frame._fitFloor = tonumber(opts.minWidth) or UI.BUTTON_FIT_FLOOR
    function frame:FitWidth()
        local pad = themeSpace("lg", 12)
        local ink = self.caption and UI.TextWidth(self.caption, 0) or 0
        local width = math.ceil((self._captionLeft or pad) + ink + pad
            + (self._captionRight or 0))
        if width < self._fitFloor then width = self._fitFloor end
        if self._fit then call(self, "SetWidth", width) end
        return width
    end

    function frame:SetCaption(id)
        self._captionId, self._key, self._fallback, self._wordsFn = id, nil, nil, nil
        self._untrustedText, self._untrustedBytes = nil, nil
        return self:Refresh()
    end

    function frame:SetKey(key, fallback)
        self._captionId, self._key, self._fallback, self._wordsFn = nil, key, fallback, nil
        self._untrustedText, self._untrustedBytes = nil, nil
        return self:Refresh()
    end

    function frame:SetUntrusted(value, maxBytes)
        self._captionId, self._key, self._fallback, self._wordsFn = nil, nil, nil, nil
        self._untrustedText, self._untrustedBytes = value, maxBytes
        if value == nil then self._untrustedText = nil end
        return self:Refresh()
    end

    -- For a caption with a figure in it ("Clear 2 older rows"). The caller's resolver holds the
    -- literal key, where the locale scanner reads it.
    function frame:SetWords(fn)
        self._captionId, self._key, self._fallback = nil, nil, nil
        self._untrustedText, self._untrustedBytes = nil, nil
        self._wordsFn = type(fn) == "function" and fn or nil
        return self:Refresh()
    end

    -- Greys the press, or offers it again for nil: a greyed control always has a reason. Takes a
    -- `REASON_TEXTS` id, or a key and its fallback.
    function frame:SetReason(idOrKey, fallback)
        self._reasonId = nil
        self._reasonKey, self._reasonFallback = nil, nil
        if idOrKey == nil then
            self:SetUIEnabled(true)
            return true
        end
        if fallback == nil and UI.ReasonText(idOrKey) ~= nil then
            self._reasonId = idOrKey
        else
            self._reasonKey, self._reasonFallback = idOrKey, fallback
        end
        self:SetUIEnabled(false)
        return true
    end

    function frame:Reason()
        if self._reasonId ~= nil then return UI.ReasonText(self._reasonId) end
        if self._reasonKey ~= nil then
            -- A reason with figures in it passes a resolver as its fallback.
            local fallback = self._reasonFallback
            if type(fallback) == "function" then
                local ok, text = pcall(fallback)
                if ok and type(text) == "string" then return text end
                fallback = nil
            end
            return label(self._reasonKey, fallback)
        end
        return nil
    end

    -- Not named `SetEnabled`: that would shadow the client's own method on this frame.
    function frame:SetUIEnabled(enabled)
        enabled = enabled and true or false
        self._uiEnabled = enabled
        if enabled then
            call(self, "Enable")
            self._reasonId, self._reasonKey = nil, nil
        else
            call(self, "Disable")
            self._hovered, self._held = nil, nil
        end
        -- `Disable` already greyed a native button with its template's own art.
        if self._native then return enabled end
        -- Latched: the confirm presses call this at every stage.
        if self._groundEnabled ~= enabled then
            self._groundEnabled = enabled
            ctl.recedeGreyed(self)
            if self._filled and self.surface == nil then ctl.flatPlate(self, self._kind) end
            -- An edge the builder drew on a flat press (a dropdown's field).
            if self._edge ~= nil then
                ctl.paintBorder(self, enabled and self._edge
                    or (ctl.EDGE_OFF[self._kind] or self._edge))
            end
        end
        ctl.repaintPress(self)
        return enabled
    end

    function frame:IsUIEnabled()
        return self._uiEnabled ~= false
    end

    -- Changes the kind in place, so a surface whose main action moves needs no hidden twin. Only
    -- between the filled kinds; any other press answers false.
    function frame:SetKind(nextKind)
        if type(nextKind) ~= "string" or not ctl.KINDS[nextKind] then return false end
        if self._kind == nextKind then return true end
        if self._native or not self._filled or not BUTTON_FILL[nextKind] then return false end
        local was = self._kind
        if self.surface == nil and self.bgTexture ~= nil then
            self._kind = nextKind
            ctl.flatPlate(self, nextKind)
            if not self._ownInk then self._textToken = BUTTON_TEXT[nextKind] or "text.hi" end
            ctl.recedeGreyed(self, was)
            ctl.repaintPress(self)
            return true
        end
        local surface = self.surface
        if surface == nil or self._material ~= ctl.PLATE[self._kind]
            or type(surface.SetRecipe) ~= "function" then
            return false
        end
        local name = ctl.PLATE[nextKind]
        local ok, worn = pcall(surface.SetRecipe, surface, name)
        if not ok or worn ~= true then return false end
        self._kind, self._material = nextKind, name
        if not self._ownInk then self._textToken = BUTTON_TEXT[nextKind] or "text.hi" end
        ctl.recedeGreyed(self, was)
        ctl.repaintPress(self)
        return true
    end

    function frame:Kind() return self._kind end

    function frame:Sound()
        if self._sound == nil or self._uiEnabled == false then return false end
        return ctl.sound(self._sound)
    end

    if type(opts.onClick) == "function" then
        call(frame, "SetScript", "OnClick", function(self, ...)
            -- Checked here again rather than trusted to the client's own disable.
            if not self:IsUIEnabled() then return end
            self:Sound()
            return opts.onClick(self, ...)
        end)
    end

    -- The client sends no `OnEnter` to a disabled button unless asked, and a greyed press must say
    -- why on hover.
    call(frame, "SetMotionScriptsWhileDisabled", true)
    if type(UI.AttachTooltip) == "function" then
        local tooltip = {
            -- `_wholeWords`: a caption its owner cut itself, said whole here.
            captionFn = function() return frame._wholeWords or frame:GetText() end,
            reasonFn = function() return frame:Reason() end,
        }
        if opts.tooltipKey ~= nil or opts.tooltipFallback ~= nil then
            tooltip.bodyKey, tooltip.bodyFallback = opts.tooltipKey, opts.tooltipFallback
        else
            tooltip.reasonOnly = true
            -- `_hintFn` is a body set after the build, such as a column's full title.
            tooltip.bodyFn = function()
                local hint = rawget(frame, "_hintFn")
                if type(hint) == "function" then return hint() end
                return nil
            end
        end
        UI.AttachTooltip(frame, tooltip)
    end

    frame:Refresh()
    if opts.enabled == false then
        frame:SetUIEnabled(false)
    else
        frame._uiEnabled = true
    end
    return frame
end

-- ── UI.Glyph ──────────────────────────────────────────────────────────────────
--
-- A mark from the addon's own atlas. Every caller keeps a fallback, since the atlas may lack the
-- name or the client refuse the file.
ctl.GLYPH_UNITS = 12
ctl.glyphCells = {}

-- `pixels` is the cell's size in physical pixels and picks the sheet, the largest when nil. Kept,
-- so a list binding a status builds no table.
function ctl.glyphCell(name, pixels)
    if type(name) ~= "string" then return nil end
    local theme = themeTable()
    local sheet = (theme and type(theme.glyphSheet) == "function")
        and theme.glyphSheet(pixels) or 0
    local cells = ctl.glyphCells[sheet]
    if cells == nil then
        cells = {}
        ctl.glyphCells[sheet] = cells
    end
    local cell = cells[name]
    if cell ~= nil then return cell or nil end
    local ok, found = false, nil
    if theme and type(theme.glyph) == "function" then
        ok, found = pcall(theme.glyph, name, pixels)
    end
    cell = (ok and type(found) == "table" and type(found.path) == "string") and found or false
    cells[name] = cell
    return cell or nil
end

-- The theme's loader asks for the smoothest filter the client takes.
local function loadGlyphFile(texture, path)
    local theme = themeTable()
    if theme and type(theme.loadGlyph) == "function" then
        local ok, loaded = pcall(theme.loadGlyph, texture, path)
        return ok and loaded == true
    end
    local ok, result = call(texture, "SetTexture", path)
    return ok and result ~= false
end

-- Latched on the name and the sheet, so binding the same mark again is cheap. Answers whether a
-- glyph shows.
function ctl.setGlyph(texture, name)
    local cut = ctl.pixelCut[texture]
    local pixels = cut ~= nil and cut.pixels or nil
    if texture._glyphName == name and texture._glyphPixels == pixels then
        return texture._glyphShown == true
    end
    local shown = ctl.pointGlyph(texture, name, pixels)
    call(texture, shown and "Show" or "Hide")
    return shown
end

-- Leaves visibility alone: a glyph its owner hid must stay hidden when it is cut again.
function ctl.pointGlyph(texture, name, pixels)
    texture._glyphName, texture._glyphPixels = name, pixels
    local cell = ctl.glyphCell(name, pixels)
    local shown = false
    if cell ~= nil then
        if texture._glyphPath ~= cell.path and loadGlyphFile(texture, cell.path) then
            texture._glyphPath = cell.path
        end
        shown = texture._glyphPath == cell.path
            and call(texture, "SetTexCoord", cell.left, cell.right, cell.top, cell.bottom)
            or false
    end
    texture._glyphShown = shown
    return shown
end

-- For a texture that switched to a client icon: the next `ctl.setGlyph` must load its sheet again.
function ctl.forgetGlyph(texture)
    texture._glyphName, texture._glyphPixels, texture._glyphShown = nil, nil, false
    texture._glyphPath = nil
end

function UI.SetGlyph(texture, name)
    if type(texture) ~= "table" then return false end
    return ctl.setGlyph(texture, name)
end

function UI.ForgetGlyph(texture)
    if type(texture) == "table" then ctl.forgetGlyph(texture) end
end

function ctl.tintGlyph(texture, token, alpha)
    local r, g, b, a = themeColor(token, texture)
    if r == nil then return false end
    local ok = call(texture, "SetVertexColor", r, g, b, alpha or a)
    if ok then ctl.recordPaint(texture, token, alpha, true) end
    return ok
end

function ctl.tintState(texture, state, hue)
    hue = hue or themeState(state)
    if hue == nil then return false end
    local ok = call(texture, "SetVertexColor", hue.r, hue.g, hue.b, 1)
    if ok then ctl.recordPaint(texture, nil, nil, true, state) end
    return ok
end

-- Cut down to whole physical pixels, but at least one, so it never outgrows the slot it was given.
-- Also answers the pixels in a unit, or nil.
function ctl.wholePixels(parent, units)
    local theme = themeTable()
    if theme and type(theme.pixelRatio) == "function" and type(theme.px) == "function" then
        local ok, ratio = pcall(theme.pixelRatio, parent)
        if ok and type(ratio) == "number" and ratio > 0 then
            local pixels = math.max(1, math.floor(units * ratio + 1e-6))
            local fine, size = pcall(theme.px, parent, pixels, ratio)
            if fine and type(size) == "number" and size > 0 then return size, ratio end
        end
    end
    return units
end

-- A size cut to whole pixels at one scale falls between them at the next, so each is cut again on a
-- scale change. Weak-keyed, and an entry names no frame, so it cannot keep its region alive.
ctl.pixelCut = setmetatable({}, { __mode = "k" })

local function regionParent(region)
    local ok, parent = call(region, "GetParent")
    if ok and type(parent) == "table" then return parent end
    return nil
end

-- Another number of pixels may need another glyph sheet.
local function applyCut(region, entry)
    local parent = regionParent(region)
    local size, ratio = ctl.wholePixels(parent, entry.units)
    if entry.w then call(region, "SetWidth", size) end
    if entry.h then call(region, "SetHeight", size) end
    local theme = themeTable()
    if theme and type(theme.glyphPixels) == "function" then
        local ok, pixels = pcall(theme.glyphPixels, parent, size, ratio)
        entry.pixels = ok and pixels or nil
    end
    if region._glyphName ~= nil and region._glyphPixels ~= entry.pixels then
        ctl.pointGlyph(region, region._glyphName, entry.pixels)
    end
    return size
end

-- `axes` is "wh", "w" or "h". Answers the size applied.
function ctl.cutToPixels(region, units, axes)
    local entry = { units = units, w = axes ~= "h", h = axes ~= "w" }
    ctl.pixelCut[region] = entry
    return applyCut(region, entry)
end

function ctl.recutPixels()
    local count = 0
    for region, entry in pairs(ctl.pixelCut) do
        applyCut(region, entry)
        count = count + 1
    end
    return count
end

ctl.pixelCutListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "scale" then ctl.recutPixels() end
    end,
}
if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(ctl.pixelCutListener) end

-- A nil `name` builds the texture hidden, for a mark that is named later. `size` is in units.
function UI.Glyph(parent, name, opts)
    opts = options(opts) or {}
    if ctl.glyphCell(name or "check") == nil then return nil end
    local texture = createTexture(parent, opts.layer or "ARTWORK")
    if not texture then return nil end
    -- Cut before the cell is named: the cut's pixels choose the sheet.
    ctl.cutToPixels(texture, tonumber(opts.size) or ctl.GLYPH_UNITS, "wh")
    if name ~= nil and not ctl.setGlyph(texture, name) then return nil end
    if opts.token ~= nil then ctl.tintGlyph(texture, opts.token, opts.alpha) end
    anchor(texture, opts.point)
    if name == nil then call(texture, "Hide") end
    return texture
end

-- The glyph of each state and of two task outcomes. `ok` and `done` differ, so the mark alone tells
-- ready from done. The ASCII marks remain for chat lines, tooltips and a missing atlas.
ctl.STATE_GLYPHS = { ok = "ok", warn = "warn", danger = "close", info = "info",
    muted = "minus", done = "check", skipped = "chevronRight" }
-- For an atlas without a mark for ready.
ctl.STATE_GLYPH_FALLBACK = { ok = "plus" }

function UI.StateGlyphName(state)
    if type(state) ~= "string" then return nil end
    local name = ctl.STATE_GLYPHS[state]
    local fallback = ctl.STATE_GLYPH_FALLBACK[state]
    if fallback ~= nil and ctl.glyphCell(name) == nil then return fallback end
    return name
end

-- The art fills about two thirds of its cell, so a cell a tenth over the type size draws the mark
-- at the height of a capital.
function ctl.markUnits(token)
    local size = 12
    local theme = themeTable()
    if theme and type(theme.font) == "function" then
        local ok, d = pcall(theme.font, token)
        if ok and type(d) == "table" and type(d.size) == "number" then size = d.size end
    end
    return size * 1.1
end

-- Centred on `region`, the ASCII mark it replaces, which keeps one line's height so that both hold
-- their place while it is empty. Hidden until `ctl.showStateMark` names a glyph.
function ctl.stateMark(parent, region, token, slot)
    if region == nil then return nil end
    local units = ctl.markUnits(token)
    if type(slot) == "number" and units > slot then units = slot end
    local theme = themeTable()
    if theme and type(theme.HoldLineHeight) == "function" then
        theme.HoldLineHeight(region, token)
    else
        call(region, "SetHeight", lineHeightOf(region, token))
    end
    return UI.Glyph(parent, nil, { size = units,
        point = { "CENTER", region, "CENTER", 0, 0 } })
end

-- The ASCII mark under a drawn glyph is emptied, not faded: on some clients `SetTextColor` brings
-- back what `SetAlpha` hid.
function ctl.markText(region, text)
    if region == nil then return end
    region._markText = text
    if region._markDrawn ~= true then applyText(region, text) end
end

function ctl.showStateMark(texture, region, name, shown)
    local drawn = false
    if texture ~= nil then
        if shown ~= false then drawn = ctl.setGlyph(texture, name) end
        call(texture, drawn and "Show" or "Hide")
    end
    if region ~= nil and region._markDrawn ~= drawn then
        region._markDrawn = drawn
        applyText(region, (not drawn) and region._markText or nil)
    end
    return drawn
end

function ctl.glyphMark(button, name, size)
    local glyph = UI.Glyph(button, name, { size = size })
    if glyph == nil then return nil end
    button._marks = button._marks or {}
    button._marks[#button._marks + 1] = glyph
    ctl.inkMark(glyph, button._uiEnabled == false and ctl.OFF_TEXT
        or (button._markToken or button._textToken or "text.hi"))
    return glyph
end

-- A press that is one glyph. It has no word, so its hover must say what it does: `tooltipFn`, or
-- `tooltipKey` and `tooltipFallback`.
function UI.IconButton(parent, opts)
    opts = options(opts) or {}
    local side = tonumber(opts.size) or ctl.control("md", DEFAULT_BUTTON_HEIGHT)
    local frame = UI.Button(parent, {
        kind = opts.kind or "ghost", width = side, height = side, point = opts.point,
        onClick = opts.onClick, enabled = opts.enabled,
        tooltipKey = opts.tooltipKey, tooltipFallback = opts.tooltipFallback,
    })
    if frame == nil then return nil end
    if type(opts.tooltipFn) == "function" then frame._hintFn = opts.tooltipFn end
    frame.glyph = ctl.glyphMark(frame, opts.glyph, tonumber(opts.glyphSize) or ctl.GLYPH_UNITS)
    if frame.glyph ~= nil then call(frame.glyph, "SetPoint", "CENTER", frame, "CENTER", 0, 0) end
    return frame
end

function ctl.inkMark(texture, token)
    if texture._glyphPath ~= nil then return ctl.tintGlyph(texture, token) end
    return paintTexture(texture, token)
end

-- A flat bar for where the atlas draws nothing; it takes the caption's ink, and the caller sizes
-- it.
function ctl.pressMark(button, layer)
    local texture = createTexture(button, layer or "ARTWORK")
    if not texture then return nil end
    button._marks = button._marks or {}
    button._marks[#button._marks + 1] = texture
    local token = button._uiEnabled == false and ctl.OFF_TEXT
        or (button._markToken or button._textToken or "text.hi")
    paintTexture(texture, token)
    return texture
end

-- The chevron, or where the atlas draws nothing, a wedge of four bars one unit high. Answers the
-- marks, top first.
ctl.DISCLOSURE_WIDTHS = { 8, 6, 4, 2 }
ctl.DISCLOSURE_GLYPH = 14

function ctl.disclosureMark(button, inset)
    local glyph = ctl.glyphMark(button, "chevronDown", ctl.DISCLOSURE_GLYPH)
    if glyph ~= nil then
        call(glyph, "SetPoint", "CENTER", button, "RIGHT",
            -(inset + ctl.DISCLOSURE_WIDTHS[1] / 2), 0)
        return { glyph }
    end
    local bars = {}
    local previous = nil
    for i = 1, #ctl.DISCLOSURE_WIDTHS do
        local bar = ctl.pressMark(button, "ARTWORK")
        if bar == nil then break end
        call(bar, "SetWidth", ctl.DISCLOSURE_WIDTHS[i])
        call(bar, "SetHeight", 1)
        if previous == nil then
            -- 2 is half of the wedge's four rows, so it stands centred.
            call(bar, "SetPoint", "TOPRIGHT", button, "RIGHT", -inset, 2)
        else
            call(bar, "SetPoint", "TOP", previous, "BOTTOM", 0, 0)
        end
        bars[#bars + 1] = bar
        previous = bar
    end
    return bars
end

local DEFAULT_ICON_SIZE = 18

-- Desaturated, then tinted, so client icons of different styles read as one set. A nil token gives
-- an icon its own colours back.
function UI.TintIcon(texture, token)
    if type(texture) ~= "table" then return false end
    if texture._tintToken == token then return texture._tinted == true end
    texture._tintToken = token
    if token == nil then
        call(texture, "SetDesaturated", false)
        texture._tinted = call(texture, "SetVertexColor", 1, 1, 1, 1)
        return texture._tinted
    end
    local r, g, b = themeColor(token)
    if r == nil then
        texture._tinted = false
        return false
    end
    call(texture, "SetDesaturated", true)
    texture._tinted = call(texture, "SetVertexColor", r, g, b, 1)
    return texture._tinted
end

-- A do-block, for Lua 5.1's limit of 200 locals in one chunk.
do
-- ── UI.TabBar ─────────────────────────────────────────────────────────────────
--
-- A native tab shows its selected state by toggling its template's own textures, never through
-- `PanelTemplates_SetTab`; the modern and Classic templates name them differently. `caption` marks
-- the set whose caption moves with the art, `middles` the pieces whose width we set.
local NATIVE_TAB_ACTIVE_SETS = {
    { "LeftActive", "MiddleActive", "RightActive", caption = true },
    { "LeftDisabled", "MiddleDisabled", "RightDisabled", caption = false,
        middles = { "Middle", "MiddleDisabled" } },
}
local NATIVE_TAB_IDLE = { "Left", "Middle", "Right" }

local function showTabArt(button, names, shown)
    local touched = 0
    for i = 1, #names do
        local texture = button[names[i]]
        if type(texture) == "table" then
            if call(texture, shown and "Show" or "Hide") then touched = touched + 1 end
        end
    end
    return touched
end

-- The caption moves with the art, as in Blizzard's `PanelTemplates_SelectTab`: +2 idle and -3
-- selected for a bottom tab, -8 and -4 for a top one, unless the template's own fields say
-- otherwise.
local function placeNativeTabCaption(button, active)
    local region = button.caption
    if type(region) ~= "table" then region = button.Text end
    if type(region) ~= "table" then return false end
    local x, y
    if active then
        x = tonumber(button.selectedTextX) or 0
        y = tonumber(button.selectedTextY) or -3
        if button.isTopTab then y = -y - 7 end
    else
        x = tonumber(button.deselectedTextX) or 0
        y = tonumber(button.deselectedTextY) or 2
        if button.isTopTab then y = -y - 6 end
    end
    call(region, "ClearAllPoints")
    return (call(region, "SetPoint", "CENTER", button, "CENTER", x, y))
end

-- True where the template drew the selected state, so the caller need not.
function paintNativeTab(button, active)
    for i = 1, #NATIVE_TAB_ACTIVE_SETS do
        local set = NATIVE_TAB_ACTIVE_SETS[i]
        if showTabArt(button, set, active) > 0 then
            showTabArt(button, NATIVE_TAB_IDLE, not active)
            if set.caption then placeNativeTabCaption(button, active) end
            return true
        end
    end
    return false
end

local function nativeTabSet(button)
    for i = 1, #NATIVE_TAB_ACTIVE_SETS do
        local set = NATIVE_TAB_ACTIVE_SETS[i]
        if button[set[1]] ~= nil then return set end
    end
    return nil
end

-- `PanelTemplates_TabResize` sized the Classic tab's middle pieces while the button had no caption,
-- so they arrive 0 wide. This is its arithmetic over our own textures.
local function fitNativeTabArt(button, width)
    local set = nativeTabSet(button)
    if set == nil or set.middles == nil then return false end
    width = tonumber(width)
    if width == nil then
        local _, measured = call(button, "GetWidth")
        width = tonumber(measured)
    end
    if width == nil or width <= 0 then return false end
    local _, side = call(button.Left, "GetWidth")
    side = tonumber(side)
    if side == nil then return false end
    local middle = math.max(width - (2 * side), 1)
    local fitted = false
    for i = 1, #set.middles do
        local piece = button[set.middles[i]]
        if type(piece) == "table" and call(piece, "SetWidth", middle) then fitted = true end
    end
    if type(button.HighlightTexture) == "table" then
        call(button.HighlightTexture, "SetWidth", width)
    end
    return fitted
end

local function armNativeTabArt(button)
    local set = nativeTabSet(button)
    if set == nil or set.middles == nil then return false end
    call(button, "SetScript", "OnSizeChanged", function(self, width)
        fitNativeTabArt(self, width)
    end)
    fitNativeTabArt(button)
    return true
end

-- The chosen tab takes the tone of the surface it opens into, with a mark along its top, and breaks
-- the bar's rule, which runs under the idle ones. `opts.ground` names that surface's tone; the bar
-- then draws no rule, since the surface's own edge is the line.
ctl.TAB_FIT_FLOOR = 48

function ctl.tabMark(button)
    local mark = ctl.rule(button, "ARTWORK", nil, "h", ctl.mark(2))
    if not mark then return nil end
    local recipe = ctl.recipe(button._material)
    local inset = recipe and tonumber(recipe.radius) or 0
    call(mark, "SetPoint", "TOPLEFT", button, "TOPLEFT", inset, 0)
    call(mark, "SetPoint", "TOPRIGHT", button, "TOPRIGHT", -inset, 0)
    ctl.clearPaint(mark)
    return mark
end

-- An idle tab's stretch of the bar's rule.
function ctl.tabFoot(button)
    local foot = ctl.rule(button, "ARTWORK", "line.hard", "h")
    if not foot then return nil end
    call(foot, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    call(foot, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    return foot
end

function ctl.paintTab(button)
    local enabled = button:IsUIEnabled()
    local active = button._tabActive == true
    local surface = button.surface
    if surface ~= nil then
        local state = active and "selected" or ((enabled and button._hovered) and "hover" or nil)
        surface:SetState(state)
        -- The tone of the surface the bar opens into, where its owner named one.
        local fill = surface.parts.fill
        if fill ~= nil then
            local recipe = surface.recipe
            local own = state ~= nil and recipe.states and recipe.states[state] or nil
            local ground = (active and button._tabGround) or (own and own.ground)
                or recipe.ground
            if fill.token ~= ground then fill:Paint(ground) end
        end
    end
    if button.selection then
        if active then
            paintTexture(button.selection, "select.mark")
        else
            ctl.clearPaint(button.selection)
        end
    end
    if button.foot then
        call(button.foot, (active or button._tabGround ~= nil) and "Hide" or "Show")
    end
    local token = button._textToken
    if not enabled then
        token = ctl.OFF_TEXT
    elseif surface ~= nil then
        token = surface:Ink() or token
    elseif button._hovered then
        token = "text.hi"
    end
    if button.caption and button._ink ~= token then
        button._ink = token
        paintText(button.caption, token)
    end
end

-- `_words` is what a changing tab reads now, used only while the row holds the width of its widest
-- word.
function ctl.tabCaption(button)
    local own = button._own
    if own == nil then return nil end
    if own.id ~= nil then return UI.ButtonCaption(own.id) or UI.ColumnLabel(own.id) end
    return label(own.key, own.fallback)
end

function ctl.tabWord(button)
    if button._keepsWidest and button._words ~= nil then
        local ok, text = pcall(button._words)
        if ok and type(text) == "string" and text ~= "" then return text end
    end
    return ctl.tabCaption(button)
end

-- The badge takes no room: it stands after the word where the tab has width to spare, else on the
-- top corner, high enough to clear the word's last letter.
ctl.TAB_BADGE = 10

function ctl.placeTabBadge(button)
    for _, mark in ipairs({ button.badge or false, button.spinner or false }) do
        if mark then
            mark = mark.frame or mark
            call(mark, "ClearAllPoints")
            if button._keepsWidest and button.caption ~= nil then
                call(mark, "SetPoint", "LEFT", button.caption, "RIGHT", themeSpace("sm", 4), 0)
            else
                -- Past the tab's edge on purpose, so it counts as decoration and not as layout.
                mark._decoration = true
                if button.badgeMark ~= nil then button.badgeMark._decoration = true end
                call(mark, "SetPoint", "TOPRIGHT", button, "TOPRIGHT", 1, 4)
            end
        end
    end
end

-- "busy" turns where the client can animate; "paused" is the same mark standing still.
function ctl.drawTabBadge(button, state)
    local waiting = state == "busy" or state == "paused"
    if state == "busy" and button.spinner == nil then
        local spinner = ctl.piece("spinner", button, { size = ctl.TAB_BADGE, token = "accent" })
        local turns = spinner ~= nil and spinner.frame ~= nil and spinner.group ~= nil
        if spinner ~= nil and not turns then spinner:Hide() end
        button.spinner = turns and spinner or false
    end
    local turning = state == "busy" and button.spinner ~= false
    if button.spinner then button.spinner:SetShown(turning) end
    local still = state ~= nil and not turning
    if button.badge == nil and still then
        button.badge = UI.Label(button, { font = "small", width = ctl.TAB_BADGE,
            justify = "CENTER" })
        button.badgeMark = ctl.stateMark(button, button.badge, "small", ctl.TAB_BADGE)
    end
    if button.badge ~= nil then
        ctl.markText(button.badge, still and stateGlyph(waiting and "info" or state) or nil)
        ctl.showStateMark(button.badgeMark, button.badge,
            waiting and "spinner" or UI.StateGlyphName(state), still)
        call(button.badge, still and "Show" or "Hide")
        local hue = still and not waiting and themeState(state) or nil
        if hue ~= nil then
            call(button.badge, "SetTextColor", hue.r, hue.g, hue.b, 1)
            if button.badgeMark ~= nil then ctl.tintState(button.badgeMark, state, hue) end
        elseif still then
            paintText(button.badge, "accent")
            if button.badgeMark ~= nil then ctl.tintGlyph(button.badgeMark, "accent") end
        end
    end
    ctl.placeTabBadge(button)
    return true
end

-- By the measure the layouts place words with.
function ctl.pastWidth(caption)
    local ok, width = call(caption, "GetWidth")
    return ok and type(width) == "number" and width > 0 and UI.TextWidth(caption, 0) > width + 0.5
end

function ctl.captionCut(button)
    local caption = button.caption
    if caption == nil then return false end
    local ok, cut = call(caption, "IsTruncated")
    if ok and type(cut) == "boolean" then return cut end
    return ctl.pastWidth(caption)
end

-- As the client's own tabs do. A greyed tab's tooltip already says its word whole.
function ctl.tabEnter(button)
    if not button:IsUIEnabled() or not ctl.captionCut(button) then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    pcall(drawTooltip, tip, button, button:GetText(), nil, nil)
end

function ctl.dropOwnedTip(owner)
    local tip = _G.GameTooltip
    local ok, current = call(tip, "GetOwner")
    if ok and current ~= nil and owner ~= nil and BBB.PlainValue(current) == owner then
        call(tip, "Hide")
    end
end

-- A copy of `ids`, or nil unless it holds each id of `order` exactly once.
function ctl.permutation(order, ids)
    if type(ids) ~= "table" then return nil end
    local want, n, count = {}, #order, 0
    for i = 1, n do want[order[i]] = true end
    for _ in pairs(ids) do count = count + 1 end
    if count ~= n then return nil end
    local out = {}
    for i = 1, n do
        local id = ids[i]
        if id == nil or not want[id] then return nil end
        want[id] = nil
        out[i] = id
    end
    return out
end

function UI.TabBar(parent, opts)
    opts = options(opts) or {}
    local tabs = type(opts.tabs) == "table" and opts.tabs or nil
    if not tabs or #tabs == 0 then return nil end
    local height = themeRow(opts.size == "sm" and "compact" or "header", 22)
    local frame = UI.Frame(parent, {
        width = opts.width, height = height, point = opts.point,
    })
    if not frame then return nil end
    frame.tabs = {}
    frame.order = {}
    -- The tabs that were told a widest word (`SetTabWords`).
    frame._told = {}
    local nativeTabs = opts.native == true
        and templateCandidates(opts.tabTemplates) ~= nil

    local gap = themeSpace("sm", 4)
    local x = 0
    local themed = false
    for i = 1, #tabs do
        local spec = tabs[i]
        if type(spec) == "table" and spec.id ~= nil then
            local width = type(spec.width) == "number" and spec.width
                or (type(opts.tabWidth) == "number" and opts.tabWidth) or 96
            local button = UI.Button(frame, {
                -- A native tab whose templates all failed wears the tab plate too.
                kind = "flat", material = "tab", width = width,
                -- A native tab keeps its template's height.
                height = (not nativeTabs) and height or nil,
                native = nativeTabs or nil, templates = opts.tabTemplates,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", frame, "TOPLEFT", x, 0 },
                -- The bar plays the sound itself, and only for a newly chosen tab.
                sound = false,
                onClick = function()
                    if frame._selected ~= spec.id then ctl.sound("tab") end
                    frame:Select(spec.id)
                end,
            })
            if button then
                button._tabId = spec.id
                -- A tab in Blizzard's art shows its selection itself.
                if not button._native then
                    button._painter = ctl.paintTab
                    button._tabGround = type(opts.ground) == "string" and opts.ground or nil
                    button.selection = ctl.tabMark(button)
                    button.foot = ctl.tabFoot(button)
                    -- Bounded, so the client cuts a word too long for a tab of a stated width.
                    local word = (not opts.fit) and button:EnsureCaption() or nil
                    if word ~= nil then
                        local inset = themeSpace("sm", 4)
                        call(word, "ClearAllPoints")
                        call(word, "SetPoint", "LEFT", button, "LEFT", inset, 0)
                        call(word, "SetPoint", "RIGHT", button, "RIGHT", -inset, 0)
                    end
                    ctl.hookScript(button, "OnEnter", ctl.tabEnter)
                    themed = true
                else
                    armNativeTabArt(button)
                end
                frame.tabs[spec.id] = button
                frame.order[#frame.order + 1] = spec.id
                x = x + width + gap
            end
        end
    end
    if #frame.order == 0 then return nil end

    -- The rule shows between and past the tabs. It is made either way and hidden while the bar
    -- names the surface it opens into.
    if themed then
        frame.rule = ctl.rule(frame, "BORDER", "line.hard", "h")
        if frame.rule then
            call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.rule, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
            if type(opts.ground) == "string" then call(frame.rule, "Hide") end
        end
    end

    -- Changes the surface the bar opens into; nil goes back to the one it was built with.
    function frame:SetGround(token)
        local ground = type(token) == "string" and token
            or (type(opts.ground) == "string" and opts.ground) or nil
        for i = 1, #self.order do
            local button = self.tabs[self.order[i]]
            if not button._native and button._tabGround ~= ground then
                button._tabGround = ground
                ctl.paintTab(button)
            end
        end
        if self.rule then call(self.rule, ground ~= nil and "Hide" or "Show") end
        return ground
    end

    -- `opts.fit` makes each tab as wide as its word, and a hidden tab takes no room. In a row wider
    -- than `opts.room` the padding shrinks first; with `opts.wrap` the minimum width goes next, and
    -- then the tabs fold into more rows. No word is ever cut.
    local function tabWidth(button, pad, floor)
        if button._native then
            local fine, measured = call(button, "GetWidth")
            return (fine and tonumber(measured)) or 0
        end
        local ink = (button._keepsWidest and button._widestInk) or button._plainInk
            or (button.caption and UI.TextWidth(button.caption, 0)) or 0
        return math.max(floor, math.ceil(ink + 2 * pad))
    end

    -- The ruler keeps no text after a reading, because a walk over the frames would find the word.
    local function inkOf(text)
        if type(text) ~= "string" or text == "" then return 0 end
        if frame._ruler == nil then
            frame._ruler = UI.Label(frame, { font = "body", hideOnRefusal = false }) or false
            if frame._ruler then call(frame._ruler, "Hide") end
        end
        if not frame._ruler then return 0 end
        applyText(frame._ruler, text)
        local ink = UI.TextWidth(frame._ruler, 0)
        applyText(frame._ruler, nil)
        return ink
    end

    -- The width on one line, then the rows it folds into inside `room` and the widest of them.
    local function rowWidth(self, pad, floor, room)
        local total, placed, rows, left, widest = 0, 0, 1, 0, 0
        for i = 1, #self.order do
            local button = self.tabs[self.order[i]]
            local ok, visible = call(button, "IsShown")
            if not ok or visible ~= false then
                local width = tabWidth(button, pad, floor)
                if placed > 0 then total = total + gap end
                total = total + width
                if room ~= nil and left > 0 and left + gap + width > room then
                    rows, left = rows + 1, width
                else
                    left = left + (left > 0 and gap or 0) + width
                end
                if left > widest then widest = left end
                placed = placed + 1
            end
        end
        return total, rows, widest
    end

    local function fitRow(self)
        local md, sm, floor = themeSpace("md", 8), themeSpace("sm", 4), ctl.TAB_FIT_FLOOR
        local room = opts.room
        if not opts.fit or room == nil then return md, floor, nil, 1 end
        if type(room) == "function" then
            local ok, answer = pcall(room)
            room = ok and answer or nil
        end
        room = tonumber(room)
        if room == nil or rowWidth(self, md, floor) <= room then return md, floor, nil, 1 end
        if not opts.wrap or rowWidth(self, sm, floor) <= room then return sm, floor, nil, 1 end
        if rowWidth(self, sm, 0) <= room then return sm, 0, nil, 1 end
        local _, loose, widest = rowWidth(self, md, floor, room)
        local _, tight = rowWidth(self, sm, floor, room)
        if loose <= tight and widest <= room then return md, floor, room, loose end
        return sm, floor, room, tight
    end

    -- The padding, the minimum width and the room to fold in (nil for one row).
    function frame:TabFit()
        local pad, floor, fold = fitRow(self)
        return pad, floor, fold
    end

    -- A tab holds the width of its widest word only where that costs the bar no extra row; tabs
    -- that yield are tried last.
    local function holdTold(self)
        local told = self._told
        if #told == 0 then return end
        for _, button in ipairs(told) do
            local ok, text = pcall(button._widest)
            button._keepsWidest = nil
            button._plainInk = inkOf(ctl.tabCaption(button))
            button._widestInk = math.max(button._plainInk, inkOf(ok and text or nil))
        end
        local _, _, _, lines = fitRow(self)
        for _, yields in ipairs({ false, true }) do
            for _, button in ipairs(told) do
                if (button._yields == true) == yields then
                    button._keepsWidest = true
                    local _, _, _, now = fitRow(self)
                    if now > lines then button._keepsWidest = nil end
                end
            end
        end
    end

    function frame:TabPadding()
        return (self:TabFit())
    end

    -- From the last layout: the rows, their height together and the widest one.
    function frame:Rows()
        local rows = self._rows or 1
        return rows, rows * height + (rows - 1) * gap, self._rowWidth or 0
    end

    function frame:Layout()
        holdTold(self)
        local pad, floor, fold = self:TabFit()
        local left, top, rows, widest = 0, 0, 1, 0
        for i = 1, #self.order do
            local button = self.tabs[self.order[i]]
            local ok, visible = call(button, "IsShown")
            if not ok or visible ~= false then
                local width
                if opts.fit and not button._native then
                    width = tabWidth(button, pad, floor)
                    call(button, "SetWidth", width)
                else
                    local fine, measured = call(button, "GetWidth")
                    width = (fine and tonumber(measured)) or 0
                end
                if fold ~= nil and left > 0 and left + gap + width > fold then
                    if left > widest then widest = left end
                    rows, left, top = rows + 1, 0, top + height + gap
                elseif left > 0 then
                    left = left + gap
                end
                -- A native tab keeps the place it was built at.
                if not button._native then
                    call(button, "ClearAllPoints")
                    call(button, "SetPoint", "TOPLEFT", self, "TOPLEFT", left, -top)
                end
                left = left + width
            elseif opts.fit and not button._native then
                -- Sized while hidden too, so it has the row's padding when it is shown.
                call(button, "SetWidth", tabWidth(button, pad, floor))
            end
        end
        if left > widest then widest = left end
        self._rows, self._rowWidth = rows, widest
        if opts.fit then call(self, "SetWidth", widest) end
        if opts.wrap then call(self, "SetHeight", rows * height + (rows - 1) * gap) end
        for _, button in ipairs(self._told) do
            button:Refresh()
            ctl.placeTabBadge(button)
        end
        return widest
    end

    -- For a tab whose word changes while it stands, such as a percentage: `words` answers it now
    -- and `widest` the widest it will ever be, so a change moves no other tab. Where that width
    -- would cost the bar another row, the tab shows its own caption instead; one that `yields`
    -- gives way first.
    function frame:SetTabWords(id, words, widest, yields)
        local button = self.tabs[id]
        if button == nil or button._native then return false end
        if yields ~= nil then button._yields = yields == true end
        button._words = type(words) == "function" and words or nil
        local first = button._widest == nil
        if first and type(widest) ~= "function" then return false end
        if type(widest) == "function" then button._widest = widest end
        if not first then return button:Refresh() end
        button._own = { id = button._captionId, key = button._key, fallback = button._fallback }
        self._told[#self._told + 1] = button
        button:SetWords(function() return ctl.tabWord(button) end)
        self:Layout()
        return true
    end

    function frame:HoldsWidest(id)
        local button = self.tabs[id]
        return button ~= nil and button._keepsWidest == true
    end

    -- False, and nothing moves, unless `ids` holds each tab exactly once.
    function frame:SetOrder(ids)
        local order = ctl.permutation(self.order, ids)
        if order == nil then return false end
        self.order = order
        self:Layout()
        return true
    end

    -- A hidden tab that was selected stays the bar's selection: what to show instead is the
    -- caller's choice.
    function frame:SetTabShown(id, shown)
        local button = self.tabs[id]
        if button == nil then return false end
        call(button, shown and "Show" or "Hide")
        self:Layout()
        return true
    end

    -- `state` is a theme state, "busy", "paused", or nil for none. It is a mark, because colour
    -- alone must never carry a state.
    function frame:SetBadge(id, state)
        local button = self.tabs[id]
        if not button then return false end
        if button._badgeState == state then return true end
        button._badgeState = state
        return ctl.drawTabBadge(button, state)
    end

    function frame:Select(id)
        if self.tabs[id] == nil then return false end
        if self._selected == id then return true end
        self._selected = id
        for i = 1, #self.order do
            local tabId = self.order[i]
            local button = self.tabs[tabId]
            local active = tabId == id
            local painted = button._native and paintNativeTab(button, active)
            -- A native caption keeps its template's colours. A themed tab stores its ink, so a
            -- later `SetUIEnabled(true)` keeps it.
            if not painted and not button._native then
                button._tabActive = active
                button._textToken = active and "text.hi" or "text.mid"
                -- The chosen tab's word does not move under a press.
                button._pressStill = active or nil
                ctl.pressOffset(button, ctl.clickable(button))
                ctl.paintTab(button)
            elseif not painted and button.selection then
                if active then
                    paintTexture(button.selection, "select.mark")
                else
                    ctl.clearPaint(button.selection)
                end
            end
        end
        -- As in the client, choosing a tab hides the tooltip it holds.
        ctl.dropOwnedTip(self.tabs[id])
        if type(opts.onSelect) == "function" then pcall(opts.onSelect, id) end
        return true
    end

    function frame:Selected() return self._selected end

    -- For a page that shows something no tab owns, such as search results: the chosen tab is unlit,
    -- and the choice stands.
    function frame:SetLit(lit)
        local button = self.tabs[self._selected]
        if button == nil or button._native then return false end
        button._tabActive, button._pressStill = lit == true, lit == true or nil
        button._textToken = lit == true and "text.hi" or "text.mid"
        ctl.pressOffset(button, ctl.clickable(button))
        ctl.paintTab(button)
        return true
    end

    function frame:Refresh()
        for i = 1, #self.order do
            self.tabs[self.order[i]]:Refresh()
        end
        if opts.fit then self:Layout() end
    end

    if opts.fit then frame:Layout() end
    -- A stored tab that this build no longer has falls back to the first: with none selected the
    -- player would be stuck.
    if not frame:Select(opts.selected) then frame:Select(frame.order[1]) end
    return frame
end

end
-- ── UI.ChipGroup ──────────────────────────────────────────────────────────────
--
-- A segmented control: one of a few choices, with one raised thumb that moves into the chosen one.
-- A chip is `{ id }` with `text` (a resolver), `key` and `fallback`, `caption` or `untrusted`.
-- `Select(nil)` chooses none; `Select(id, true)` reports nothing. `chipWidth` makes them equal;
-- otherwise each fits its word. Past `SetRoom(width)` they go on to further lines.
UI.CHIP_MIN_WIDTH = 44
-- Units between a plate and its member's edge.
ctl.CHIP_INSET = 2

function ctl.chipPlate(group, material)
    local plate = createFrame("Frame", group)
    if not plate then return nil end
    -- Decoration under a member: it must not take the mouse.
    plate._decoration = true
    call(plate, "EnableMouse", false)
    local ok, level = call(group, "GetFrameLevel")
    if ok and type(level) == "number" then call(plate, "SetFrameLevel", level + 1) end
    plate.surface = ctl.surface(plate, material)
    call(plate, "Hide")
    return plate
end

-- Latched on the member; nil puts the plate away.
function ctl.seatPlate(plate, chip)
    if plate == nil or plate._chip == chip then return end
    plate._chip = chip
    if chip == nil then
        call(plate, "Hide")
        return
    end
    local inset = ctl.wholePixels(chip, ctl.CHIP_INSET)
    call(plate, "ClearAllPoints")
    call(plate, "SetPoint", "TOPLEFT", chip, "TOPLEFT", inset, -inset)
    call(plate, "SetPoint", "BOTTOMRIGHT", chip, "BOTTOMRIGHT", -inset, inset)
    if plate.surface ~= nil then plate.surface:Recut() end
    call(plate, "Show")
end

-- A greyed group keeps its thumb, stepped down: it still shows which choice is current.
function ctl.paintChip(chip)
    local group = chip._group
    local enabled = chip:IsUIEnabled()
    local thumb = group and group.thumb or nil
    if chip._chipActive and thumb ~= nil then
        ctl.seatPlate(thumb, chip)
        if thumb.surface ~= nil then
            thumb.surface:SetState((not enabled) and "disabled" or nil)
        end
    end
    local token = enabled and chip._textToken or ctl.OFF_TEXT
    if enabled and (chip._hovered or chip._held) then token = "text.hi" end
    if chip.caption and chip._ink ~= token then
        chip._ink = token
        paintText(chip.caption, token)
    end
    -- A greyed member fades, but the chosen one keeps full strength: faded on the greyed thumb, its
    -- word would be too faint to read.
    if not enabled then call(chip, "SetAlpha", chip._chipActive and 1 or ctl.OFF_ALPHA) end
end

function UI.ChipGroup(parent, opts)
    opts = options(opts) or {}
    local specs = type(opts.chips) == "table" and opts.chips or nil
    if not specs then return nil end
    local height = tonumber(opts.height) or ctl.control("md", 22)
    -- A field, so it reads as one family with an edit box beside it.
    local frame = UI.Frame(parent, { height = height, point = opts.point, material = "field" })
    if not frame then return nil end
    frame.buttons, frame.order = {}, {}
    frame.thumb = ctl.chipPlate(frame, ctl.PLATE.secondary)
    for i = 1, #specs do
        local spec = specs[i]
        if type(spec) == "table" and spec.id ~= nil then
            local chip = UI.Button(frame, {
                kind = "flat", material = false, height = height,
                width = tonumber(opts.chipWidth) or UI.CHIP_MIN_WIDTH,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
                -- The group plays the sound itself, and only for a newly chosen member.
                sound = false,
                onClick = function()
                    if frame._selected ~= spec.id then ctl.sound("tab") end
                    frame:Select(spec.id)
                end,
            })
            if chip then
                if type(spec.text) == "function" then
                    chip:SetWords(spec.text)
                elseif spec.untrusted ~= nil then
                    chip:SetUntrusted(spec.untrusted, spec.maxBytes)
                end
                chip._chipId, chip._group = spec.id, frame
                chip._painter = ctl.paintChip
                -- Over the thumb, whatever level the client gave it.
                local ok, level = call(frame, "GetFrameLevel")
                if ok and type(level) == "number" then
                    call(chip, "SetFrameLevel", level + 2)
                end
                frame.buttons[spec.id] = chip
                frame.order[#frame.order + 1] = spec.id
                -- Named directly too: the frame walk follows plain keys and does not reach into
                -- `buttons`.
                frame["chip" .. #frame.order] = chip
            end
        end
    end
    if #frame.order == 0 then return nil end

    function frame:Chip(id) return self.buttons[id] end

    function frame:Layout()
        local pad = self._tight and themeSpace("sm", 4) + 1 or themeSpace("md", 8)
        local floor = tonumber(opts.minWidth) or UI.CHIP_MIN_WIDTH
        local x, y, widest = 0, 0, 0
        for i = 1, #self.order do
            local chip = self.buttons[self.order[i]]
            local ok, visible = call(chip, "IsShown")
            if not ok or visible ~= false then
                local width = tonumber(opts.chipWidth)
                if width == nil then
                    local ink = chip.caption and UI.TextWidth(chip.caption, 0) or 0
                    width = math.max(floor, math.ceil(ink + 2 * pad))
                end
                if self._room ~= nil and x > 0 and x + width > self._room then
                    x, y = 0, y + height
                end
                call(chip, "SetWidth", width)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -y)
                x = x + width
                widest = math.max(widest, x)
            end
        end
        call(self, "SetWidth", widest)
        if self._room ~= nil then call(self, "SetHeight", y + height) end
        self._width, self._high = widest, y + height
        if self.surface ~= nil then self.surface:Recut() end
        -- A new scale changes the pixels the inset is made of, so the thumb is seated again.
        local thumb = self.thumb
        if thumb ~= nil and thumb._chip ~= nil then
            local chip = thumb._chip
            thumb._chip = nil
            ctl.seatPlate(thumb, chip)
            local ok, visible = call(chip, "IsShown")
            if ok and visible == false then call(thumb, "Hide") end
        end
        return widest
    end

    function frame:Width() return self._width or 0 end

    function frame:High() return self._high or height end

    function frame:SetRoom(room)
        if self._room == room then return end
        self._room = room
        self:Layout()
    end

    -- The members' words closer to their edges, for a row that would not hold the group else.
    function frame:SetTight(tight)
        tight = tight == true or nil
        if self._tight == tight then return end
        self._tight = tight
        self:Layout()
    end

    function frame:Select(id, quiet)
        if id == nil then
            if self._selected == nil then return true end
            self._selected = nil
            ctl.seatPlate(self.thumb, nil)
            for i = 1, #self.order do
                local chip = self.buttons[self.order[i]]
                chip._chipActive, chip._textToken = false, "text.mid"
                ctl.paintChip(chip)
            end
            if not quiet and type(opts.onSelect) == "function" then pcall(opts.onSelect, nil) end
            return true
        end
        local target = self.buttons[id]
        if target == nil then return false end
        if self._selected == id then return true end
        self._selected = id
        for i = 1, #self.order do
            local chip = self.buttons[self.order[i]]
            chip._chipActive = self.order[i] == id
            chip._textToken = chip._chipActive and "text.hi" or "text.mid"
            ctl.paintChip(chip)
        end
        if not quiet and type(opts.onSelect) == "function" then pcall(opts.onSelect, id) end
        return true
    end

    function frame:Selected() return self._selected end

    function frame:SetChipShown(id, shown)
        local chip = self.buttons[id]
        if chip == nil then return false end
        call(chip, shown and "Show" or "Hide")
        -- The thumb is the group's own, so it is hidden and shown with its member.
        local thumb = self.thumb
        if thumb ~= nil and thumb._chip == chip then call(thumb, shown and "Show" or "Hide") end
        self:Layout()
        return true
    end

    -- False, and nothing moves, unless `ids` holds each member exactly once.
    function frame:SetOrder(ids)
        local order = ctl.permutation(self.order, ids)
        if order == nil then return false end
        self.order = order
        self:Layout()
        return true
    end

    function frame:Refresh()
        for i = 1, #self.order do
            self.buttons[self.order[i]]:Refresh()
        end
        return self:Layout()
    end

    function frame:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then self:Layout() end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    frame:Layout()
    -- A stored choice that this build no longer offers falls back to the first.
    if opts.selected == nil or not frame:Select(opts.selected, true) then
        frame:Select(frame.order[1], true)
    end
    return frame
end
-- ── UI.CheckBox ───────────────────────────────────────────────────────────────
--
-- Our own flag is the truth and the client's checked state mirrors it, because not every client has
-- that setter. The client's art is the tick where the atlas draws nothing.
local CHECK_ART = "Interface\\Buttons\\UI-CheckBox-Check"

-- ── The check row ─────────────────────────────────────────────────────────────
--
-- `UI.CheckBox` with `row = true`: a press that carries the box and its words, so a click on the
-- words ticks it. `faceRoom` keeps room after the words for a wider face.
UI.CHECK_BOX_SIZE = 20

function ctl.checkRow(parent, opts)
    local boxSize = tonumber(opts.boxSize) or UI.CHECK_BOX_SIZE
    local gap = themeSpace("sm", 4)
    local row
    row = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = boxSize + gap,
        textColor = type(opts.color) == "string" and opts.color or "text.hi",
        font = opts.font, width = opts.width, point = opts.point,
        height = tonumber(opts.height) or ctl.control("md", 22),
        key = opts.key, fallback = opts.fallback,
        enabled = opts.enabled,
        -- The row plays an on or an off sound instead.
        sound = false,
        onClick = function(self)
            local nextState = not self:GetChecked()
            self:SetChecked(nextState)
            ctl.sound(nextState and "checkOn" or "checkOff")
            if type(opts.onToggle) == "function" then pcall(opts.onToggle, nextState) end
        end,
    })
    if not row then return nil end
    call(row, "RegisterForClicks", "LeftButtonUp")
    if type(opts.text) == "function" then
        row:SetWords(opts.text)
    elseif opts.untrusted ~= nil then
        row:SetUntrusted(opts.untrusted, opts.maxBytes)
    end
    row.box = UI.CheckBox(row, {
        size = boxSize, checked = opts.checked,
        point = { "LEFT", row, "LEFT", 0, 0 },
    })
    if row.box then
        -- The row takes the click; the box is its picture.
        call(row.box, "EnableMouse", false)
        if row.box.text then call(row.box.text, "Hide") end
    end
    row.text = row.caption
    row._checked = opts.checked and true or false

    function row:GetChecked()
        if self.box then return self.box:GetChecked() end
        return self._checked == true
    end

    function row:SetChecked(on)
        self._checked = on and true or false
        if self.box then self.box:SetChecked(self._checked) end
        return self._checked
    end

    function row:Measure()
        local caption = self.caption and UI.TextWidth(self.caption, 0) or 0
        local room = opts.faceRoom and UI.FaceRoom(caption) or 0
        return math.ceil(boxSize + gap + caption + room + ctl.fieldInset())
    end

    local setEnabled = row.SetUIEnabled
    function row:SetUIEnabled(enabled)
        local result = setEnabled(self, enabled)
        -- The box and the words grey themselves. Fading the row as well would all but lose the
        -- box's edge.
        call(self, "SetAlpha", 1)
        if self.box then self.box:SetGreyed(not result) end
        return result
    end
    if opts.enabled == false then row:SetUIEnabled(false) end

    if opts.fit then call(row, "SetWidth", row:Measure()) end
    return row
end

function UI.CheckBox(parent, opts)
    opts = options(opts) or {}
    if opts.row == true then return ctl.checkRow(parent, opts) end
    local size = type(opts.size) == "number" and opts.size or DEFAULT_ICON_SIZE
    local frame = createFrame("CheckButton", parent, opts.template)
    if not frame then return nil end
    sizeFrame(frame, size, size)
    anchor(frame, opts.point)
    -- The edit field's ground, corners and ring, so a box matches the fields beside it.
    local field = ctl.recipe("field")
    local radius = field and field.radius or 0
    frame._restGround = field and field.ground or "bg.well"
    frame.ground = ctl.piece("fill", frame, { token = frame._restGround, radius = radius })
    frame.ring = frame.ground and ctl.piece("ring", frame,
        { token = "line.control", radius = radius }) or nil
    if frame.ground ~= nil then
        frame.box = frame.ground.regions[1]
        frame.borderArm = frame._borderPath or (frame.ring ~= nil and "ring") or nil
    else
        frame.box = fillBackground(frame, frame._restGround)
        frame.borderArm = applyThemeBorder(frame, "line.control")
    end
    frame.check = UI.Glyph(frame, "check", { size = size - 2, token = "accent",
        point = { "CENTER", frame, "CENTER", 0, 0 } })
    if frame.check == nil then
        frame.check = createTexture(frame, "ARTWORK")
        if frame.check then
            call(frame.check, "SetAllPoints", frame)
            call(frame.check, "SetTexture", CHECK_ART)
        end
    end
    if frame.check then call(frame.check, "Hide") end
    frame.mark = UI.Label(frame, {
        font = "body", color = "accent",
        point = { "CENTER", frame, "CENTER", 0, 0 },
    })
    frame.text = UI.Label(frame, {
        key = opts.key, fallback = opts.fallback, font = "body", color = "text.hi",
        point = { "LEFT", frame, "RIGHT", themeSpace("sm", 4), 0 },
    })

    -- Taken before ours replaces it under the same name.
    local clientSetChecked = type(frame.SetChecked) == "function" and frame.SetChecked
        or nil

    function frame:SetChecked(checked)
        checked = checked and true or false
        if self._checked == checked then return checked end
        self._checked = checked
        if clientSetChecked then pcall(clientSetChecked, self, checked) end
        if self.check then
            call(self.check, checked and "Show" or "Hide")
        elseif self.mark then
            applyText(self.mark, checked and stateGlyph("ok") or "")
        end
        return checked
    end

    function frame:GetChecked() return self._checked == true end

    -- A greyed ground under a soft edge, not the live box faded.
    function frame:SetGreyed(greyed)
        greyed = greyed and true or false
        if self._greyed == greyed then return greyed end
        self._greyed = greyed
        local ground = greyed and ctl.OFF_FILL or self._restGround
        local edge = greyed and "line.soft" or "line.control"
        if self.ground ~= nil then
            self.ground:Paint(ground)
            if self.ring ~= nil then self.ring:Paint(edge) end
        else
            if self.box then paintTexture(self.box, ground) end
            ctl.paintBorder(self, edge)
        end
        if self.check and self.check._glyphPath ~= nil then
            ctl.tintGlyph(self.check, greyed and ctl.OFF_TEXT or "accent")
        end
        return greyed
    end

    function frame:IsGreyed() return self._greyed == true end

    function frame:Refresh()
        if self.text then self.text:Refresh() end
    end

    call(frame, "SetScript", "OnClick", function(self)
        local next = not self:GetChecked()
        self:SetChecked(next)
        if not self._greyed then ctl.sound(next and "checkOn" or "checkOff") end
        if type(opts.onToggle) == "function" then pcall(opts.onToggle, next) end
    end)

    frame._checked = nil
    frame:SetChecked(opts.checked)
    return frame
end

-- ── UI.EditBox ────────────────────────────────────────────────────────────────
--
-- Escape only lets the keyboard go. `SetPropagateKeyboardInput` is never called here: false is the
-- default, and in combat the client blocks the call, which `pcall` does not catch. A focused field
-- lights its ring and selects its text, so typing replaces it. `opts.multiLine`: a box of many
-- lines, whose SetContents keeps line breaks and tabs.
ctl.litField = nil

function ctl.paintField(box)
    local surface = box.surface
    if surface == nil then
        ctl.paintBorder(box, box._focusLit and "line.focus" or "line.hard")
        return
    end
    surface:SetState(box._focusLit and "focus" or nil)
end

function ctl.lightField(box, lit)
    if lit then
        local prior = ctl.litField
        if prior ~= nil and prior ~= box then ctl.lightField(prior, false) end
        ctl.litField = box
    elseif ctl.litField == box then
        ctl.litField = nil
    end
    if box._focusLit == lit then return end
    box._focusLit = lit
    ctl.paintField(box)
end

function ctl.hookScript(frame, script, fn)
    if type(frame.HookScript) == "function" then
        if call(frame, "HookScript", script, fn) then return true end
    end
    return (call(frame, "SetScript", script, fn))
end

function ctl.unlightField(box)
    ctl.lightField(box, false)
    call(box, "HighlightText", 0, 0)
    -- The money-box setting changed while this box held the keyboard, so it is applied now.
    local c = rawget(box, "_coin")
    if c ~= nil and c.owed then ctl.coinRemode(box) end
end

function ctl.scriptOf(frame, script)
    local ok, handler = call(frame, "GetScript", script)
    if ok then return handler end
    return nil
end

-- `SetScript` drops every hook on the script it replaces, so a caller's own loss handler would
-- leave the ring lit. Checked each time the box lights.
function ctl.keepUnlightHook(box)
    local current = ctl.scriptOf(box, "OnEditFocusLost")
    if current == box._lossHandler then return false end
    ctl.hookScript(box, "OnEditFocusLost", ctl.unlightField)
    box._lossHandler = ctl.scriptOf(box, "OnEditFocusLost")
    return true
end

function UI.EditBox(parent, opts)
    opts = options(opts) or {}
    local frame = createFrame("EditBox", parent, opts.template)
    if not frame then return nil end
    sizeFrame(frame, opts.width, opts.height or ctl.control("md", 22))
    anchor(frame, opts.point)
    frame.surface = ctl.surface(frame, "field")
    if frame.surface == nil then
        frame.bgTexture = fillBackground(frame, "bg.row")
        frame.borderArm = applyThemeBorder(frame, "line.hard")
    else
        ctl.hookScript(frame, "OnSizeChanged", ctl.recutSurface)
    end
    applyThemeFont(frame, "body")
    paintText(frame, "text.hi")
    call(frame, "SetAutoFocus", false)
    if opts.multiLine then
        frame._multiLine = true
        call(frame, "SetMultiLine", true)
    end
    if type(opts.maxLetters) == "number" then
        call(frame, "SetMaxLetters", opts.maxLetters)
    end
    if opts.numeric then call(frame, "SetNumeric", true) end

    -- Pinned on both edges, so a long hint is cut inside the box. Typed text starts where the hint
    -- does.
    local inset = ctl.fieldInset()
    call(frame, "SetTextInsets", inset, inset, 0, 0)
    frame.placeholder = UI.Label(frame, {
        key = opts.placeholderKey, fallback = opts.placeholderFallback,
        font = "body", color = "text.low",
        point = { { "LEFT", frame, "LEFT", inset, 0 },
            { "RIGHT", frame, "RIGHT", -inset, 0 } },
    })

    -- A region of its own: text in the box is text the player would submit.
    function frame:UpdatePlaceholder()
        if not self.placeholder then return end
        local current = self:GetContents()
        if current ~= "" then
            call(self.placeholder, "Hide")
        else
            call(self.placeholder, "Show")
        end
    end

    function frame:GetContents()
        local ok, text = call(self, "GetText")
        if not ok or type(text) ~= "string" then return "" end
        return text
    end

    function frame:SetContents(value)
        applyUntrusted(self, value, opts.maxBytes, false)
        self:UpdatePlaceholder()
        return self:GetContents()
    end

    function frame:IsFocusLit() return self._focusLit == true end

    call(frame, "SetScript", "OnTextChanged", function(self)
        self:UpdatePlaceholder()
        if type(opts.onChange) == "function" then pcall(opts.onChange, self:GetContents()) end
    end)
    call(frame, "SetScript", "OnEnterPressed", function(self)
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, self:GetContents()) end
    end)
    call(frame, "SetScript", "OnEscapePressed", function(self)
        call(self, "ClearFocus")
    end)
    -- While locked, the box takes neither the mouse nor the keyboard; `ctl.fieldGained` gives back
    -- a focus it gains anyway.
    function frame:SetLocked(locked)
        locked = locked == true
        if (self._locked == true) == locked then return false end
        self._locked = locked or nil
        if locked then
            call(self, "ClearFocus")
            call(self, "Disable")
        else
            call(self, "Enable")
        end
        call(self, "EnableMouse", not locked)
        paintText(self, locked and "text.disabled" or "text.hi")
        return true
    end

    function frame:IsLocked() return self._locked == true end

    ctl.hookScript(frame, "OnEditFocusLost", ctl.unlightField)
    frame._lossHandler = ctl.scriptOf(frame, "OnEditFocusLost")
    ctl.hookScript(frame, "OnEditFocusGained", ctl.fieldGained)
    ctl.hookScript(frame, "OnHide", ctl.unlightField)

    frame:UpdatePlaceholder()
    return frame
end

function ctl.fieldGained(box)
    if box._locked then
        call(box, "ClearFocus")
        return
    end
    ctl.lightField(box, true)
    ctl.keepUnlightHook(box)
    call(box, "HighlightText")
end

function ctl.recutSurface(frame)
    if frame.surface ~= nil then frame.surface:Recut() end
end

-- ── UI.ChainFocus ─────────────────────────────────────────────────────────────
--
-- Tab moves to the next shown and enabled box, Shift-Tab to the one before, wrapping at both ends.
-- Hooked, so a box's own Tab handler still runs. Answers how many boxes were chained.
function ctl.boxTakesFocus(box)
    if type(box) ~= "table" then return false end
    local ok, visible = call(box, "IsVisible")
    if ok and visible == false then return false end
    local fine, enabled = call(box, "IsEnabled")
    if fine and enabled == false then return false end
    return type(box.SetFocus) == "function"
end

function UI.ChainFocus(boxes)
    if type(boxes) ~= "table" then return 0 end
    local chain = {}
    for i = 1, #boxes do
        if type(boxes[i]) == "table" then chain[#chain + 1] = boxes[i] end
    end
    if #chain < 2 then return 0 end
    for i = 1, #chain do
        local index = i
        ctl.hookScript(chain[i], "OnTabPressed", function()
            local back = false
            if type(_G.IsShiftKeyDown) == "function" then
                local ok, down = pcall(_G.IsShiftKeyDown)
                back = ok and down and true or false
            end
            local step = back and -1 or 1
            for hop = 1, #chain - 1 do
                local target = chain[((index - 1 + step * hop) % #chain) + 1]
                if ctl.boxTakesFocus(target) then
                    call(target, "SetFocus")
                    return
                end
            end
        end)
    end
    return #chain
end

-- ── UI.LevelRange ─────────────────────────────────────────────────────────────
--
-- The game's two level boxes; 0 means no bound. A range is committed on Enter, when a box loses the
-- keyboard and on `Commit()`, and `onChange(min, max)` runs only if that moved it. `clamp` lowers a
-- minimum above the maximum, as the modern auction house does. `SetRange` reports nothing.
UI.LEVEL_BOX_WIDTH = 36

function ctl.levelOf(box)
    if box == nil then return 0 end
    local n = tonumber(box:GetContents():match("^%s*(%d+)%s*$") or "")
    if n == nil or n < 0 then return 0 end
    return math.floor(n)
end

function ctl.showLevel(box, n)
    if box == nil then return end
    local text = n > 0 and tostring(n) or ""
    if box:GetContents() ~= text then box:SetContents(text) end
end

function UI.LevelRange(parent, opts)
    opts = options(opts) or {}
    local height = tonumber(opts.height) or ctl.control("md", 22)
    local boxWidth = tonumber(opts.boxWidth) or UI.LEVEL_BOX_WIDTH
    local gap = 2 * themeSpace("sm", 4) + 6
    local frame = UI.Frame(parent, { point = opts.point, width = 2 * boxWidth + gap,
        height = height })
    if not frame then return nil end
    frame._min, frame._max = 0, 0
    frame._clamp = opts.clamp == true

    function frame:SetClamp(on) self._clamp = on == true end

    function frame:Commit()
        local lo, hi = ctl.levelOf(self.min), ctl.levelOf(self.max)
        if self._clamp and hi ~= 0 and lo > hi then lo = hi end
        ctl.showLevel(self.min, lo)
        ctl.showLevel(self.max, hi)
        if lo == self._min and hi == self._max then return false end
        self._min, self._max = lo, hi
        if type(opts.onChange) == "function" then pcall(opts.onChange, lo, hi) end
        return true
    end

    local function escape(box)
        call(box, "ClearFocus")
        if type(opts.onEscape) == "function" then pcall(opts.onEscape, frame) end
    end

    local function makeBox()
        local box = UI.EditBox(frame, { width = boxWidth, height = height, numeric = true,
            maxLetters = 3, onEnter = function() frame:Commit() end })
        if box == nil then return nil end
        call(box, "SetJustifyH", "CENTER")
        call(box, "SetScript", "OnEscapePressed", escape)
        ctl.hookScript(box, "OnEnterPressed", function(self) call(self, "ClearFocus") end)
        ctl.hookScript(box, "OnEditFocusLost", function() frame:Commit() end)
        return box
    end
    frame.min = makeBox()
    frame.max = makeBox()
    if frame.min then call(frame.min, "SetPoint", "LEFT", frame, "LEFT", 0, 0) end
    if frame.max then call(frame.max, "SetPoint", "LEFT", frame, "LEFT", boxWidth + gap, 0) end
    frame.dash = UI.Label(frame, { font = "body", color = "text.mid", justify = "CENTER",
        width = gap, point = { "LEFT", frame, "LEFT", boxWidth, 0 } })
    if frame.dash then applyText(frame.dash, "-") end
    UI.ChainFocus({ frame.min, frame.max })

    function frame:SetRange(lo, hi)
        lo = math.max(0, math.floor(tonumber(lo) or 0))
        hi = math.max(0, math.floor(tonumber(hi) or 0))
        self._min, self._max = lo, hi
        ctl.showLevel(self.min, lo)
        ctl.showLevel(self.max, hi)
        return true
    end

    function frame:Range() return self._min, self._max end

    function frame:Measure() return 2 * boxWidth + gap end

    function frame:ClearFocus()
        call(self.min, "ClearFocus")
        call(self.max, "ClearFocus")
    end

    return frame
end

-- ── UI.SearchBox ──────────────────────────────────────────────────────────────
--
-- Delivers the query on the keystroke's own frame, at most once a frame; `opts.delay` (seconds)
-- holds it back for a slow filter. A shift-clicked link becomes the item's name. The client inserts
-- links only into its own boxes, so `opts.onLink(itemId, link, name)` hooks its inserter and hears
-- the item in place of `onChange`.

-- The client's own magnifier, for a build without the atlas. A client without the file draws
-- nothing.
local SEARCH_ICON = "Interface\\Common\\UI-Searchbox-Icon"
ctl.SEARCH_GLYPH = 14

-- The name in the first item link, or nil. A Retail reagent's name carries its quality as an inline
-- picture, which is cut out.
function ctl.linkName(text)
    if type(text) ~= "string" then return nil end
    local name = text:match("|Hitem:.-|h%[(.-)%]|h")
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return name:match("^%s*(.-)%s*$")
end

--- The same for a link typed after a command.
UI.LinkName = ctl.linkName

-- ── UI.FoldText ───────────────────────────────────────────────────────────────
--
-- `string.lower` lowers ASCII alone. This also lowers the accented, French and Cyrillic capitals of
-- the client's languages by their two UTF-8 bytes, some into another lead byte.
do
    local char, lower, find, gsub = string.char, string.lower, string.find, string.gsub
    local FOLD = {}
    for b = 0x80, 0x9E do
        if b ~= 0x97 then FOLD["\195" .. char(b)] = "\195" .. char(b + 0x20) end
    end
    for b = 0x90, 0x9F do FOLD["\208" .. char(b)] = "\208" .. char(b + 0x20) end
    for b = 0xA0, 0xAF do FOLD["\208" .. char(b)] = "\209" .. char(b - 0x20) end
    FOLD["\208\129"] = "\209\145"
    FOLD["\197\146"] = "\197\147"
    FOLD["\197\184"] = "\195\191"

    function UI.FoldText(text)
        text = lower(text)
        if find(text, "[\195\197\208]") then text = gsub(text, "[\195\197\208][\128-\191]", FOLD) end
        return text
    end

    -- For searches alone: accents come off too, so "epee" finds "Épée". Never compare names with
    -- it, since two characters' names may differ only by an accent.
    local BARE = { ["\195\166"] = "ae", ["\195\167"] = "c", ["\195\177"] = "n",
        ["\195\184"] = "o", ["\195\189"] = "y", ["\195\191"] = "y", ["\195\159"] = "ss",
        ["\197\147"] = "oe", ["\209\145"] = "\208\181" }
    for letter, run in pairs({ a = { 0xA0, 0xA5 }, e = { 0xA8, 0xAB }, i = { 0xAC, 0xAF },
        o = { 0xB2, 0xB6 }, u = { 0xB9, 0xBC } }) do
        for b = run[1], run[2] do BARE["\195" .. char(b)] = letter end
    end

    function UI.SearchFold(text)
        text = UI.FoldText(text)
        if find(text, "[\195\197\209]") then text = gsub(text, "[\195\197\209][\128-\191]", BARE) end
        return text
    end
end

local function reduceItemLink(text)
    if type(text) ~= "string" then return "" end
    return ctl.linkName(text) or text
end

function UI.SearchBox(parent, opts)
    opts = options(opts) or {}
    local box = UI.EditBox(parent, {
        width = opts.width, height = opts.height, point = opts.point,
        maxLetters = opts.maxLetters, maxBytes = opts.maxBytes,
        placeholderKey = opts.placeholderKey,
        placeholderFallback = opts.placeholderFallback,
    })
    if not box then return nil end
    -- `FitPlaceholder` knows the shipped hint by this resolver.
    if box.placeholder and opts.placeholderKey == nil then
        box.placeholder:SetResolver(UI.SearchPlaceholder)
    end

    -- No text stands in for a missing magnifier: it would read as something the player typed.
    box.icon = UI.Glyph(box, "search", { size = ctl.SEARCH_GLYPH, token = "text.low",
        layer = "OVERLAY" })
    box._iconSize = box.icon and ctl.SEARCH_GLYPH or DEFAULT_ICON_SIZE
    if box.icon == nil then
        box.icon = createTexture(box, "OVERLAY")
        if box.icon then
            call(box.icon, "SetTexture", SEARCH_ICON)
            call(box.icon, "SetWidth", DEFAULT_ICON_SIZE)
            call(box.icon, "SetHeight", DEFAULT_ICON_SIZE)
        end
    end
    if box.icon then
        local inset = ctl.fieldInset()
        call(box.icon, "SetPoint", "LEFT", box, "LEFT", inset, 0)
        -- Typed text starts after the magnifier and stops short of the clear press.
        local lead = inset + box._iconSize + themeSpace("xs", 2)
        local band = box._iconSize + 2 * inset
        ctl.placeHint(box)
        call(box, "SetTextInsets", lead, band, 0, 0)
    end

    -- Only the shipped hint steps down to its short form; a caller's own words stay as set.
    function box:FitPlaceholder()
        local hint = self.placeholder
        if hint == nil then return nil end
        local current = hint._resolver
        if current ~= UI.SearchPlaceholder and current ~= UI.SearchShortPlaceholder then
            self._hintShort = false
            return nil
        end
        local okW, width = call(self, "GetWidth")
        if not okW or type(width) ~= "number" or width ~= width or width <= 0 then
            return nil
        end
        -- Must match the anchors in `ctl.placeHint`.
        local inset = ctl.fieldInset()
        local room = width - 2 * inset
        if self.icon then room = room - self._iconSize - themeSpace("xs", 2) end
        if self._clearShown then room = room - self._iconSize - themeSpace("xs", 2) end
        if current ~= UI.SearchPlaceholder then hint:SetResolver(UI.SearchPlaceholder) end
        local short = UI.TextWidth(hint, 0) > room
        if short then hint:SetResolver(UI.SearchShortPlaceholder) end
        self._hintShort = short
        return short
    end

    function box:IsHintShort() return self._hintShort == true end

    -- The full hint, only while the box shows the short one.
    ctl.hookScript(box, "OnEnter", function(self)
        if not self._hintShort then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
            or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
            return
        end
        pcall(drawTooltip, tip, self, UI.SearchPlaceholder(), nil, nil)
    end)
    ctl.hookScript(box, "OnLeave", function(self)
        if self._hintShort then hideOurTooltip(self) end
    end)
    ctl.hookScript(box, "OnSizeChanged", function(self) self:FitPlaceholder() end)
    function box:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then self:FitPlaceholder() end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(box) end
    box:FitPlaceholder()

    function box:Query()
        return reduceItemLink(self:GetContents())
    end

    local delay = tonumber(opts.delay)
    if delay ~= nil and delay <= 0 then delay = nil end

    local function deliver()
        box._pending = false
        box._deliveredAt = ctl.frameTime()
        local query = box:Query()
        if box._delivered == query then return end
        box._delivered = query
        if type(opts.onChange) == "function" then pcall(opts.onChange, query) end
    end

    -- `SetText` may announce the change at once, so a quiet query is recorded first and is not
    -- delivered.
    function box:SetQuery(text, quiet)
        if quiet then self._delivered = reduceItemLink(text) end
        local _, current = call(self, "GetText")
        if ctl.secret(current) or current ~= text then self:SetContents(text) end
        if quiet then self._delivered = self:Query() else deliver() end
    end

    -- A second keystroke in the same frame waits for the next one. Without `C_Timer` every
    -- keystroke is delivered: a filter that never runs is worse than one that runs twice.
    local function schedule()
        local now = ctl.frameTime()
        if delay == nil and (now == nil or box._deliveredAt ~= now) and not box._pending then
            return deliver()
        end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then
            return deliver()
        end
        if box._pending then return end
        box._pending = true
        local ok = pcall(timer.After, delay or 0, deliver)
        if not ok then
            box._pending = false
            deliver()
        end
    end

    call(box, "SetScript", "OnTextChanged", function(self)
        self:UpdatePlaceholder()
        schedule()
    end)
    -- Enter gives the keyboard back, as the client's search box does, so a movement key pressed
    -- next does not type into the filter.
    call(box, "SetScript", "OnEnterPressed", function(self)
        deliver()
        if type(opts.onEnter) == "function" then
            local ok, action = pcall(opts.onEnter, self:Query())
            if ok and action == "keepFocus" then return end
        end
        call(self, "ClearFocus")
    end)

    if box.icon and ctl.glyphCell("close") ~= nil then
        box.clear = ctl.searchClear(box, function()
            box:SetContents("")
            deliver()
            call(box, "ClearFocus")
        end)
    end
    local placeholderShown = box.UpdatePlaceholder
    function box:UpdatePlaceholder()
        placeholderShown(self)
        ctl.searchMarks(self)
    end
    ctl.hookScript(box, "OnEditFocusGained", ctl.searchMarks)
    ctl.hookScript(box, "OnEditFocusLost", ctl.searchMarks)
    box:UpdatePlaceholder()

    if type(opts.onLink) == "function" then
        box._onLink = opts.onLink
        ctl.hookScript(box, "OnEditFocusGained", function(self)
            ctl.hookLinkInsert()
            ctl.linkSearch = self
        end)
        local function letGo(self)
            if ctl.linkSearch == self then ctl.linkSearch = nil end
        end
        ctl.hookScript(box, "OnEditFocusLost", letGo)
        ctl.hookScript(box, "OnHide", letGo)
        -- `takesDrops`: an item dropped on the box is taken like a shift-click, and goes back to
        -- its slot.
        if opts.takesDrops then
            function box:TakeCursorItem()
                local id, link = ctl.takeCursorItem()
                if id == nil then return nil end
                local name = ctl.linkName(link)
                if name ~= nil then
                    self._delivered = name
                    name = self:SetContents(name)
                    self._delivered = self:Query()
                end
                pcall(self._onLink, id, link, name)
                return id
            end
            call(box, "SetScript", "OnReceiveDrag", function(self) self:TakeCursorItem() end)
            ctl.hookScript(box, "OnMouseUp", function(self) self:TakeCursorItem() end)
        end
    end

    return box
end

-- `GetTime` answers one value for a whole frame.
function ctl.frameTime()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if not ok or type(now) ~= "number" then return nil end
    return now
end

-- The timer can run late, so the click handler must also check the deadline itself.
function UI.ExpireConfirmation(owner, seconds, disarm)
    local timer = rawget(_G, "C_Timer")
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return end
    local token, start = {}, ctl.frameTime()
    owner._confirmation = token
    pcall(timer.After, seconds, function()
        if owner._confirmation ~= token then return end
        owner._confirmation = nil
        local now = ctl.frameTime()
        if start and now and now - start < seconds then return end
        disarm()
    end)
end

-- As in the client's search box: letting the keyboard go puts both out only when the box is empty.
function ctl.searchMarks(box)
    local holding = box:GetContents() ~= ""
    local okFocus, focused = call(box, "HasFocus")
    local active = holding or (okFocus and focused == true)
    if box._searchActive ~= active then
        box._searchActive = active
        if box.icon ~= nil and box.icon._glyphPath ~= nil then
            ctl.tintGlyph(box.icon, active and "text.hi" or "text.low")
        end
    end
    if box.clear ~= nil and box._clearShown ~= active then
        box._clearShown = active
        call(box.clear, active and "Show" or "Hide")
        ctl.placeHint(box)
        box:FitPlaceholder()
    end
end

-- The hint stops short of the clear mark while that shows.
function ctl.placeHint(box)
    local hint = box.placeholder
    if hint == nil then return end
    local inset = ctl.fieldInset()
    local lead = inset + box._iconSize + themeSpace("xs", 2)
    call(hint, "ClearAllPoints")
    call(hint, "SetPoint", "LEFT", box, "LEFT", lead, 0)
    call(hint, "SetPoint", "RIGHT", box, "RIGHT", -(box._clearShown and lead or inset), 0)
end

function ctl.searchClear(box, onClear)
    local press = createFrame("Button", box)
    if not press then return nil end
    local inset = ctl.fieldInset()
    sizeFrame(press, box._iconSize + 2 * inset, nil)
    call(press, "SetPoint", "TOPRIGHT", box, "TOPRIGHT", 0, 0)
    call(press, "SetPoint", "BOTTOMRIGHT", box, "BOTTOMRIGHT", 0, 0)
    call(press, "EnableMouse", true)
    press.glyph = UI.Glyph(press, "close", { size = box._iconSize, token = "text.low",
        layer = "OVERLAY", point = { "RIGHT", press, "RIGHT", -inset, 0 } })
    call(press, "SetScript", "OnClick", function()
        ctl.sound("press")
        onClear()
    end)
    call(press, "SetScript", "OnEnter", function(self)
        if self.glyph then ctl.tintGlyph(self.glyph, "text.hi") end
        local tip = _G.GameTooltip
        if type(tip) == "table" and type(tip.SetOwner) == "function"
            and type(tip.AddLine) == "function" and type(tip.Show) == "function" then
            pcall(drawTooltip, tip, self, label("UI_LIST_CLEAR_SEARCH", "Clear search"),
                nil, nil)
        end
    end)
    call(press, "SetScript", "OnLeave", function(self)
        if self.glyph then ctl.tintGlyph(self.glyph, "text.low") end
        hideOurTooltip(self)
    end)
    -- A hidden press hears no mouse-up or leave, so hiding puts its mark and tooltip back at rest.
    call(press, "SetScript", "OnMouseDown", function(self, mouse)
        if mouse == nil or mouse == "LeftButton" then ctl.sinkMark(self, true) end
    end)
    call(press, "SetScript", "OnMouseUp", function(self) ctl.sinkMark(self, false) end)
    call(press, "SetScript", "OnHide", function(self)
        ctl.sinkMark(self, false)
        if self.glyph then ctl.tintGlyph(self.glyph, "text.low") end
        ctl.dropOwnedTip(self)
    end)
    call(press, "Hide")
    return press
end

function ctl.sinkMark(press, down)
    local glyph = press.glyph
    if glyph == nil or (press._sunk == true) == down then return end
    press._sunk = down or nil
    local x, y = -ctl.fieldInset(), 0
    if down then x, y = x + 1, -1 end
    call(glyph, "ClearAllPoints")
    call(glyph, "SetPoint", "RIGHT", press, "RIGHT", x, y)
end

-- ── UI.Dropdown ───────────────────────────────────────────────────────────────
--
-- Not `UIDropDownMenu`: every addon shares its global state, so a taint in it spreads. An item is
-- `{ id }` with `key` and `fallback`, `caption`, `text` or `untrusted`. An item with a `level`
-- makes the list a tree (`glyph`, `count`, `open`); `keepOpen` leaves the list open so the caller
-- can refill it. `dynamic` allows no items.
UI.DROPDOWN_MAX_ROWS = 12
UI.DROPDOWN_MIN_ROWS = 4
UI.DROPDOWN_WHEEL_ROWS = 3

-- What every list and menu over a page wears, on the strata of the client's own menus. Answers nil
-- where it is drawn flat.
ctl.POPUP_STRATA = "FULLSCREEN_DIALOG"

function ctl.overlay(frame)
    local surface = ctl.surface(frame, "overlay")
    if surface ~= nil then
        frame.surface = surface
        return surface
    end
    frame.bgTexture = fillBackground(frame, "bg.hover")
    frame.borderArm = applyThemeBorder(frame, "line.hard")
    return nil
end

function ctl.popupInset(frame)
    return (ctl.wholePixels(frame, themeSpace("sm", 4)))
end

function ctl.popupGap(frame)
    return (ctl.wholePixels(frame, themeSpace("xs", 2)))
end

-- While a list is open, a press outside closes it and still reaches what it landed on, as with the
-- client's menus. Nil where the client refuses `GLOBAL_MOUSE_DOWN`; `ctl.dropCatcher` stands in
-- there.
function ctl.pressWatcher()
    if ctl.watcher ~= nil then return ctl.watcher or nil end
    ctl.watcher = false
    local watcher = createFrame("Frame", _G.UIParent)
    if not watcher or type(watcher.RegisterEvent) ~= "function" then return nil end
    if not pcall(watcher.RegisterEvent, watcher, "GLOBAL_MOUSE_DOWN") then return nil end
    call(watcher, "UnregisterEvent", "GLOBAL_MOUSE_DOWN")
    -- A hidden frame still hears its events.
    call(watcher, "Hide")
    call(watcher, "SetScript", "OnEvent", function()
        local open = ctl.openDropdown
        if open == nil then return end
        local _, onField = call(open, "IsMouseOver")
        local _, onList = call(open.popup, "IsMouseOver")
        -- A press on the button that opened a menu is left to it: closed here first, its click
        -- would open the menu again.
        local onAnchor = open._anchor ~= nil and select(2, call(open._anchor, "IsMouseOver"))
        if onField ~= true and onList ~= true and onAnchor ~= true then ctl.dismiss(open) end
    end)
    ctl.watcher = watcher
    return watcher
end

-- For a client without `GLOBAL_MOUSE_DOWN`: a full-screen frame under the list. A press on it
-- closes the list and goes no further.
function ctl.dropCatcher()
    if ctl.catcher ~= nil then return ctl.catcher end
    local root = _G.UIParent
    if type(root) ~= "table" then return nil end
    local catcher = createFrame("Frame", root)
    if not catcher then return nil end
    call(catcher, "SetFrameStrata", ctl.POPUP_STRATA)
    call(catcher, "SetAllPoints", root)
    call(catcher, "EnableMouse", true)
    call(catcher, "SetScript", "OnMouseDown", function()
        local open = ctl.openDropdown
        if open ~= nil then ctl.dismiss(open) end
    end)
    call(catcher, "Hide")
    ctl.catcher = catcher
    return catcher
end

-- Escape must close an open list and not the window under it, so a keyboard frame takes that key
-- while a layer is held and passes every other key on. Never add to the client's own Escape
-- handlers: it walks them outside a secure call, so our entry would taint every later Escape,
-- stop-casting included. In combat the client blocks a change to key passing, so a frame that is
-- not passing keys on is not shown then.
ctl.escapeHolds = {}

function ctl.closeHolds()
    local holds = ctl.escapeHolds
    if next(holds) == nil then return false end
    ctl.escapeHolds = {}
    if ctl.escapeKeys then call(ctl.escapeKeys, "Hide") end
    for owner, close in pairs(holds) do pcall(close, owner) end
    return true
end

function ctl.inCombat()
    local lockdown = _G.InCombatLockdown
    if type(lockdown) ~= "function" then return false end
    local ok, locked = pcall(lockdown)
    return ok and locked == true
end

-- The client blocks this change in combat. Answers whether keys pass now.
function ctl.passKeys(frame, pass)
    local ok, now = call(frame, "GetPropagateKeyboardInput")
    if ok and now == pass then return pass end
    if ctl.inCombat() then return ok and now == true end
    call(frame, "SetPropagateKeyboardInput", pass)
    return pass
end

function ctl.isEscapeKey(key)
    if key == "ESCAPE" then return true end
    local binding = _G.GetBindingFromClick
    if type(binding) ~= "function" then return false end
    local ok, action = pcall(binding, key)
    return ok and action == "TOGGLEGAMEMENU"
end

-- "keys", or false where the client's frames take no keyboard.
function ctl.escapeRoad()
    if ctl.road ~= nil then return ctl.road end
    ctl.road = false
    local keys = createFrame("Frame", _G.UIParent)
    if not keys or type(keys.EnableKeyboard) ~= "function"
        or type(keys.SetPropagateKeyboardInput) ~= "function" then
        return ctl.road
    end
    call(keys, "SetFrameStrata", "FULLSCREEN_DIALOG")
    call(keys, "SetSize", 1, 1)
    call(keys, "Hide")
    call(keys, "EnableKeyboard", true)
    call(keys, "SetScript", "OnKeyDown", function(self, key)
        if ctl.isEscapeKey(key) and next(ctl.escapeHolds) ~= nil then
            ctl.passKeys(self, false)
            ctl.closeHolds()
            return
        end
        ctl.passKeys(self, true)
    end)
    ctl.escapeKeys = keys
    ctl.road = "keys"
    return ctl.road
end

-- `close(owner)` runs on Escape. Answers whether this client lets a layer take the key.
function UI.HoldEscape(owner, close)
    if owner == nil or type(close) ~= "function" then return false end
    if ctl.escapeRoad() ~= "keys" then return false end
    if not ctl.passKeys(ctl.escapeKeys, true) then return false end
    ctl.escapeHolds[owner] = close
    call(ctl.escapeKeys, "Show")
    return true
end

-- For a layer that closed in any other way.
function UI.ReleaseEscape(owner)
    if owner == nil or ctl.escapeHolds[owner] == nil then return false end
    ctl.escapeHolds[owner] = nil
    if next(ctl.escapeHolds) == nil and ctl.escapeKeys then call(ctl.escapeKeys, "Hide") end
    return true
end

-- For a layer the player put away, which sounds. One closed by code calls `Close` and is silent.
function ctl.dismiss(layer)
    if layer == nil then return end
    local ok, open = call(layer, "IsOpen")
    if ok and open == false then return end
    layer:Close()
    ctl.sound("menuClose")
end

-- Shared, so opening a list builds no closure.
function ctl.closeDropdown(drop) ctl.dismiss(drop) end

-- ── The choice row ────────────────────────────────────────────────────────────
--
-- The row of every list, menu and tree. `rest` is its words' ink, `treeRest` the same in a tree,
-- and `low` that of counts and empty nodes: `text.low` is readable only on a pane's own ground.
-- `hover` serves only a build without the material module.
ctl.TREE_STEP = 12

function ctl.choiceRow(parent, opts)
    local rest = opts.rest or "text.hi"
    -- Silent, because each list sounds its own picks; no grounds of its own, because the washes
    -- take their place.
    local row = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = opts.inset, textColor = rest,
        width = opts.width, height = opts.height, point = opts.point, onClick = opts.onClick,
        sound = false, material = false,
    })
    if row == nil then return nil end
    row.wash = ctl.piece("wash", row, { token = "wash", shown = false })
    if row.wash ~= nil and #row.wash.regions > 0 then
        row.selection = ctl.piece("wash", row, { token = "wash.select", fade = true,
            shown = false, sublevel = -5 })
    else
        row.wash = nil
        row.hoverTexture = hoverGround(row)
        if row.hoverTexture and opts.hover then
            paintTexture(row.hoverTexture, opts.hover[1], opts.hover[2])
        end
        row.selection = createTexture(row, "BACKGROUND")
        if row.selection then
            call(row.selection, "SetAllPoints", row)
            paintTexture(row.selection, "bg.active")
            call(row.selection, "Hide")
        end
    end
    row.mark = ctl.rule(row, "ARTWORK", "select.mark", "w", ctl.mark(2))
    if row.mark then
        call(row.mark, "SetPoint", "TOPLEFT", row, "TOPLEFT", 0, 0)
        call(row.mark, "SetPoint", "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
        call(row.mark, "Hide")
    end
    row._inset, row._restPlain = opts.inset, rest
    row._restTree, row._low = opts.treeRest or "text.mid", opts.low or "text.mid"
    row._rest, row._words = rest, rest
    ctl.hookScript(row, "OnEnter", ctl.choiceEnter)
    ctl.hookScript(row, "OnLeave", ctl.choiceLeave)
    -- A hidden row hears no leave.
    ctl.hookScript(row, "OnHide", ctl.choiceLeave)
    return row
end

-- Words in a quality's ink get only the bar: over the gold wash they would be too faint to read.
function ctl.markChoice(row, current)
    local selection = row.selection
    if selection ~= nil then
        if type(selection.SetShown) == "function" and selection.regions ~= nil then
            selection:SetShown(current and row._quality == nil)
        else
            call(selection, current and "Show" or "Hide")
        end
    end
    if row.mark then call(row.mark, current and "Show" or "Hide") end
end

function ctl.inkChoice(row)
    local raised = row._hovered == true or row._current == true
    local words = row._rest
    if raised or row._open then
        words = "text.hi"
    elseif row._empty then
        words = row._low
    end
    -- A quality's ink stays in every state, as an item's name does.
    local quality = row._quality
    if row._words ~= words or row._inked ~= quality then
        row._words, row._inked = words, quality
        row._textToken = words
        if row.caption ~= nil and row._uiEnabled ~= false
            and (quality == nil or not ctl.paintQuality(row.caption, quality)) then
            paintText(row.caption, words)
        end
        if row.glyph ~= nil then ctl.tintGlyph(row.glyph, words) end
    end
    if row.count ~= nil then row.count:SetRaised(raised) end
end

function ctl.choiceCut(row)
    local caption = row.caption
    if caption == nil then return false end
    local ok, cut = call(caption, "IsTruncated")
    if ok and type(cut) == "boolean" then return cut end
    local okWidth, width = call(caption, "GetWidth")
    return okWidth and type(width) == "number" and UI.TextWidth(caption, 0) > width + 0.5
end

-- The client's menus light a disabled entry faintly too (`MenuVariants.DisabledHighlightOpacity`).
ctl.OFF_LIGHT = 0.4

function ctl.dimWash(row, dim)
    if row._washDim == dim then return end
    row._washDim = dim
    local regions = row.wash.regions
    for i = 1, #regions do call(regions[i], "SetAlpha", dim and ctl.OFF_LIGHT or 1) end
end

-- A name cut short shows whole on hover, as in the client's category list; one that fits shows no
-- tooltip.
function ctl.choiceEnter(row)
    row._hovered = true
    if row.wash ~= nil then
        ctl.dimWash(row, row._uiEnabled == false)
        row.wash:Show()
    end
    ctl.inkChoice(row)
    -- `item` is an id, a link or an item string.
    local spec = row._spec or row._item
    local item = type(spec) == "table" and spec.item or nil
    if item ~= nil then
        local link = type(item) == "string" and item or nil
        local id = tonumber(item) or (link ~= nil and tonumber(link:match("item:(%d+)"))) or nil
        row._itemTip = ctl.itemTip(row, id, link) or nil
        if row._itemTip then return end
    end
    if not ctl.choiceCut(row) then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    pcall(drawTooltip, tip, row, row:GetText(), nil, nil)
end

function ctl.choiceLeave(row)
    row._hovered = nil
    if row._itemTip then
        row._itemTip = nil
        hideOurTooltip(row)
    end
    if row.wash ~= nil then row.wash:Hide() end
    ctl.inkChoice(row)
end

-- In a `tree` every row keeps the glyph's slot, so a node without children lines up with its
-- siblings. The caller writes the words after this.
function ctl.bindChoice(row, level, glyph, count, tree, open)
    level = tonumber(level) or 1
    if level < 1 then level = 1 end
    count = tonumber(count)
    if glyph ~= nil and row.glyph == nil then
        row.glyph = UI.Glyph(row, nil, { size = ctl.GLYPH_UNITS })
        if row.glyph ~= nil then ctl.tintGlyph(row.glyph, row._words) end
        row._glyphX = nil
    end
    if count ~= nil and row.count == nil then
        row.count = UI.Value(row, { font = "small", color = row._low, justify = "RIGHT",
            point = { "RIGHT", row, "RIGHT", -row._inset, 0 } })
    end
    local x = row._inset + (level - 1) * ctl.TREE_STEP
    if row.glyph ~= nil then
        if row._glyphX ~= x then
            row._glyphX = x
            call(row.glyph, "ClearAllPoints")
            call(row.glyph, "SetPoint", "LEFT", row, "LEFT", x, 0)
        end
        ctl.setGlyph(row.glyph, glyph)
    end
    local right = 0
    if row.count ~= nil then
        if count ~= nil then
            row.count:BindCount(count)
            call(row.count, "Show")
            right = UI.TextWidth(row.count, 0) + themeSpace("md", 8)
        else
            call(row.count, "Hide")
        end
    end
    local left = tree and (x + ctl.GLYPH_UNITS + themeSpace("sm", 4)) or x
    if row._captionLeft ~= left or row._captionRight ~= right then
        row._captionLeft, row._captionRight = left, right
        if row.caption ~= nil then ctl.placeCaption(row, row.caption) end
    end
    row._rest = tree and row._restTree or row._restPlain
    row._open = open == true
    row._empty = count == 0
    ctl.inkChoice(row)
end

function ctl.choiceNeed(row, edge)
    local ink = row.caption and UI.TextWidth(row.caption, 0) or 0
    return math.ceil((row._captionLeft or row._inset) + ink + (row._captionRight or 0)
        + row._inset + 2 * (edge or 1))
end

-- Nil where the client cannot place the field yet.
function ctl.rowsBelow(field, rowHeight)
    local okBottom, bottom = call(field, "GetBottom")
    local okScale, scale = call(field, "GetEffectiveScale")
    local root = _G.UIParent
    if not okBottom or type(bottom) ~= "number" or bottom ~= bottom
        or type(root) ~= "table" then
        return nil
    end
    if not okScale or type(scale) ~= "number" or scale <= 0 or scale ~= scale then scale = 1 end
    local okRoot, rootBottom = call(root, "GetBottom")
    local okRootScale, rootScale = call(root, "GetEffectiveScale")
    if not okRoot or type(rootBottom) ~= "number" or rootBottom ~= rootBottom then return nil end
    if not okRootScale or type(rootScale) ~= "number" or rootScale <= 0 then rootScale = 1 end
    local room = (bottom * scale - rootBottom * rootScale) / scale
        - ctl.popupGap(field) - 2 * ctl.popupInset(field)
    return math.floor(room / rowHeight)
end

function ctl.rowsAbove(field, rowHeight)
    local okTop, top = call(field, "GetTop")
    local root = _G.UIParent
    if not okTop or type(top) ~= "number" or top ~= top or type(root) ~= "table" then
        return nil
    end
    local okRoot, rootTop = call(root, "GetTop")
    if not okRoot or type(rootTop) ~= "number" or rootTop ~= rootTop then return nil end
    local scale = ctl.scaleOf(field) or 1
    local rootScale = ctl.scaleOf(root) or 1
    local room = (rootTop * rootScale - top * scale) / scale
        - ctl.popupGap(field) - 2 * ctl.popupInset(field)
    return math.floor(room / rowHeight)
end

function ctl.paintDropField(drop)
    local surface = drop.surface
    if surface == nil then return end
    local state = nil
    if drop._uiEnabled == false then
        state = "disabled"
    elseif drop._listOpen then
        state = "focus"
    end
    surface:SetState(state)
    local fill = surface.parts.fill
    if fill == nil then return end
    local recipe = surface.recipe
    local ground = state and recipe.states and recipe.states[state]
        and recipe.states[state].ground or recipe.ground
    if state ~= "disabled" and drop._fieldHover then ground = "bg.row" end
    if fill.token ~= ground then fill:Paint(ground) end
end

-- The press's own painter would set states the field's recipe lacks, over the ring of an open list.
function ctl.paintDropPress(drop)
    ctl.inkPress(drop)
    ctl.paintDropField(drop)
end

function ctl.dropFieldEnter(drop)
    drop._fieldHover = true
    ctl.paintDropField(drop)
end

function ctl.dropFieldLeave(drop)
    drop._fieldHover = nil
    ctl.paintDropField(drop)
end

function ctl.dropdownItems(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for i = 1, #list do
        local spec = list[i]
        if type(spec) == "table" and spec.id ~= nil then out[#out + 1] = spec end
    end
    return out
end

-- In screen units, since the regions compared may differ in scale. Nil where the client cannot
-- place it yet.
function ctl.screenSpan(region)
    local okLeft, left = call(region, "GetLeft")
    local okRight, right = call(region, "GetRight")
    if not okLeft or not okRight or type(left) ~= "number" or type(right) ~= "number"
        or left ~= left or right ~= right then
        return nil
    end
    local ok, scale = call(region, "GetEffectiveScale")
    if not ok or type(scale) ~= "number" or scale <= 0 or scale ~= scale then scale = 1 end
    return left * scale, right * scale, scale
end

-- The outermost ancestor that still holds the field, inside the screen: its window, but not
-- something the window only hangs beside, as the dock does beside the auction house.
function ctl.boundsOf(field, fieldLeft, fieldRight)
    local boundLeft, boundRight
    local up = field
    for _ = 1, 32 do
        local ok, parent = call(up, "GetParent")
        if not ok or type(parent) ~= "table" or parent == _G.UIParent then break end
        local left, right = ctl.screenSpan(parent)
        if left ~= nil and left <= fieldLeft + 0.5 and right >= fieldRight - 0.5 then
            boundLeft, boundRight = left, right
        end
        up = parent
    end
    local rootLeft, rootRight = ctl.screenSpan(_G.UIParent)
    if rootLeft ~= nil then
        if boundLeft == nil or boundLeft < rootLeft then boundLeft = rootLeft end
        if boundRight == nil or boundRight > rootRight then boundRight = rootRight end
    end
    if boundLeft == nil then return nil end
    return boundLeft, boundRight
end

-- "right" opens from the field's left edge, "left" from its right one. `floor` is the least width.
function ctl.dropdownSide(field, want, floor)
    local left, right, scale = ctl.screenSpan(field)
    if left == nil then return "right", want end
    local boundLeft, boundRight = ctl.boundsOf(field, left, right)
    if boundLeft == nil then return "right", want end
    local roomRight = (boundRight - left) / scale
    local roomLeft = (right - boundLeft) / scale
    if want <= roomRight + 0.5 then return "right", want end
    if want <= roomLeft + 0.5 then return "left", want end
    local side, room = "right", roomRight
    if roomLeft > roomRight then side, room = "left", roomLeft end
    return side, math.max(floor, math.floor(room))
end

function ctl.itemWords(button, spec)
    if spec.caption ~= nil then return button:SetCaption(spec.caption) end
    if type(spec.text) == "function" then return button:SetWords(spec.text) end
    if spec.untrusted ~= nil then
        return button:SetUntrusted(spec.untrusted, spec.maxBytes)
    end
    return button:SetKey(spec.key, spec.fallback)
end

function UI.Dropdown(parent, opts)
    opts = options(opts) or {}
    -- An item without an id could never be selected, so such entries are dropped.
    local items = ctl.dropdownItems(opts.items)
    if #items == 0 and opts.dynamic ~= true then return nil end
    local width = type(opts.width) == "number" and opts.width or 140
    local popupWidth = math.max(width, tonumber(opts.popupWidth) or 0)
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local wedge = ctl.DISCLOSURE_WIDTHS[1]
    -- Both are cut again when the list opens (`placeEdges`).
    local edge = ctl.popupInset(parent)
    local gap = ctl.popupGap(parent)

    local frame = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = inset,
        captionRight = wedge + themeSpace("sm", 4), textColor = "text.hi",
        width = width, height = opts.height or ctl.control("md", 22),
        point = opts.point,
        -- `Toggle` plays the menu sounds.
        sound = false, material = false,
        onClick = function(self) self:Toggle() end,
    })
    if not frame then return nil end
    frame.items = items
    frame._dropField = true
    -- Without the material module: an edit box's ground, under the press's own two at -2 and -1,
    -- and its edge.
    frame.surface = ctl.surface(frame, "field")
    if frame.surface ~= nil then
        frame._painter = ctl.paintDropPress
        ctl.hookScript(frame, "OnEnter", ctl.dropFieldEnter)
        ctl.hookScript(frame, "OnLeave", ctl.dropFieldLeave)
        local setEnabled = frame.SetUIEnabled
        function frame:SetUIEnabled(enabled)
            local result = setEnabled(self, enabled)
            ctl.paintDropField(self)
            return result
        end
    else
        frame.field = createTexture(frame, "BACKGROUND")
        if frame.field then
            call(frame.field, "SetDrawLayer", "BACKGROUND", -3)
            call(frame.field, "SetAllPoints", frame)
            paintTexture(frame.field, "bg.row")
        end
        frame._edge = "line.hard"
        frame.borderArm = applyThemeBorder(frame, "line.hard")
        frame.hoverTexture = hoverGround(frame)
    end
    frame._markToken = "text.mid"
    frame.chevron = ctl.disclosureMark(frame, inset)

    local maxRows = math.floor(tonumber(opts.maxRows) or UI.DROPDOWN_MAX_ROWS)
    if maxRows < 1 then maxRows = 1 end
    -- `_first` counts from 0.
    frame._first, frame._visible = 0, math.min(#items, maxRows)
    frame._rowCap = maxRows

    local popup = UI.Frame(frame, {
        width = popupWidth, height = rowHeight * math.max(frame._visible, 1) + 2 * edge,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -gap }, strata = ctl.POPUP_STRATA,
    })
    frame.popup = popup
    if popup then
        call(popup, "Hide")
        popup.rows = {}
        -- Leaves a level below for the catcher and the overlay's shadow.
        local okLevel, level = call(popup, "GetFrameLevel")
        if not okLevel or type(level) ~= "number" or level < 2 then
            call(popup, "SetFrameLevel", 2)
        end
        -- Dressed at the first opening, so a list never opened costs nothing.
    end

    local placePopup
    frame._popupSide = "right"

    local function rowWidth(self, wide)
        local band = (#self.items > self._visible) and (UI.SCROLLBAR_WIDTH or 12) or 0
        return (wide or self._popupWidth or popupWidth) - 2 * edge - band
    end

    -- A `keepOpen` pick is reported even when it is already the choice, so the caller can step back
    -- to its parent.
    local function pickRow(row)
        local spec = row._spec
        if spec ~= nil and spec.keepOpen == true then
            -- `Select` moves the choice before it reports, so the caller's refill sees no change.
            -- This flag makes the refill scroll to it anyway.
            frame._pickRefill = true
            ctl.sound("press")
            if frame._selectedId == row._itemId then
                if type(opts.onSelect) == "function" then pcall(opts.onSelect, row._itemId) end
            else
                frame:Select(row._itemId)
            end
            frame._pickRefill = nil
            return
        end
        frame:Select(row._itemId)
        ctl.dismiss(frame)
    end

    local function ensureRow(index)
        local row = popup.rows[index]
        if row ~= nil then return row end
        -- `hover` is half of `bg.active`, so that without washes a row under the pointer does not
        -- look like the current choice.
        row = ctl.choiceRow(popup, {
            inset = inset, width = frame._rowWidth or rowWidth(frame), height = rowHeight,
            point = { "TOPLEFT", popup, "TOPLEFT", edge, -edge - (index - 1) * rowHeight },
            hover = { "bg.active", 0.5 }, onClick = pickRow,
        })
        if row == nil then return nil end
        popup.rows[index] = row
        -- Named directly too, so the frame walk reaches it.
        popup["row" .. index] = row
        return row
    end

    local function markRows(self)
        if not popup then return end
        for i = 1, #popup.rows do
            local row = popup.rows[i]
            local current = i <= self._visible and row._itemId == self._selectedId
            ctl.markChoice(row, current)
            if row._current ~= current then
                row._current = current
                ctl.inkChoice(row)
            end
        end
    end

    local function isTree(self)
        for i = 1, #self.items do
            if self.items[i].level ~= nil then return true end
        end
        return false
    end

    local function bindItem(row, spec, tree)
        row._itemId, row._spec = spec.id, spec
        row._quality = tonumber(spec.quality)
        ctl.bindChoice(row, spec.level or (spec.indent == true and 2 or 1), spec.glyph,
            spec.count, tree, spec.open)
        ctl.itemWords(row, spec)
        -- The first words may make the caption region, so the ink comes after them.
        if row._quality ~= nil then
            row._words = nil
            ctl.inkChoice(row)
        end
        if type(opts.bindRow) == "function" then pcall(opts.bindRow, row, spec) end
    end

    -- Moves only for a choice out of view, which it centres.
    local function revealFirst(self, visible)
        local first = self._first
        for i = 1, #self.items do
            if self.items[i].id == self._selectedId then
                if i <= first or i > first + visible then
                    first = i - math.ceil(visible / 2)
                end
                break
            end
        end
        return first
    end

    -- Two latches: the scrollbar changes the rows' width and not the list's.
    local function applyWidth(self, wide)
        local rows = rowWidth(self, wide)
        if wide ~= self._popupWidth then
            self._popupWidth = wide
            call(popup, "SetWidth", wide)
        end
        if rows ~= self._rowWidth then
            self._rowWidth = rows
            for i = 1, #popup.rows do call(popup.rows[i], "SetWidth", rows) end
        end
    end

    local function bindWindow(self)
        if not popup then return end
        local count, visible = #self.items, self._visible
        local limit = count - visible
        if limit < 0 then limit = 0 end
        if self._first > limit then self._first = limit end
        if self._first < 0 then self._first = 0 end
        local tree = self._tree
        for i = 1, visible do
            local row = ensureRow(i)
            local spec = self.items[self._first + i]
            if row and spec then
                bindItem(row, spec, tree)
                call(row, "Show")
            end
        end
        for i = visible + 1, #popup.rows do
            popup.rows[i]._itemId, popup.rows[i]._spec = nil, nil
            call(popup.rows[i], "Hide")
        end
        call(popup, "SetHeight", rowHeight * math.max(visible, 1) + 2 * edge)
        local bar = popup.scrollBar
        if bar == nil and count > visible and type(UI.ScrollBar) == "function" then
            bar = UI.ScrollBar(popup, {
                point = { { "TOPRIGHT", popup, "TOPRIGHT", -edge, -edge },
                    { "BOTTOMRIGHT", popup, "BOTTOMRIGHT", -edge, edge } },
                onChange = function(offset) frame:ScrollTo(offset) end,
            })
            popup.scrollBar = bar
        end
        if bar ~= nil then
            bar:SetTrackHeight(rowHeight * visible)
            bar:SetRange(count, visible)
            bar:SetOffset(self._first)
        end
        markRows(self)
    end

    -- From the field's width now, which its host may have changed. Never narrower than the field,
    -- nor wider than twice it (at least 320) unless `popupMaxWidth` says so.
    local function listBounds(self)
        local ok, live = call(self, "GetWidth")
        local field = (ok and type(live) == "number" and live > 0 and live == live) and live
            or width
        local floor = math.max(field, tonumber(opts.popupWidth) or 0)
        local ceiling = tonumber(opts.popupMaxWidth) or math.max(2 * field, 320)
        -- The scrollbar's room is added to the words', so it does not cut them.
        local want = math.max(floor, self._wordsWidth or 0) + (self._wordsBand or 0)
        if want > ceiling then want = ceiling end
        return want, floor
    end

    -- To the right where it fits, else to the left, else on the side with more room, cut to that.
    function placePopup(self)
        local want, floor = listBounds(self)
        local side, wide = ctl.dropdownSide(self, want, floor)
        applyWidth(self, wide)
        if side == self._popupSide then return end
        self._popupSide = side
        call(popup, "ClearAllPoints")
        if side == "left" then
            call(popup, "SetPoint", "TOPRIGHT", self, "BOTTOMRIGHT", 0, -gap)
        else
            call(popup, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -gap)
        end
    end

    -- A new scale changes the pixels the margin and gap are made of.
    local function placeEdges(self)
        local unit = ctl.popupInset(self)
        local hang = ctl.popupGap(self)
        if unit == edge and hang == gap then return end
        edge, gap = unit, hang
        for i = 1, #popup.rows do
            call(popup.rows[i], "ClearAllPoints")
            call(popup.rows[i], "SetPoint", "TOPLEFT", popup, "TOPLEFT", edge,
                -edge - (i - 1) * rowHeight)
        end
        local bar = popup.scrollBar
        if bar ~= nil then
            call(bar, "ClearAllPoints")
            call(bar, "SetPoint", "TOPRIGHT", popup, "TOPRIGHT", -edge, -edge)
            call(bar, "SetPoint", "BOTTOMRIGHT", popup, "BOTTOMRIGHT", -edge, edge)
        end
        call(popup, "SetHeight", rowHeight * math.max(self._visible, 1) + 2 * edge)
        self._rowWidth, self._popupSide = nil, nil
    end

    local function bindRows(self)
        if not popup then return end
        local count = #self.items
        self._visible = math.min(count, self._rowCap or maxRows)
        self._tree = isTree(self)
        -- Every item is measured, not only the rows shown, so the list never widens as it scrolls.
        local widest = 0
        local function measure(row)
            if row == nil then return end
            local need = ctl.choiceNeed(row, edge)
            if need > widest then widest = need end
        end
        if count > self._visible then
            local probe = ensureRow(1)
            if probe then
                for i = 1, count do
                    bindItem(probe, self.items[i], self._tree)
                    measure(probe)
                end
            end
        end
        bindWindow(self)
        for i = 1, self._visible do measure(popup.rows[i]) end
        self._wordsWidth = widest
        self._wordsBand = count > self._visible and (UI.SCROLLBAR_WIDTH or 12) or 0
        if self:IsOpen() then placePopup(self) else applyWidth(self, (listBounds(self))) end
    end

    function frame:VisibleRows() return self._visible end
    function frame:ScrollOffset() return self._first end

    function frame:ScrollTo(first)
        first = math.floor((tonumber(first) or 0) + 0.5)
        local limit = #self.items - self._visible
        if limit < 0 then limit = 0 end
        if first > limit then first = limit end
        if first < 0 then first = 0 end
        if first == self._first then return false end
        self._first = first
        bindWindow(self)
        return true
    end

    if popup then
        call(popup, "EnableMouseWheel", true)
        call(popup, "SetScript", "OnMouseWheel", function(_, delta)
            frame:ScrollTo(frame._first - (tonumber(delta) or 0) * UI.DROPDOWN_WHEEL_ROWS)
        end)
    end

    function frame:Selected() return self._selectedId end

    function frame:ItemCount() return #self.items end

    function frame:Select(id, quiet)
        for i = 1, #self.items do
            local spec = self.items[i]
            if spec.id == id then
                if self._selectedId == id then return true end
                self._selectedId = id
                ctl.itemWords(self, spec)
                markRows(self)
                if not quiet and type(opts.onSelect) == "function" then
                    pcall(opts.onSelect, id)
                end
                return true
            end
        end
        return false
    end

    -- Chooses `selectedId`, else keeps the choice, else takes the first item, and reports nothing.
    -- An open list keeps its place unless the choice moved or a `keepOpen` pick asked for the
    -- refill.
    function frame:SetItems(list, selectedId)
        local fromPick = self._pickRefill
        self._pickRefill = nil
        self.items = ctl.dropdownItems(list)
        bindRows(self)
        local before = self._selectedId
        local want = selectedId
        if want == nil then want = before end
        self._selectedId = nil
        if not self:Select(want, true) then
            if #self.items > 0 then
                self:Select(self.items[1].id, true)
            else
                if type(opts.emptyText) == "function" then
                    self:SetWords(opts.emptyText)
                else
                    self:SetWords(nil)
                end
                markRows(self)
                self:Close()
            end
        end
        if self:IsOpen() and (fromPick or self._selectedId ~= before) then
            self:ScrollTo(revealFirst(self, self._visible))
        end
        return #self.items
    end

    function frame:IsOpen()
        if not self.popup then return false end
        local ok, shown = call(self.popup, "IsShown")
        return ok and shown == true
    end

    -- Every way a list closes ends here.
    local function standDown(self)
        if ctl.openDropdown == self then
            ctl.openDropdown = nil
            if ctl.catcher ~= nil then call(ctl.catcher, "Hide") end
            if ctl.watcher then call(ctl.watcher, "UnregisterEvent", "GLOBAL_MOUSE_DOWN") end
            UI.ReleaseEscape(self)
        end
    end

    function frame:Close()
        if not self.popup then return false end
        standDown(self)
        call(self.popup, "Hide")
        if self._listOpen then
            self._listOpen = nil
            ctl.paintDropField(self)
        end
        -- A hidden row hears no leave, so its light is put out here.
        for i = 1, #self.popup.rows do
            local row = self.popup.rows[i]
            if row._hovered then ctl.choiceLeave(row) end
        end
        return true
    end

    function frame:Open()
        if not self.popup or #self.items == 0 then return false end
        local other = ctl.openDropdown
        if other ~= nil and other ~= self then other:Close() end
        -- As many rows as the screen has room for under the field, scrolled to the current choice.
        local cap = maxRows
        local fit = ctl.rowsBelow(self, rowHeight)
        if fit ~= nil and fit < cap then cap = math.max(UI.DROPDOWN_MIN_ROWS, fit) end
        if cap > maxRows then cap = maxRows end
        local visible = math.min(#self.items, cap)
        local first = revealFirst(self, visible)
        placeEdges(self)
        if cap ~= self._rowCap or visible ~= self._visible then
            self._rowCap, self._first = cap, first
            bindRows(self)
        elseif not self:ScrollTo(first) then
            markRows(self)
        end
        placePopup(self)
        if not self.popup._dressed then
            self.popup._dressed = true
            ctl.overlay(self.popup)
        end
        call(self.popup, "Show")
        local shown = self:IsOpen()
        if shown then
            self._listOpen = true
            ctl.paintDropField(self)
            ctl.openDropdown = self
            if opts.escape ~= false then UI.HoldEscape(self, ctl.closeDropdown) end
            local watcher = type(self.popup.IsMouseOver) == "function"
                and type(self.IsMouseOver) == "function" and ctl.pressWatcher() or nil
            local catcher = watcher == nil and ctl.dropCatcher() or nil
            if watcher then call(watcher, "RegisterEvent", "GLOBAL_MOUSE_DOWN") end
            if catcher then
                local okLevel, level = call(self.popup, "GetFrameLevel")
                if okLevel and type(level) == "number" and level >= 2 then
                    call(catcher, "SetFrameLevel", level - 1)
                end
                call(catcher, "Show")
            end
        end
        return shown
    end

    function frame:PopupSide() return self._popupSide end

    -- The player's own press on the field, so the menu sounds play.
    function frame:Toggle()
        if self:IsOpen() then
            ctl.dismiss(self)
            return true
        end
        local opened = self:Open()
        if opened then ctl.sound("menuOpen") end
        return opened
    end

    local buttonRefresh = frame.Refresh
    function frame:Refresh()
        if popup then
            for i = 1, math.min(self._visible, #popup.rows) do popup.rows[i]:Refresh() end
        end
        return buttonRefresh(self)
    end

    -- A field hidden with its list open must not come back with it open.
    ctl.hookScript(frame, "OnHide", function(self) self:Close() end)
    -- The catcher is the screen's child: left shown after its window closed, it would swallow the
    -- next click anywhere.
    if popup then ctl.hookScript(popup, "OnHide", function() standDown(frame) end) end

    bindRows(frame)
    if #items == 0 then
        frame:SetItems(items)
    -- A stored choice that this build no longer has falls back to the first.
    elseif not frame:Select(opts.selected) then
        frame:Select(items[1].id)
    end
    return frame
end

-- ── UI.TreeList ───────────────────────────────────────────────────────────────
--
-- Nodes are `{ key, level, name, children, parent, hidden }`; `name` is untrusted. As in the
-- client, a pick opens the node, and a press on an open one steps back to its parent. `onPick(key)`
-- gets nil for the All row, and `SetCounts(fn)` asks `fn(nil)` for it.
function ctl.onPath(node, selected)
    local up = selected
    while up ~= nil do
        if up == node then return true end
        up = up.parent
    end
    return false
end

-- Only the open path's children are listed. Answers the last index filled in `out`.
function ctl.flattenTree(nodes, selected, out, n)
    if type(nodes) ~= "table" then return n end
    for i = 1, #nodes do
        local node = nodes[i]
        if type(node) == "table" and node.hidden ~= true then
            n = n + 1
            out[n] = node
            if node.children ~= nil and ctl.onPath(node, selected) then
                n = ctl.flattenTree(node.children, selected, out, n)
            end
        end
    end
    return n
end

function ctl.indexTree(nodes, byKey)
    if type(nodes) ~= "table" then return end
    for i = 1, #nodes do
        local node = nodes[i]
        if type(node) == "table" and node.hidden ~= true then
            if node.key ~= nil then byKey[node.key] = node end
            ctl.indexTree(node.children, byKey)
        end
    end
end

function ctl.hasShownChild(node)
    local children = node.children
    if type(children) ~= "table" then return false end
    for i = 1, #children do
        if type(children[i]) == "table" and children[i].hidden ~= true then return true end
    end
    return false
end

function ctl.treeAllText() return label("MARKET_CATEGORY_ALL", "All categories") end

function UI.TreeList(parent, opts)
    opts = options(opts) or {}
    local ground, border = opts.bg, opts.border
    if ground == nil then ground = "bg.panel" end
    if border == nil then border = "line.hard" end
    local frame = UI.Frame(parent, { width = opts.width, height = opts.height,
        point = opts.point, bg = ground or nil, border = border or nil,
        material = type(opts.material) == "string" and opts.material or nil })
    if not frame then return nil end
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local allText = type(opts.allText) == "function" and opts.allText or ctl.treeAllText
    frame.rows = {}
    frame._flat = {}
    frame._byKey = {}
    frame._roots, frame._selected, frame._countFn = nil, nil, nil
    frame._total, frame._first, frame._visible = 1, 0, 0

    local function rowWidth()
        local ok, width = call(frame, "GetWidth")
        if not ok or type(width) ~= "number" then width = 0 end
        local w = width - 2 * ctl.onePixel(frame) - UI.SCROLLBAR_WIDTH
        if w < 0 then w = 0 end
        return w
    end

    local function nodeAt(i) return i > 1 and frame._flat[i - 1] or nil end

    local function bindRow(row, i)
        local node = nodeAt(i)
        local selected = frame._selected
        local countFn = frame._countFn
        local count = nil
        if countFn ~= nil then
            local ok, value = pcall(countFn, node)
            if ok and type(value) == "number" then count = value end
        end
        row._node = node
        row._current = node == selected
        -- `SetUntrusted` sanitizes, so the words are written only when they change.
        if node == nil then
            ctl.bindChoice(row, 1, nil, count, true, false)
            if row._allRow ~= true then
                row._allRow, row._name = true, nil
                row:SetWords(allText)
            end
        else
            local glyph = nil
            local open = ctl.onPath(node, selected)
            if ctl.hasShownChild(node) then glyph = open and "chevronDown" or "chevronRight" end
            ctl.bindChoice(row, node.level, glyph, count, true, open and node ~= selected)
            if row._name ~= node.name or row._allRow then
                row._allRow, row._name = nil, node.name
                row:SetUntrusted(node.name)
            end
        end
        ctl.markChoice(row, row._current)
    end

    local onRowClick

    local function ensureRow(index)
        local row = frame.rows[index]
        if row ~= nil then return row end
        local edge = ctl.onePixel(frame)
        row = ctl.choiceRow(frame, {
            inset = inset, width = rowWidth(), height = rowHeight,
            point = { "TOPLEFT", frame, "TOPLEFT", edge, -edge - (index - 1) * rowHeight },
            rest = "text.mid", treeRest = "text.mid", low = "text.low", onClick = onRowClick,
        })
        if row == nil then return nil end
        frame.rows[index] = row
        frame["row" .. index] = row
        return row
    end

    local function bindWindow()
        local limit = frame._total - frame._visible
        if limit < 0 then limit = 0 end
        if frame._first > limit then frame._first = limit end
        if frame._first < 0 then frame._first = 0 end
        for i = 1, frame._visible do
            local row = ensureRow(i)
            if row ~= nil then
                bindRow(row, frame._first + i)
                call(row, "Show")
            end
        end
        for i = frame._visible + 1, #frame.rows do call(frame.rows[i], "Hide") end
        local bar = frame.scrollBar
        if bar ~= nil then
            bar:SetTrackHeight(rowHeight * frame._visible)
            bar:SetRange(frame._total, frame._visible)
            bar:SetOffset(frame._first)
        end
    end

    local function layout()
        local okHeight, height = call(frame, "GetHeight")
        if not okHeight or type(height) ~= "number" then height = 0 end
        local width = rowWidth()
        local edge = ctl.onePixel(frame)
        local fit = math.floor((height - 2 * edge) / rowHeight)
        if fit < 0 then fit = 0 end
        frame._fit = fit
        frame._visible = math.min(fit, frame._total)
        if frame._rowWidth ~= width then
            frame._rowWidth = width
            for i = 1, #frame.rows do call(frame.rows[i], "SetWidth", width) end
        end
        bindWindow()
    end

    local function indexOf(node)
        if node == nil then return 1 end
        for i = 1, frame._total - 1 do
            if frame._flat[i] == node then return i + 1 end
        end
        return nil
    end

    local function flatten()
        local n = ctl.flattenTree(frame._roots, frame._selected, frame._flat, 0)
        for i = #frame._flat, n + 1, -1 do frame._flat[i] = nil end
        frame._total = n + 1
        frame._visible = math.min(frame._fit or 0, frame._total)
    end

    -- `top` puts a picked category at the pane's top, as the client does; otherwise the node is
    -- only brought into view. All keeps the pane's place.
    local function reveal(node, top)
        if node == nil then return end
        local index = indexOf(node) or 1
        local first = frame._first
        if top and frame._total > frame._visible then
            first = index - 1
        elseif index <= first then
            first = index - 1
        elseif index > first + frame._visible then
            first = index - frame._visible
        end
        frame._first = first
    end

    local function select(node, top)
        if node == frame._selected then return false end
        frame._selected = node
        flatten()
        reveal(node, top)
        bindWindow()
        return true
    end

    -- As in the client, every node of the open path counts as picked, so a press on one steps back
    -- to its parent.
    function onRowClick(row)
        local node = row._node
        local target = node
        if node ~= nil and ctl.onPath(node, frame._selected) then target = node.parent end
        local moved = select(target, target ~= nil and target.level == 1)
        if moved and type(opts.onPick) == "function" then
            pcall(opts.onPick, target and target.key or nil)
        end
    end

    function frame:SetNodes(roots)
        self._roots = type(roots) == "table" and roots or nil
        for key in pairs(self._byKey) do self._byKey[key] = nil end
        ctl.indexTree(self._roots, self._byKey)
        local kept = self._selected and self._byKey[self._selected.key] or nil
        self._selected = kept
        flatten()
        reveal(kept, false)
        bindWindow()
        return self._total - 1
    end

    function frame:SetSelected(key)
        local node = key ~= nil and self._byKey[key] or nil
        return select(node, false)
    end

    function frame:Selected() return self._selected and self._selected.key or nil end

    function frame:SetCounts(fn)
        self._countFn = type(fn) == "function" and fn or nil
        bindWindow()
        return true
    end

    function frame:ContentHeight()
        return self._total * rowHeight + 2 * ctl.onePixel(self)
    end

    function frame:VisibleRows() return self._visible end
    function frame:ScrollOffset() return self._first end

    function frame:ScrollTo(first)
        first = math.floor((tonumber(first) or 0) + 0.5)
        local limit = self._total - self._visible
        if limit < 0 then limit = 0 end
        if first > limit then first = limit end
        if first < 0 then first = 0 end
        if first == self._first then return false end
        self._first = first
        bindWindow()
        return true
    end

    frame.scrollBar = UI.ScrollBar(frame, {
        point = { { "TOPRIGHT", frame, "TOPRIGHT", -ctl.onePixel(frame), -ctl.onePixel(frame) },
            { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -ctl.onePixel(frame), ctl.onePixel(frame) } },
        onChange = function(offset) frame:ScrollTo(offset) end,
    })
    call(frame, "EnableMouseWheel", true)
    call(frame, "SetScript", "OnMouseWheel", function(self, delta)
        self:ScrollTo(self._first - (tonumber(delta) or 0) * UI.STACK_WHEEL_ROWS)
    end)
    ctl.hookScript(frame, "OnSizeChanged", function() layout() end)
    layout()
    return frame
end

-- ── UI.Menu ───────────────────────────────────────────────────────────────────
--
-- One pooled frame serves every menu. An entry has `text`, `onPress`, `disabled` and `hint`, or a
-- `kind`: "title", "gap", "check" (`checked`, `onToggle`), "radio" (`checked`, `onPress`) or
-- "range" (`min`, `max`, `clamp`, `onChange`). Checks, radios and `keepOpen` leave it open. `at` is
-- `{ x, y }` in UIParent's units, `{ below = region }` or nil for the pointer.
UI.MENU_MIN_WIDTH = 140
UI.MENU_MAX_WIDTH = 320
UI.MENU_BOX_SIZE = 14

ctl.menuMethods = {}
ctl.menuMeta = { __index = ctl.menuMethods }

function UI.Menu(owner, opts)
    return setmetatable({ _owner = owner, _opts = options(opts) or {} }, ctl.menuMeta)
end

function ctl.menuShown()
    local frame = ctl.menuFrame
    if frame == nil then return false end
    local ok, shown = call(frame, "IsShown")
    return ok and shown == true
end

function ctl.menuMethods.IsOpen(menu) return ctl.menuOwner == menu and ctl.menuShown() end

function ctl.menuMethods.OwnerIs(menu, frame)
    return menu._owner == frame and menu:IsOpen()
end

function ctl.menuMethods.Close(menu)
    if ctl.menuOwner ~= menu or ctl.menuFrame == nil then return false end
    ctl.menuFrame:Close()
    return true
end

function ctl.menuChecked(entry)
    local checked = entry.checked
    if type(checked) == "function" then
        local ok, value = pcall(checked)
        return ok and value == true
    end
    return checked == true
end

-- A plain `checked` flips here; where it is a function, `onToggle` must change what it answers.
function ctl.menuPress(row)
    local entry = row._entry
    if type(entry) ~= "table" then return end
    local kind = entry.kind
    if kind == "check" then
        local now = not ctl.menuChecked(entry)
        if type(entry.checked) ~= "function" then entry.checked = now end
        ctl.sound(now and "checkOn" or "checkOff")
        if type(entry.onToggle) == "function" then pcall(entry.onToggle, now) end
        ctl.menuMarks(ctl.menuFrame)
        return
    end
    ctl.sound("press")
    if kind == "radio" or entry.keepOpen == true then
        if type(entry.onPress) == "function" then pcall(entry.onPress) end
        ctl.menuMarks(ctl.menuFrame)
        return
    end
    ctl.menuFrame:Close()
    if type(entry.onPress) == "function" then pcall(entry.onPress) end
end

function ctl.menuMarks(frame)
    if frame == nil or not ctl.menuShown() then return end
    for i = 1, #frame.rows do
        local row = frame.rows[i]
        local entry = row._entry
        local kind = type(entry) == "table" and entry.kind or nil
        local checked = (kind == "check" or kind == "radio") and ctl.menuChecked(entry)
        if row.box ~= nil then row.box:SetChecked(kind == "check" and checked) end
        local current = kind == "radio" and checked
        ctl.markChoice(row, current)
        if row._current ~= current then
            row._current = current
            ctl.inkChoice(row)
        end
    end
end

function ctl.buildMenu()
    local root = _G.UIParent
    if type(root) ~= "table" then return nil end
    local menu = UI.Frame(root, { strata = ctl.POPUP_STRATA,
        width = UI.MENU_MIN_WIDTH, height = themeRow("nav", 24) })
    if menu == nil then return nil end
    call(menu, "Hide")
    local okLevel, level = call(menu, "GetFrameLevel")
    if not okLevel or type(level) ~= "number" or level < 2 then call(menu, "SetFrameLevel", 2) end
    ctl.overlay(menu)
    -- The press watcher reads an open layer's field and its list; the menu is both.
    menu.popup = menu
    menu.rows = {}
    function menu:Close()
        -- As in the client's own menu, closing commits what was typed in the level boxes.
        local range = self.range
        if range ~= nil and range._entry ~= nil and not self._closing then
            self._closing = true
            range:ClearFocus()
            range:Commit()
            self._closing = nil
        end
        if range ~= nil then range._entry = nil end
        self._anchor, self._entries = nil, nil
        if ctl.openDropdown == self then
            ctl.openDropdown = nil
            if ctl.catcher ~= nil then call(ctl.catcher, "Hide") end
            if ctl.watcher then call(ctl.watcher, "UnregisterEvent", "GLOBAL_MOUSE_DOWN") end
            UI.ReleaseEscape(self)
        end
        ctl.menuOwner = nil
        call(self, "Hide")
        for i = 1, #self.rows do
            if self.rows[i]._hovered then ctl.choiceLeave(self.rows[i]) end
        end
    end
    -- However the menu was hidden, the open layer is given up.
    ctl.hookScript(menu, "OnHide", function(self)
        if ctl.openDropdown == self or ctl.menuOwner ~= nil then self:Close() end
    end)
    ctl.menuFrame = menu
    return menu
end

function ctl.scaleOf(region)
    local ok, scale = call(region, "GetEffectiveScale")
    if not ok or type(scale) ~= "number" or scale <= 0 or scale ~= scale then return nil end
    return scale
end

-- Its edges are one physical pixel at the old scale, so they are sized again.
function ctl.scaleMenu(frame, scale)
    local ok, current = call(frame, "GetScale")
    if ok and type(current) == "number" and math.abs(current - scale) < 1e-6 then return end
    if not call(frame, "SetScale", scale) then return end
    local theme = themeTable()
    if theme and type(theme.ResnapHairlines) == "function" then pcall(theme.ResnapHairlines) end
end

-- In the menu's own units, opening toward the room.
function ctl.menuPoint(menu, at, width, height)
    local root = _G.UIParent
    local rootScale = ctl.scaleOf(root) or 1
    local scale = ctl.scaleOf(ctl.menuFrame) or rootScale
    -- Turns UIParent's units into the menu's.
    local ratio = rootScale / scale
    local x, y
    if type(at) == "table" then
        x, y = tonumber(at.x or at[1]), tonumber(at.y or at[2])
        if x ~= nil and y ~= nil then x, y = x * ratio, y * ratio end
    end
    if (x == nil or y == nil) and type(_G.GetCursorPosition) == "function" then
        local ok, cx, cy = pcall(_G.GetCursorPosition)
        if ok and type(cx) == "number" and type(cy) == "number" then
            x, y = cx / scale, cy / scale
        end
    end
    local owner = menu._owner
    if (x == nil or y == nil) and type(owner) == "table"
        and type(owner.GetCenter) == "function" then
        local okCentre, cx, cy = pcall(owner.GetCenter, owner)
        if okCentre and type(cx) == "number" and type(cy) == "number" then
            local own = (ctl.scaleOf(owner) or scale) / scale
            x, y = cx * own, cy * own
        end
    end
    if x == nil or y == nil then return nil end
    local okWidth, rootWidth = call(root, "GetWidth")
    local okHeight, rootHeight = call(root, "GetHeight")
    if okWidth and type(rootWidth) == "number" then
        rootWidth = rootWidth * ratio
    else
        rootWidth = x + width
    end
    if okHeight and type(rootHeight) == "number" then
        rootHeight = rootHeight * ratio
    else
        rootHeight = y
    end
    local left = x
    if left + width > rootWidth then left = x - width end
    if left + width > rootWidth then left = rootWidth - width end
    if left < 0 then left = 0 end
    local top = y
    if top - height < 0 then top = y + height end
    if top > rootHeight then top = rootHeight end
    if top - height < 0 then top = height end
    return left, top
end

-- Under the region, or over it where the screen has no room below. Anchored to the region only
-- where the client cannot say where it is.
function ctl.anchorBelow(frame, region, width, height)
    local edge = ctl.onePixel(frame)
    local scale = ctl.scaleOf(frame) or 1
    local own = (ctl.scaleOf(region) or scale) / scale
    local root = _G.UIParent
    local okLeft, left = call(region, "GetLeft")
    local okRight, right = call(region, "GetRight")
    local okTop, top = call(region, "GetTop")
    local okBottom, bottom = call(region, "GetBottom")
    if okLeft and okRight and okTop and okBottom and type(left) == "number"
        and type(right) == "number" and type(top) == "number" and type(bottom) == "number"
        and left == left and bottom == bottom then
        local ratio = (ctl.scaleOf(root) or 1) / scale
        local okWidth, rootWidth = call(root, "GetWidth")
        rootWidth = (okWidth and type(rootWidth) == "number") and rootWidth * ratio
            or (left * own + width)
        local x = left * own
        if x + width > rootWidth then x = right * own - width end
        if x < 0 then x = 0 end
        local y = bottom * own - edge
        if y - height < 0 then y = top * own + edge + height end
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", root, "BOTTOMLEFT", x, y)
        frame._left, frame._top = x, y
        return
    end
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", region, "BOTTOMLEFT", 0, -edge)
end

function ctl.menuEntryHeight(entry, rowHeight)
    local kind = entry.kind
    if kind == "range" then return ctl.control("md", 22) + 2 * themeSpace("sm", 4) end
    if kind == "title" then return rowHeight - themeSpace("sm", 4) end
    if kind == "gap" then return themeSpace("sm", 4) end
    return rowHeight
end

-- Answers the width the entry needs.
function ctl.bindMenuRow(frame, row, entry, inset, edge)
    local kind = entry.kind
    row._entry = entry
    row._hintFn = type(entry.hint) == "function" and entry.hint or nil
    row._quality = (kind == "check" or kind == "radio") and tonumber(entry.quality) or nil
    row._restPlain = kind == "title" and "text.head" or "text.hi"
    ctl.bindChoice(row, 1, nil, nil, false, false)
    if kind == "check" then
        if row.box == nil then
            row.box = UI.CheckBox(row, { size = UI.MENU_BOX_SIZE,
                point = { "LEFT", row, "LEFT", inset, 0 } })
            -- The row takes the click; the box is its picture.
            if row.box then
                call(row.box, "EnableMouse", false)
                call(row.box, "SetScript", "OnClick", nil)
            end
        end
        local left = inset + UI.MENU_BOX_SIZE + themeSpace("sm", 4)
        if row._captionLeft ~= left then
            row._captionLeft = left
            if row.caption ~= nil then ctl.placeCaption(row, row.caption) end
        end
    end
    if row.box ~= nil then call(row.box, kind == "check" and "Show" or "Hide") end
    if kind == "gap" or kind == "range" then
        row:SetUntrusted(nil)
    elseif type(entry.text) == "function" then
        row:SetWords(entry.text)
    else
        row:SetUntrusted(entry.text ~= nil and tostring(entry.text) or nil)
    end
    -- A disabled entry still takes the pointer, to light faintly and show a cut name; the greyed
    -- press refuses the click.
    local pressable = kind ~= "title" and kind ~= "gap" and kind ~= "range"
    row:SetUIEnabled(not pressable or entry.disabled ~= true)
    call(row, "EnableMouse", pressable)
    -- `SetUIEnabled` painted the words in the row's own token, so they are inked again.
    row._words = nil
    ctl.inkChoice(row)
    if kind == "range" then
        local range = frame.range
        return range and (range:Measure() + 2 * inset + 2 * (edge or 1)) or 0
    end
    return ctl.choiceNeed(row, edge)
end

-- One pair of level boxes serves every menu.
function ctl.menuRange(frame)
    if frame.range ~= nil then return frame.range or nil end
    local range = UI.LevelRange(frame, {
        onChange = function(lo, hi)
            local entry = frame.range and frame.range._entry
            if entry ~= nil and type(entry.onChange) == "function" then
                pcall(entry.onChange, lo, hi)
            end
        end,
        onEscape = function() if ctl.menuShown() then frame:Close() end end,
    })
    frame.range = range or false
    if range then call(range, "Hide") end
    return range
end

-- Answers the width and height, or nil where a row cannot be made.
function ctl.layMenu(frame, entries)
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local edge = ctl.popupInset(frame)
    local widest = UI.MENU_MIN_WIDTH
    local range = nil
    for i = 1, #entries do
        local row = frame.rows[i]
        if row == nil then
            row = ctl.choiceRow(frame, { inset = inset, height = rowHeight,
                width = UI.MENU_MIN_WIDTH - 2 * edge, hover = { "bg.active", 0.5 },
                onClick = ctl.menuPress })
            if row == nil then return nil end
            frame.rows[i] = row
            frame["row" .. i] = row
        end
        local entry = entries[i]
        if entry.kind == "range" and range == nil then
            range = ctl.menuRange(frame)
            if range then
                range._entry = entry
                range:SetClamp(entry.clamp)
                range:SetRange(entry.min, entry.max)
            end
        end
        local need = ctl.bindMenuRow(frame, row, entry, inset, edge)
        if need > widest then widest = need end
    end
    if frame.range and range == nil then
        frame.range._entry = nil
        call(frame.range, "Hide")
    end
    if widest > UI.MENU_MAX_WIDTH then widest = UI.MENU_MAX_WIDTH end
    local y = edge
    for i = 1, #frame.rows do
        local row = frame.rows[i]
        local entry = entries[i]
        if entry ~= nil then
            local height = ctl.menuEntryHeight(entry, rowHeight)
            local kind = entry.kind
            -- The level boxes stand on the menu itself, so no press may lie under them.
            if kind == "gap" or kind == "range" then
                call(row, "Hide")
            else
                call(row, "ClearAllPoints")
                call(row, "SetPoint", "TOPLEFT", frame, "TOPLEFT", edge, -y)
                call(row, "SetSize", widest - 2 * edge, height)
                call(row, "Show")
            end
            if kind == "range" and range ~= nil and range._entry == entry then
                call(range, "ClearAllPoints")
                call(range, "SetPoint", "LEFT", frame, "TOPLEFT", edge + inset, -(y + height / 2))
                call(range, "Show")
            end
            y = y + height
        else
            row._entry = nil
            call(row, "Hide")
        end
    end
    frame._entries = entries
    ctl.menuMarks(frame)
    return widest, y + edge
end

function ctl.menuMethods.Open(menu, entries, at)
    if type(entries) ~= "table" or #entries == 0 then
        menu:Close()
        return false
    end
    local frame = ctl.menuFrame or ctl.buildMenu()
    if frame == nil then return false end
    local other = ctl.openDropdown
    if other ~= nil and other ~= frame then other:Close() end
    -- Closing commits the other menu's level boxes to their own entry before this one's rows take
    -- the frame.
    if ctl.menuOwner ~= nil and ctl.menuOwner ~= menu and ctl.menuShown() then frame:Close() end
    -- The shared frame is UIParent's child, so it takes its owner's scale: a scaled window's menu
    -- matches its rows.
    local ownerScale, rootScale = ctl.scaleOf(menu._owner), ctl.scaleOf(_G.UIParent)
    if ownerScale ~= nil and rootScale ~= nil then
        ctl.scaleMenu(frame, ownerScale / rootScale)
    end
    local widest, height = ctl.layMenu(frame, entries)
    if widest == nil then return false end
    call(frame, "SetSize", widest, height)
    local below = type(at) == "table" and type(at.below) == "table" and at.below or nil
    if below ~= nil then
        ctl.anchorBelow(frame, below, widest, height)
    else
        local left, top = ctl.menuPoint(menu, at, widest, height)
        if left == nil then return false end
        call(frame, "ClearAllPoints")
        call(frame, "SetPoint", "TOPLEFT", _G.UIParent, "BOTTOMLEFT", left, top)
        frame._left, frame._top = left, top
    end
    frame._anchor = below
    ctl.menuOwner = menu
    if not menu._watchingOwner and menu._owner ~= nil then
        menu._watchingOwner = true
        ctl.hookScript(menu._owner, "OnHide", function()
            if ctl.menuOwner == menu then ctl.menuFrame:Close() end
        end)
    end
    local opening = not ctl.menuShown()
    if opening then call(frame, "Show") end
    if not ctl.menuShown() then return false end
    if opening then ctl.sound("menuOpen") end
    -- Again, because this does nothing while the menu is hidden.
    ctl.menuMarks(frame)
    if ctl.openDropdown ~= frame then
        ctl.openDropdown = frame
        UI.HoldEscape(frame, ctl.closeDropdown)
        local watcher = type(frame.IsMouseOver) == "function" and ctl.pressWatcher() or nil
        local catcher = watcher == nil and ctl.dropCatcher() or nil
        if watcher then call(watcher, "RegisterEvent", "GLOBAL_MOUSE_DOWN") end
        if catcher then
            local okLevel, level = call(frame, "GetFrameLevel")
            if okLevel and type(level) == "number" and level >= 2 then
                call(catcher, "SetFrameLevel", level - 1)
            end
            call(catcher, "Show")
        end
    end
    return true
end

-- Keeps the menu's top-left corner and the words being typed in its level boxes.
function ctl.menuMethods.Rebind(menu, entries)
    local frame = ctl.menuFrame
    if frame == nil or frame._closing or not menu:IsOpen() then return false end
    if type(entries) ~= "table" or #entries == 0 then
        menu:Close()
        return false
    end
    local range = frame.range
    local typing = range and range._entry ~= nil and { range.min:GetContents(),
        range.max:GetContents() } or nil
    local widest, height = ctl.layMenu(frame, entries)
    if widest == nil then return false end
    if typing ~= nil and range._entry ~= nil then
        ctl.showLevelText(range.min, typing[1])
        ctl.showLevelText(range.max, typing[2])
    end
    call(frame, "SetSize", widest, height)
    if frame._anchor ~= nil then
        ctl.anchorBelow(frame, frame._anchor, widest, height)
        return true
    end
    local top = frame._top or height
    if top - height < 0 then top = height end
    frame._top = top
    call(frame, "ClearAllPoints")
    call(frame, "SetPoint", "TOPLEFT", _G.UIParent, "BOTTOMLEFT", frame._left or 0, top)
    return true
end

function ctl.showLevelText(box, text)
    if box ~= nil and box:GetContents() ~= text then box:SetContents(text) end
end

-- ── UI.PopupList ──────────────────────────────────────────────────────────────
--
-- The dropdown's list without its field, for a view that draws its own control; items are as in
-- `UI.Dropdown`. `Toggle()` is the player's press and sounds, `Open()` and `Close()` are silent. A
-- press on `owner` is left to `owner`. A pick closes the list before `onPick(id, item)` runs.
function ctl.lightOwner(owner, lit)
    if type(owner) ~= "table" or owner._dropField ~= true then return end
    lit = lit or nil
    if owner._listOpen == lit then return end
    owner._listOpen = lit
    ctl.paintDropField(owner)
end

function UI.PopupList(owner, opts)
    opts = options(opts) or {}
    if type(owner) ~= "table" then return nil end
    local okWidth, ownerWidth = call(owner, "GetWidth")
    local width = tonumber(opts.width)
        or (okWidth and type(ownerWidth) == "number" and ownerWidth > 0 and ownerWidth) or 160
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local edge = ctl.popupInset(owner)
    local maxRows = math.max(1, math.floor(tonumber(opts.maxRows) or UI.DROPDOWN_MAX_ROWS))
    local frame = UI.Frame(owner, { width = width, height = rowHeight + 2 * edge,
        strata = ctl.POPUP_STRATA })
    if not frame then return nil end
    call(frame, "ClearAllPoints")
    if type(opts.point) == "table" then
        anchor(frame, opts.point)
    else
        call(frame, "SetPoint", "TOPLEFT", owner, "BOTTOMLEFT", 0, -ctl.popupGap(owner))
    end
    call(frame, "Hide")
    local okLevel, level = call(frame, "GetFrameLevel")
    if not okLevel or type(level) ~= "number" or level < 2 then call(frame, "SetFrameLevel", 2) end
    ctl.overlay(frame)
    frame.popup, frame._anchor = frame, owner
    frame.rows, frame.items = {}, {}
    frame._first, frame._visible = 0, 0

    local function pick(row)
        local item = row._item
        if item == nil then return end
        frame._selectedId = item.id
        ctl.dismiss(frame)
        if type(opts.onPick) == "function" then pcall(opts.onPick, item.id, item) end
    end

    -- Read live: a view may resize the list after the build.
    local function rowWidth()
        local band = (#frame.items > frame._visible) and UI.SCROLLBAR_WIDTH or 0
        local ok, live = call(frame, "GetWidth")
        local wide = (ok and type(live) == "number" and live == live and live > 0) and live
            or width
        return wide - 2 * edge - band
    end

    local function ensureRow(i)
        local row = frame.rows[i]
        if row ~= nil then return row end
        row = ctl.choiceRow(frame, { inset = inset, width = rowWidth(), height = rowHeight,
            point = { "TOPLEFT", frame, "TOPLEFT", edge, -edge - (i - 1) * rowHeight },
            hover = { "bg.active", 0.5 }, onClick = pick })
        if row == nil then return nil end
        frame.rows[i] = row
        frame["row" .. i] = row
        return row
    end

    local function bindWindow()
        local count, visible = #frame.items, frame._visible
        local limit = math.max(0, count - visible)
        if frame._first > limit then frame._first = limit end
        if frame._first < 0 then frame._first = 0 end
        local wide = rowWidth()
        for i = 1, visible do
            local row = ensureRow(i)
            local item = frame.items[frame._first + i]
            if row ~= nil and item ~= nil then
                row._item = item
                if row._boundWidth ~= wide then
                    row._boundWidth = wide
                    call(row, "SetWidth", wide)
                end
                ctl.bindChoice(row, 1, nil, nil, false, false)
                ctl.itemWords(row, item)
                local current = item.id == frame._selectedId
                ctl.markChoice(row, current)
                if row._current ~= current then
                    row._current = current
                    ctl.inkChoice(row)
                end
                if type(opts.bindRow) == "function" then pcall(opts.bindRow, row, item) end
                call(row, "Show")
            end
        end
        for i = visible + 1, #frame.rows do
            frame.rows[i]._item = nil
            call(frame.rows[i], "Hide")
        end
        call(frame, "SetHeight", rowHeight * math.max(visible, 1) + 2 * edge)
        local bar = frame.scrollBar
        if bar == nil and count > visible then
            bar = UI.ScrollBar(frame, {
                point = { { "TOPRIGHT", frame, "TOPRIGHT", -edge, -edge },
                    { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -edge, edge } },
                onChange = function(offset) frame:ScrollTo(offset) end,
            })
            frame.scrollBar = bar
        end
        if bar ~= nil then
            bar:SetTrackHeight(rowHeight * visible)
            bar:SetRange(count, visible)
            bar:SetOffset(frame._first)
        end
    end

    function frame:SetItems(items, selectedId)
        self.items = ctl.dropdownItems(items)
        if selectedId ~= nil then self._selectedId = selectedId end
        self._visible = math.min(#self.items, self._rowCap or maxRows)
        bindWindow()
        if #self.items == 0 then self:Close() end
        return #self.items
    end

    -- Moves only for a choice out of view, which it centres.
    local function revealFirst(visible)
        local first = frame._first
        for i = 1, #frame.items do
            if frame.items[i].id == frame._selectedId then
                if i <= first or i > first + visible then first = i - math.ceil(visible / 2) end
                break
            end
        end
        return first
    end

    -- Shows fewer rows where the screen has less room. Where even the fewest do not fit below but
    -- do above, the list hangs above its owner until the next opening.
    local function placeOnScreen(self)
        if self._home ~= nil then
            local home = self._home
            local ok, point = call(self, "GetPoint", 1)
            if ok and point == home.flipped then
                call(self, "ClearAllPoints")
                call(self, "SetPoint", home[1], home[2], home[3], home[4], home[5])
            end
            self._home = nil
        end
        local cap = maxRows
        local below = ctl.rowsBelow(owner, rowHeight)
        if below ~= nil and below < cap then cap = math.max(UI.DROPDOWN_MIN_ROWS, below) end
        local visible = math.min(#self.items, cap)
        if below == nil or below >= visible then return cap, visible end
        local above = ctl.rowsAbove(owner, rowHeight)
        if above == nil or above < visible or above <= below then return cap, visible end
        if type(self.GetPoint) ~= "function" then return cap, visible end
        local ok, point, relativeTo, relativePoint, x, y = pcall(self.GetPoint, self, 1)
        if not ok or type(point) ~= "string" or type(relativePoint) ~= "string"
            or not point:find("^TOP") or not relativePoint:find("^BOTTOM") then
            return cap, visible
        end
        local flipped = point:gsub("^TOP", "BOTTOM")
        self._home = { point, relativeTo, relativePoint, x, y, flipped = flipped }
        call(self, "ClearAllPoints")
        call(self, "SetPoint", flipped, relativeTo, (relativePoint:gsub("^BOTTOM", "TOP")),
            x, -(tonumber(y) or 0))
        return cap, visible
    end

    function frame:Select(id)
        self._selectedId = id
        bindWindow()
        return true
    end

    function frame:Selected() return self._selectedId end
    function frame:Row(i) return self.rows[i] end
    function frame:VisibleRows() return self._visible end

    function frame:ScrollTo(first)
        first = math.floor((tonumber(first) or 0) + 0.5)
        local limit = math.max(0, #self.items - self._visible)
        if first > limit then first = limit end
        if first < 0 then first = 0 end
        if first == self._first then return false end
        self._first = first
        bindWindow()
        return true
    end

    call(frame, "EnableMouseWheel", true)
    call(frame, "SetScript", "OnMouseWheel", function(self, delta)
        self:ScrollTo(self._first - (tonumber(delta) or 0) * UI.DROPDOWN_WHEEL_ROWS)
    end)

    function frame:IsOpen()
        local ok, shown = call(self, "IsShown")
        return ok and shown == true
    end

    local function standDown(self)
        ctl.lightOwner(owner, false)
        if ctl.openDropdown ~= self then return end
        ctl.openDropdown = nil
        if ctl.catcher ~= nil then call(ctl.catcher, "Hide") end
        if ctl.watcher then call(ctl.watcher, "UnregisterEvent", "GLOBAL_MOUSE_DOWN") end
        UI.ReleaseEscape(self)
    end

    function frame:Close()
        standDown(self)
        call(self, "Hide")
        for i = 1, #self.rows do
            if self.rows[i]._hovered then ctl.choiceLeave(self.rows[i]) end
        end
        return true
    end

    function frame:Open()
        if #self.items == 0 then return false end
        local other = ctl.openDropdown
        if other ~= nil and other ~= self then other:Close() end
        local cap, visible = placeOnScreen(self)
        local first = revealFirst(visible)
        if cap ~= self._rowCap or visible ~= self._visible then
            self._rowCap, self._visible, self._first = cap, visible, first
            bindWindow()
        else
            self:ScrollTo(first)
        end
        call(self, "Show")
        if not self:IsOpen() then return false end
        ctl.lightOwner(owner, true)
        if ctl.openDropdown ~= self then
            ctl.openDropdown = self
            if opts.escape ~= false then UI.HoldEscape(self, ctl.closeDropdown) end
            local watcher = type(self.IsMouseOver) == "function" and ctl.pressWatcher() or nil
            local catcher = watcher == nil and ctl.dropCatcher() or nil
            if watcher then call(watcher, "RegisterEvent", "GLOBAL_MOUSE_DOWN") end
            if catcher then
                local okAt, at = call(self, "GetFrameLevel")
                if okAt and type(at) == "number" and at >= 2 then
                    call(catcher, "SetFrameLevel", at - 1)
                end
                call(catcher, "Show")
            end
        end
        return true
    end

    function frame:Toggle()
        if self:IsOpen() then
            ctl.dismiss(self)
            return true
        end
        local opened = self:Open()
        if opened then ctl.sound("menuOpen") end
        return opened
    end

    -- However it was hidden, its own shown flag goes too, or it would stand open when its window
    -- comes back.
    ctl.hookScript(frame, "OnHide", ctl.popupHidden)
    frame._standDown = standDown
    return frame
end

function ctl.popupHidden(popup)
    popup._standDown(popup)
    local ok, shown = call(popup, "IsShown")
    if ok and shown == true then popup:Close() end
end

-- ── 15. UI.ProgressBar ──────────────────────────────────────────────────────
--
-- Drawn with the addon's own art on plain frames, so that it looks alike on every client. A pair
-- that makes no valid share shows an indeterminate track, never a clamped number.
local DEFAULT_BAR_HEIGHT = 8

-- The narrowest fill that still holds its two round ends.
local function fillLeast(bar)
    local shape = bar.fill and bar.fill.shape
    local cap = shape ~= nil and not shape.flat and tonumber(shape.corner) or nil
    if cap ~= nil and 2 * cap > bar._barHeight then return 2 * cap end
    return bar._barHeight
end

-- A run between the round ends that is under a physical pixel would show as a seam. The ends then
-- meet with no run or, where they are together narrower than the bar is tall, it gets one whole
-- pixel.
local function fillWidth(bar, drawn)
    local shape = bar.fill.shape
    local cap = shape ~= nil and not shape.flat and tonumber(shape.corner) or nil
    if cap == nil then return drawn end
    local run, pixel = drawn - 2 * cap, ctl.onePixel(bar.fill)
    if run <= 1e-6 or run >= pixel - 1e-6 then return drawn end
    if 2 * cap < bar._barHeight then return 2 * cap + pixel end
    return 2 * cap
end

-- A run of nothing between the round ends draws a seam, so it is hidden.
local function trimRun(bar, width)
    local shape = bar.fill.shape
    local run = shape ~= nil and not shape.flat and shape.regions[2] or nil
    if run == nil then return end
    local spans = width - 2 * (tonumber(shape.corner) or 0) >= ctl.onePixel(bar.fill) - 1e-6
    call(run, spans and "Show" or "Hide")
end

function UI.ProgressBar(parent, opts)
    opts = options(opts) or {}
    local height = type(opts.height) == "number" and opts.height or DEFAULT_BAR_HEIGHT
    local width = type(opts.width) == "number" and opts.width or 120
    local frame = createFrame("Frame", parent, opts.template)
    if not frame then return nil end
    -- For callers that would dress a client StatusBar themselves: this bar is never one.
    frame._statusBar = false
    sizeFrame(frame, width, height)
    anchor(frame, opts.point)
    -- The rim keeps 3:1 contrast on the bar's ground, so that the player sees where the bar ends.
    frame.rail = ctl.piece("pill", frame, { token = "bar.track", rim = "bar.rim",
        thickness = height, layer = "BACKGROUND", sublevel = -7 })
    if frame.rail ~= nil then
        frame.track = frame.rail.regions[1]
    else
        frame.track = fillBackground(frame, "bar.track")
    end

    local fillColor = opts.color or "accent"
    frame.fill = createFrame("Frame", frame)
    if frame.fill then
        call(frame.fill, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
        call(frame.fill, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        call(frame.fill, "SetWidth", height)
        frame.fill.shape = ctl.piece("pill", frame.fill, { token = fillColor,
            thickness = height, layer = "BACKGROUND", sublevel = -7 })
        if frame.fill.shape == nil then
            frame.fill.ground = fillBackground(frame.fill, fillColor)
        end
        call(frame.fill, "Hide")
    end
    -- Not `_width`: the client may keep a field of that name on a frame, and our sums would follow
    -- its resizes. The build width stands in only until the bar has a drawn one.
    frame._barWidth, frame._barHeight = width, height

    -- Fills against the width the bar is drawn at, because a host may stretch it between two
    -- anchors.
    function frame:FillToWidth()
        local fill = self.fill
        if fill == nil then return false end
        local ok, live = call(self, "GetWidth")
        local span = (ok and type(live) == "number" and live == live and live > 0) and live
            or self._barWidth
        local fraction = self._fraction or 0
        if self._fillSpan == span and self._fillShare == fraction then return true end
        self._fillSpan, self._fillShare = span, fraction
        local share = span * fraction
        if share > 0 then
            local drawn = fillWidth(self, math.max(share, math.min(fillLeast(self), span)))
            call(fill, "SetWidth", drawn)
            trimRun(self, drawn)
            call(fill, "Show")
        else
            call(fill, "Hide")
        end
        return true
    end
    ctl.hookScript(frame, "OnSizeChanged", function(self) self:FillToWidth() end)
    -- A new scale cuts the round ends again, so the fill is measured again.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self._fillSpan = nil
        self:FillToWidth()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    function frame:SetProgress(done, total)
        if self._done == done and self._total == total then
            return self._indeterminate ~= true
        end
        self._done, self._total = done, total
        local a, b = tonumber(done), tonumber(total)
        local valid = a ~= nil and b ~= nil and a == a and b == b
            and b > 0 and a >= 0 and a <= b
        self._indeterminate = not valid
        local fraction = valid and (a / b) or 0
        self._fraction = valid and fraction or nil
        self:FillToWidth()
        local trackToken = valid and "bar.track" or "line.soft"
        if self.track and self._trackToken ~= trackToken then
            self._trackToken = trackToken
            if self.rail ~= nil then
                self.rail:Paint(trackToken)
                -- A bar with no count has no end for the rim to mark.
                if self.rail.rim ~= nil then self.rail.rim:SetShown(valid) end
            else
                paintTexture(self.track, trackToken)
            end
        end
        return valid
    end

    function frame:Fraction() return self._fraction end
    function frame:IsIndeterminate() return self._indeterminate == true end
    -- The share from 0 to 1, as a client StatusBar would answer it; 0 where there is none.
    function frame:GetValue() return self._fraction or 0 end

    -- `frame` equals no pair, so the first one is always read, even nil and nil.
    frame._done = frame
    frame:SetProgress(opts.done, opts.total)
    return frame
end

-- ── 16. UI.Divider ──────────────────────────────────────────────────────────
--
-- `thickness` is in physical pixels. The caller's `point` replaces the default anchors: a rule held
-- by both would take its thickness from them. opts: color, orientation ("V"), thickness, inset,
-- layer, point.
function UI.Divider(parent, opts)
    opts = options(opts) or {}
    local vertical = opts.orientation == "V"
    local texture = ctl.rule(parent, opts.layer or "OVERLAY", opts.color or "line.soft",
        vertical and "w" or "h",
        type(opts.thickness) == "number" and opts.thickness or 1)
    if not texture then return nil end
    if anchor(texture, opts.point) > 0 then return texture end
    local inset = type(opts.inset) == "number" and opts.inset or 0
    if vertical then
        call(texture, "SetPoint", "TOP", parent, "TOP", 0, -inset)
        call(texture, "SetPoint", "BOTTOM", parent, "BOTTOM", 0, inset)
    else
        call(texture, "SetPoint", "LEFT", parent, "LEFT", inset, 0)
        call(texture, "SetPoint", "RIGHT", parent, "RIGHT", -inset, 0)
    end
    return texture
end
-- A do-block, for Lua 5.1's limit of 200 locals in one chunk.
do
-- ── 17. UI.Badge — the state pill ───────────────────────────────────────────
--
-- State is never shown by colour alone: a mark, its colour, then a short word. `wordColor = "text"`
-- paints the word text.hi, which a list row needs to stay readable. The mark has a slot of fixed
-- width, so that every word in a column starts at one x.
UI.BADGE_GLYPH_SLOT = 12

-- A status word is a label: capitalised, no full stop. `glyph` is a status's own mark where another
-- status has the same tone, so that a column tells them apart without the word. Each key stands
-- beside its fallback because the locale scanner reads the pair.
local STATUS = {
    ready = { state = "ok", word = function() return label("UI_STATUS_READY", "Ready") end },
    queued = { state = "muted",
        word = function() return label("UI_STATUS_QUEUED", "Queued") end },
    waiting = { state = "info",
        word = function() return label("UI_STATUS_WAITING", "Waiting") end },
    blocked = { state = "warn",
        word = function() return label("UI_STATUS_BLOCKED", "Blocked") end },
    attention = { state = "danger",
        word = function() return label("UI_STATUS_ATTENTION", "Needs a look") end },
    done = { state = "ok", glyph = "v", glyphName = "check",
        word = function() return label("UI_STATUS_DONE", "Done") end },
    skipped = { state = "muted", glyph = ">", glyphName = "chevronRight",
        word = function() return label("UI_STATUS_SKIPPED", "Skipped") end },
}

UI.STATUS_IDS = { "ready", "queued", "waiting", "blocked", "attention", "done", "skipped" }

-- Marks for a surface's own word that borrows a status's tone without being that status. SetState
-- takes these ids where it takes a status id.
local OWN_MARKS = {
    toRead = { glyph = "=", glyphName = "menu" },
    byHand = { glyph = "^", glyphName = "external" },
}

function UI.StatusState(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    return entry and entry.state or nil
end

-- nil for an unknown id, because a mistyped id must never reach the player's screen.
function UI.StatusWord(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.word()
end

function UI.StatusGlyph(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.glyph or stateGlyph(entry.state)
end

function UI.StatusGlyphName(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.glyphName or UI.StateGlyphName(entry.state)
end

function UI.Badge(parent, opts)
    opts = options(opts) or {}
    local baseHeight = opts.height or themeRow("compact", 16)
    local frame = UI.Frame(parent, {
        width = opts.width, height = baseHeight,
        point = opts.point, bg = opts.bg,
    })
    if not frame then return nil end
    frame._baseHeight, frame._fitHeight = baseHeight, baseHeight
    local xs = themeSpace("xs", 2)
    frame.glyph = UI.Label(frame, {
        font = "body", width = UI.BADGE_GLYPH_SLOT, justify = "CENTER",
        point = { "LEFT", frame, "LEFT", 0, 0 },
    })
    -- The drawn glyph stands in for the ASCII mark under it.
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "body", UI.BADGE_GLYPH_SLOT)
    -- A badge in a list cell takes the row's type step, so that its word sits on its neighbours'
    -- line.
    frame._font = type(opts.font) == "string" and opts.font or "small"
    frame.text = UI.Label(frame, {
        font = frame._font,
        point = { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT", xs, 0 },
    })
    if not frame.glyph and not frame.text then return nil end
    frame._wordColor = opts.wordColor == "text" and "text" or "state"
    -- `bounded`: the caller's two horizontal anchors give the badge its width.
    frame._bounded = type(opts.width) == "number" or opts.bounded == true
    frame._baseWidth = type(opts.width) == "number" and opts.width or nil
    frame._wordCut, frame._wordLead, frame._lead = false, 0, 0

    -- Not latched, because a colour-vision change repaints a state that did not change.
    local function paintHues(self)
        local descriptor = themeState(self._state)
        if self.glyph and descriptor then
            call(self.glyph, "SetTextColor", descriptor.r, descriptor.g, descriptor.b, 1)
        end
        if self.glyphMark and descriptor then
            ctl.tintState(self.glyphMark, self._state, descriptor)
        end
        if self.text then
            if self._wordColor == "text" then
                paintText(self.text, "text.hi")
            elseif descriptor then
                call(self.text, "SetTextColor", descriptor.r, descriptor.g, descriptor.b, 1)
            end
        end
    end

    -- The word, the count and the reason follow the mark, each anchored to the last one shown.
    local function hasText(region)
        if region == nil then return false end
        local ok, text = call(region, "GetText")
        return ok and type(text) == "string" and text ~= ""
    end
    -- In a bounded badge a word on its own is cut at the edge by the client's ellipsis. One with a
    -- count or a reason after it is cut only where the word alone is too wide, and those two are
    -- then hidden.
    local function wordCut(self, word, tailed)
        if not self._bounded or self.text == nil then return false end
        local ok, width = call(self, "GetWidth")
        if not ok or type(width) ~= "number" or width ~= width or width <= 0 then
            width = self._baseWidth
        end
        -- A badge with room for its mark alone keeps the word's one anchor.
        local room = width ~= nil and (width - UI.BADGE_GLYPH_SLOT - xs) or nil
        if not tailed then return room == nil or room > 2 * xs end
        if not word or room == nil then return false end
        return UI.TextWidth(self.text, 0) > room + 0.5
    end
    local function placeTail(self)
        local word = hasText(self.text)
        local count = self.count ~= nil and self._count ~= nil
        local reason = self.reason ~= nil and self._reason ~= nil
        local cut = wordCut(self, word, count or reason)
        local lead = self._lead or 0
        local bare = self._bare == true and not word
        local shape = (word and 1 or 0) + (count and 2 or 0) + (reason and 4 or 0)
            + (cut and 8 or 0) + (lead > 0 and 16 or 0) + (bare and 32 or 0)
        if self._tailShape == shape then return end
        self._tailShape = shape
        if self.text ~= nil and (self._wordCut ~= cut or self._wordLead ~= lead) then
            self._wordCut, self._wordLead = cut, lead
            call(self.text, "ClearAllPoints")
            call(self.text, "SetPoint", "LEFT", self.glyph or self,
                self.glyph and "RIGHT" or "LEFT", self.glyph and xs or (lead + xs), 0)
            if cut then call(self.text, "SetPoint", "RIGHT", self, "RIGHT", -lead, 0) end
        end
        local down = cut and word and (count or reason)
        if down then
            self._tailDown = true
            if self.count then call(self.count, "Hide") end
            if self.reason then call(self.reason, "Hide") end
        elseif self._tailDown then
            self._tailDown = nil
            if self.count then call(self.count, "Show") end
            if self.reason then call(self.reason, "Show") end
        end
        local last = word and self.text or (not bare and self.glyph) or self
        local lastPoint = (last == self) and "LEFT" or "RIGHT"
        if self.count then
            -- The wider gap after a word keeps "Ready 2" from reading "Ready2".
            call(self.count, "ClearAllPoints")
            call(self.count, "SetPoint", "LEFT", last, lastPoint,
                word and themeSpace("sm", 4) or (bare and lead) or xs, 0)
            if count then last, lastPoint = self.count, "RIGHT" end
        end
        if self.reason then
            call(self.reason, "ClearAllPoints")
            call(self.reason, "SetPoint", "LEFT", last, lastPoint, themeSpace("sm", 4), 0)
            if self._bounded then
                call(self.reason, "SetPoint", "RIGHT", self, "RIGHT", -xs, 0)
            end
        end
    end

    -- `statusId`, from UI.STATUS_IDS or OWN_MARKS, draws that mark beside a word the surface
    -- resolves itself.
    function frame:SetState(state, key, fallback, statusId)
        if self._status == nil and self._state == state and self._key == key
            and self._statusId == statusId then
            if key == nil then
                -- A caller may have written `badge.text` itself since, which this latch does not
                -- see.
                if hasText(self.text) then
                    self.text:Clear()
                    if self._bounded or self.count or self.reason then placeTail(self) end
                end
                return true
            end
            -- A locale may have arrived since, so the word is resolved again.
            if self.text then ctl.setWord(self.text, key, fallback) end
            return true
        end
        local hadStatus = self._status ~= nil
        self._status, self._statusReason = nil, nil
        self._state, self._key, self._statusId = state, key, statusId
        local own = statusId ~= nil and OWN_MARKS[statusId] or nil
        ctl.markText(self.glyph, own and own.glyph
            or (statusId and UI.StatusGlyph(statusId)) or stateGlyph(state))
        ctl.showStateMark(self.glyphMark, self.glyph, own and own.glyphName
            or (statusId and UI.StatusGlyphName(statusId)) or UI.StateGlyphName(state))
        if self.text then
            -- Cleared but left shown: a caller may write its own word next, and SetResolver shows
            -- again only a region that a refused text hid.
            if key == nil then
                self.text:Clear()
                call(self.text, "Show")
            else
                call(self.text, "Show")
                ctl.setWord(self.text, key, fallback)
            end
        end
        paintHues(self)
        -- The old status's reason does not belong to a state that was given none.
        if hadStatus and self._reason ~= nil then self:SetReason(nil) end
        if self._bounded or self.count or self.reason then placeTail(self) end
        return true
    end

    -- `reason` is a resolver, a locale-resolved string or nil. An unknown id draws the muted mark
    -- with no word and answers false.
    function frame:SetStatus(id, reason)
        if self._status ~= nil and self._status == id and self._statusReason == reason then
            return true
        end
        local entry = type(id) == "string" and STATUS[id] or nil
        if not entry then
            self:SetState("muted")
            self:SetReason(nil)
            return false
        end
        self._status, self._statusReason = id, reason
        self._state, self._key, self._statusId = entry.state, nil, id
        ctl.markText(self.glyph, UI.StatusGlyph(id))
        ctl.showStateMark(self.glyphMark, self.glyph, UI.StatusGlyphName(id))
        if self.text then
            call(self.text, "Show")
            self.text:SetResolver(entry.word)
        end
        paintHues(self)
        self:SetReason(reason)
        placeTail(self)
        return true
    end

    -- A resolver or a locale-resolved string; nil clears it. The region is made on first use,
    -- because most badges in a list have no reason.
    function frame:SetReason(reason)
        if reason == nil then
            if self._reason == nil then return true end
            self._reason = nil
            if self.reason then self.reason:Clear() end
            placeTail(self)
            return true
        end
        if self._reason == reason then return true end
        if self.reason == nil then
            self.reason = UI.Label(self, { font = self._font, color = "text.mid" })
            if self.reason == nil then return false end
            -- One resolver per badge, so that a recycled row makes no new closure.
            local badge = self
            self._reasonResolver = function()
                local value = badge._reason
                if type(value) == "function" then
                    local ok, text = pcall(value)
                    value = ok and text or nil
                end
                if type(value) ~= "string" or value == "" then return nil end
                return BBB.FormatLabel("UI_STATUS_REASON", "· %s", value)
            end
        end
        self._reason = reason
        self.reason:SetResolver(self._reasonResolver)
        placeTail(self)
        return true
    end

    function frame:Reason() return self._reason end

    local function onPill(self)
        return self.pill ~= nil and self._count ~= nil and self.pill:IsShown()
    end

    local function partsWidth(self)
        local bare = self._bare == true and not hasText(self.text)
        local width = bare and 0 or UI.BADGE_GLYPH_SLOT
        if hasText(self.text) then width = width + xs + UI.TextWidth(self.text, 0) end
        if self._count ~= nil and hasText(self.count) then
            width = width + (hasText(self.text) and themeSpace("sm", 4) or (bare and 0) or xs)
                + UI.TextWidth(self.count, 0)
        end
        if self._reason ~= nil and hasText(self.reason) then
            width = width + themeSpace("sm", 4) + UI.TextWidth(self.reason, 0)
        end
        return width
    end

    -- `on` false: for a caller with no room for both, the count takes the mark's place. The state
    -- stands.
    function frame:ShowMark(on)
        local bare = on == false or nil
        if self._bare == bare then return end
        self._bare = bare
        for _, region in pairs({ a = self.glyph, b = self.glyphMark }) do
            call(region, "SetAlpha", bare and 0 or 1)
        end
        placeTail(self)
    end

    -- The width the badge needs for all it shows now, padding included.
    function frame:PaddedWidth()
        if onPill(self) then return math.ceil(partsWidth(self) + 2 * themeSpace("sm", 4)) end
        return math.ceil(partsWidth(self) + xs)
    end

    -- The mark stands in by the pill's padding only where the width holds the padded parts, so that
    -- a narrower badge keeps everything inside it.
    local function fitLead(self)
        local lead = 0
        if onPill(self) then
            local ok, width = call(self, "GetWidth")
            if ok and type(width) == "number" and width + 0.5 >= self:PaddedWidth() then
                lead = themeSpace("sm", 4)
            end
        end
        if self._lead == lead then return end
        self._lead = lead
        if self.glyph ~= nil then
            call(self.glyph, "ClearAllPoints")
            call(self.glyph, "SetPoint", "LEFT", self, "LEFT", lead, 0)
        end
        placeTail(self)
    end

    -- The mark's distance from the left edge at the badge's width now. It places the mark first, so
    -- it is right straight after a SetWidth, before the size hook runs.
    function frame:MarkLead()
        fitLead(self)
        return self._lead or 0
    end

    -- Theme.fontSize enlarges type that falls below the legible floor. The pill grows by what that
    -- adds to the count's line, or the figure would stand out over its top.
    local function fitHeight(self)
        local height = self._baseHeight
        local theme = themeTable()
        if self._count ~= nil and self.count ~= nil and type(height) == "number"
            and theme and type(theme.fontSize) == "function"
            and type(theme.nominalFontSize) == "function" then
            local stepped, asked = theme.fontSize(self._font), theme.nominalFontSize(self._font)
            if type(stepped) == "number" and type(asked) == "number" and stepped > asked then
                local line = lineHeightOf(self.count, self._font)
                height = math.ceil(height + line * (stepped - asked) / stepped - 0.01)
            end
        end
        if type(height) == "number" and self._fitHeight ~= height then
            self._fitHeight = height
            call(self, "SetHeight", height)
            -- The round ends are half the height, so a new height cuts them again.
            if self.pill ~= nil and type(self.pill.Recut) == "function" then self.pill:Recut() end
        end
    end

    -- In text.mid, not the state's colour, which falls under 4.5:1 on a selected or hovered row.
    -- nil clears it.
    function frame:SetCount(n)
        n = tonumber(n)
        if n ~= nil and (n ~= n or n == math.huge or n == -math.huge) then n = nil end
        if n ~= nil then n = math.floor(n) end
        if self._count == n then return true end
        self._count = n
        if n == nil then
            if self.count then self.count:Clear() end
            if self.pill ~= nil then self.pill:Hide() end
            fitLead(self)
            placeTail(self)
            if self._baseWidth ~= nil then call(self, "SetWidth", self._baseWidth) end
            fitHeight(self)
            return true
        end
        if self.count == nil then
            self.count = UI.Label(self, { font = self._font, color = "text.mid" })
            if self.count == nil then return false end
            self.pill = ctl.piece("pill", self, { token = "wash", layer = "BACKGROUND",
                sublevel = -7 })
            if self.pill ~= nil then ctl.hookScript(self, "OnSizeChanged", fitLead) end
        end
        if self.pill ~= nil then self.pill:Show() end
        local digits = tostring(n)
        if type(BBB.GroupDigits) == "function" then digits = BBB.GroupDigits(digits) end
        applyText(self.count, digits)
        placeTail(self)
        fitHeight(self)
        if self._baseWidth ~= nil then
            call(self, "SetWidth", math.max(self._baseWidth, math.ceil(partsWidth(self) + xs)))
        end
        fitLead(self)
        return true
    end

    function frame:StateKey() return self._state end
    function frame:StatusId() return self._status end
    function frame:Count() return self._count end
    function frame:WordColor() return self._wordColor end

    function frame:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then fitHeight(self) end
        if kind ~= nil and kind ~= "colour" then return end
        paintHues(self)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end
    -- A list re-sizes its cells, and a word that fitted beside its reason may no longer.
    if frame._bounded then
        call(frame, "SetScript", "OnSizeChanged", placeTail)
    end

    if opts.status ~= nil then
        frame:SetStatus(opts.status, opts.reason)
    else
        frame:SetState(opts.state or "muted", opts.key, opts.fallback)
    end
    return frame
end

-- ── 18. UI.ItemCell — icon, name, quality, link and tooltip ─────────────────
--
-- A click goes to HandleModifiedItemClick (shift links, ctrl dresses) and a hover shows the item's
-- tooltip; `interactive = false` turns both off, for a dropdown whose cells must select. An
-- uncached item shows the caller's name, its placeholder or the id until the client's data comes.
-- Clients publish either of two events for that.
local ITEM_DATA_EVENTS = { "ITEM_DATA_LOAD_RESULT", "GET_ITEM_INFO_RECEIVED" }

UI.ITEM_CELL_LARGE = 32
ctl.ICON_CROP_LOW, ctl.ICON_CROP_HIGH = 0.08, 0.92
ctl.QUALITY_FRAME = "Interface\\Common\\WhiteIconFrame"
ctl.QUALITY_FRAMED = 2

function ctl.frameQuality(cell)
    local border = cell.iconFrame
    if border == nil then return false end
    local quality = tonumber(cell._itemQuality)
    local shown = false
    if cell._iconShown and quality ~= nil and quality >= ctl.QUALITY_FRAMED then
        local r, g, b = ctl.qualityInk(quality)
        if r ~= nil then
            if cell._frameInk ~= quality then
                cell._frameInk = quality
                call(border, "SetVertexColor", r, g, b, 1)
            end
            shown = true
        end
    end
    if cell._frameShown ~= shown then
        cell._frameShown = shown
        call(border, shown and "Show" or "Hide")
    end
    return shown
end

local itemWatcher = nil
local itemWaiters = nil

-- The type is checked first, because another addon may have left something else in C_Item. The bare
-- globals come second: they are deprecated aliases that Blizzard means to retire.
local function itemApi(member)
    local ns = _G.C_Item
    if type(ns) == "table" and type(ns[member]) == "function" then return ns[member] end
    return nil
end

local function itemInfo(id)
    local getter = itemApi("GetItemInfo") or _G.GetItemInfo
    if type(getter) ~= "function" then return nil end
    local ok, name, link = pcall(getter, id)
    if not ok then return nil end
    return name, link
end

local function itemIcon(id)
    local getter = itemApi("GetItemIconByID") or _G.GetItemIcon
    if type(getter) ~= "function" then return nil end
    local ok, path = pcall(getter, id)
    if not ok then return nil end
    return path
end

-- Both calls answer from the client's own data, whether or not the item is cached.
function ctl.instantIcon(id)
    local path = itemIcon(id)
    if path ~= nil then return path end
    local instant = itemApi("GetItemInfoInstant") or _G.GetItemInfoInstant
    if type(instant) ~= "function" then return nil end
    local ok, _, _, _, _, icon = pcall(instant, id)
    if not ok then return nil end
    return icon
end

-- The client's quality colour, lifted toward white until it reads on the lightest ground a list row
-- can have, so that a rare or epic name reads on a selected row too. Kept per quality and checked
-- against the client's colour and that ground, because either can change.
ctl.qualityInks = {}
ctl.TEXT_FLOOR = 4.5
-- A list row's grounds, and the light added over them when it is selected or under the pointer.
ctl.ROW_GROUNDS = { "bg.row", "bg.rowAlt" }
ctl.ROW_WASHES = { "wash.row.select", "wash.row" }

function ctl.linear(c)
    if c <= 0.04045 then return c / 12.92 end
    return ((c + 0.055) / 1.055) ^ 2.4
end

function ctl.luminance(r, g, b)
    return 0.2126 * ctl.linear(r) + 0.7152 * ctl.linear(g) + 0.0722 * ctl.linear(b)
end

-- The theme's own answer, else each row ground under both washes, added as the client adds them,
-- and never darker than the opaque selection's ground.
function ctl.rowLightest(theme)
    if type(theme.rowLightest) == "function" then
        local ok, r, g, b = pcall(theme.rowLightest)
        if ok and type(r) == "number" and type(g) == "number" and type(b) == "number" then
            return r, g, b
        end
    end
    if type(theme.color) ~= "function" then return nil end
    local lr, lg, lb = theme.color("bg.active")
    local lightest = lr ~= nil and ctl.luminance(lr, lg, lb) or -1
    for i = 1, #ctl.ROW_GROUNDS do
        local r, g, b = theme.color(ctl.ROW_GROUNDS[i])
        if r ~= nil then
            for j = 1, #ctl.ROW_WASHES do
                local wr, wg, wb, wa = theme.color(ctl.ROW_WASHES[j])
                if wr ~= nil then
                    wa = wa or 1
                    r, g, b = math.min(1, r + wr * wa), math.min(1, g + wg * wa),
                        math.min(1, b + wb * wa)
                end
            end
            local lum = ctl.luminance(r, g, b)
            if lum > lightest then lightest, lr, lg, lb = lum, r, g, b end
        end
    end
    return lr, lg, lb
end

-- Mixes the colour toward white until text in it reads on the ground `gr, gg, gb`.
function ctl.liftOn(r, g, b, gr, gg, gb)
    local base = ctl.luminance(gr, gg, gb) + 0.05
    for step = 0, 100 do
        local t = step / 100
        local mr, mg, mb = r + (1 - r) * t, g + (1 - g) * t, b + (1 - b) * t
        if (ctl.luminance(mr, mg, mb) + 0.05) / base >= ctl.TEXT_FLOOR then return mr, mg, mb end
    end
    return 1, 1, 1
end

function ctl.qualityInk(quality)
    quality = tonumber(quality)
    if quality == nil then return nil end
    local reader = itemApi("GetItemQualityColor") or _G.GetItemQualityColor
    local r, g, b
    if type(reader) == "function" then
        local ok, red, green, blue = pcall(reader, quality)
        if ok then r, g, b = red, green, blue end
    end
    if type(r) ~= "number" then
        local colours = _G.ITEM_QUALITY_COLORS
        local colour = type(colours) == "table" and colours[quality] or nil
        if type(colour) == "table" then r, g, b = colour.r, colour.g, colour.b end
    end
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
    local theme = themeTable()
    local gr, gg, gb
    if theme then gr, gg, gb = ctl.rowLightest(theme) end
    local ink = ctl.qualityInks[quality]
    if ink ~= nil and ink.r == r and ink.g == g and ink.b == b and ink.gr == gr
        and ink.gg == gg and ink.gb == gb then
        return ink[1], ink[2], ink[3]
    end
    local lr, lg, lb = r, g, b
    if gr ~= nil then lr, lg, lb = ctl.liftOn(r, g, b, gr, gg, gb) end
    ink = ink or {}
    ink.r, ink.g, ink.b, ink.gr, ink.gg, ink.gb = r, g, b, gr, gg, gb
    ink[1], ink[2], ink[3] = lr, lg, lb
    ctl.qualityInks[quality] = ink
    return lr, lg, lb
end

function UI.QualityInk(quality)
    return ctl.qualityInk(quality)
end

-- False where the quality has no colour, and the caller then paints the ordinary one.
function ctl.paintQuality(region, quality)
    local r, g, b = ctl.qualityInk(quality)
    if r == nil then return false end
    return (call(region, "SetTextColor", r, g, b, 1))
end

-- `muting`: the cell is muted for now, so its name's own ink is not forgotten.
function ctl.paintLowInk(cell, muting)
    if not muting then cell._nameLow = true end
    cell._lowInk, cell._qualityName = true, false
    return paintText(cell.text, cell._raised and "text.mid" or "text.low")
end

-- A muted cell keeps the low ink, and the quality is remembered for when it is let go.
function ctl.inkName(cell, quality)
    cell._nameLow, cell._nameQuality = false, quality
    if cell._muted then return ctl.paintLowInk(cell, true) end
    cell._lowInk = false
    cell._qualityName = (cell._quality and ctl.paintQuality(cell.text, quality)) == true
    if not cell._qualityName then paintText(cell.text, "text.hi") end
end

ctl.ELLIPSIS = "..."

-- The width of the longest start of the head that fits `room` with an ellipsis, 0 for none. It
-- measures on the head itself, then puts its whole words back. It never cuts inside a UTF-8
-- character.
function ctl.headCut(cell, head, room)
    local ok, full = call(head, "GetText")
    if not ok or type(full) ~= "string" or full == "" then return 0 end
    local path, size
    if type(head.GetFont) == "function" then
        local okFont, p, n = pcall(head.GetFont, head)
        if okFont then path, size = p, n end
    end
    if cell._cutText == full and cell._cutRoom == room and cell._cutPath == path
        and cell._cutSize == size then
        return cell._cutW
    end
    local best, lo, hi = 0, 1, #full - 1
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local stop = mid
        local nextByte = full:byte(stop + 1)
        while stop > 0 and nextByte ~= nil and nextByte >= 0x80 and nextByte <= 0xBF do
            stop = stop - 1
            nextByte = full:byte(stop + 1)
        end
        local start = (full:sub(1, stop):gsub("%s+$", ""))
        local w = nil
        if start ~= "" and applyText(head, start .. ctl.ELLIPSIS) then w = UI.TextWidth(head, 0) end
        if w ~= nil and w <= room then best, lo = w, mid + 1 else hi = mid - 1 end
    end
    applyText(head, full)
    cell._cutText, cell._cutRoom, cell._cutPath, cell._cutSize, cell._cutW = full, room, path, size, best
    return best
end

-- Cuts a variant's tail from its beginning, because its end tells two variants apart ("с защитой от
-- огня", "с защитой от льда"). Keeps as many last whole words as fit after `lead`; with `glyphs`,
-- the last letters where no word fits. Answers the text and its width, or nil, and leaves the tail
-- holding `full`.
function ctl.tailCut(tail, full, room, lead, glyphs)
    local best, bestW = nil, 0
    local function try(start, mark)
        local kept = (full:sub(start):gsub("^%s+", ""))
        if kept == "" or not applyText(tail, mark .. kept) then return false end
        local w = UI.TextWidth(tail, 0)
        -- The box is one unit wider than its words, because the client draws them a little wider
        -- than it measures. That unit has to fit too.
        if math.ceil(w) + 1 > room then return false end
        best, bestW = mark .. kept, w
        return true
    end
    -- From the longest end, so that the first that fits has the most words.
    for start in full:gmatch("()%S+") do
        if start > 1 and try(start, lead) then break end
    end
    if best == nil and glyphs then
        -- Glyphs stand against their ellipsis; whole words stand a space off it.
        local mark = (lead:gsub("%s+$", ""))
        if not mark:find(ctl.ELLIPSIS, 1, true) then mark = lead .. ctl.ELLIPSIS end
        local lo, hi = 2, #full
        while lo <= hi do
            local mid = math.floor((lo + hi) / 2)
            local start = mid
            local byte = full:byte(start)
            while byte ~= nil and byte >= 0x80 and byte <= 0xBF do
                start = start + 1
                byte = full:byte(start)
            end
            if start <= #full and try(start, mark) then hi = mid - 1 else lo = mid + 1 end
        end
    end
    applyText(tail, full)
    return best, bestW
end

-- A variant's name keeps its end (" of the Bear"), or two variants of one item would read alike:
-- the head is cut instead. Where that leaves the head too little, the tail drops its first word
-- ("of", "des") if that makes room for the head. Else the whole tail stands alone if it fits, since
-- "Protection" without "of Arcane" names five variants. Else the tail is cut to its end, with a
-- short head beside it where the cell has the room.
ctl.TAIL_HEAD_FLOOR = 40
ctl.TAIL_HEAD_LEAST = 24

-- Answers the head's drawn width, 0 for none, and whether that is all of it.
function ctl.headIn(cell, head, headW, room)
    if room >= headW then return headW, true end
    if room <= 0 then return 0, false end
    return ctl.headCut(cell, head, room), false
end

function ctl.placeTail(cell, head, tail, inset)
    local full = cell._boundTail
    if type(full) == "string" then applyText(tail, full) end
    local tailW, headW = UI.TextWidth(tail), UI.TextWidth(head)
    cell._tailNatural = tailW
    local w = cell._cellWidth
    if w == nil then
        local ok, got = call(cell, "GetWidth")
        w = ok and tonumber(got) or nil
        if w ~= nil and w <= 0 then w = nil end
    end
    local headBox, tailX, tailBox, drawn = math.ceil(headW) + 1, headW, math.ceil(tailW) + 1, true
    local shown = full
    if w ~= nil then
        local inner = w - inset
        if inner < 0 then inner = 0 end
        if headW + tailW > inner then
            local least = math.min(ctl.TAIL_HEAD_LEAST, headW)
            local floor = math.min(ctl.TAIL_HEAD_FLOOR, headW)
            local room = inner - math.min(tailBox, inner)
            local cut, whole, text, width = nil, false, nil, nil
            if type(full) == "string" and room < least then
                if tailBox <= inner then
                    -- The tail drops its first word only beside a cut head, whose ellipsis marks
                    -- what went.
                    local rest = full:match("^%s*%S+%s+(.+)$")
                    if rest ~= nil and applyText(tail, " " .. rest) then
                        local restW = UI.TextWidth(tail, 0)
                        applyText(tail, full)
                        local held = inner - (math.ceil(restW) + 1)
                        if held >= least and held < headW then
                            local got = ctl.headCut(cell, head, held)
                            if got > 0 then
                                text, width, room, cut = " " .. rest, restW, held, got
                            end
                        end
                    end
                elseif inner - floor >= ctl.TAIL_HEAD_FLOOR then
                    -- Whole words beside the head at its floor, then at its least; then the tail's
                    -- last letters.
                    for pass = 1, 3 do
                        local got, all = ctl.headIn(cell, head, headW, pass == 2 and least or floor)
                        if got > 0 then
                            text, width = ctl.tailCut(tail, full, inner - got,
                                all and (" " .. ctl.ELLIPSIS .. " ") or " ", pass == 3)
                            if text ~= nil then
                                cut, whole = got, all
                                break
                            end
                        end
                    end
                end
                if text == nil and tailBox > inner then
                    room = 0
                    text, width = ctl.tailCut(tail, full, inner, ctl.ELLIPSIS .. " ", true)
                end
            end
            if cut == nil then cut, whole = ctl.headIn(cell, head, headW, room) end
            if whole then
                tailX = headW
            elseif cut > 0 then
                headBox, tailX = math.min(cut + 1, math.max(room, cut + 1)), cut
            else
                -- A font string of width 0 has no bound at all, so the hidden head keeps 1.
                headBox, tailX, drawn = 1, 0, false
            end
            local left = inner - tailX
            if text ~= nil then
                shown, tailBox = text, math.min(math.ceil(width) + 1, math.max(left, 1))
            else
                tailBox = math.max(math.min(tailBox, left), 1)
            end
        else
            tailBox = math.min(tailBox, inner - headW)
        end
    end
    if shown ~= full and type(shown) == "string" then applyText(tail, shown) end
    if cell._nameWidth ~= headBox then
        cell._nameWidth = headBox
        call(head, "SetWidth", headBox)
    end
    if cell._headDrawn ~= drawn then
        cell._headDrawn = drawn
        -- Hidden, not faded: a repaint of the head's ink would bring a faded head back.
        call(head, drawn and "Show" or "Hide")
    end
    if cell._tailX ~= tailX then
        cell._tailX = tailX
        call(tail, "ClearAllPoints")
        call(tail, "SetPoint", "LEFT", head, "LEFT", tailX, 0)
    end
    if cell._tailWidth ~= tailBox then
        cell._tailWidth = tailBox
        call(tail, "SetWidth", tailBox)
    end
end

function ctl.inkTail(cell)
    local tail = cell.tailText
    if tail == nil then return end
    if cell._boundTail == nil then
        call(tail, "Hide")
        return
    end
    if cell._muted then
        paintText(tail, cell._raised and "text.mid" or "text.low")
    elseif not (cell._qualityName and ctl.paintQuality(tail, cell._itemQuality)) then
        paintText(tail, "text.hi")
    end
    call(tail, "Show")
end

-- Bounded, because a long list of uncached items would otherwise hold every cell. At the cap the
-- whole set is dropped.
local MAX_ITEM_WAITERS = 256

local function ensureItemWatcher()
    if itemWatcher ~= nil then return itemWatcher end
    local frame = createFrame("Frame")
    if not frame then
        itemWatcher = false
        return false
    end
    itemWaiters = {}
    local registered = 0
    for i = 1, #ITEM_DATA_EVENTS do
        if type(frame.RegisterEvent) == "function" then
            local ok = pcall(frame.RegisterEvent, frame, ITEM_DATA_EVENTS[i])
            if ok then registered = registered + 1 end
        end
    end
    if registered == 0 then
        itemWatcher = false
        return false
    end
    -- The ids the client could not load.
    frame._unloadable, frame._unloadableCount = {}, 0
    call(frame, "SetScript", "OnEvent", function(_, _, first, loaded)
        local id = tonumber(first)
        if id == nil then return end
        local waiting = itemWaiters[id]
        if waiting == nil then return end
        itemWaiters[id] = nil
        -- A failed load wakes no one and is not asked for again, or it would repaint and ask
        -- forever. A client that sends no second argument is taken to have loaded the item.
        if loaded == false then
            if frame._unloadableCount >= MAX_ITEM_WAITERS then
                frame._unloadable, frame._unloadableCount = {}, 0
            end
            if not frame._unloadable[id] then
                frame._unloadable[id] = true
                frame._unloadableCount = frame._unloadableCount + 1
            end
            return
        end
        -- A waiter is a cell, or a function that UI.ItemName was given.
        for waiter in pairs(waiting) do
            if type(waiter) == "function" then
                pcall(waiter, id)
            elseif waiter._itemId == id then
                pcall(waiter.Invalidate, waiter)
            end
        end
    end)
    itemWatcher = frame
    return frame
end

local function awaitItem(cell, id)
    local watcher = ensureItemWatcher()
    if watcher == false then return false end
    if watcher._unloadable[id] then return false end
    if itemWaiters[id] == nil then
        local distinct = 0
        for _ in pairs(itemWaiters) do distinct = distinct + 1 end
        if distinct >= MAX_ITEM_WAITERS then itemWaiters = {} end
        itemWaiters[id] = {}
    end
    itemWaiters[id][cell] = true
    -- Where the client has no loader, the data comes once something else asks for the item. Do not
    -- poll.
    local loader = itemApi("RequestLoadItemDataByID")
    if type(loader) == "function" then pcall(loader, id) end
    return true
end

--- The client's name for an item, or nil while it is not cached. `onArrive(id)` then runs once the
--- data comes, never after a failed load. Pass one stable function per surface, because it is the
--- key of the waiting set, and repaint on a debounce, because it runs inside the event.
function UI.ItemName(id, onArrive)
    local n = tonumber(id)
    if n == nil then return nil end
    local name = itemInfo(n)
    if type(name) == "string" and name ~= "" then return name end
    if type(onArrive) == "function" then awaitItem(onArrive, n) end
    return nil
end

--- Whether the client refused to load item `id`: no name of it will come.
function UI.ItemRefused(id)
    local watcher = itemWatcher
    return type(watcher) == "table" and watcher._unloadable[tonumber(id) or 0] == true
end

--- The whole link that chat and the dressing room take, from an item id, a link or an item string.
--- nil while the client cannot answer.
function UI.WholeItemLink(item)
    if item == nil then return nil end
    local text = type(item) == "string"
    if text and item:find("|H", 1, true) then return item end
    local _, link = itemInfo(item)
    if type(link) == "string" then return link end
    -- A version the client cannot answer for yet links as its item, never as raw text.
    local id = text and tonumber(item:match("item:(%d+)")) or nil
    if id ~= nil then
        _, link = itemInfo(id)
        if type(link) == "string" then return link end
    end
    return nil
end

-- `mouse = false`: a list row owns the mouse and routes the modified click itself. `iconSlot`:
-- "keep" holds the icon's room even with no icon, so that every name in a column starts at one x;
-- "fit" gives it back.
function UI.ItemCell(parent, opts)
    opts = options(opts) or {}
    local size = type(opts.size) == "number" and opts.size
        or (opts.size == "large" and UI.ITEM_CELL_LARGE) or DEFAULT_ICON_SIZE
    local frame = UI.Frame(parent, {
        kind = "Button", width = opts.width, height = opts.height or size,
        point = opts.point,
    })
    if not frame then return nil end
    frame._interactive = opts.interactive ~= false
    -- The caller's words for an uncached item that nobody named; without them the cell shows the
    -- id.
    frame._placeholder = type(opts.placeholder) == "function" and opts.placeholder or nil
    frame._showName = opts.showName ~= false
    frame._quality = opts.quality ~= false
    frame._iconSize = size
    frame._iconSlot = opts.iconSlot == "fit" and "fit" or "keep"
    frame._iconShown = false
    frame._cellWidth = type(opts.width) == "number" and opts.width or nil
    frame._font = type(opts.font) == "string" and opts.font or "body"
    if opts.mouse == false then call(frame, "EnableMouse", false) end

    frame.icon = createTexture(frame, "ARTWORK")
    if frame.icon then
        call(frame.icon, "SetPoint", "LEFT", frame, "LEFT", 0, 0)
        call(frame.icon, "SetWidth", size)
        call(frame.icon, "SetHeight", size)
        call(frame.icon, "SetTexCoord", ctl.ICON_CROP_LOW, ctl.ICON_CROP_HIGH,
            ctl.ICON_CROP_LOW, ctl.ICON_CROP_HIGH)
        local border = createTexture(frame, "OVERLAY")
        if border then
            local ok, loaded = call(border, "SetTexture", ctl.QUALITY_FRAME)
            if ok and loaded ~= false then
                call(border, "SetAllPoints", frame.icon)
                call(border, "Hide")
                frame.iconFrame = border
            else
                call(border, "Hide")
            end
        end
    end
    if frame._showName then
        -- Bounded on both edges, or a long name would run on under the next column.
        frame.text = UI.Label(frame, {
            font = frame._font, color = "text.hi",
            point = { { "LEFT", frame, "LEFT", 0, 0 }, { "RIGHT", frame, "RIGHT", 0, 0 } },
        })
    end

    function frame:NameInset()
        local sm = themeSpace("sm", 4)
        if self.icon == nil then return sm end
        if self._iconHeld or (self._iconSlot == "fit" and not self._iconShown) then return 0 end
        return self._iconSize + sm
    end

    function frame:ShowsIcon() return self._iconShown == true end

    -- The whole name, a variant's tail included, however little of it the cell draws. nil while the
    -- client has not named the item.
    function frame:BoundName() return self._boundName end

    -- A variant's whole name where the cell draws less than all of it, for the row's hover; else
    -- nil.
    function frame:CutName()
        local name, tail = self._boundName, self._boundTail
        if name == nil or tail == nil or self.text == nil or self.tailText == nil then
            return nil
        end
        if self._headDrawn == false then return name end
        local ok, cut = call(self.text, "IsTruncated")
        if ok and cut == true then return name end
        local read, words = call(self.tailText, "GetText")
        if read and type(words) == "string" and words ~= tail then return name end
        ok, cut = call(self.tailText, "IsTruncated")
        if ok and cut == true then return name end
        return nil
    end

    -- The width is set as well as the anchors, so that the client cuts the name at the column's
    -- edge.
    local function placeName(self)
        local text = self.text
        if text == nil then return end
        local inset = self:NameInset()
        local tail = self._boundTail ~= nil and self.tailText or nil
        local tailed = tail ~= nil
        if self._nameInset ~= inset or (self._nameTailed or false) ~= tailed then
            if (self._nameTailed or false) ~= tailed then
                self._nameWidth = nil
                -- Width 0 lets the two anchors size the head again.
                if not tailed and self._cellWidth == nil then call(text, "SetWidth", 0) end
                if not tailed and self._headDrawn == false then
                    self._headDrawn = nil
                    call(text, "Show")
                end
            end
            self._nameInset, self._nameTailed = inset, tailed
            call(text, "ClearAllPoints")
            call(text, "SetPoint", "LEFT", self, "LEFT", inset, 0)
            if not tailed then call(text, "SetPoint", "RIGHT", self, "RIGHT", 0, 0) end
        end
        if tailed then return ctl.placeTail(self, text, tail, inset) end
        local w = self._cellWidth
        if w ~= nil then
            local inner = w - inset
            if inner < 0 then inner = 0 end
            if self._nameWidth ~= inner then
                self._nameWidth = inner
                call(text, "SetWidth", inner)
            end
        end
    end

    local function showIcon(self, shown)
        self._iconWanted = shown and true or false
        shown = shown and not self._iconHeld
        if self.icon then call(self.icon, shown and "Show" or "Hide") end
        self._iconShown = shown and self.icon ~= nil or false
        ctl.frameQuality(self)
        placeName(self)
    end

    function frame:SetIconSlot(mode)
        local slot = mode == "fit" and "fit" or "keep"
        if self._iconSlot == slot then return false end
        self._iconSlot = slot
        placeName(self)
        return true
    end

    -- `held`: the icon gives its room to the name, where a column is too narrow for both.
    function frame:SetIconHeld(held)
        held = held == true
        if (self._iconHeld == true) == held then return false end
        self._iconHeld = held or nil
        showIcon(self, self._iconWanted == true)
        return true
    end
    placeName(frame)

    -- A compact row's icon is shorter than the line of text beside it, which would hang out of the
    -- cell.
    local function cellHeight(self, icon)
        local h = icon
        if self.text ~= nil then
            local line = lineHeightOf(self.text, self._font)
            if line > h then h = line end
        end
        return h
    end
    if opts.height == nil then call(frame, "SetHeight", cellHeight(frame, size)) end

    function frame:SetCellWidth(width)
        local w = tonumber(width)
        if w == nil then return false end
        call(self, "SetWidth", w)
        self._cellWidth = w
        placeName(self)
        return true
    end

    function frame:SetIconSize(px)
        local n = tonumber(px)
        if n == nil or n <= 0 or n == self._iconSize then return false end
        self._iconSize = n
        if self.icon then
            call(self.icon, "SetWidth", n)
            call(self.icon, "SetHeight", n)
        end
        call(self, "SetHeight", cellHeight(self, n))
        placeName(self)
        return true
    end

    -- The name comes from the client, so it is trusted. Text read from disk is not.
    function frame:Invalidate()
        local id = self._itemId
        if id == nil then return false end
        -- A bound name may be a variant's, so it is put back as it was, never as the item id's own
        -- name.
        local bound, tail = self._bindLatched and self._boundName or nil, self._boundTail
        if bound ~= nil and self.text ~= nil then
            applyText(self.text, tail ~= nil and bound:sub(1, #bound - #tail) or bound)
            -- Placed again, because the box was sized for the part of the tail that the cell drew.
            if tail ~= nil then
                applyText(self.tailText, tail)
                placeName(self)
            end
            ctl.inkName(self, self._itemQuality)
            ctl.inkTail(self)
            return true
        end
        local name, link = itemInfo(id)
        self._link = link
        if self.icon then
            local path = itemIcon(id)
            if path ~= nil then call(self.icon, "SetTexture", path) end
            showIcon(self, path ~= nil)
        end
        if not self.text then return name ~= nil end
        if name == nil then
            if self._fallbackName ~= nil
                and applyUntrusted(self.text, self._fallbackName, nil, false) then
                ctl.inkName(self, nil)
                return false
            end
            local text = nil
            if self._placeholder ~= nil then
                local ok, words = pcall(self._placeholder, id)
                if ok and type(words) == "string" then text = words end
            end
            applyText(self.text, text or ("%d"):format(id))
            ctl.paintLowInk(self)
            return false
        end
        applyText(self.text, name)
        ctl.inkName(self, self._itemQuality)
        return true
    end

    -- `name` comes from disk, so it is sanitized. It stands for an item with no id (a sale from a
    -- mail invoice) and until an uncached item's data comes. `isTitle` marks the caller's own
    -- words, which are never looked up, or they could take some item's link and tooltip.
    function frame:SetItem(itemKeyOrId, quality, name, isTitle)
        self._exactLink = nil
        local id = tonumber(itemKeyOrId)
        if id == nil and type(itemKeyOrId) == "string" then
            id = tonumber(itemKeyOrId:match("item:(%d+)"))
            if name == nil then name = itemKeyOrId:match("|h%[(.-)%]|h") end
        end
        if type(name) ~= "string" or name == "" then name = nil end
        if id == nil and name ~= nil and isTitle ~= true then
            -- A name finds one id only, and Retail's quality tiers of a reagent share one name, so
            -- a caller that knows the id has to pass it.
            local _, link = itemInfo(name)
            id = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        end
        -- The name is part of the latch, because a fresh cell and every row without an id have the
        -- same nil id.
        if self._latched and self._itemId == id and self._itemQuality == quality
            and self._fallbackName == name then
            return self._resolved == true
        end
        self._latched = true
        if self._bindLatched then self._bindLatched, self._boundName = false, nil end
        if self._boundTail ~= nil then
            self._boundTail, self._boundLink = nil, nil
            ctl.inkTail(self)
            placeName(self)
        end
        self._itemId, self._itemQuality, self._fallbackName = id, quality, name
        self._resolved = false
        if id == nil then
            -- The last item's link must not stay behind for the hover and the shift-click.
            self._link = nil
            showIcon(self, false)
            if self.text then
                if name ~= nil and applyUntrusted(self.text, name, nil, false) then
                    ctl.inkName(self, nil)
                else
                    applyText(self.text, stateGlyph("muted"))
                    ctl.paintLowInk(self)
                end
            end
            return false
        end
        self._resolved = self:Invalidate()
        if not self._resolved then awaitItem(self, id) end
        return self._resolved
    end

    -- Draws a name the caller has already read and asks for no item info, so that scrolling costs
    -- the client nothing per row. A nil name draws "Item <id>" and waits for nothing. `link`: the
    -- exact item, such as a variant's own. `tail`: the end of `name` that is kept when the name is
    -- cut.
    function frame:BindItem(id, name, quality, link, tail)
        self._exactLink = nil
        if type(name) ~= "string" or name == "" then name = nil end
        if type(link) ~= "string" or link == "" then link = nil end
        if type(tail) ~= "string" or tail == "" or name == nil or #tail >= #name
            or name:sub(-#tail) ~= tail then
            tail = nil
        end
        if self._bindLatched and self._itemId == id and self._boundName == name
            and self._itemQuality == quality and self._boundLink == link
            and self._boundTail == tail then
            return name ~= nil
        end
        local iconStale = not self._bindLatched or self._itemId ~= id
        self._bindLatched, self._latched = true, false
        self._itemId, self._itemQuality, self._boundName = id, quality, name
        self._fallbackName, self._resolved = nil, name ~= nil
        self._link, self._linkAsked, self._boundLink = link, false, link
        local hadTail = self._boundTail ~= nil
        self._boundTail = tail
        if tail ~= nil and self.text ~= nil and self.tailText == nil then
            self.tailText = UI.Label(self, { font = self._font, color = "text.hi",
                point = { "LEFT", self.text, "LEFT", 0, 0 } })
        end
        if iconStale and self.icon then
            local path = nil
            if id ~= nil then path = ctl.instantIcon(id) end
            if path ~= nil then call(self.icon, "SetTexture", path) end
            showIcon(self, path ~= nil)
        else
            ctl.frameQuality(self)
        end
        if self.text then
            if name == nil then
                local fmt = type(id) == "number" and id == math.floor(id) and id >= 0
                    and id < ctl.COUNT_LIMIT and ctl.itemFallbackFormat() or nil
                if not (fmt and applyFormatted(self.text, fmt, id)) then
                    applyText(self.text, ctl.mutedGlyph())
                end
                ctl.paintLowInk(self)
            elseif tail ~= nil then
                applyText(self.text, name:sub(1, #name - #tail))
                applyText(self.tailText, tail)
                ctl.inkName(self, quality)
            else
                applyText(self.text, name)
                ctl.inkName(self, quality)
            end
            if tail ~= nil or hadTail then
                ctl.inkTail(self)
                placeName(self)
            end
        end
        return name ~= nil
    end

    -- The low ink rises to text.mid while the row is raised. A quality's ink already reads there.
    function frame:SetRaised(raised)
        raised = raised and true or false
        if self._raised == raised then return false end
        self._raised = raised
        if self._lowInk and self.text then ctl.paintLowInk(self, self._muted) end
        if self._muted and self._boundTail ~= nil then ctl.inkTail(self) end
        return true
    end

    -- For a row the player set aside: the name in the low ink and the icon greyed.
    function frame:SetMuted(on)
        on = on == true or nil
        if self._muted == on then return false end
        self._muted = on
        if self.icon then UI.TintIcon(self.icon, on and "text.low" or nil) end
        if self.text == nil then return true end
        if on then
            ctl.paintLowInk(self, true)
        elseif self._nameLow then
            ctl.paintLowInk(self)
        else
            ctl.inkName(self, self._nameQuality)
        end
        ctl.inkTail(self)
        return true
    end

    function frame:IsMuted() return self._muted == true end

    -- The exact item of a SetItem row (a variant's own link), until the next SetItem or BindItem.
    function frame:SetExactLink(link)
        local id = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        if id == nil or id ~= self._itemId then link = nil end
        self._exactLink = link
    end

    -- Read on the first ask, and only for a named item: asking about an unnamed one would start the
    -- client's load outside the caller's own pacing.
    function frame:ItemLink()
        if self._exactLink ~= nil then return self._exactLink end
        if self._link == nil and self._bindLatched and not self._linkAsked
            and self._boundName ~= nil and self._itemId ~= nil then
            self._linkAsked = true
            local _, link = itemInfo(self._itemId)
            if type(link) == "string" then self._link = link end
        end
        return self._link
    end

    -- A quality's ink depends on the row's ground, so a new theme colour tints both again.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" then return end
        self._frameInk = nil
        ctl.frameQuality(self)
        if self._qualityName and self.text then ctl.paintQuality(self.text, self._itemQuality) end
        if self._boundTail ~= nil then ctl.inkTail(self) end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- No scripts at all: they could never fire, and a Button with scripts still reads as something
    -- the player can click.
    if opts.mouse == false then
        if opts.item ~= nil then frame:SetItem(opts.item, opts.itemQuality) end
        return frame
    end

    call(frame, "SetScript", "OnClick", function(self, ...)
        -- A tooltip takes a version's item string, but the click router needs the whole link.
        local link = self._interactive and UI.WholeItemLink(self:ItemLink()) or nil
        if link ~= nil and type(_G.HandleModifiedItemClick) == "function" then
            local ok, handled = pcall(_G.HandleModifiedItemClick, link)
            if ok and handled then return end
        end
        if type(opts.onClick) == "function" then pcall(opts.onClick, self, ...) end
    end)

    call(frame, "SetScript", "OnEnter", function(self)
        if not self._interactive then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        local shown = false
        local link = self:ItemLink()
        if link ~= nil and type(tip.SetHyperlink) == "function" then
            shown = pcall(tip.SetHyperlink, tip, link)
        end
        if not shown and self._itemId ~= nil and type(tip.SetItemByID) == "function" then
            shown = pcall(tip.SetItemByID, tip, self._itemId)
        end
        if not shown then return end
        if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    end)

    call(frame, "SetScript", "OnLeave", function(self)
        if not self._interactive then return end
        hideOurTooltip(self)
    end)

    if opts.item ~= nil then frame:SetItem(opts.item, opts.itemQuality) end
    return frame
end

-- ── 18b. UI.ItemHover — an item's tooltip where it is drawn outside a cell ──
--
-- For a heading or a material's line. SetItem takes an item id, a link or an item string; nil puts
-- the hover away. `clicks = false`, for a hover inside the game's own window, lets a click fall
-- through to what is under it.
function UI.ItemHover(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, { width = opts.width, height = opts.height, point = opts.point })
    if not frame then return nil end
    frame._hoversItem = true
    call(frame, "EnableMouse", true)
    if opts.clicks == false then call(frame, "SetMouseClickEnabled", false) end

    function frame:SetItem(item)
        local id, link = tonumber(item), nil
        if id == nil and type(item) == "string" then
            id = tonumber(item:match("item:(%d+)"))
            if id ~= nil then link = item end
        end
        local changed = self._itemId ~= id or self._link ~= link
        self._itemId, self._link = id, link
        call(self, id ~= nil and "Show" or "Hide")
        -- The pointer may be resting on it, so its tooltip follows the item or goes with it.
        if id == nil then
            self._over = nil
            hideOurTooltip(self)
        elseif changed and self._over and ctl.ownsTip(self) then
            ctl.itemTip(self, id, link or self:ItemLink())
        end
        return id ~= nil
    end

    function frame:ItemLink()
        if self._itemId == nil then return nil end
        return UI.WholeItemLink(self._link or self._itemId)
    end

    call(frame, "SetScript", "OnMouseUp", function(self, button, inside)
        if (button ~= nil and button ~= "LeftButton") or inside == false then return end
        local modified, router = _G.IsModifiedClick, _G.HandleModifiedItemClick
        if type(modified) ~= "function" or type(router) ~= "function" then return end
        local okLink, chat = pcall(modified, "CHATLINK")
        local okDress, dress = pcall(modified, "DRESSUP")
        if not ((okLink and chat) or (okDress and dress)) then return end
        local link = self:ItemLink()
        if link ~= nil then pcall(router, link) end
    end)

    call(frame, "SetScript", "OnEnter", function(self)
        self._over = true
        ctl.itemTip(self, self._itemId, self._link or self:ItemLink())
    end)

    -- Not every client sends OnLeave to a frame that is hidden under the pointer.
    local function left(self)
        self._over = nil
        hideOurTooltip(self)
    end
    call(frame, "SetScript", "OnLeave", left)
    call(frame, "SetScript", "OnHide", left)

    frame:SetItem(opts.item)
    return frame
end

-- ── 19. UI.StateView — six variants, one model ──────────────────────────────
--
-- `unsupported` is muted, but an action the client just refused must fail visibly, so `refused` is
-- not. `loading` turns into `error` at a deadline; `working`, a long job the player started, has
-- none. Placement "center" is for a view that stands in for a list or a section, "top" for a short
-- pane.
UI.STATE_LOADING_TIMEOUT = 8
UI.STATE_GLYPH_SLOT = 14
UI.STATE_MARK_SIZE = 28
UI.STATE_CENTER_MAX_WIDTH = 440
UI.STATE_PROGRESS_WIDTH = 220
-- Taken only where the view is tall enough to hold its whole block at this cap.
UI.STATE_TOP_REASON_LINES = 4

local STATE_VARIANTS = {
    empty = { state = "muted", muted = true, mark = "info" },
    loading = { state = "muted", muted = true, deadline = true, spinner = true },
    working = { state = "info", muted = false, progress = true, mark = "info", spinner = true },
    error = { state = "danger", muted = false, glyph = true, mark = "close" },
    unsupported = { state = "muted", muted = true, mark = "info" },
    refused = { state = "danger", muted = false, glyph = true, mark = "close" },
}

local STATE_PLACEMENTS = { top = true, center = true }

-- Where a centred paragraph's last line holds only a word or two, finds the least width that keeps
-- the line count. A try that the line cap would cut counts as too narrow. Answers the width set.
ctl.BALANCE_SHARE, ctl.BALANCE_TRIES = 0.25, 8

function ctl.balanceLines(region, width, token)
    call(region, "SetWidth", width)
    local line = lineHeightOf(region, token)
    if line <= 0 then return width end
    local function lines() return math.floor(UI.TextHeight(region, 0) / line + 0.5) end
    local count = lines()
    if count < 2 then return width end
    local whole = UI.TextWidth(region, 0)
    if whole - (count - 1) * width > width * ctl.BALANCE_SHARE then return width end
    local lo, hi = math.floor(whole / count), width
    for _ = 1, ctl.BALANCE_TRIES do
        if hi - lo <= 1 then break end
        local mid = math.floor((lo + hi) / 2)
        call(region, "SetWidth", mid)
        local _, cut = call(region, "IsTruncated")
        if lines() <= count and cut ~= true then hi = mid else lo = mid end
    end
    call(region, "SetWidth", hi)
    return hi
end

function ctl.stateSpinner(view)
    if view._spinnerAsked then return view.spinner end
    view._spinnerAsked = true
    local spinner = ctl.piece("spinner", view, { size = UI.STATE_MARK_SIZE,
        token = "text.mid", point = { "TOPLEFT", view, "TOPLEFT", 0, 0 } })
    if spinner ~= nil and (spinner.frame == nil or spinner.flat) then
        if spinner.frame ~= nil then call(spinner.frame, "Hide") end
        spinner = nil
    end
    if spinner ~= nil then call(spinner.frame, "Hide") end
    view.spinner = spinner
    return spinner
end

-- The press in `view[slot]`: "action", or "alsoAction" beside it. `reason` greys it and says why on
-- hover; a model without one lifts only a reason that a model gave, never the surface's own.
-- `over(press)` tells a surface that lays its own press over this one, and gets nil once another
-- step takes the place.
function ctl.statePress(view, slot, action)
    local shownKey, reasonedKey = "_" .. slot .. "Shown", "_" .. slot .. "Reasoned"
    local overKey = "_" .. slot .. "Over"
    local over = type(action) == "table" and action.over or nil
    if view[overKey] ~= nil and view[overKey] ~= over then pcall(view[overKey], nil) end
    view[overKey] = over
    if type(action) ~= "table" or type(action.onClick) ~= "function" then
        view[shownKey] = false
        if view[slot] then call(view[slot], "Hide") end
        return false
    end
    if not view[slot] then
        view[slot] = UI.Button(view, { kind = "secondary", width = 140,
            size = view._control, fit = true, minWidth = 140 })
    end
    local press = view[slot]
    if not press then return false end
    if type(action.captionResolver) == "function" then
        press:SetWords(action.captionResolver)
    elseif type(action.caption) == "string" then
        local caption = action.caption
        press:SetWords(function() return caption end)
    else
        press:SetKey(action.key, action.fallback)
    end
    press:FitWidth()
    -- Some templates still deliver clicks to a disabled button, so the press is asked first.
    call(press, "SetScript", "OnClick", function(button)
        if not button:IsUIEnabled() then return end
        button:Sound()
        pcall(action.onClick)
    end)
    if action.reason ~= nil then
        view[reasonedKey] = true
        press:SetReason(action.reason, action.reasonFallback)
    elseif view[reasonedKey] then
        view[reasonedKey] = nil
        press:SetReason(nil)
    end
    view[shownKey] = true
    call(press, "Show")
    if over ~= nil then pcall(over, press) end
    return true
end

function UI.StateView(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height, point = opts.point,
    })
    if not frame then return nil end
    local pad = themeSpace("md", 8)
    local gap = themeSpace("sm", 4)
    frame._inset = type(opts.inset) == "number" and opts.inset or pad
    frame._placement = STATE_PLACEMENTS[opts.placement] and opts.placement or "top"
    frame._maxWidth = type(opts.maxWidth) == "number" and opts.maxWidth
        or UI.STATE_CENTER_MAX_WIDTH
    frame._control = opts.control == "lg" and "lg" or "md"
    frame.glyph = UI.Label(frame, {
        font = "head", width = UI.STATE_GLYPH_SLOT, justify = "CENTER",
    })
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "head", UI.STATE_GLYPH_SLOT)
    frame.mark = UI.Glyph(frame, "info", { size = UI.STATE_MARK_SIZE, token = "text.low",
        layer = "ARTWORK" })
    if frame.mark ~= nil and frame.mark._glyphPath == nil then frame.mark = nil end
    if opts.well == true then frame.surface = ctl.surface(frame, "well") end
    -- Only a change of variant fades in. The same variant set again must not flicker.
    frame._fade = ctl.fadeIn(frame, ctl.OPEN_FADE_SECONDS)
    frame.title = UI.Label(frame, { font = "head", color = "text.head" })
    -- The next step has three lines, because the longest one, in German, needs them.
    local rowStep = themeRow("nav", 24)
    frame.because = UI.Label(frame, {
        font = "body", color = "text.mid", wrap = true, maxLines = 2,
    })
    frame.nextStep = UI.Label(frame, {
        font = "small", color = "text.low", wrap = true, maxLines = 3,
    })
    frame._generation = 0

    local function hasText(region)
        if region == nil then return false end
        local ok, text = call(region, "GetText")
        return ok and type(text) == "string" and text ~= ""
    end

    local function measured(self, which)
        local ok, value = call(self, which)
        if ok and type(value) == "number" and value == value and value > 0 then
            return value
        end
        return nil
    end

    -- How far a row pushes the next one: at least a nav row, and more where it folded.
    local function advance(region)
        local h = UI.TextHeight(region, 0)
        if h + pad > rowStep then return h + pad end
        return rowStep
    end

    local function place(self, region, y, center, width)
        if region == nil then return end
        call(region, "ClearAllPoints")
        if center then
            call(region, "SetPoint", "TOP", self, "TOP", 0, -y)
            if width then call(region, "SetWidth", width) end
            call(region, "SetJustifyH", "CENTER")
        else
            call(region, "SetPoint", "TOPLEFT", self, "TOPLEFT", self._inset, -y)
            call(region, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", -self._inset, -y)
            call(region, "SetJustifyH", "LEFT")
        end
    end

    -- Runs on Set and whenever the view's size moves, because the client then folds the sentences
    -- anew.
    function frame:Layout()
        local center = self._placement == "center"
        local inset = self._inset
        local width = measured(self, "GetWidth") or tonumber(opts.width)
        local blockW
        if center then
            blockW = self._maxWidth
            if width then blockW = math.min(blockW, math.max(width - 2 * inset, 1)) end
        end
        local shape = STATE_VARIANTS[self._variant or ""] or STATE_VARIANTS.empty
        local titled = hasText(self.title)
        local progressShown = self.progress ~= nil and self._progressShown == true
        -- The row is held empty until the first count, so that nothing moves when the bar fills.
        local counted = progressShown and (self.progress:Fraction() or 0) > 0
        -- Only a centred block, which stands in for a list or a section, is headed by the large
        -- mark.
        local spinning = center and shape.spinner == true and ctl.stateSpinner(self) ~= nil
        local marked = spinning or (center and titled and shape.mark ~= nil and self.mark ~= nil)
        local glyphShown = shape.glyph == true and self.glyph ~= nil and not marked
        if self.glyph then call(self.glyph, glyphShown and "Show" or "Hide") end
        ctl.showStateMark(self.glyphMark, self.glyph, UI.StateGlyphName(shape.state),
            glyphShown)
        local actionShown = self.action ~= nil and self._actionShown == true

        -- First the block's height, which a centred block needs to be placed.
        local markSize = UI.STATE_MARK_SIZE
        local blockH = 0
        if marked then blockH = blockH + markSize + gap end
        if titled or glyphShown then blockH = blockH + rowStep end
        -- The sentences fold at this width, so it is set before they are measured. A centred block
        -- has the room for a third line of its reason.
        if center and blockW then
            call(self.because, "SetWidth", blockW)
            call(self.nextStep, "SetWidth", blockW)
        elseif not center and width then
            -- A top-placed block is anchored only further down. Measured without a width, its lines
            -- would be counted too few.
            local textW = math.max(width - 2 * inset, 1)
            call(self.because, "SetWidth", textW)
            call(self.nextStep, "SetWidth", textW)
        end
        local becauseLines = center and 3 or 2
        if self.because and self.because._lineCap ~= becauseLines then
            capLines(self.because, becauseLines, "body")
        end
        local becauseShown = hasText(self.because)
        local nextShown = hasText(self.nextStep)
        local becauseW, nextW = blockW, blockW
        if center and blockW then
            if becauseShown then becauseW = ctl.balanceLines(self.because, blockW, "body") end
            if nextShown then nextW = ctl.balanceLines(self.nextStep, blockW, "small") end
        end
        local noteShown = actionShown and self.actionNote ~= nil and hasText(self.actionNote)
        if self.actionNote then
            call(self.actionNote, noteShown and "Show" or "Hide")
            if center and blockW then
                call(self.actionNote, "SetWidth", blockW)
            elseif not center and width then
                call(self.actionNote, "SetWidth", math.max(width - 2 * inset, 1))
            end
        end
        local rest = 0
        if progressShown then rest = rest + rowStep end
        if nextShown then rest = rest + advance(self.nextStep) end
        if actionShown then rest = rest + rowStep + gap end
        if noteShown then rest = rest + gap + advance(self.actionNote) end
        if not center and becauseShown and self.because then
            local height = measured(self, "GetHeight") or tonumber(opts.height)
            local wide = UI.STATE_TOP_REASON_LINES
            if height ~= nil and wide > becauseLines then
                capLines(self.because, wide, "body")
                local fits = blockH + advance(self.because) + rest + 2 * inset <= height
                if not fits then capLines(self.because, becauseLines, "body") end
            end
        end
        if becauseShown then blockH = blockH + advance(self.because) end
        blockH = blockH + rest
        -- A host too short for the block gets the rows without the mark, so that nothing leaves the
        -- view. The height asked for still counts the mark.
        local asked = blockH
        local tall = measured(self, "GetHeight")
        if marked and tall ~= nil and blockH + 2 * inset > tall + 0.5 then
            marked, spinning = false, false
            blockH = blockH - markSize - gap
            if shape.glyph == true and self.glyph ~= nil and titled then
                glyphShown = true
                call(self.glyph, "Show")
                ctl.showStateMark(self.glyphMark, self.glyph, UI.StateGlyphName(shape.state),
                    true)
            end
        end

        -- A centred block starts at one point in every variant, so that loading turning to error
        -- moves nothing. One too tall for that rises only as far as it must to end inside the view.
        local y = inset
        if center then
            local height = measured(self, "GetHeight") or tonumber(opts.height)
            if height then
                y = math.floor((height - markSize) * 0.4)
                if y + blockH + inset > height then y = math.floor(height - blockH - inset) end
                if y < inset then y = inset end
            end
        end

        if self.mark then
            call(self.mark, "ClearAllPoints")
            if center then
                call(self.mark, "SetPoint", "TOP", self, "TOP", 0, -y)
            else
                call(self.mark, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
            end
            call(self.mark, (marked and not spinning) and "Show" or "Hide")
        end
        if self.spinner then
            local holder = self.spinner.frame
            call(holder, "ClearAllPoints")
            if center then
                call(holder, "SetPoint", "TOP", self, "TOP", 0, -y)
            else
                call(holder, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
            end
            call(holder, spinning and "Show" or "Hide")
        end
        if marked then y = y + markSize + gap end

        -- A hidden mark keeps an anchor, so that no region is left unplaced.
        if self.glyph and not glyphShown then
            call(self.glyph, "ClearAllPoints")
            call(self.glyph, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
        end
        if titled or glyphShown then
            local slot = UI.STATE_GLYPH_SLOT
            if center then
                local titleW = 0
                if titled then
                    -- UI.FaceRoom leaves room for a client that draws its own, wider typeface and
                    -- would cut the title.
                    local words = UI.TextWidth(self.title, 0)
                    titleW = math.ceil(words) + UI.FaceRoom(words)
                    local room = blockW and blockW - (glyphShown and slot + gap or 0)
                    if room and titleW > room then titleW = room end
                end
                local total = titleW + (glyphShown and (slot + (titled and gap or 0)) or 0)
                local left = -math.floor(total / 2)
                if glyphShown then
                    call(self.glyph, "ClearAllPoints")
                    call(self.glyph, "SetPoint", "TOPLEFT", self, "TOP", left, -y)
                    left = left + slot + gap
                end
                call(self.title, "ClearAllPoints")
                call(self.title, "SetPoint", "TOPLEFT", self, "TOP", left, -y)
                if titled then call(self.title, "SetWidth", math.max(titleW, 1)) end
                call(self.title, "SetJustifyH", glyphShown and "LEFT" or "CENTER")
            else
                local x = inset
                if glyphShown then
                    call(self.glyph, "ClearAllPoints")
                    call(self.glyph, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
                    x = inset + slot + gap
                end
                call(self.title, "ClearAllPoints")
                call(self.title, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -y)
                call(self.title, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", -inset, -y)
                call(self.title, "SetJustifyH", "LEFT")
            end
            y = y + rowStep
        else
            -- Without a title row both regions still keep an anchor.
            if self.glyph then
                call(self.glyph, "ClearAllPoints")
                call(self.glyph, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
            end
            place(self, self.title, y, false)
        end
        place(self, self.because, y, center, becauseW)
        if becauseShown then y = y + advance(self.because) end
        if self.progress then
            call(self.progress, (progressShown and counted) and "Show" or "Hide")
            call(self.progress, "ClearAllPoints")
            if center then
                call(self.progress, "SetPoint", "TOP", self, "TOP", 0, -(y + gap))
            else
                call(self.progress, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -(y + gap))
            end
            if progressShown then y = y + rowStep end
        end
        place(self, self.nextStep, y, center, nextW)
        if nextShown then y = y + advance(self.nextStep) end
        local also = actionShown and self.alsoAction ~= nil and self._alsoActionShown == true
        if self.alsoAction and not also then call(self.alsoAction, "Hide") end
        local firstW = also and (self.action:FitWidth() or 140) or 0
        local alsoW = also and (self.alsoAction:FitWidth() or 140) or 0
        if self.action then
            call(self.action, "ClearAllPoints")
            if center and also then
                call(self.action, "SetPoint", "TOPLEFT", self, "TOP",
                    -math.floor((firstW + gap + alsoW) / 2), -(y + gap))
            elseif center then
                call(self.action, "SetPoint", "TOP", self, "TOP", 0, -(y + gap))
            else
                call(self.action, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -(y + gap))
            end
        end
        if also then
            call(self.alsoAction, "ClearAllPoints")
            call(self.alsoAction, "SetPoint", "TOPLEFT", self.action, "TOPRIGHT", gap, 0)
        end
        if self.actionNote then
            place(self, self.actionNote, y + gap + rowStep + gap, center, blockW)
        end
        self._blockHeight = asked
        return asked
    end

    -- Says why the press is greyed and when it comes back, where the player must see it without
    -- hovering, as in a fight. It shows only while the press does; nil takes it down.
    function frame:SetActionNote(resolver)
        if type(resolver) ~= "function" then
            if self.actionNote == nil then return false end
            self.actionNote:Clear()
        else
            if self.actionNote == nil then
                self.actionNote = UI.Label(self, {
                    font = "small", color = "text.mid", wrap = true, maxLines = 2,
                })
                if self.actionNote == nil then return false end
            end
            self.actionNote:SetResolver(resolver)
        end
        self:Layout()
        return true
    end

    function frame:ContentHeight()
        return (self._blockHeight or 0) + 2 * self._inset
    end

    function frame:SetPlacement(placement, inset)
        if not STATE_PLACEMENTS[placement] then return false end
        self._placement = placement
        if type(inset) == "number" then self._inset = inset end
        self:Layout()
        return true
    end

    function frame:Placement() return self._placement end

    local function paintVariant(self, variant)
        local shape = STATE_VARIANTS[variant]
        local descriptor = themeState(shape.state)
        if self.glyph then
            ctl.markText(self.glyph, stateGlyph(shape.state))
            if descriptor then
                call(self.glyph, "SetTextColor", descriptor.r, descriptor.g,
                    descriptor.b, 1)
            end
        end
        if self.glyphMark and descriptor then
            ctl.tintState(self.glyphMark, shape.state, descriptor)
        end
        if self.mark and shape.mark then
            ctl.setGlyph(self.mark, shape.mark)
            if shape.muted then
                ctl.tintGlyph(self.mark, "text.low")
            elseif descriptor then
                ctl.tintState(self.mark, shape.state, descriptor)
            end
        end
        if self.title then paintText(self.title, "text.head") end
    end

    -- With nothing given the row is cleared, or it would keep the last variant's words.
    local function setRow(region, resolver, key, fallback)
        if region == nil then return end
        if type(resolver) == "function" then
            region:SetResolver(resolver)
        elseif key ~= nil then
            region:SetKey(key, fallback)
        else
            region:Clear()
        end
    end

    function frame:Set(variant, model)
        if STATE_VARIANTS[variant] == nil then return false end
        model = type(model) == "table" and model or nil
        self._generation = self._generation + 1
        local changed = self._variant ~= nil and self._variant ~= variant
        self._variant = variant
        if changed then
            local okVisible, visible = call(self, "IsVisible")
            if okVisible and visible then ctl.playFade(self) end
        end
        self._model = model
        paintVariant(self, variant)
        setRow(self.title, model and model.titleResolver,
            model and model.titleKey, model and model.titleFallback)
        setRow(self.because, model and model.becauseResolver,
            model and model.becauseKey, model and model.becauseFallback)
        if variant == "unsupported" then
            -- The client does not publish the call, so there is no next step to offer.
            setRow(self.nextStep, nil, nil, nil)
        else
            setRow(self.nextStep, model and model.nextResolver,
                model and model.nextKey, model and model.nextFallback)
        end
        self:ShowProgress(STATE_VARIANTS[variant].progress == true,
            model and type(model.progress) == "table" and model.progress.done or nil,
            model and type(model.progress) == "table" and model.progress.total or nil)
        self:SetAction(variant ~= "unsupported" and model and model.action or nil)
        self:SetAlsoAction(variant ~= "unsupported" and model and model.alsoAction or nil)
        -- An `indefinite` wait is on the player, who may be reading Blizzard's own confirmation
        -- window. It has no deadline, so that it never reads as given up.
        self._indefinite = variant == "loading" and model ~= nil and model.indefinite == true
        if STATE_VARIANTS[variant].deadline and not self._indefinite then self:ArmDeadline() end
        self:Layout()
        return true
    end

    function frame:IsIndefinite() return self._indefinite == true end

    -- Made on first use. Answers whether the pair made a share.
    function frame:ShowProgress(shown, done, total)
        if not shown then
            if self._progressShown then
                self._progressShown = false
                if self.progress then call(self.progress, "Hide") end
            end
            return false
        end
        if self.progress == nil then
            if type(UI.ProgressBar) ~= "function" then return false end
            self.progress = UI.ProgressBar(self, { width = UI.STATE_PROGRESS_WIDTH, height = 6 })
            if self.progress == nil then return false end
        end
        self._progressShown = true
        -- Layout shows it, once it has a count to draw.
        return self.progress:SetProgress(done, total)
    end

    -- Moves the bar without resolving the view's sentences again, for a scan that reports every
    -- page. The first count lays the block out again, because the bar then shows in the row held
    -- for it.
    function frame:SetProgress(done, total)
        if self._variant ~= "working" or self.progress == nil then return false end
        local before = (self.progress:Fraction() or 0) > 0
        local valid = self.progress:SetProgress(done, total)
        if ((self.progress:Fraction() or 0) > 0) ~= before then self:Layout() end
        return valid
    end

    function frame:SetAction(action)
        return ctl.statePress(self, "action", action)
    end

    function frame:SetAlsoAction(action)
        return ctl.statePress(self, "alsoAction", action)
    end

    -- The timed-out view uses UI.TimedOutTitle and UI.TimedOutNext, unless the loading model names
    -- its own `timeoutTitle...`, `timeoutNext...` or `timeoutAction`.
    function frame:ArmDeadline()
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
        local generation = self._generation
        return (pcall(timer.After, UI.STATE_LOADING_TIMEOUT, function()
            if self._generation ~= generation then return end
            if self._variant ~= "loading" then return end
            local model = self._model or {}
            local titleResolver = model.timeoutTitleResolver
            if type(titleResolver) ~= "function" and model.timeoutTitleKey == nil then
                titleResolver = UI.TimedOutTitle
            end
            local nextResolver = model.timeoutNextResolver
            if type(nextResolver) ~= "function" and model.timeoutNextKey == nil then
                nextResolver = UI.TimedOutNext
            end
            self:Set("error", {
                titleResolver = titleResolver,
                titleKey = model.timeoutTitleKey,
                titleFallback = model.timeoutTitleFallback,
                becauseResolver = UI.TimedOutText,
                nextResolver = nextResolver,
                nextKey = model.timeoutNextKey,
                nextFallback = model.timeoutNextFallback,
                action = model.timeoutAction,
            })
        end))
    end

    function frame:Variant() return self._variant end

    function frame:IsMuted()
        local shape = STATE_VARIANTS[self._variant or ""]
        return shape ~= nil and shape.muted == true
    end

    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" and kind ~= "scale" then return end
        if STATE_VARIANTS[self._variant or ""] == nil then return end
        if kind ~= "scale" then paintVariant(self, self._variant) end
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    call(frame, "SetScript", "OnSizeChanged", function(self)
        if self._variant ~= nil then self:Layout() end
    end)

    if opts.variant ~= nil then frame:Set(opts.variant, opts.model) end
    return frame
end

end

-- ── Layout: UI.ScrollBar, UI.Stack, UI.TextBlock ────────────────────────────

local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- The whole band takes the pointer. Its width meets the target size of WCAG 2.5.8 on a high-density
-- display.
UI.SCROLLBAR_WIDTH = 13
UI.SCROLLBAR_MIN_THUMB = 20
-- The player has to find the thumb, so its tokens keep 3:1 contrast on the grounds a track stands
-- on.
UI.SCROLLBAR_THUMB_WIDTH = 8
UI.SCROLLBAR_TRACK_WIDTH = 11

-- A theme with no drag token keeps the hover's.
function ctl.paintThumb(bar)
    local token = (bar._thumbDrag and "thumb.drag") or (bar._thumbHover and "thumb.hover")
        or "thumb"
    if bar._thumbToken == token then return end
    bar._thumbToken = token
    local grip = bar.grip
    if grip ~= nil then
        grip:SetState((token == "thumb.drag" and "drag") or (token == "thumb.hover" and "hover")
            or nil)
        return
    end
    local thumb = bar.thumb
    if thumb == nil then return end
    if not paintTexture(thumb, token) and token == "thumb.drag" then
        paintTexture(thumb, "thumb.hover")
    end
end

function ctl.thumbEnter(bar) bar._thumbHover = true; ctl.paintThumb(bar) end
function ctl.thumbLeave(bar) bar._thumbHover = nil; ctl.paintThumb(bar) end
-- The client's Slider jumps the thumb under the pointer, so a press anywhere on the bar holds it.
function ctl.thumbDown(bar)
    bar._thumbDrag = true
    ctl.paintThumb(bar)
    if bar._needed then ctl.sound("page") end
end
function ctl.thumbUp(bar) bar._thumbDrag = nil; ctl.paintThumb(bar) end

-- nil where the material module draws no pills, and the band then keeps the flat gutter.
function ctl.scrollMaterial(bar, thumb, width, token)
    local rail = createFrame("Frame", bar)
    if not rail then return nil end
    call(rail, "SetPoint", "TOP", bar, "TOP", 0, 0)
    call(rail, "SetPoint", "BOTTOM", bar, "BOTTOM", 0, 0)
    call(rail, "SetWidth", width)
    call(rail, "EnableMouse", false)
    local track = ctl.surface(rail, "track", { pill = "v" })
    if track == nil or track.flat then
        call(rail, "Hide")
        return nil
    end
    if token ~= nil and track.parts.fill ~= nil and track.parts.fill.token ~= token then
        track.parts.fill:Paint(token)
    end
    local holder = createFrame("Frame", bar)
    if not holder then
        call(rail, "Hide")
        return nil
    end
    call(holder, "SetAllPoints", thumb)
    call(holder, "EnableMouse", false)
    local okLevel, level = call(rail, "GetFrameLevel")
    if okLevel and type(level) == "number" then call(holder, "SetFrameLevel", level + 1) end
    local grip = ctl.surface(holder, "thumb", { pill = "v" })
    if grip == nil or grip.flat then
        call(rail, "Hide")
        call(holder, "Hide")
        return nil
    end
    call(thumb, "SetAlpha", 0)
    bar.rail, bar.track, bar.grip, bar.gripFrame = rail, track, grip, holder
    bar._railWidth = width
    ctl.fitRail(bar)
    return grip
end

-- The round ends would stand outside a band shorter than it is wide. The height is the one
-- OnSizeChanged gave last, because a hidden bar's GetHeight need not be current.
function ctl.fitRail(bar, height)
    local rail = bar.rail
    if rail == nil then return end
    local h = tonumber(height)
    if h ~= nil and h == h and h >= 0 then
        bar._railHeight = h
    else
        h = bar._railHeight
        if h == nil or h <= 0 then
            local ok, got = call(bar, "GetHeight")
            h = ok and tonumber(got) or nil
        end
    end
    local fits = h ~= nil and h >= (bar._railWidth or 0)
    if fits then
        bar.track:Recut()
        bar.grip:Recut()
    end
    if bar._railFits == fits then return end
    bar._railFits = fits
    call(rail, fits and "Show" or "Hide")
    call(bar.gripFrame, fits and "Show" or "Hide")
end

-- ── UI.ScrollBar ────────────────────────────────────────────────────────────
--
-- The units are the caller's: rows for a list, pixels for a stack. The client's own thumb texture
-- stays the drag handle and draws nothing where `grip` is drawn over it. opts: width, height,
-- point, track (a colour token), onChange(offset).
function UI.ScrollBar(parent, opts)
    opts = options(opts) or {}
    local width = tonumber(opts.width) or UI.SCROLLBAR_WIDTH
    local frame = createFrame("Slider", parent)
    if not frame then return nil end
    frame._count, frame._visible, frame._offset, frame._limit = 0, 0, 0, 0
    frame._onChange = type(opts.onChange) == "function" and opts.onChange or nil
    call(frame, "SetOrientation", "VERTICAL")
    call(frame, "SetWidth", width)
    call(frame, "SetValueStep", 1)
    call(frame, "SetObeyStepOnDrag", true)
    call(frame, "SetMinMaxValues", 0, 0)
    call(frame, "SetValue", 0)

    -- The client makes the thumb and moves and centres it, so it is only painted and sized here.
    if call(frame, "SetThumbTexture", WHITE_TEXTURE) then
        local ok, thumb = call(frame, "GetThumbTexture")
        if ok and type(thumb) == "table" then
            frame.thumb = thumb
            call(thumb, "SetDrawLayer", "ARTWORK")
            local thumbWidth = UI.SCROLLBAR_THUMB_WIDTH
            if thumbWidth > width - 2 then thumbWidth = width - 2 end
            -- A whole number of pixels, so its two edges draw alike.
            ctl.cutToPixels(thumb, thumbWidth, "w")
            call(thumb, "SetHeight", UI.SCROLLBAR_MIN_THUMB)
            local recipe = themeTable() and themeTable().material
                and themeTable().material("track") or nil
            local trackWidth = UI.SCROLLBAR_TRACK_WIDTH
            if trackWidth > width then trackWidth = width end
            ctl.scrollMaterial(frame, thumb, ctl.wholePixels(frame, trackWidth),
                opts.track or (recipe and recipe.ground) or "bg.well")
            ctl.paintThumb(frame)
            ctl.hookScript(frame, "OnEnter", ctl.thumbEnter)
            ctl.hookScript(frame, "OnLeave", ctl.thumbLeave)
            ctl.hookScript(frame, "OnMouseDown", ctl.thumbDown)
            ctl.hookScript(frame, "OnMouseUp", ctl.thumbUp)
        end
    end
    if frame.grip == nil then frame.track = fillBackground(frame, "bg.panel") end

    local function sizeThumb(self)
        local thumb = self.thumb
        if thumb == nil then return end
        local track = self._track
        if track == nil then
            local ok, h = call(self, "GetHeight")
            if ok and type(h) == "number" and h > 0 then track = h end
        end
        local height = UI.SCROLLBAR_MIN_THUMB
        if track ~= nil and self._count > 0 and self._visible < self._count then
            height = self._visible / self._count * track
            if height < UI.SCROLLBAR_MIN_THUMB then height = UI.SCROLLBAR_MIN_THUMB end
        end
        if track ~= nil and height > track then height = track end
        if self._thumbHeight == height then return end
        self._thumbHeight = height
        call(thumb, "SetHeight", height)
    end

    -- For a list, which knows its height before the client has laid the bar out.
    function frame:SetTrackHeight(height)
        local h = tonumber(height)
        if h == nil or h ~= h or h < 0 then return false end
        if self._track == h then return true end
        self._track = h
        sizeThumb(self)
        return true
    end

    function frame:SetRange(count, visible)
        count = math.floor(tonumber(count) or 0)
        visible = math.floor(tonumber(visible) or 0)
        if count < 0 then count = 0 end
        if visible < 0 then visible = 0 end
        if self._count == count and self._visible == visible and self._needed ~= nil then
            return self._needed
        end
        self._count, self._visible = count, visible
        local limit = count - visible
        if limit < 0 then limit = 0 end
        if self._limit ~= limit then
            self._limit = limit
            call(self, "SetMinMaxValues", 0, limit)
        end
        if self._offset > limit then self:SetOffset(limit) end
        local needed = count > visible
        if self._needed ~= needed then
            self._needed = needed
            call(self, needed and "Show" or "Hide")
            if needed then ctl.fitRail(self) end
        end
        sizeThumb(self)
        return needed
    end

    -- The client's SetValue fires OnValueChanged. `_writing` keeps a scroll from writing the bar
    -- that writes the scroll.
    function frame:SetOffset(offset)
        local value = math.floor((tonumber(offset) or 0) + 0.5)
        if value < 0 then value = 0 end
        if value > self._limit then value = self._limit end
        if self._offset == value then return false end
        self._offset = value
        self._writing = true
        call(self, "SetValue", value)
        self._writing = false
        return true
    end

    function frame:Offset() return self._offset end
    function frame:IsNeeded() return self._needed == true end
    function frame:ThumbHeight() return self._thumbHeight end

    call(frame, "SetScript", "OnValueChanged", function(self, value)
        if self._writing then return end
        local offset = math.floor((tonumber(value) or 0) + 0.5)
        if offset == self._offset then return end
        self._offset = offset
        if self._onChange then pcall(self._onChange, offset) end
    end)
    -- Set before the anchors, so that the first layout reaches it.
    call(frame, "SetScript", "OnSizeChanged", function(self, _, h)
        local track = tonumber(h)
        if track ~= nil and track > 0 and self._track ~= track then
            self._track = track
            sizeThumb(self)
        end
        ctl.fitRail(self, h)
    end)
    if type(opts.height) == "number" then call(frame, "SetHeight", opts.height) end
    anchor(frame, opts.point)
    ctl.fitRail(frame)
    frame._needed = false
    call(frame, "Hide")
    return frame
end

-- ── UI.Stack — children placed from the top down ────────────────────────────
--
-- `stack:Add(child, spec)`, where `spec` has `height`; `measure`; `fill`, which takes the
-- remainder, or with `fit` only what child:NeedHeight() asks for; `min`; `gap`, the one before the
-- child; or `pin = "bottom"`, which puts it and all after it at the foot. A hidden child, or one
-- that measures zero, takes no space and no gap.
UI.STACK_WHEEL_ROWS = 3

local function spaceValue(token, fallback)
    if type(token) == "number" then return token end
    if type(token) == "string" then return themeSpace(token, fallback) end
    return fallback
end

local function isShownRegion(child)
    local ok, shown = call(child, "IsShown")
    if not ok then return true end
    return shown ~= false
end

-- nil where the child cannot say, and it then takes the whole remainder.
function ctl.stackNeed(child)
    if type(child.NeedHeight) ~= "function" then return nil end
    local ok, need = pcall(child.NeedHeight, child)
    need = ok and tonumber(need) or nil
    if need == nil or need ~= need or need <= 0 then return nil end
    return need
end

function UI.Stack(parent, opts)
    opts = options(opts) or {}
    local frame = createFrame("Frame", parent, opts.template)
    if not frame then return nil end
    frame._entries = {}
    frame._gap = spaceValue(opts.gap or "sm", 4)
    frame._padding = spaceValue(opts.padding or 0, 0)
    frame._scroll = opts.scroll == true
    frame._contentHeight = 0
    frame._scrollOffset = 0
    frame._boxW, frame._boxH = nil, nil
    -- `scrollBand = "auto"` gives the scrollbar room only while the content overflows; by default
    -- it always has it.
    frame._autoBand = frame._scroll and opts.scrollBand == "auto"
    frame._band = (frame._scroll and not frame._autoBand) and UI.SCROLLBAR_WIDTH or 0
    frame._onBand = frame._autoBand and type(opts.onBandChanged) == "function"
        and opts.onBandChanged or nil
    frame._gapsYield = frame._scroll and (opts.gapsYield == true or opts.gapsYield == "always")
        and opts.gapsYield or nil
    frame._yieldGap = spaceValue(opts.yieldGap or frame._gap, frame._gap)
    frame._yieldDeeper = frame._gapsYield ~= nil and tonumber(opts.yieldDeeper) or 0
    frame._depth = 0

    if frame._scroll then
        frame.scrollFrame = createFrame("ScrollFrame", frame)
        if frame.scrollFrame then
            call(frame.scrollFrame, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
            call(frame.scrollFrame, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT",
                -frame._band, 0)
            frame.canvas = createFrame("Frame", frame.scrollFrame)
            if frame.canvas then
                call(frame.scrollFrame, "SetScrollChild", frame.canvas)
                call(frame.canvas, "SetPoint", "TOPLEFT", frame.scrollFrame, "TOPLEFT", 0, 0)
            end
        end
        frame.scrollBar = UI.ScrollBar(frame, {
            point = { { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 },
                { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 } },
            onChange = function(offset) frame:ScrollTo(offset) end,
        })
        call(frame, "EnableMouseWheel", true)
        call(frame, "SetScript", "OnMouseWheel", function(self, delta)
            local step = UI.STACK_WHEEL_ROWS * themeRow("nav", 24)
            self:ScrollTo(self._scrollOffset - (tonumber(delta) or 0) * step)
        end)
    end

    function frame:Host() return self.canvas or self end

    function frame:Width()
        if self._boxW ~= nil then return self._boxW end
        local ok, w = call(self, "GetWidth")
        if ok and type(w) == "number" then return w end
        return tonumber(opts.width)
    end

    function frame:Height()
        if self._boxH ~= nil then return self._boxH end
        local ok, h = call(self, "GetHeight")
        if ok and type(h) == "number" then return h end
        return tonumber(opts.height) or 0
    end

    function frame:ContentHeight() return self._contentHeight end

    function frame:Add(child, spec)
        if type(child) ~= "table" then return false end
        spec = type(spec) == "table" and spec or {}
        -- Only one child can take the remainder.
        if spec.fill then
            for i = 1, #self._entries do
                local entry = self._entries[i]
                if entry.spec.fill and entry.child ~= child then return false end
            end
        end
        self:Remove(child)
        self._entries[#self._entries + 1] = { child = child, spec = spec }
        -- Lets a child whose height moves on its own reflow its stack in the same call.
        child._stackOwner = self
        child._stackFit = spec.fill == true and spec.fit == true or nil
        return true
    end

    function frame:Remove(child)
        for i = #self._entries, 1, -1 do
            if self._entries[i].child == child then
                table.remove(self._entries, i)
                child._stackTop, child._stackHeight = nil, nil
                child._stackFit, child._stackNeed = nil, nil
                if child._stackOwner == self then child._stackOwner = nil end
                return true
            end
        end
        return false
    end

    -- `other` takes the place and the spec of `child`. Answers whether `child` had a place to give.
    function frame:Replace(child, other)
        if type(child) ~= "table" or type(other) ~= "table" or child == other
            or child._stackOwner ~= self then
            return false
        end
        self:Remove(other)
        for i = 1, #self._entries do
            local entry = self._entries[i]
            if entry.child == child then
                self:Remove(child)
                entry.child = other
                table.insert(self._entries, i, entry)
                other._stackOwner = self
                other._stackFit = entry.spec.fill == true and entry.spec.fit == true or nil
                return true
            end
        end
        return false
    end

    function frame:Children()
        local out = {}
        for i = 1, #self._entries do out[i] = self._entries[i].child end
        return out
    end

    local function measured(child, spec)
        local floor = tonumber(spec.min) or 0
        if type(child.ContentHeight) == "function" then
            local ok, h = pcall(child.ContentHeight, child)
            h = ok and tonumber(h) or 0
            if h <= 0 then return 0 end
            if h < floor then return floor end
            return h
        end
        return UI.TextHeight(child, floor)
    end

    local function gapBefore(self, spec)
        local gap = self._gap
        if spec.gap ~= nil then gap = spaceValue(spec.gap, self._gap) end
        if self._tight and gap > self._yieldGap then return self._yieldGap end
        return gap
    end

    local function place(self, host, child, top, height, rightInset)
        local pad = self._padding
        if child._stackTop ~= top or child._stackHost ~= host
            or child._stackRight ~= rightInset then
            child._stackTop, child._stackHost, child._stackRight = top, host, rightInset
            call(child, "ClearAllPoints")
            call(child, "SetPoint", "TOPLEFT", host, "TOPLEFT", pad, -top)
            call(child, "SetPoint", "TOPRIGHT", host, "TOPRIGHT", -rightInset, -top)
        end
        if child._stackHeight ~= height then
            child._stackHeight = height
            return true
        end
        return false
    end

    local function pass(self)
        local host = self:Host()
        local pad = self._padding
        local padY = self._depth >= 2 and math.min(pad, self._yieldGap) or pad
        local rightInset = pad
        local height = self:Height()
        local width = self:Width()
        local entries = self._entries
        -- The canvas first, so that a sentence is measured at the width it will fold at.
        local canvasWidth = width
        if self._scroll and width ~= nil then
            canvasWidth = width - self._band
            self:SizeCanvas(width)
        end
        local inner = canvasWidth ~= nil and (canvasWidth - pad - rightInset) or nil
        -- First what every shown child but the filling one needs, and the gaps between them.
        local used, gaps, placed, fillEntry = 0, 0, 0, nil
        for i = 1, #entries do
            local entry = entries[i]
            local child, spec = entry.child, entry.spec
            local h = nil
            if isShownRegion(child) then
                if spec.fill then
                    fillEntry = entry
                    h = 0
                elseif spec.measure then
                    -- A sentence block hears its new width only on the client's next layout pass,
                    -- so it is told now.
                    if inner ~= nil and inner > 0 and type(child.SetTextWidth) == "function" then
                        pcall(child.SetTextWidth, child, inner)
                    end
                    h = measured(child, spec)
                elseif type(spec.height) == "number" then
                    h = spec.height
                end
            end
            if h ~= nil and (h > 0 or spec.fill) then
                if placed > 0 then gaps = gaps + gapBefore(self, spec) end
                placed = placed + 1
                used = used + h
                entry.h = h
                entry.anchorOnly = nil
            else
                entry.h = nil
                -- An empty action bar is still anchored, because other frames hang on it. Left
                -- where it last stood, it could lie outside a host that has shrunk since.
                entry.anchorOnly = h == 0 and child._stackAnchorEmpty == true or nil
            end
        end
        local spare = 0
        if fillEntry ~= nil and fillEntry.h ~= nil then
            local floor = tonumber(fillEntry.spec.min) or 0
            local remainder = height - 2 * padY - used - gaps
            if remainder < floor then remainder = floor end
            fillEntry.h = remainder
            local need = fillEntry.spec.fit and ctl.stackNeed(fillEntry.child) or nil
            if need ~= nil then
                if need < floor then need = floor end
                if need < remainder then
                    spare = remainder - need
                    fillEntry.h = need
                end
            end
            fillEntry.child._stackNeed = need
        end
        -- The space a fitted child leaves goes above the first pinned child: a bar whose presses
        -- move money must hold its place while the list above it grows and shrinks.
        local y, first = padY, true
        for i = 1, #entries do
            local entry = entries[i]
            local h = entry.h
            if spare > 0 and entry.spec.pin == "bottom" and (h ~= nil or entry.anchorOnly) then
                y = y + spare
                spare = 0
            end
            if h ~= nil then
                if not first then y = y + gapBefore(self, entry.spec) end
                first = false
                local child = entry.child
                local moved = place(self, host, child, y, h, rightInset)
                if entry.spec.fill and type(child.SetListSize) == "function" then
                    -- The width the child is anchored to, not the stack's own, which includes the
                    -- scrollbar's band.
                    if moved or child._stackWidth ~= inner then
                        child._stackWidth = inner
                        pcall(child.SetListSize, child, inner, h)
                    end
                elseif moved then
                    call(child, "SetHeight", h)
                end
                y = y + h
            elseif entry.anchorOnly then
                -- Anchored only: the child keeps the height it gave itself.
                place(self, host, entry.child, y, 0, rightInset)
            end
        end
        local content = y + padY
        if first then content = 0 end
        self._contentHeight = content
        return content
    end

    -- Compared after the `min` floor, as the pass stores it: a need that moves below the floor
    -- changes nothing.
    function frame:NeedChanged(child)
        if type(child) ~= "table" or child._stackOwner ~= self or not child._stackFit then
            return false
        end
        local need = ctl.stackNeed(child)
        if need ~= nil then
            for i = 1, #self._entries do
                local entry = self._entries[i]
                if entry.child == child then
                    local floor = tonumber(entry.spec.min) or 0
                    if need < floor then need = floor end
                    break
                end
            end
        end
        if need == child._stackNeed then return false end
        return self:ScheduleReflow()
    end

    local function setBand(self, band)
        if self._band == band then return false end
        self._band = band
        if self.scrollFrame then
            call(self.scrollFrame, "ClearAllPoints")
            call(self.scrollFrame, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            call(self.scrollFrame, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", -band, 0)
        end
        return true
    end

    function frame:ScrollBand() return self._band end

    function frame:GapsYielded() return self._tight == true end
    function frame:YieldDepth() return self._depth end

    function frame:ChildTop(child)
        if type(child) ~= "table" or child._stackOwner ~= self then return nil end
        return child._stackTop
    end

    -- The least scroll that shows the canvas from `top` to `bottom`, or from `top` where not all of
    -- it fits. Answers whether the page moved.
    function frame:Reveal(top, bottom)
        if not self._scroll or type(top) ~= "number" then return false end
        local offset = self._scrollOffset or 0
        local want = offset
        if type(bottom) == "number" and bottom > offset + self:Height() then
            want = bottom - self:Height()
        end
        if top < want then want = top end
        if math.abs(want - offset) < 0.01 then return false end
        return self:ScrollTo(want)
    end

    -- Both ends are rounded the same way, so that content that exactly fits a fractional frame gets
    -- no one-unit scrollbar.
    local function overrun(content, height)
        local past = math.floor(content + 0.5) - math.floor(height + 0.5)
        if past < 0 then return 0 end
        return past
    end

    -- `gapsYield`: where the content runs past the frame, the wider gaps shrink to `yieldGap`, then
    -- up to `yieldDeeper` further levels follow, which shrink the padding too. If the page scrolls
    -- all the same, the gaps go back, or stay at the tightest level with `gapsYield = "always"`.
    local function settle(self, height)
        self._tight, self._depth = false, 0
        local content = pass(self)
        if not self._gapsYield or overrun(content, height) <= 0 then return content end
        self._tight, self._depth = true, 1
        local tight = pass(self)
        for depth = 2, 1 + self._yieldDeeper do
            if overrun(tight, height) <= 0 then break end
            self._depth = depth
            tight = pass(self)
        end
        if overrun(tight, height) <= 0 or self._gapsYield == "always" then return tight end
        self._tight, self._depth = false, 0
        return pass(self)
    end

    function frame:Reflow()
        local bandBefore = self._band
        local height = self:Height()
        local content = settle(self, height)
        if self._autoBand then
            local over = overrun(content, height) > 0
            -- The band makes sentences fold sooner, so a page that fits without it gives it back.
            if over and self._band > 0 and self._gapsYield then
                setBand(self, 0)
                local bare = settle(self, height)
                if overrun(bare, height) <= 0 then
                    content, over = bare, false
                else
                    setBand(self, UI.SCROLLBAR_WIDTH)
                    content = settle(self, height)
                end
            end
            if over and self._band == 0 then
                setBand(self, UI.SCROLLBAR_WIDTH)
                content = settle(self, height)
            elseif not over and self._band > 0 then
                setBand(self, 0)
                content = settle(self, height)
                -- A child may size itself so that a wider page is taller. A page that fits only
                -- beside the band keeps it.
                if overrun(content, height) > 0 then
                    setBand(self, UI.SCROLLBAR_WIDTH)
                    content = settle(self, height)
                end
            end
        end
        if self._scroll then
            if self.canvas then call(self.canvas, "SetHeight", content) end
            if self.scrollBar then
                self.scrollBar:SetTrackHeight(height)
                local visible = math.floor(height + 0.5)
                self.scrollBar:SetRange(visible + overrun(content, height), visible)
            end
            self:ScrollTo(self._scrollOffset)
        end
        -- Once per reflow, and only for a net change of the band.
        if self._onBand ~= nil and self._band ~= bandBefore then
            pcall(self._onBand, self, self._band)
        end
        return content
    end

    function frame:ScrollTo(offset)
        if not self._scroll then return false end
        -- An overrun that rounds to nothing gives no scroll, as it gives no bar.
        local height = self:Height()
        local limit = 0
        if overrun(self._contentHeight, height) > 0 then
            limit = self._contentHeight - height
        end
        local value = tonumber(offset) or 0
        if value < 0 then value = 0 end
        if value > limit then value = limit end
        self._scrollOffset = value
        if self.scrollFrame then call(self.scrollFrame, "SetVerticalScroll", value) end
        if self.scrollBar then self.scrollBar:SetOffset(value) end
        ctl.fadeStackEdges(self, value, limit)
        return true
    end

    function frame:ScrollOffset() return self._scrollOffset end

    -- One reflow per frame, however many size events come. A Flush that ran it early leaves the
    -- timer already in flight nothing to do.
    frame._reflowSkips = 0
    frame._reflowFn = function()
        if frame._reflowSkips > 0 then
            frame._reflowSkips = frame._reflowSkips - 1
            return
        end
        frame._reflowArmed = false
        frame:Reflow()
    end

    -- Lays the stack out now, at the size its parent just gave it. The client's own size event
    -- reaches it only on the next layout pass.
    function frame:LayAt(width, height)
        local w, h = tonumber(width), tonumber(height)
        if w ~= nil then
            self._boxW = w
            self:SizeCanvas(w)
        end
        if h ~= nil then self._boxH = h end
        return self:Reflow()
    end

    -- Runs a reflow owed to the next frame now, so that a tab shows its page already laid out.
    -- Answers whether one was owed.
    function frame:Flush()
        if not self._reflowArmed then return false end
        self._reflowArmed = false
        self._reflowSkips = self._reflowSkips + 1
        self:Reflow()
        return true
    end
    function frame:ScheduleReflow()
        if self._reflowArmed then return true end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then
            self:Reflow()
            return true
        end
        if not pcall(timer.After, 0, self._reflowFn) then
            self:Reflow()
            return true
        end
        self._reflowArmed = true
        return true
    end

    function frame:SizeCanvas(width)
        local w = tonumber(width)
        if not self._scroll or self.canvas == nil or w == nil then return false end
        w = w - self._band
        if self._canvasWidth == w then return true end
        self._canvasWidth = w
        return (call(self.canvas, "SetWidth", w))
    end

    -- Set before the stack gets a size, so that the client's first layout reaches it. The canvas
    -- follows at once, because a section may measure its blocks before the debounced reflow.
    call(frame, "SetScript", "OnSizeChanged", function(self, w, h)
        self._boxW, self._boxH = tonumber(w), tonumber(h)
        self:SizeCanvas(self._boxW)
        self:ScheduleReflow()
    end)
    sizeFrame(frame, opts.width, opts.height)
    anchor(frame, opts.point)
    return frame
end

-- Fades the edge of a scrolled page that has more beyond it, as the client's ScrollBox does. A
-- client with no SetAlphaGradient or CreateVector2D keeps a hard edge.
UI.STACK_EDGE_FADE = 16

function ctl.fadeStackEdges(stack, offset, limit)
    local scroller = stack.scrollFrame
    if scroller == nil or stack._edgeFade == false then return end
    if stack._edgeFade == nil then
        local make = _G.CreateVector2D
        if type(scroller.SetAlphaGradient) ~= "function" or type(make) ~= "function" then
            stack._edgeFade = false
            return
        end
        local okTop, top = pcall(make, 0, 0)
        local okFoot, foot = pcall(make, 0, 0)
        if not okTop or not okFoot or type(top) ~= "table" or type(foot) ~= "table"
            or type(top.SetXY) ~= "function" then
            stack._edgeFade = false
            return
        end
        stack._edgeFade = { top, foot }
    end
    local length = UI.STACK_EDGE_FADE
    local above = math.min(1, math.max(0, offset / length))
    local below = math.min(1, math.max(0, (limit - offset) / length))
    if stack._fadeAbove == above and stack._fadeBelow == below then return end
    stack._fadeAbove, stack._fadeBelow = above, below
    local vectors = stack._edgeFade
    pcall(vectors[1].SetXY, vectors[1], 0, length * above)
    pcall(vectors[2].SetXY, vectors[2], 0, length * below)
    call(scroller, "SetAlphaGradient", 0, vectors[1])
    call(scroller, "SetAlphaGradient", 1, vectors[2])
end

-- A do-block, for Lua 5.1's limit of 200 locals in one chunk.
do
-- ── UI.TextBlock — a wrapping sentence ──────────────────────────────────────
--
-- Wraps to at most `maxLines` (1 truncates). While the client cuts it short, a hover shows the
-- whole text; it takes the pointer's motion only, so that a click still reaches what is beneath.
function UI.TextBlock(parent, opts)
    opts = options(opts) or {}
    local maxLines = math.floor(tonumber(opts.maxLines) or DEFAULT_WRAP_LINES)
    if maxLines < 1 then maxLines = 1 end
    local frame = createFrame("Frame", parent)
    if not frame then return nil end
    local token = opts.font or "body"
    frame._maxLines = maxLines
    frame.text = UI.Label(frame, {
        font = token, color = opts.color or "text.mid", justify = opts.justify,
        wrap = maxLines > 1, maxLines = maxLines, hideOnRefusal = opts.hideOnRefusal,
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
    })
    if not frame.text then return nil end
    -- Fit shows it once it has words.
    call(frame.text, "Hide")
    frame._lineSpacing = 0
    if maxLines > 1 then
        local spacing = tonumber(opts.spacing) or themeSpace("xs", 2)
        if spacing > 0 and call(frame.text, "SetSpacing", spacing) then
            frame._lineSpacing = spacing
        end
    end

    function frame:SetTextWidth(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w <= 0 then return false end
        if self._textWidth == w then return true end
        self._textWidth = w
        call(self.text, "SetWidth", w)
        self:Fit()
        return true
    end

    function frame:ContentHeight()
        local h = UI.TextHeight(self.text, 0)
        if h <= 0 then return 0 end
        local cap = self._maxLines * lineHeightOf(self.text, token)
            + (self._maxLines - 1) * self._lineSpacing
        if h > cap then return cap end
        return h
    end

    function frame:IsTruncated()
        local ok, truncated = call(self.text, "IsTruncated")
        return ok and truncated == true
    end

    -- Never above the cap the block was built with, which nil restores. Answers whether the cap
    -- moved.
    function frame:SetMaxLines(lines)
        local cap = math.floor(tonumber(lines) or maxLines)
        if cap < 1 then cap = 1 end
        if cap > maxLines then cap = maxLines end
        if self._maxLines == cap then return false end
        self._maxLines = cap
        capLines(self.text, cap, token)
        self:Fit()
        return true
    end

    -- Takes the pointer only while the text is cut, or the block would sit over its pane.
    function frame:Fit()
        local h = self:ContentHeight()
        if self._fitHeight ~= h then
            self._fitHeight = h
            call(self, "SetHeight", h)
            -- The game gives a frame of no height no rectangle, so the words of an empty block are
            -- hidden.
            call(self.text, h > 0 and "Show" or "Hide")
        end
        local wants = self:IsTruncated()
        if self._hover ~= wants then
            self._hover = wants
            if not call(self, "SetMouseMotionEnabled", wants) then
                call(self, "EnableMouse", wants)
            end
        end
        return h
    end

    function frame:SetKey(key, fallback)
        local ok = self.text:SetKey(key, fallback)
        self:Fit()
        return ok
    end

    function frame:SetResolver(fn)
        local ok = self.text:SetResolver(fn)
        self:Fit()
        return ok
    end

    function frame:SetUntrusted(value, maxBytes)
        local ok = self.text:SetUntrusted(value, maxBytes)
        self:Fit()
        return ok
    end

    -- Through the label's own Clear, or its latch would swallow the same sentence set again.
    function frame:Clear()
        if type(self.text.Clear) == "function" then
            self.text:Clear()
        else
            applyText(self.text, nil)
        end
        self:Fit()
        return true
    end

    function frame:Refresh()
        local ok = self.text:Refresh()
        self:Fit()
        return ok
    end

    function frame:GetText()
        local ok, text = call(self.text, "GetText")
        if not ok then return nil end
        return text
    end

    call(frame, "SetScript", "OnEnter", function(self)
        if not self:IsTruncated() then return end
        local tip = _G.GameTooltip
        if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
            or type(tip.AddLine) ~= "function" then
            return
        end
        local text = self:GetText()
        if type(text) ~= "string" or text == "" then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_TOP")
        UI.TooltipLine(tip, "title", text)
        if type(tip.Show) == "function" then pcall(tip.Show, tip) end
    end)
    call(frame, "SetScript", "OnLeave", hideOurTooltip)
    call(frame, "SetScript", "OnSizeChanged", function(self, w) self:SetTextWidth(w) end)
    if type(opts.width) == "number" then call(frame, "SetWidth", opts.width) end
    anchor(frame, opts.point)
    if type(opts.width) == "number" then frame:SetTextWidth(opts.width) end
    frame._hover = nil
    if type(opts.resolver) == "function" then
        frame:SetResolver(opts.resolver)
    elseif opts.key ~= nil then
        frame:SetKey(opts.key, opts.fallback)
    else
        frame:Fit()
    end
    return frame
end

-- ── UI.ArmPriceRetraction — repaints a surface when its prices expire ───────
--
-- The client sends no event when a price source's window ends, so one repaint per shown owner is
-- scheduled for BBB:PriceSurfaceExpiresAt(). Where that end is unknown or past, or ages keep
-- counting, it repaints every RETRACTION_TICK_SECONDS. `ownAges`: the surface moves its own ages.
-- Never repaints within the call, because the repaint calls it again.
UI.RETRACTION_TICK_SECONDS = 30

local retractions = setmetatable({}, { __mode = "k" })

local function ownerShown(owner)
    local ok, shown = call(owner, "IsShown")
    return ok and shown == true
end

local function tickClock()
    local getTime = rawget(_G, "GetTime")
    if type(getTime) ~= "function" then return nil end
    local ok, at = pcall(getTime)
    if ok and type(at) == "number" and at == at then return at end
    return nil
end

local function standDownTick(state)
    if state.ticking then state.ticking.live = false end
    state.ticking = nil
    if state.ticker then call(state.ticker, "SetScript", "OnUpdate", nil) end
end

local function standDownRetraction(state)
    if state.pending then state.pending.live = false end
    state.pending = nil
    standDownTick(state)
end

-- Leaves a pending tick for the next arm to move. A callback already due is kept: the realm's clock
-- counts whole seconds, so it comes within the second, long before a tick would.
local function standDownPending(state, now)
    local pending = state.pending
    if pending and pending.live and now ~= nil and now >= pending.deadline then return end
    if pending then pending.live = false end
    state.pending = nil
end

--- Hiding the owner does this on its own. A surface that stops drawing prices while shown has to
--- call it.
function UI.StandDownPriceRetraction(owner)
    local state = retractions[owner]
    if state then
        standDownRetraction(state)
        state.owed = nil
        state.awaitingSource = nil
    end
end

local function retractionNow()
    if type(BBB.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(BBB.ServerNow, BBB)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

-- What the next show owes the owner: the deadline that was pending, false for a repaint in any
-- case, or nil when nothing was armed.
local function owedAtHide(state)
    if state.counting and state.ticking then return false end
    if state.pending and state.pending.live then return state.pending.deadline end
    if state.ticking then return state.ticking.deadline or false end
    if state.awaitingSource then return false end
    return nil
end

local function retractionState(owner)
    local state = retractions[owner]
    if state then return state end
    state = {}
    retractions[owner] = state
    local wire = type(owner.HookScript) == "function" and "HookScript" or nil
    if wire then
        call(owner, wire, "OnHide", function()
            local owed = owedAtHide(state)
            if owed ~= nil then state.owed = { deadline = owed } end
            standDownRetraction(state)
        end)
        -- A surface that repaints on every show has already armed again and cleared `owed`, because
        -- its own OnShow hook runs first.
        call(owner, wire, "OnShow", function()
            local owed = state.owed
            state.owed = nil
            if not owed or type(state.repaint) ~= "function" then return end
            local now = retractionNow()
            if owed.deadline == false or now == nil or now >= owed.deadline then
                pcall(state.repaint)
            else
                UI.ArmPriceRetraction(owner, state.repaint)
            end
        end)
    end
    return state
end

-- A price source opened or moved: every owner that waited for one repaints, now or at its next
-- show. Gathered first, because a repaint can make an owner wait again.
local function wakeAwaitingSource()
    local waiting = {}
    for owner, state in pairs(retractions) do
        if state.awaitingSource then waiting[#waiting + 1] = owner end
    end
    for _, owner in ipairs(waiting) do
        local state = retractions[owner]
        if state and state.awaitingSource then
            state.awaitingSource = nil
            if not ownerShown(owner) then
                state.owed = { deadline = false }
            elseif type(state.repaint) == "function" then
                pcall(state.repaint)
            end
        end
    end
end

-- Whether a source that opens will wake a waiting owner. Where it will not, the owner keeps
-- polling.
local sourceWake = { wired = false }

local function wireSourceWake()
    if sourceWake.wired then return true end
    if type(BBB.RegisterPriceSourcesListener) ~= "function" then return false end
    local ok, registered = pcall(BBB.RegisterPriceSourcesListener, BBB, wakeAwaitingSource)
    if not ok or registered ~= true then return false end
    if type(BBB.RegisterScanSnapshotListener) == "function" then
        ok, registered = pcall(BBB.RegisterScanSnapshotListener, BBB, wakeAwaitingSource)
        if not ok or registered ~= true then return false end
    end
    sourceWake.wired = true
    return true
end

-- `deadline` is nil where none is known. Without one, or with no clock to compare it with, every
-- tick repaints.
local function fallbackTick(owner, state, deadline)
    local after = BBB.ClientAfter
    local at = tickClock()
    local live = state.ticking
    if live and live.wake and live.live then
        live.deadline = deadline
        live.due = at and at + UI.RETRACTION_TICK_SECONDS or live.due
        return true
    end
    if type(after) == "function" then
        local mine = { deadline = deadline, live = true,
            due = at and at + UI.RETRACTION_TICK_SECONDS or nil }
        mine.wake = function()
            if not mine.live then return end
            local now = tickClock()
            -- Woken before the due time that a later arm set.
            if mine.due and now and now < mine.due and after(mine.due - now, mine.wake) then
                return
            end
            if mine.deadline ~= nil then
                local server = retractionNow()
                if server ~= nil and server < mine.deadline then
                    mine.due = now and now + UI.RETRACTION_TICK_SECONDS or nil
                    if after(UI.RETRACTION_TICK_SECONDS, mine.wake) then return end
                end
            end
            mine.live = false
            if state.ticking == mine then state.ticking = nil end
            if ownerShown(owner) and type(state.repaint) == "function" then
                pcall(state.repaint)
            end
        end
        if after(UI.RETRACTION_TICK_SECONDS, mine.wake) then
            if state.ticker then call(state.ticker, "SetScript", "OnUpdate", nil) end
            state.ticking = mine
            return true
        end
    end
    if not state.ticker then
        state.ticker = createFrame("Frame", owner)
        if state.ticker then
            call(state.ticker, "SetPoint", "TOPLEFT", owner, "TOPLEFT", 0, 0)
            call(state.ticker, "SetSize", 1, 1)
        end
    end
    local ticker = state.ticker
    if not ticker then return false end
    local elapsed = 0
    state.ticking = { deadline = deadline }
    return (call(ticker, "SetScript", "OnUpdate", function(self, delta)
        elapsed = elapsed + (tonumber(delta) or 0)
        if elapsed < UI.RETRACTION_TICK_SECONDS then return end
        elapsed = 0
        if deadline ~= nil then
            local now = retractionNow()
            if now ~= nil and now < deadline then return end
        end
        call(self, "SetScript", "OnUpdate", nil)
        state.ticking = nil
        if ownerShown(owner) and type(state.repaint) == "function" then
            pcall(state.repaint)
        end
    end))
end

function UI.ArmPriceRetraction(owner, repaint, ownAges)
    if type(owner) ~= "table" or type(repaint) ~= "function" then return false end
    local state = retractionState(owner)
    state.repaint = repaint
    state.owed = nil
    state.awaitingSource = nil
    local deadline, openEnded, anyOpen, counting
    if type(BBB.PriceSurfaceExpiresAt) == "function" then
        local ok, d, o, a, c = pcall(BBB.PriceSurfaceExpiresAt, BBB)
        if ok then deadline, openEnded, anyOpen, counting = d, o, a, c end
    end
    local ages = counting == true and ownAges ~= true
    state.counting = ages or nil
    local now = retractionNow()
    if deadline == nil and not openEnded and anyOpen == false and wireSourceWake() then
        -- With no source open there is no figure to take down, so the owner waits for one to open
        -- and does not poll.
        standDownPending(state, now)
        standDownTick(state)
        state.awaitingSource = true
        return state.pending ~= nil
    end
    if openEnded then
        -- No deadline, but ages that keep counting: the tick repaints them, unless the surface
        -- does.
        if ownAges == true then
            standDownPending(state, now)
            standDownTick(state)
            return true
        end
        standDownPending(state, now)
        return fallbackTick(owner, state, nil)
    end
    if type(deadline) ~= "number" or deadline ~= deadline then
        -- The surface has drawn prices whose end is unknown, so it has to poll.
        standDownPending(state, now)
        return fallbackTick(owner, state, nil)
    end
    if now == nil then
        standDownPending(state, now)
        return fallbackTick(owner, state, deadline)
    end
    local delay = deadline - now
    if delay ~= delay or delay <= 0 then
        -- Already past. The tick repaints, not this call, whose caller is in the middle of
        -- painting.
        standDownPending(state, now)
        return fallbackTick(owner, state, deadline)
    end
    local pending = state.pending
    if pending and pending.live and pending.deadline <= deadline then
        if ages then fallbackTick(owner, state, nil) end
        return true
    end
    local mine = { deadline = deadline, live = true }
    local after = BBB.ClientAfter
    if type(after) == "function" and after(delay, function()
        if state.pending == mine then state.pending = nil end
        if not mine.live then return end
        mine.live = false
        if ownerShown(owner) and type(state.repaint) == "function" then
            pcall(state.repaint)
        end
    end) then
        standDownRetraction(state)
        state.pending = mine
        if ages then fallbackTick(owner, state, nil) end
        return true
    end
    standDownRetraction(state)
    if ages then return fallbackTick(owner, state, nil) end
    return fallbackTick(owner, state, deadline)
end

-- ── UI.MoneyInput — money the player types ──────────────────────────────────
--
-- An empty box is no amount (`GetCopper` answers nil) and an unreadable one is invalid, never zero.
-- opts: width, height, point, copper, onChange(copper, valid), onEnter(copper, valid), echoWidth,
-- inlineEcho (a short echo beside the field), goldDigits, and onMode(box, coins, late), run when
-- the field changes between one box and three (`late`: after the setting's own press).
local MONEY_EXAMPLE_COPPER = 124005

local function moneyExample()
    local ok, text = pcall(BBB.FormatMoney, BBB, MONEY_EXAMPLE_COPPER)
    if ok and type(text) == "string" then return text end
    return "12g 40s 5c"
end

function UI.MoneyInput(parent, opts)
    opts = options(opts) or {}
    local box = UI.EditBox(parent, {
        width = opts.width or 110, height = opts.height, point = opts.point,
        maxLetters = 40,
    })
    if not box then return nil end
    if box.placeholder then box.placeholder:SetResolver(moneyExample) end
    box.echo = UI.Label(opts.inlineEcho and parent or box, {
        font = "body", color = "text.mid", width = opts.echoWidth,
        point = { "LEFT", box, "RIGHT", themeSpace("sm", 4), 0 },
    })
    if opts.inlineEcho then
        ctl.hookScript(box, "OnHide", function() call(box.echo, "Hide") end)
        ctl.hookScript(box, "OnShow", function() call(box.echo, "Show") end)
    end

    function box:InvalidReason()
        return BBB.FormatLabel("UI_MONEY_INPUT_INVALID",
            "That is not an amount this box can read. Type it like %s.", moneyExample())
    end

    function box:Reparse()
        local text = self:GetContents()
        if self._parsedText == text then return self._copper, self._valid end
        self._parsedText = text
        local copper, valid = nil, true
        if text:match("%S") then
            local ok, parsed = pcall(BBB.ParseMoneyText, BBB, text)
            copper = ok and parsed or nil
            valid = copper ~= nil
        end
        self._copper, self._valid = copper, valid
        if self.echo then
            if ctl.coinsOn(self) then
                applyText(self.echo, nil)
            elseif copper ~= nil then
                local ok, icons = pcall(BBB.FormatMoneyIcons, BBB, copper)
                applyText(self.echo, ok and icons or nil)
            elseif not valid then
                applyText(self.echo, opts.inlineEcho and label("AUC_EDIT_PRICE_UNREADABLE", "Can't read this")
                    or self:InvalidReason())
            else
                applyText(self.echo, nil)
            end
        end
        return copper, valid
    end

    function box:GetCopper()
        local copper = self:Reparse()
        return copper
    end

    function box:IsValid()
        local _, valid = self:Reparse()
        return valid
    end

    function box:SetCopper(copper)
        local text = ""
        if copper ~= nil and copper ~= false then
            text = ctl.moneySpelling(copper)
            if text == nil then return false end
        end
        self:SetContents(text)
        self:Reparse()
        return true
    end

    call(box, "SetScript", "OnTextChanged", function(self)
        local c = self._coin
        if c ~= nil and c.quiet then return end
        -- Text set on the field itself, as the client's SetText does, goes into its coin boxes.
        if c ~= nil and c.on and not c.forwarding then ctl.coinAdopt(self) end
        self:UpdatePlaceholder()
        local copper, valid = self:Reparse()
        if type(opts.onChange) == "function" then pcall(opts.onChange, copper, valid) end
        if c ~= nil and c.owed and not c.on then ctl.coinRemode(self) end
    end)
    call(box, "SetScript", "OnEnterPressed", function(self)
        local copper, valid = self:Reparse()
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, copper, valid) end
        call(self, "ClearFocus")
    end)

    if opts.copper ~= nil then box:SetCopper(opts.copper) else box:Reparse() end
    if ctl.coinsOffered() then ctl.coinArm(box, opts) end
    return box
end

-- FormatMoney's form without leading zero coins ("12s 0c", never "0g 12s 0c"), which the parser
-- reads back to the same copper. nil for an amount FormatMoney refuses.
function ctl.moneySpelling(copper)
    local ok, plain, _, gold, silver = pcall(BBB.FormatMoney, BBB, copper)
    if not ok or type(plain) ~= "string" then return nil end
    -- A form this pattern cannot split is kept whole, and it still parses.
    local _, _, sd, su, cd, cu = plain:match("^(%d+)(%S*) (%d+)(%S*) (%d+)(%S*)$")
    if cd ~= nil and gold == 0 then
        return (silver ~= 0) and (sd .. su .. " " .. cd .. cu) or (cd .. cu)
    end
    return plain
end

-- ── Coin boxes: the money field typed as gold, silver and copper ────────────
--
-- On Retail and WoW Forever a money field is three boxes, unless the player chose one box in copper
-- (`money.copper`). The caller still holds one EditBox: the three are its children, and its text,
-- focus, lock and scripts answer for them (ctl.COIN_FACE). Its focus loss runs once, when the
-- keyboard leaves all three. Three empty boxes are no amount.
ctl.COIN_KEYS = { "gold", "silver", "copper" }
ctl.COIN_WHOLE = { "gold", "silver" }
ctl.COIN_UNIT = { gold = 10000, silver = 100, copper = 1 }
ctl.COIN_ART = {
    gold = "Interface\\MoneyFrame\\UI-GoldIcon",
    silver = "Interface\\MoneyFrame\\UI-SilverIcon",
    copper = "Interface\\MoneyFrame\\UI-CopperIcon",
}
-- The game's gold cap, 9,999,999g.
ctl.COIN_GOLD_DIGITS = 7
ctl.moneyFields = setmetatable({}, { __mode = "k" })

-- FirstOpen.lua loads on Retail and WoW Forever only.
function ctl.coinsOffered() return BBB.FIRST_OPEN == true end

function ctl.coinsOn(box)
    local c = type(box) == "table" and rawget(box, "_coin") or nil
    return c ~= nil and c.on == true
end

function UI.MoneyEntryCoins()
    if not ctl.coinsOffered() then return false end
    if type(BBB.Preference) ~= "function" then return true end
    local ok, single = pcall(BBB.Preference, BBB, "money.copper")
    return not (ok and single == true)
end

function UI.MoneyInCoins(box) return ctl.coinsOn(box) end

-- `single` is the width the caller gives the one box.
function UI.MoneyInputWidth(box, single)
    if not ctl.coinsOn(box) then return single end
    return box._coin.width or single
end

-- Over a `grain` of 1 the auction house takes whole silver only, so the field has no copper box.
-- Answers whether the field took it.
function UI.MoneyInputGrain(box, grain)
    local c = type(box) == "table" and rawget(box, "_coin") or nil
    if c == nil then return false end
    local whole = type(grain) == "number" and grain > 1
    if c.wholeSilver ~= whole then
        c.wholeSilver = whole
        if c.on then
            ctl.coinLayout(box)
            -- Filled again for the boxes that now show.
            local _, focused = call(box, "HasFocus")
            if focused ~= true then ctl.coinFill(box, box:GetCopper()) end
        end
    end
    return true
end

function UI.MoneyEntryChanged()
    for box in pairs(ctl.moneyFields) do ctl.coinRemode(box) end
end

-- A field the player is typing in, or whose one box holds unreadable text, changes later, when the
-- keyboard leaves it or its text reads again. So the setting commits nothing half typed and empties
-- no draft.
function ctl.coinRemode(box)
    local c = box._coin
    local coins = UI.MoneyEntryCoins()
    if c.on == coins then
        c.owed = nil
        return
    end
    -- Late: the surface has already laid itself out after the setting's press.
    local late = c.owed == true
    local _, focused = call(box, "HasFocus")
    local held = focused == true
    if not held and not c.on then
        local ok, _, valid = pcall(box.Reparse, box)
        held = not ok or valid == false
    end
    c.owed = held or nil
    if held then return end
    if coins then ctl.coinOn(box) else ctl.coinOff(box) end
    if type(c.onMode) == "function" then pcall(c.onMode, box, coins, late) end
end

function ctl.coinArm(box, opts)
    -- Armed again, coinKeep would wrap the field's own coinWire around itself.
    if rawget(box, "_coin") ~= nil then return end
    box._coin = { on = false, saved = {}, native = {},
        goldDigits = tonumber(opts.goldDigits) or ctl.COIN_GOLD_DIGITS, onMode = opts.onMode }
    ctl.coinKeep(box)
    ctl.moneyFields[box] = true
    ctl.coinListen()
    if UI.MoneyEntryCoins() then ctl.coinOn(box) end
end

-- The scripts that the three boxes run for the field, kept here in order. GetScript cannot give
-- them back: a client that keeps HookScript's hooks apart answers the handler alone, which would
-- drop a caller's hooked commit. SetScript drops the hooks, as the client's own does.
ctl.COIN_SCRIPTS = { "OnEditFocusLost", "OnTextChanged", "OnEnterPressed", "OnEscapePressed",
    "OnTabPressed", "OnEnter", "OnLeave" }
ctl.coinWire = {}

function ctl.coinKeep(box)
    local c = box._coin
    c.handlers, c.wire = {}, {}
    for _, script in ipairs(ctl.COIN_SCRIPTS) do
        c.handlers[script] = { ctl.scriptOf(box, script) }
    end
    for name, fn in pairs(ctl.coinWire) do
        if type(box[name]) == "function" then
            c.wire[name] = box[name]
            box[name] = fn
        end
    end
end

function ctl.coinWire.SetScript(self, script, fn, ...)
    local c = self._coin
    c.wire.SetScript(self, script, fn, ...)
    if c.handlers[script] ~= nil then
        c.handlers[script] = { type(fn) == "function" and fn or nil }
    end
end

function ctl.coinWire.HookScript(self, script, fn, ...)
    local c = self._coin
    c.wire.HookScript(self, script, fn, ...)
    local kept = c.handlers[script]
    if kept ~= nil and type(fn) == "function" then kept[#kept + 1] = fn end
end

function ctl.coinRun(box, script, ...)
    local kept = box._coin.handlers[script]
    for i = 1, #kept do kept[i](box, ...) end
end

-- A new scale changes the type the boxes are measured in.
function ctl.coinListen()
    if ctl.coinListener ~= nil or type(UI.OnThemeChange) ~= "function" then return end
    ctl.coinListener = {
        OnThemeChanged = function(_, kind)
            if kind ~= nil and kind ~= "scale" then return end
            for box in pairs(ctl.moneyFields) do
                if box._coin.on then ctl.coinLayout(box) end
            end
        end,
    }
    UI.OnThemeChange(ctl.coinListener)
end

function ctl.coinBuild(box)
    local c = box._coin
    local _, height = call(box, "GetHeight")
    local boxes, marks = {}, {}
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub = UI.EditBox(box, { width = 32, height = tonumber(height),
            numeric = true, maxLetters = key == "gold" and c.goldDigits or 2 })
        local mark = sub and createTexture(box, "ARTWORK")
        if not (sub and mark) then return false end
        sub._coinField, sub._coinKey = box, key
        call(sub, "SetJustifyH", "RIGHT")
        call(sub, "SetScript", "OnEnterPressed", ctl.coinEnter)
        call(sub, "SetScript", "OnEscapePressed", ctl.coinEscape)
        call(sub, "SetScript", "OnTabPressed", ctl.coinTab)
        ctl.hookScript(sub, "OnTextChanged", ctl.coinTyped)
        ctl.hookScript(sub, "OnEditFocusGained", ctl.coinGained)
        ctl.hookScript(sub, "OnEditFocusLost", ctl.coinLost)
        sub._lossHandler = ctl.scriptOf(sub, "OnEditFocusLost")
        -- A tooltip that a caller attached to the field shows over its three boxes too.
        ctl.hookScript(sub, "OnEnter", ctl.coinHover)
        ctl.hookScript(sub, "OnLeave", ctl.coinUnhover)
        call(mark, "SetTexture", ctl.COIN_ART[key])
        boxes[key], marks[key] = sub, mark
    end
    box.coins = {
        gold = boxes.gold, silver = boxes.silver, copper = boxes.copper,
        goldMark = marks.gold, silverMark = marks.silver, copperMark = marks.copper,
    }
    c.boxes, c.marks = boxes, marks
    c.probe = UI.Label(box, { font = "body", hideOnRefusal = false }) or false
    if c.probe then call(c.probe, "Hide") end
    return true
end

-- The widest run of digits in the box's own typeface, with its insets and the caret.
function ctl.coinBoxWidth(box, digits)
    local probe = box._coin.probe
    local widest = 7 * digits
    if probe then
        widest = 0
        for d = 0, 9 do
            applyText(probe, string.rep(tostring(d), digits))
            local w = UI.TextWidth(probe, 0)
            if w > widest then widest = w end
        end
        -- Emptied, because a hidden figure is still a figure to whatever walks the frames.
        applyText(probe, nil)
    end
    return math.ceil(widest) + 2 * ctl.fieldInset() + ctl.STEPPER_CARET
end

function ctl.coinLayout(box)
    local c = box._coin
    local coin = UI.CoinSize()
    local markGap, gap = themeSpace("xs", 2), themeSpace("md", 8)
    local x = 0
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub, mark = c.boxes[key], c.marks[key]
        if key == "copper" and c.wholeSilver then
            call(sub, "Hide")
            call(mark, "Hide")
        else
            if x > 0 then x = x + gap end
            local w = ctl.coinBoxWidth(box, key == "gold" and c.goldDigits or 2)
            call(sub, "ClearAllPoints")
            call(sub, "SetPoint", "TOPLEFT", box, "TOPLEFT", x, 0)
            call(sub, "SetPoint", "BOTTOMLEFT", box, "BOTTOMLEFT", x, 0)
            call(sub, "SetWidth", w)
            x = x + w + markGap
            call(mark, "SetSize", coin, coin)
            call(mark, "ClearAllPoints")
            call(mark, "SetPoint", "LEFT", box, "LEFT", x, 0)
            x = x + coin
            call(sub, "Show")
            call(mark, "Show")
        end
    end
    c.width = x
    call(box, "SetWidth", x)
    return x
end

function ctl.coinOn(box)
    local c = box._coin
    if c.on then return true end
    local _, focused = call(box, "HasFocus")
    if focused then call(box, "ClearFocus") end
    -- Read after the keyboard left, because the commit that runs then may change what the box
    -- holds.
    local ok, copper = pcall(box.Reparse, box)
    copper = ok and copper or nil
    if c.boxes == nil and not ctl.coinBuild(box) then return false end
    c.pending = nil
    local _, width = call(box, "GetWidth")
    c.single = tonumber(width)
    c.on = true
    for name, fn in pairs(ctl.COIN_FACE) do
        c.native[name] = c.native[name] or box[name]
        c.saved[name] = rawget(box, name)
        box[name] = fn
    end
    -- The field's own text, ground and mouse stand down under the boxes.
    ctl.coinFill(box, copper)
    ctl.coinClear(box)
    box._parsedText = nil
    box:Reparse()
    ctl.coinGround(box, false)
    call(box, "EnableMouse", false)
    call(box.placeholder, "Hide")
    local okColor, r, g, b, a = pcall(box.GetTextColor, box)
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub = c.boxes[key]
        if okColor and type(r) == "number" then call(sub, "SetTextColor", r, g, b, a) end
        if box._locked then sub:SetLocked(true) end
    end
    ctl.coinLayout(box)
    return true
end

function ctl.coinOff(box)
    local c = box._coin
    if not c.on then return true end
    if ctl.coinFocused(box) ~= nil then box:ClearFocus() end
    local copper = box:GetCopper()
    c.on, c.pending = false, nil
    for name in pairs(ctl.COIN_FACE) do box[name] = c.saved[name] end
    for _, key in ipairs(ctl.COIN_KEYS) do
        call(c.boxes[key], "Hide")
        call(c.marks[key], "Hide")
    end
    ctl.coinGround(box, true)
    call(box, "EnableMouse", not box._locked)
    if c.single ~= nil then call(box, "SetWidth", c.single) end
    c.quiet = true
    box._parsedText = nil
    box:SetCopper(copper)
    c.quiet = nil
    box:UpdatePlaceholder()
    return true
end

function ctl.coinGround(box, shown)
    if box.surface ~= nil then
        box.surface:SetShown(shown)
        return
    end
    call(box.bgTexture, shown and "Show" or "Hide")
    if shown then ctl.paintField(box) else ctl.paintBorder(box, "line.hard", 0) end
end

function ctl.coinClear(box)
    local c = box._coin
    c.quiet = true
    applyText(box, "")
    c.quiet = nil
end

-- The amount spelled as the one box would spell it; "" with all three empty.
function ctl.coinText(box)
    local c = box._coin
    local _, raw = call(box, "GetText")
    if type(raw) == "string" and raw ~= "" and not c.quiet then ctl.coinAdopt(box) end
    local any, total = false, 0
    for _, key in ipairs(ctl.COIN_KEYS) do
        local digits = c.boxes[key]:GetContents():gsub("%D", "")
        if digits ~= "" then
            any = true
            total = total + (tonumber(digits) or 0) * ctl.COIN_UNIT[key]
        end
    end
    if not any then return "" end
    -- Past what FormatMoney can spell, the bare copper. No money reading takes it, so the field
    -- reads as unreadable, not as empty, which a caller would take for no amount.
    return ctl.moneySpelling(total) or ("%.0f"):format(total)
end

-- Text the field itself was given: an amount fills the boxes, anything else empties them.
function ctl.coinAdopt(box)
    local _, raw = call(box, "GetText")
    ctl.coinFill(box, ctl.coinParse(raw))
    if raw ~= "" then ctl.coinClear(box) end
end

function ctl.coinParse(text)
    if type(text) == "number" then text = tostring(text) end
    if type(text) ~= "string" or not text:match("%S") then return nil end
    local ok, copper = pcall(BBB.ParseMoneyText, BBB, text)
    return ok and copper or nil
end

-- Leading zero coins stay empty and inner zeros are written. A field with no copper box still keeps
-- the copper in it, so that an amount set by code reads back whole until the player types.
function ctl.coinFill(box, copper)
    local c = box._coin
    local parts = { gold = "", silver = "", copper = "" }
    if copper ~= nil then
        local gold = math.floor(copper / 10000)
        local silver = math.floor((copper % 10000) / 100)
        parts.gold = gold > 0 and tostring(gold) or ""
        parts.silver = (gold > 0 or silver > 0 or c.wholeSilver) and tostring(silver) or ""
        parts.copper = tostring(copper % 100)
    end
    c.sync = true
    -- An amount longer than the gold box's digits is written whole, never cut.
    call(c.boxes.gold, "SetMaxLetters", math.max(c.goldDigits, #parts.gold))
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub = c.boxes[key]
        if sub:GetContents() ~= parts[key] then sub:SetContents(parts[key]) end
    end
    c.sync = nil
end

function ctl.coinTyped(sub, userInput)
    local box = sub._coinField
    local c = box._coin
    if not c.on or c.sync or userInput == false then return end
    if c.wholeSilver and sub._coinKey ~= "copper" and c.boxes.copper:GetContents() ~= "" then
        c.sync = true
        c.boxes.copper:SetContents("")
        c.sync = nil
    end
    ctl.coinWith(c, "forwarding", ctl.coinRun, box, "OnTextChanged", true)
end

function ctl.coinFocused(box)
    local c = box._coin
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub = c.boxes[key]
        local _, focused = call(sub, "HasFocus")
        if focused == true then return sub end
    end
    return nil
end

function ctl.coinOrder(box)
    return box._coin.wholeSilver and ctl.COIN_WHOLE or ctl.COIN_KEYS
end

function ctl.shiftDown()
    if type(_G.IsShiftKeyDown) ~= "function" then return false end
    local ok, down = pcall(_G.IsShiftKeyDown)
    return ok and down and true or false
end

-- Runs `fn` with a flag up, and puts the flag down even when `fn` raises.
function ctl.coinWith(c, flag, fn, ...)
    c[flag] = true
    local ok, err = pcall(fn, ...)
    c[flag] = nil
    if not ok then error(err, 0) end
end

function ctl.coinGained(sub)
    sub._coinField._coin.pending = nil
end

-- The field loses the keyboard only if none of its three boxes is getting it.
function ctl.coinLost(sub)
    local box = sub._coinField
    local c = box._coin
    if not c.on or c.moving then return end
    if not c.leaving then
        for _, key in ipairs(ctl.coinOrder(box)) do
            local other = c.boxes[key]
            local _, over = call(other, "IsMouseOver")
            local _, enabled = call(other, "IsEnabled")
            if other ~= sub and over == true and enabled ~= false then
                -- The client gives the pressed box the keyboard right after this.
                c.pending = true
                return ctl.coinSettle(box)
            end
        end
    end
    ctl.coinLeft(box)
end

function ctl.coinLeft(box)
    local c = box._coin
    c.pending = nil
    ctl.coinRun(box, "OnEditFocusLost")
    if c.owed then ctl.coinRemode(box) end
end

-- If the press took none of the three after all, the field's loss runs one frame late.
function ctl.coinSettle(box)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return ctl.coinLeft(box) end
    local ok = pcall(timer.After, 0, function()
        if box._coin.pending and ctl.coinFocused(box) == nil then ctl.coinLeft(box) end
    end)
    if not ok then ctl.coinLeft(box) end
end

function ctl.coinMove(box, target)
    ctl.coinWith(box._coin, "moving", target.SetFocus, target)
end

-- Tab walks the three boxes, Shift-Tab backwards, and then runs the field's own Tab. A field with
-- none keeps Tab among the three.
function ctl.coinTab(sub)
    local box = sub._coinField
    local c = box._coin
    local order = ctl.coinOrder(box)
    local at = 1
    for i = 1, #order do
        if order[i] == sub._coinKey then at = i end
    end
    local step = ctl.shiftDown() and -1 or 1
    local key = order[at + step]
    if key ~= nil then return ctl.coinMove(box, c.boxes[key]) end
    if #c.handlers.OnTabPressed == 0 then
        return ctl.coinMove(box, c.boxes[order[step > 0 and 1 or #order]])
    end
    ctl.coinWith(c, "leaving", ctl.coinRun, box, "OnTabPressed")
end

function ctl.coinEnter(sub)
    ctl.coinRun(sub._coinField, "OnEnterPressed")
end

function ctl.coinEscape(sub)
    ctl.coinRun(sub._coinField, "OnEscapePressed")
end

function ctl.coinHover(sub)
    local box = sub._coinField
    if box._coin.on then ctl.coinRun(box, "OnEnter") end
end

function ctl.coinUnhover(sub)
    local box = sub._coinField
    if box._coin.on then ctl.coinRun(box, "OnLeave") end
end

-- What the field answers with while it is three boxes; ctl.coinOff puts its own methods back.
ctl.COIN_FACE = {}

function ctl.COIN_FACE.GetContents(self) return ctl.coinText(self) end

function ctl.COIN_FACE.SetContents(self, value)
    ctl.coinFill(self, ctl.coinParse(value))
    if self._coin.owed then ctl.coinRemode(self) end
    return self:GetContents()
end

function ctl.COIN_FACE.UpdatePlaceholder(self) call(self.placeholder, "Hide") end

-- A press that moves the keyboard between the three has not let go of it.
function ctl.COIN_FACE.HasFocus(self)
    return ctl.coinFocused(self) ~= nil or self._coin.pending == true
end

-- The first box, or the last where Shift-Tab brought the keyboard here.
function ctl.COIN_FACE.SetFocus(self)
    if ctl.coinFocused(self) ~= nil then return end
    local order = ctl.coinOrder(self)
    local target = self._coin.boxes[order[ctl.shiftDown() and #order or 1]]
    target:SetFocus()
end

function ctl.COIN_FACE.ClearFocus(self)
    local sub = ctl.coinFocused(self)
    if sub ~= nil then return ctl.coinWith(self._coin, "leaving", sub.ClearFocus, sub) end
    -- The loss that a press left pending runs now, for the text the field holds now.
    if self._coin.pending then ctl.coinLeft(self) end
end

function ctl.COIN_FACE.SetTextColor(self, r, g, b, a)
    local c = self._coin
    if c.native.SetTextColor then pcall(c.native.SetTextColor, self, r, g, b, a) end
    for _, key in ipairs(ctl.COIN_KEYS) do call(c.boxes[key], "SetTextColor", r, g, b, a) end
end

function ctl.COIN_FACE.SetLocked(self, locked)
    local c = self._coin
    local moved = c.native.SetLocked(self, locked)
    call(self, "EnableMouse", false)
    for _, key in ipairs(ctl.COIN_KEYS) do c.boxes[key]:SetLocked(locked) end
    return moved
end

function ctl.COIN_FACE.IsFocusLit(self)
    for _, key in ipairs(ctl.COIN_KEYS) do
        if self._coin.boxes[key]._focusLit == true then return true end
    end
    return false
end

function ctl.COIN_FACE.IsMouseEnabled(self)
    for _, key in ipairs(ctl.coinOrder(self)) do
        local _, on = call(self._coin.boxes[key], "IsMouseEnabled")
        if on == true then return true end
    end
    return false
end

end
-- ── UI.Stepper — a whole number with a minus and a plus ─────────────────────
--
-- The committed value is always inside [min, max]. A held end repeats faster and faster. opts: min,
-- max, step, value, width, height, point, onChange(value), format(value) for the read-out,
-- editable, snap (steps land on multiples of `step`), fit (widens for the largest value, because an
-- edit box scrolls a longer text and shows only its end).
ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK = 8, 2
ctl.STEPPER_GLYPH = 12
ctl.STEPPER_HOLD = { delay = 0.5, floor = 0.075, ramp = 3 }
-- Room for the caret beside the last digit.
ctl.STEPPER_CARET = 4

-- Only on Retail and WoW Forever do Escape and a hidden box put the committed value back.
function ctl.stepperRestores()
    return BBB.FIRST_OPEN == true
end

function ctl.paintStepEnd(button)
    local shape = button._shape
    local off = button._uiEnabled == false
    if shape ~= nil then
        local token = nil
        if off then
            token = ctl.OFF_FILL
        elseif button._held then
            token = button._pressGround
        elseif button._hovered then
            token = button._hoverGround
        end
        if token ~= nil then
            if shape.token ~= token then shape:Paint(token) end
            shape:Show()
        else
            shape:Hide()
        end
    end
    if off then
        -- The greyed ground and mark already say it, so the end does not fade as well.
        call(button, "SetAlpha", 1)
        -- A greyed end gets no click, which would have cleared this.
        button._stepped = nil
    end
    ctl.inkPress(button)
end

function ctl.stepperRelease(button)
    if button._holdWait == nil then return end
    button._holdWait, button._holdFor = nil, nil
    call(button, "SetScript", "OnUpdate", nil)
end

function ctl.stepperHold(button, elapsed)
    elapsed = tonumber(elapsed) or 0
    local held = (button._holdFor or 0) + elapsed
    local wait = (button._holdWait or 0) - elapsed
    button._holdFor = held
    if wait <= 0 then
        local stepper = button._stepper
        if stepper == nil or not button:IsUIEnabled() then return ctl.stepperRelease(button) end
        stepper:Nudge(button._stepBy)
        if not button:IsUIEnabled() then return ctl.stepperRelease(button) end
        local hold = ctl.STEPPER_HOLD
        local along = math.min(1, held / hold.ramp)
        wait = wait + hold.delay + (hold.floor - hold.delay) * along
    end
    button._holdWait = wait
end

-- The number the box shows, which a step starts from; nil where it is unreadable or out of range.
function ctl.stepperShown(stepper)
    local box = stepper and stepper.box
    if box == nil then return nil end
    local _, text = call(box, "GetContents")
    local value = tonumber(text)
    if value == nil or value ~= value then return nil end
    value = math.floor(value)
    if type(stepper.Range) == "function" then
        local low, high = stepper:Range()
        if (low ~= nil and value < low) or (high ~= nil and value > high) then return nil end
    end
    return value
end

-- A press steps from the number typed in the box: the box lets go of the keyboard first, which
-- commits it. An unreadable box first shows the value again, so that letting go commits nothing.
function ctl.stepperTyped(stepper)
    local box = stepper and stepper.box
    if box ~= nil and ctl.stepperShown(stepper) == nil then
        stepper:SetValue(stepper:GetValue(), true)
    end
    local _, focused = call(box, "HasFocus")
    if focused then call(box, "ClearFocus") end
    local shown = ctl.stepperShown(stepper)
    if shown ~= nil and shown ~= stepper:GetValue() then stepper:SetValue(shown) end
end

function ctl.stepperPress(button, mouse)
    if mouse ~= nil and mouse ~= "LeftButton" then return end
    local stepper = button._stepper
    if stepper == nil or not button:IsUIEnabled() then return end
    ctl.stepperTyped(stepper)
    if not button:IsUIEnabled() then return end
    -- The click that follows this press must not step again.
    button._stepped = true
    ctl.sound("press")
    stepper:Nudge(button._stepBy)
    if button:IsUIEnabled() then
        button._holdFor, button._holdWait = 0, ctl.STEPPER_HOLD.delay
        call(button, "SetScript", "OnUpdate", ctl.stepperHold)
    end
end

function ctl.stepperEnd(stepper, side, size, by)
    local button = UI.Button(stepper, {
        kind = "flat", material = false, textColor = "text.hi",
        width = size, height = size,
        point = { side, stepper, side, 0, 0 },
        -- The sound plays on the mouse going down, so the click has none.
        sound = false,
        onClick = function(self)
            if self._stepped then
                self._stepped = nil
                return
            end
            ctl.stepperTyped(stepper)
            if not self:IsUIEnabled() then return end
            ctl.sound("press")
            stepper:Nudge(by)
        end,
    })
    if not button then return nil end
    button._stepper, button._stepBy = stepper, by
    local recipe = ctl.recipe(ctl.PLATE.secondary)
    if recipe ~= nil then
        local states = recipe.states or {}
        button._hoverGround = states.hover and states.hover.ground or recipe.ground
        button._pressGround = states.press and states.press.ground or recipe.ground
        button._shape = ctl.piece("fill", button, { token = button._hoverGround,
            radius = recipe.radius, corners = side == "LEFT" and "left" or "right",
            lit = recipe.lit })
        if button._shape ~= nil then button._shape:Hide() end
    end
    button._painter = ctl.paintStepEnd
    ctl.hookScript(button, "OnMouseDown", ctl.stepperPress)
    ctl.hookScript(button, "OnMouseUp", ctl.stepperRelease)
    ctl.hookScript(button, "OnHide", ctl.stepperRelease)
    return button
end

-- A bar may give the stepper another height: its ends stay square and the value stays between them.
function ctl.stepperFit(frame)
    local _, height = call(frame, "GetHeight")
    local h = tonumber(height)
    if h == nil or h <= 0 or h == frame._press then return end
    frame._press = h
    for _, button in ipairs({ frame.minus or false, frame.plus or false }) do
        if button then call(button, "SetSize", h, h) end
    end
    local xs, inset = themeSpace("xs", 2), themeSpace("sm", 4)
    local box, readout = frame.box, frame.readout
    if box then
        call(box, "ClearAllPoints")
        call(box, "SetPoint", "TOPLEFT", frame, "TOPLEFT", h, 0)
        call(box, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -h, 0)
        call(box, "SetHeight", h)
    end
    if readout then
        call(readout, "ClearAllPoints")
        call(readout, "SetPoint", "LEFT", frame, "LEFT", h + xs, 0)
        call(readout, "SetPoint", "RIGHT", frame, "RIGHT", -(h + xs), 0)
    end
    for side, rule in pairs({ LEFT = frame.ruleLeft or false, RIGHT = frame.ruleRight or false }) do
        if rule then
            local x = side == "LEFT" and h or -h
            call(rule, "ClearAllPoints")
            call(rule, "SetPoint", "TOP", frame, "TOP" .. side, x, -inset)
            call(rule, "SetPoint", "BOTTOM", frame, "BOTTOM" .. side, x, inset)
        end
    end
    if type(frame.Fit) == "function" then frame:Fit() end
end

function UI.Stepper(parent, opts)
    opts = options(opts) or {}
    local low = tonumber(opts.min) or 1
    local high = tonumber(opts.max)
    local step = tonumber(opts.step) or 1
    if step < 1 then step = 1 end
    local press = tonumber(opts.height) or ctl.control("md", 22)
    local frame = UI.Frame(parent, {
        width = (opts.width or 96), height = press, point = opts.point,
        material = ctl.PLATE.secondary,
    })
    if not frame then return nil end
    frame._press = press
    frame.minus = ctl.stepperEnd(frame, "LEFT", press, -step)
    frame.plus = ctl.stepperEnd(frame, "RIGHT", press, step)
    local function bar(button, width, height)
        if not button then return nil end
        local mark = ctl.pressMark(button, "ARTWORK")
        if not mark then return nil end
        call(mark, "SetWidth", width)
        call(mark, "SetHeight", height)
        call(mark, "SetPoint", "CENTER", button, "CENTER", 0, 0)
        return mark
    end
    local function glyph(button, name)
        local mark = button and ctl.glyphMark(button, name, ctl.STEPPER_GLYPH)
        if mark then call(mark, "SetPoint", "CENTER", button, "CENTER", 0, 0) end
        return mark
    end
    if frame.minus then
        frame.minus.markH = glyph(frame.minus, "minus")
            or bar(frame.minus, ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK)
    end
    if frame.plus then
        frame.plus.markH = glyph(frame.plus, "plus")
        if frame.plus.markH == nil then
            frame.plus.markH = bar(frame.plus, ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK)
            frame.plus.markV = bar(frame.plus, ctl.STEPPER_MARK_THICK, ctl.STEPPER_MARK_LONG)
        end
    end
    local xs = themeSpace("xs", 2)
    if opts.editable ~= false then
        frame.box = UI.EditBox(frame, {
            numeric = true, maxLetters = 7, height = press,
            point = { { "TOPLEFT", frame, "TOPLEFT", press, 0 },
                { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -press, 0 } },
        })
        if frame.box then call(frame.box, "SetJustifyH", "CENTER") end
    else
        frame.readout = UI.Label(frame, {
            font = "num", color = "text.hi", justify = "CENTER",
            point = { { "LEFT", frame, "LEFT", press + xs, 0 },
                { "RIGHT", frame, "RIGHT", -(press + xs), 0 } },
        })
        local inset = themeSpace("sm", 4)
        frame.ruleLeft = UI.Divider(frame, { orientation = "V", color = "shade",
            layer = "ARTWORK", point = { { "TOP", frame, "TOPLEFT", press, -inset },
                { "BOTTOM", frame, "BOTTOMLEFT", press, inset } } })
        frame.ruleRight = UI.Divider(frame, { orientation = "V", color = "shade",
            layer = "ARTWORK", point = { { "TOP", frame, "TOPRIGHT", -press, -inset },
                { "BOTTOM", frame, "BOTTOMRIGHT", -press, inset } } })
    end

    local function clamp(value)
        value = tonumber(value)
        if not value or value ~= value then return nil end
        value = math.floor(value)
        if value < low then value = low end
        if high and value > high then value = high end
        return value
    end

    local function words(value)
        if type(opts.format) == "function" then
            local ok, text = pcall(opts.format, value)
            if ok and type(text) == "string" then return text end
        end
        return tostring(value)
    end

    -- An end is offered while a step that way would move the number the box shows. A locked stepper
    -- keeps both greyed with the lock's reason.
    local function offerEnds(self)
        if self._locked then return end
        local value = ctl.stepperShown(self) or self._value or low
        local atLow = value <= low
        local atHigh = high ~= nil and value >= high
        if self.minus and self._atLow ~= atLow then
            self._atLow = atLow
            self.minus:SetReason(atLow and "STEPPER_AT_MIN" or nil)
        end
        if self.plus and self._atHigh ~= atHigh then
            self._atHigh = atHigh
            self.plus:SetReason(atHigh and "STEPPER_AT_MAX" or nil)
        end
    end

    function frame:GetValue() return self._value end

    function frame:Range() return low, high end

    function frame:SetValue(value, quiet)
        local clamped = clamp(value) or self._value or low
        local changed = clamped ~= self._value
        self._value = clamped
        -- `format` is for the read-out only. The box parses its text back on focus loss and would
        -- refuse "100%".
        if self.box then self.box:SetContents(tostring(clamped)) end
        if self.readout then applyText(self.readout, words(clamped)) end
        offerEnds(self)
        if changed and not quiet and type(opts.onChange) == "function" then
            pcall(opts.onChange, clamped)
        end
        return clamped
    end

    function frame:Nudge(delta)
        local value = self._value or low
        local size = delta < 0 and -delta or delta
        if opts.snap and size >= 1 then
            if delta > 0 then
                return self:SetValue(math.floor(value / size) * size + size)
            end
            return self:SetValue(math.ceil(value / size) * size - size)
        end
        return self:SetValue(value + delta)
    end

    function frame:SetRange(newLow, newHigh)
        low = tonumber(newLow) or low
        high = tonumber(newHigh)
        self:Fit()
        return self:SetValue(self._value, false)
    end

    -- Never narrower than it was built. Answers the stepper's width.
    function frame:Fit()
        local built = tonumber(opts.width) or 96
        if not (opts.fit and self.box and high) then return built end
        if self._fitProbe == nil then
            self._fitProbe = UI.Label(self, { font = "body", hideOnRefusal = false }) or false
            if self._fitProbe then call(self._fitProbe, "Hide") end
        end
        local probe = self._fitProbe
        if not probe then return built end
        applyText(probe, tostring(math.floor(high)))
        local need = math.ceil(UI.TextWidth(probe, 0)) + 2 * ctl.fieldInset() + ctl.STEPPER_CARET
        -- Emptied, because a hidden figure is still a figure to whatever walks the frames.
        applyText(probe, nil)
        local width = math.max(built, 2 * (self._press or press) + need)
        if width ~= self._fitWidth then
            self._fitWidth = width
            call(self, "SetWidth", width)
        end
        return width
    end

    function frame:Refresh()
        if self.readout and self._value ~= nil then
            applyText(self.readout, words(self._value))
        end
        self._atLow, self._atHigh = nil, nil
        offerEnds(self)
        if self.minus then self.minus:Refresh() end
        if self.plus then self.plus:Refresh() end
    end

    function frame:SetLocked(locked, reasonKey, reasonFallback)
        locked = locked == true
        self._locked = locked or nil
        if self.box then self.box:SetLocked(locked) end
        if locked then
            if self.minus then self.minus:SetReason(reasonKey, reasonFallback) end
            if self.plus then self.plus:SetReason(reasonKey, reasonFallback) end
            return true
        end
        self:Refresh()
        return true
    end

    function frame:IsLocked() return self._locked == true end

    if frame.box then
        -- A box hidden while it has the keyboard lets go of it too, and a half-typed number is not
        -- kept.
        local function restore()
            frame:SetValue(frame._value, true)
        end
        local function commit(self)
            local _, visible = call(self, "IsVisible")
            if visible == false and ctl.stepperRestores() then return restore() end
            frame:SetValue(self:GetContents())
        end
        call(frame.box, "SetScript", "OnEnterPressed", function(self)
            commit(self)
            call(self, "ClearFocus")
        end)
        -- Elsewhere the box's own Escape lets go of the keyboard, which commits.
        if ctl.stepperRestores() then
            call(frame.box, "SetScript", "OnEscapePressed", function(self)
                restore()
                call(self, "ClearFocus")
            end)
        end
        -- Hooked, so that the box's own focus edge still goes out.
        ctl.hookScript(frame.box, "OnEditFocusLost", commit)
        ctl.hookScript(frame.box, "OnTextChanged", function() offerEnds(frame) end)
    end

    ctl.hookScript(frame, "OnSizeChanged", ctl.stepperFit)
    frame:Fit()
    frame:SetValue(opts.value or low, true)
    return frame
end

-- ── UI.ItemDropTarget — an item handed to a menu ────────────────────────────
--
-- Takes an item dragged onto it (`ClearCursor()` puts that back in its slot), a shift-clicked link
-- while it has the keyboard, or a pasted link. A surface whose list takes drops too calls
-- `TakeCursorItem()` from its own OnReceiveDrag. opts: width, height, point, placeholderKey,
-- placeholderFallback, onEnter, onItem(itemId, link).
local dropTargetFocus = nil
local linkHooked = {}

local function linkItemId(text)
    if type(text) ~= "string" then return nil end
    local ok, id = pcall(function() return tonumber(text:match("|Hitem:(%d+)")) end)
    if ok and id and id > 0 then return id end
    return nil
end

-- ClearCursor puts the item back in its slot. nil where the cursor holds no item.
function ctl.takeCursorItem()
    local info = _G.GetCursorInfo
    if type(info) ~= "function" then return nil end
    local ok, kind, itemId, link = pcall(info)
    if not ok or kind ~= "item" then return nil end
    local id = tonumber(itemId) or linkItemId(link)
    if not id or id <= 0 then return nil end
    if type(_G.ClearCursor) == "function" then pcall(_G.ClearCursor) end
    return id, link
end

local function deliverItem(target, itemId, link)
    if type(itemId) ~= "number" or itemId <= 0 then return false end
    target._itemId, target._link = itemId, link
    if type(target._onItem) == "function" then pcall(target._onItem, itemId, link) end
    return true
end

-- With a chat line open the client inserts the link there, so the link belongs to the player's
-- message.
function ctl.chatLineOpen()
    local util = _G.ChatFrameUtil
    local read = type(util) == "table" and util.GetActiveWindow or nil
    if type(read) ~= "function" then read = _G.ChatEdit_GetActiveWindow end
    if type(read) ~= "function" then return false end
    local ok, line = pcall(read)
    if not ok then return true end
    -- A line the client keeps secret is still an open one.
    if BBB.PlainValue(line) == nil then return type(line) ~= "nil" end
    return true
end

function ctl.searchLink(link)
    local box = ctl.linkSearch
    if box == nil then return false end
    local ok, focused = call(box, "HasFocus")
    if not (ok and focused == true) or ctl.chatLineOpen() then return false end
    return ctl.handLink(box, link)
end

-- Answers whether the link's item was handed to the box.
function ctl.handLink(box, link)
    local id, name = linkItemId(link), ctl.linkName(link)
    if id == nil or name == nil then return false end
    -- Marked before the set too: the client's SetText fires OnTextChanged, which delivers at once
    -- where there is no timer.
    box._delivered = name
    name = box:SetContents(name)
    box._delivered = box:Query()
    pcall(box._onLink, id, link, name)
    return true
end

-- Search boxes that take a shift-clicked link without the keyboard, in the order they registered.
ctl.linkSinks = {}

-- The edit box that has the keyboard: nil for none, false where the client will not say.
function ctl.keyboardHolder()
    local current = rawget(_G, "GetCurrentKeyBoardFocus")
    if type(current) ~= "function" then return nil end
    local ok, holder = pcall(current)
    if not ok then return false end
    if type(holder) == "nil" then return nil end
    return BBB.PlainValue(holder) or false
end

-- On its Buy pages the game's own auction house puts the link into its own search box. A page that
-- cannot be read counts as one, so that no link is taken twice.
function ctl.houseTakesLinks()
    local frame = rawget(_G, "AuctionHouseFrame")
    local modes = rawget(_G, "AuctionHouseFrameDisplayMode")
    if type(frame) ~= "table" or type(modes) ~= "table" then return false end
    local okShown, visible = call(frame, "IsVisible")
    if not okShown or BBB.PlainValue(visible) ~= true then return false end
    local ok, mode = pcall(function()
        if type(frame.GetDisplayMode) == "function" then return frame:GetDisplayMode() end
        return frame.displayMode
    end)
    if not ok then return true end
    if type(mode) == "nil" then return false end
    mode = BBB.PlainValue(mode)
    if mode == nil then return true end
    local okModes, buy = pcall(function()
        return mode == modes.Buy or mode == modes.ItemBuy or mode == modes.WoWTokenBuy
            or mode == modes.CommoditiesBuy
    end)
    return not okModes or buy == true
end

-- At a merchant a shift-click buys or splits a stack, and that stays the game's. A window that
-- cannot be read counts as open.
function ctl.merchantOpen()
    local frame = rawget(_G, "MerchantFrame")
    if type(frame) ~= "table" then return false end
    local ok, visible = call(frame, "IsVisible")
    if not ok then return true end
    visible = BBB.PlainValue(visible)
    return visible == nil or visible == true
end

function ctl.sinkOwns(sink, holder)
    if holder == sink.box then return true end
    if type(sink.owns) ~= "function" then return false end
    local ok, mine = pcall(sink.owns, holder)
    return ok and mine == true
end

-- A window that cannot be read counts as closed.
function ctl.splitShown()
    local frame = rawget(_G, "StackSplitFrame")
    if type(frame) ~= "table" then return false end
    local ok, shown = call(frame, "IsShown")
    return ok and BBB.PlainValue(shown) == true
end

-- For a link while none of our boxes has the keyboard. Its taker is the box whose surface holds the
-- keyboard or, if no edit box does, the first in view. A shift-click on a stack in the bags opens
-- the game's split window only after the inserter returns, so the link waits a frame and is dropped
-- if that window has opened. A split window that was already open does not count.
function ctl.sinkLink(link)
    link = BBB.PlainValue(link)
    if type(link) ~= "string" or ctl.chatLineOpen() or ctl.houseTakesLinks()
        or ctl.merchantOpen() then
        return false
    end
    local holder = ctl.keyboardHolder()
    if holder == false then return false end
    for _, sink in ipairs(ctl.linkSinks) do
        local okShown, visible = call(sink.box, "IsVisible")
        local okView, wanted = pcall(sink.inView)
        if okShown and BBB.PlainValue(visible) == true and okView and wanted == true
            and (holder == nil or ctl.sinkOwns(sink, holder)) then
            local box, before = sink.box, ctl.splitShown()
            local deferred = type(BBB.ClientAfter) == "function" and BBB.ClientAfter(0, function()
                if not before and ctl.splitShown() then return end
                local okNow, still = call(box, "IsVisible")
                if okNow and BBB.PlainValue(still) == true then ctl.handLink(box, link) end
            end)
            if deferred then return true end
            return ctl.handLink(box, link)
        end
    end
    return false
end

--- Lets a search box with `onLink` take shift-clicked links without the keyboard while it is on
--- screen and `inView()` is true. If an edit box has the keyboard, `owns(box)` has to be true for
--- it.
function UI.TakeLinksInView(box, inView, owns)
    if type(box) ~= "table" or type(box._onLink) ~= "function" or type(inView) ~= "function" then
        return false
    end
    local entry = { box = box, inView = inView, owns = type(owns) == "function" and owns or nil }
    local slot = #ctl.linkSinks + 1
    for index, sink in ipairs(ctl.linkSinks) do
        if sink.box == box then slot = index end
    end
    ctl.linkSinks[slot] = entry
    ctl.hookLinkInsert()
    return true
end

local function onInsertedLink(link)
    local target = dropTargetFocus
    if target then
        local ok, focused = call(target, "HasFocus")
        if not (ok and focused == false) then
            local id = linkItemId(link)
            if id then
                deliverItem(target, id, link)
                target:SetContents("")
            end
            return
        end
    end
    if not ctl.searchLink(link) then ctl.sinkLink(link) end
end

-- Each click must run one hook. Where the deprecated global is a plain copy of
-- ChatFrameUtil.InsertLink it needs a hook of its own. Where it wraps that function it reaches the
-- function's hook already. The Classic clients have the global alone.
function ctl.hookLinkInsert()
    local hook = _G.hooksecurefunc
    if type(hook) ~= "function" then return false end
    local util = _G.ChatFrameUtil
    if type(util) == "table" and type(util.InsertLink) == "function" then
        if not linkHooked.util then
            local original = util.InsertLink
            linkHooked.util = pcall(hook, util, "InsertLink", onInsertedLink)
            if linkHooked.util and rawequal(rawget(_G, "ChatEdit_InsertLink"), original) then
                linkHooked.chatEdit = pcall(hook, "ChatEdit_InsertLink", onInsertedLink)
            end
        end
        return linkHooked.util == true
    end
    if type(_G.ChatEdit_InsertLink) == "function" then
        if not linkHooked.chatEdit then
            linkHooked.chatEdit = pcall(hook, "ChatEdit_InsertLink", onInsertedLink)
        end
        return linkHooked.chatEdit == true
    end
    return false
end

-- A function, because the locale scanner reads a literal key beside its literal fallback.
function UI.ItemDropPlaceholder()
    return label("UI_ITEM_DROP_PLACEHOLDER", "Shift-click or drag an item here")
end

function UI.ItemDropTarget(parent, opts)
    opts = options(opts) or {}
    local box = UI.EditBox(parent, {
        width = opts.width or 180, height = opts.height, point = opts.point,
        maxLetters = 255,
        placeholderKey = opts.placeholderKey, placeholderFallback = opts.placeholderFallback,
    })
    if not box then return nil end
    if box.placeholder and opts.placeholderKey == nil then
        box.placeholder:SetResolver(UI.ItemDropPlaceholder)
    end
    box._onItem = opts.onItem

    --- Answers the item id, or nil where the cursor held no item.
    function box:TakeCursorItem()
        local id, link = ctl.takeCursorItem()
        if id == nil then return nil end
        deliverItem(self, id, link)
        return id
    end

    function box:ItemId() return self._itemId end
    function box:ItemLink() return self._link end

    function box:Clear()
        self._itemId, self._link = nil, nil
        self:SetContents("")
    end

    call(box, "SetScript", "OnReceiveDrag", function(self) self:TakeCursorItem() end)
    call(box, "SetScript", "OnMouseUp", function(self) self:TakeCursorItem() end)
    -- The box takes items, not typing, so Enter gives the keyboard back.
    call(box, "SetScript", "OnEnterPressed", function(self)
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, self:GetContents()) end
        call(self, "ClearFocus")
    end)
    ctl.hookScript(box, "OnEditFocusGained", function(self)
        ctl.hookLinkInsert()
        dropTargetFocus = self
    end)
    ctl.hookScript(box, "OnEditFocusLost", function(self)
        if dropTargetFocus == self then dropTargetFocus = nil end
    end)
    call(box, "SetScript", "OnTextChanged", function(self)
        self:UpdatePlaceholder()
        local id = linkItemId(self:GetContents())
        if id then
            deliverItem(self, id, self:GetContents())
            self:SetContents("")
        end
    end)
    ctl.hookScript(box, "OnHide", function(self)
        if dropTargetFocus == self then dropTargetFocus = nil end
    end)
    return box
end

-- ── UI.SourceAgeChip — where a figure came from, and how old it is ──────────
--
-- Reads no price: `SetQuote` takes a quote the surface has read, `SetLegend(name, asOf)` a task
-- list's own. opts: point, width, font, color, figure ("market" for the market value's age), still
-- (the age does not count on by itself), bare (without the verb: "2 m ago"), lead (a resolver for
-- whose figure it is, said first).
UI.SOURCE_AGE_COARSE_SECONDS = 60

function UI.SourceAgeChip(parent, opts)
    opts = options(opts) or {}
    local chip = UI.Label(parent, {
        font = opts.font or "small", color = opts.color or "text.low",
        width = opts.width, point = opts.point,
    })
    if not chip then return nil end
    chip._figure = opts.figure
    chip._still, chip._bare = opts.still == true, opts.bare == true
    chip._lead = type(opts.lead) == "function" and opts.lead or nil

    local function render(self)
        local text, ticking, trusted = nil, false, true
        if self._quote ~= nil then
            local ok, t, tick = pcall(BBB.PriceAgeText, BBB, self._quote, self._figure,
                self._still, self._bare)
            if ok then text, ticking = t, tick == true end
        elseif self._legendName ~= nil and type(BBB.SourceAttributionText) == "function" then
            local ok, t, builtIn = pcall(BBB.SourceAttributionText, BBB, self._legendName,
                self._legendAsOf)
            if ok and type(t) == "string" then text, trusted = t, builtIn == true end
        end
        if text ~= nil and self._lead ~= nil then
            local ok, lead = pcall(self._lead)
            if ok and type(lead) == "string" and lead ~= "" then
                text = BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", lead, text)
            end
        end
        -- Not `_shown`: the test client keeps a frame's visibility in that field.
        if text ~= self._sourceText then
            self._sourceText = text
            if trusted or text == nil then
                applyText(self, text)
            else
                applyUntrusted(self, text, nil, false)
            end
        end
        return text, ticking
    end

    -- IsVisible, because a chip in a closed window still answers IsShown.
    local function visible(self)
        local ok, shown = call(self, "IsVisible")
        if not ok then ok, shown = call(self, "IsShown") end
        return ok and shown == true
    end

    -- One chain per chip: a new quote or a show starts another, and the old one ends when it next
    -- wakes.
    local armTick
    armTick = function(self, generation, ticking)
        local after = BBB.ClientAfter
        if type(after) ~= "function" then return end
        after(ticking and 1 or UI.SOURCE_AGE_COARSE_SECONDS, function()
            if self._generation ~= generation then return end
            if not visible(self) then return end
            local text, again = render(self)
            if text ~= nil then armTick(self, generation, again) end
        end)
    end

    local function reread(self)
        self._generation = (self._generation or 0) + 1
        local text, ticking = render(self)
        if text ~= nil and not self._still then armTick(self, self._generation, ticking) end
        return text
    end

    -- Hooked on the parent, because a font string runs no scripts of its own.
    if type(parent) == "table" and type(parent.HookScript) == "function" then
        call(parent, "HookScript", "OnShow", function()
            if chip._quote ~= nil or chip._legendName ~= nil then reread(chip) end
        end)
    end

    --- `quote` is an ItemPriceQuote answer; nil clears the chip. Answers the text shown.
    function chip:SetQuote(quote, figure)
        if figure ~= nil then self._figure = figure end
        self._quote = quote
        self._legendName, self._legendAsOf = nil, nil
        return reread(self)
    end

    --- `asOf` is in epoch seconds; a nil `name` clears the chip. Answers the text shown.
    function chip:SetLegend(name, asOf)
        self._quote = nil
        if type(name) ~= "string" then
            self._legendName, self._legendAsOf = nil, nil
        else
            self._legendName, self._legendAsOf = name, asOf
        end
        return reread(self)
    end

    function chip:Text() return self._sourceText end

    return chip
end

-- ── UI.SectionHeader — one header band for every section ────────────────────
--
-- Row 1 has the title, a status, the meta line and the search box; row 2 the tabs and the section's
-- own presses; the hint comes under them. An empty row takes no room, unless `keepRow` holds row 1
-- so that the list below does not jump. It stands outside the scroll frame, so that it stays put.
-- `compact`: no title, because the dock's tab names the surface.
UI.SECTION_TITLE_ROW = 24
UI.SECTION_SUB_ROW = 22
UI.SECTION_SEARCH_WIDTH = 220
-- What the title keeps of row 1, or its own width if that is less. A long meta line is cut first.
UI.SECTION_TITLE_MIN = 120

-- How far text of this measured width may draw past its measure.
function UI.SectionTextSlack(width)
    local w = tonumber(width) or 0
    if w ~= w or w < 0 then w = 0 end
    return math.ceil(w / 20) + 2
end

function UI.SectionHeader(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, { point = opts.point, width = opts.width,
        height = UI.SECTION_TITLE_ROW })
    if not frame then return nil end
    local md = themeSpace("md", 8)
    local sm = themeSpace("sm", 4)
    frame._compact = opts.compact == true
    frame._keepRow = opts.keepRow == true
    -- A nested band (`titleFont`) has a group heading, not the page's title.
    local nested = type(opts.titleFont) == "string" and opts.titleFont ~= "title"
    frame.title = UI.Label(frame, {
        font = nested and opts.titleFont or "title",
        color = nested and "text.head" or "text.hi" })
    if frame.title then call(frame.title, "SetWordWrap", false) end
    frame.meta = UI.Label(frame, { font = "small", color = "text.mid", justify = "RIGHT" })
    if frame.meta then call(frame.meta, "SetWordWrap", false) end
    frame.hint = UI.Label(frame, { font = "body", color = "text.mid", wrap = true,
        maxLines = 2 })
    frame.slots = {
        tabs = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
        actions = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
        search = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
        status = UI.Frame(frame, { height = UI.SECTION_TITLE_ROW, width = 1 }),
    }
    frame._mounted = {}
    if opts.rule then
        frame.rule = UI.Divider(frame, { layer = "BORDER", point = {
            { "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0 },
            { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0 } } })
    end

    local function hasText(region)
        if region == nil then return false end
        local ok, text = call(region, "GetText")
        return ok and type(text) == "string" and text ~= ""
    end

    local function slotShown(self, name)
        return self._mounted[name] ~= nil
    end

    -- nil while no width is known.
    local function bandWidth(self)
        local ok, w = call(self, "GetWidth")
        if ok and type(w) == "number" and w == w and w > 0 then return w end
        if type(self._textWidth) == "number" then return self._textWidth end
        if type(opts.width) == "number" and opts.width > 0 then return opts.width end
        return nil
    end

    -- The meta's own width, cut to what the search and the title's reserve leave of row 1.
    local function boundMeta(self, titled, search)
        local natural = math.ceil(UI.TextWidth(self.meta, 0))
        local width = natural
        local band = bandWidth(self)
        if band then
            local room = band
            if search then
                local okSlot, slotW = call(self.slots.search, "GetWidth")
                slotW = okSlot and tonumber(slotW) or UI.SECTION_SEARCH_WIDTH
                room = room - slotW - md
            end
            if titled then
                local own = math.ceil(UI.TextWidth(self.title, 0))
                local reserve = math.min(own, UI.SECTION_TITLE_MIN)
                -- A typeface can draw a few units wider than it measures, so the meta takes some of
                -- the row's spare room.
                local spare = room - own - md - natural
                local titleSlack = UI.SectionTextSlack(own)
                if spare > titleSlack then
                    width = natural + math.min(UI.SectionTextSlack(natural), spare - titleSlack)
                end
                room = room - reserve - md
            elseif room > natural then
                width = natural + math.min(UI.SectionTextSlack(natural), room - natural)
            end
            if width > room then width = room end
        end
        if width < 1 then width = 1 end
        call(self.meta, "SetWidth", width)
        self._metaWidth = width
        return width
    end

    -- Answers the band's height. The stack the band sits in reflows when that moved.
    function frame:Layout()
        local titled = not self._compact and hasText(self.title)
        local meta = hasText(self.meta)
        local search = slotShown(self, "search")
        local tabs = slotShown(self, "tabs")
        local actions = slotShown(self, "actions")
        local status = slotShown(self, "status")
        local slots = self.slots
        local y = 0
        if self.title then call(self.title, self._compact and "Hide" or "Show") end
        if meta then boundMeta(self, titled, search) end
        local row1 = titled or meta or search or status or self._keepRow
        -- At a large text scale the title's line is taller than the row and would hang over the
        -- next one.
        local rowH = UI.SECTION_TITLE_ROW
        if titled then
            local line = math.ceil(UI.TextHeight(self.title, 0))
            if line > rowH then rowH = line end
        end
        if row1 then
            local half = rowH / 2
            local rightEdge, rightPoint = self, "TOPRIGHT"
            local rightY = -(y + half)
            if search then
                call(slots.search, "ClearAllPoints")
                call(slots.search, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, -(y + half))
                call(slots.search, "Show")
                rightEdge, rightPoint, rightY = slots.search, "LEFT", 0
            end
            if self.meta then
                call(self.meta, "ClearAllPoints")
                call(self.meta, "SetPoint", "RIGHT", rightEdge, rightPoint,
                    rightEdge == self and 0 or -md, rightY)
                if meta then rightEdge, rightPoint, rightY = self.meta, "LEFT", 0 end
            end
            if status then
                local band = bandWidth(self) or 0
                local own = titled and math.ceil(UI.TextWidth(self.title, 0)) or 0
                local from = titled and (own + UI.SectionTextSlack(own) + md) or 0
                local edge = band
                if rightEdge ~= self then
                    local okRight, ownRight = call(rightEdge, "GetWidth")
                    ownRight = okRight and BBB.PlainValue(ownRight) or nil
                    edge = band - (type(ownRight) == "number" and ownRight or 0) - md
                    if search and rightEdge == self.meta then edge = edge - UI.SECTION_SEARCH_WIDTH - md end
                end
                local width = math.max(1, edge - from)
                call(slots.status, "ClearAllPoints")
                call(slots.status, "SetPoint", "RIGHT", rightEdge, rightPoint,
                    rightEdge == self and 0 or -md, rightY)
                call(slots.status, "SetSize", width, rowH)
                call(slots.status, "Show")
                local widget = self._mounted.status
                if widget ~= nil then
                    call(widget, "SetWidth", width)
                    if type(widget.SetTextWidth) == "function" then pcall(widget.SetTextWidth, widget, width) end
                end
                rightEdge, rightPoint, rightY = slots.status, "LEFT", 0
            end
            if self.title then
                call(self.title, "ClearAllPoints")
                call(self.title, "SetPoint", "LEFT", self, "TOPLEFT", 0, -(y + half))
                call(self.title, "SetPoint", "RIGHT", rightEdge, rightPoint,
                    rightEdge == self and 0 or -md, rightY)
            end
            y = y + rowH
        else
            -- With nothing on row 1 every part still keeps an anchor.
            if self.title then
                call(self.title, "ClearAllPoints")
                call(self.title, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            end
            if self.meta then
                call(self.meta, "ClearAllPoints")
                call(self.meta, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, 0)
            end
        end
        if not search then
            call(slots.search, "ClearAllPoints")
            call(slots.search, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, 0)
            call(slots.search, "Hide")
        end
        if not (status and row1) then
            call(slots.status, "ClearAllPoints")
            call(slots.status, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, 0)
            call(slots.status, "Hide")
        end
        if tabs or actions then
            if y > 0 then y = y + sm end
            call(slots.tabs, "ClearAllPoints")
            call(slots.tabs, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -y)
            call(slots.actions, "ClearAllPoints")
            call(slots.actions, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -y)
            call(slots.tabs, tabs and "Show" or "Hide")
            call(slots.actions, actions and "Show" or "Hide")
            y = y + UI.SECTION_SUB_ROW
        else
            call(slots.tabs, "ClearAllPoints")
            call(slots.tabs, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            call(slots.actions, "ClearAllPoints")
            call(slots.actions, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, 0)
            call(slots.tabs, "Hide")
            call(slots.actions, "Hide")
        end
        if self.hint then
            local hinted = hasText(self.hint)
            if hinted and y > 0 then y = y + sm end
            call(self.hint, "ClearAllPoints")
            call(self.hint, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -y)
            call(self.hint, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -y)
            if hinted then y = y + UI.TextHeight(self.hint, 0) end
        end
        if self.rule and y > 0 then y = y + sm end
        local height = math.max(y, 1)
        local moved = self._height ~= height
        self._height = height
        if moved then
            call(self, "SetHeight", height)
            local stack = self._stackOwner
            if type(stack) == "table" and type(stack.Reflow) == "function"
                and not self._inStackPass then
                pcall(stack.Reflow, stack)
            end
        end
        return height
    end

    function frame:ContentHeight() return self._height or self:Layout() end

    -- The hint folds at this width, so a stack hands it over before it measures.
    function frame:SetTextWidth(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w <= 0 then return false end
        if self._textWidth == w then return true end
        self._textWidth = w
        if self.hint then call(self.hint, "SetWidth", w) end
        self._inStackPass = true
        self:Layout()
        self._inStackPass = nil
        return true
    end

    function frame:Height() return self._height or 0 end

    function frame:SetKeepRow(keep)
        keep = keep and true or false
        if self._keepRow ~= keep then
            self._keepRow = keep
            self:Layout()
        end
        return keep
    end

    function frame:SetTitle(key, fallback)
        if not self.title then return false end
        self.title:SetKey(key, fallback)
        self:Layout()
        return true
    end

    function frame:SetTitleResolver(fn)
        if not self.title then return false end
        if type(fn) == "function" then self.title:SetResolver(fn) else self.title:Clear() end
        self:Layout()
        return true
    end

    function frame:SetMeta(fn)
        if not self.meta then return false end
        if type(fn) == "function" then self.meta:SetResolver(fn) else self.meta:Clear() end
        self:Layout()
        return true
    end

    function frame:SetHint(fn)
        if not self.hint then return false end
        if type(fn) == "function" then self.hint:SetResolver(fn) else self.hint:Clear() end
        self:Layout()
        return true
    end

    function frame:Refresh()
        if self.title then self.title:Refresh() end
        if self.meta then self.meta:Refresh() end
        if self.hint then self.hint:Refresh() end
        return self:Layout()
    end

    -- Puts a widget into the slot "tabs", "actions", "search" or "status". The slot takes the
    -- widget's width, or `width`; nil empties it.
    function frame:Mount(name, widget, width)
        local slot = self.slots[name]
        if slot == nil then return false end
        if widget == nil then
            self._mounted[name] = nil
            self:Layout()
            return true
        end
        if type(widget) ~= "table" then return false end
        local w = tonumber(width)
        if w == nil then
            local ok, measured = call(widget, "GetWidth")
            w = ok and tonumber(measured) or nil
        end
        if w == nil or w ~= w or w <= 0 then
            w = name == "search" and UI.SECTION_SEARCH_WIDTH or 1
        end
        call(slot, "SetWidth", w)
        -- A widget built without a width takes the slot's, so that its presses lie inside their
        -- parent.
        local okOwn, own = call(widget, "GetWidth")
        own = okOwn and tonumber(own) or nil
        if own == nil or own <= 0 then call(widget, "SetWidth", w) end
        call(widget, "ClearAllPoints")
        if name == "actions" then
            call(widget, "SetPoint", "RIGHT", slot, "RIGHT", 0, 0)
        elseif name == "status" then
            call(widget, "SetPoint", "TOPLEFT", slot, "TOPLEFT", 0, 0)
            call(widget, "SetPoint", "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0)
        elseif name == "search" then
            call(widget, "SetPoint", "LEFT", slot, "LEFT", 0, 0)
            call(widget, "SetPoint", "RIGHT", slot, "RIGHT", 0, 0)
        else
            call(widget, "SetPoint", "LEFT", slot, "LEFT", 0, 0)
        end
        self._mounted[name] = widget
        self:Layout()
        return true
    end

    function frame:Mounted(name) return self._mounted[name] end

    if type(opts.search) == "table" and type(UI.SearchBox) == "function" then
        local spec = opts.search
        local width = tonumber(spec.width) or UI.SECTION_SEARCH_WIDTH
        frame.search = UI.SearchBox(frame.slots.search, {
            width = width, height = UI.SECTION_SUB_ROW,
            onChange = spec.onChange, onEnter = spec.onEnter,
            placeholderKey = spec.placeholderKey,
            placeholderFallback = spec.placeholderFallback,
        })
        if frame.search then frame:Mount("search", frame.search, width) end
    end

    if frame.title then
        if type(opts.titleResolver) == "function" then
            frame.title:SetResolver(opts.titleResolver)
        elseif opts.titleKey ~= nil then
            frame.title:SetKey(opts.titleKey, opts.titleFallback)
        end
    end
    if frame.meta and type(opts.metaResolver) == "function" then
        frame.meta:SetResolver(opts.metaResolver)
    end
    if frame.hint then
        if type(opts.hintResolver) == "function" then
            frame.hint:SetResolver(opts.hintResolver)
        elseif opts.hintKey ~= nil then
            frame.hint:SetKey(opts.hintKey, opts.hintFallback)
        end
    end
    frame:Layout()

    -- Guarded, because the Layout may set the band's own height, which fires this again.
    call(frame, "SetScript", "OnSizeChanged", function(self)
        if self._inSizePass then return end
        self._inSizePass = true
        pcall(self.Layout, self)
        self._inSizePass = nil
    end)

    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    return frame
end

-- ── UI.FieldRows — label | figure | source, on one grid ─────────────────────
--
-- Reads no price: the surface hands it the copper and the quote or legend it has read.
-- `foldSource`: a source that does not fit goes on a line of its own, and the grid grows. A row's
-- `labelSpan` is the most its right-aligned value ever takes: its label may run on over the rest of
-- the column and does not widen the label column. `inColumn`: a text or a control justified RIGHT
-- ends on the money column's edge, as the figures do.
UI.FIELD_LABEL_MIN = 110
UI.FIELD_LABEL_MAX = 180

function UI.FieldRows(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, { point = opts.point, width = opts.width, height = 1 })
    if not frame then return nil end
    frame._rows = {}
    frame._order = {}
    frame._labelMin = tonumber(opts.labelMin) or UI.FIELD_LABEL_MIN
    frame._labelMax = tonumber(opts.labelMax) or UI.FIELD_LABEL_MAX
    frame._gap = spaceValue(opts.gap or "xs", 2)
    frame._fold = opts.foldSource == true
    frame._still = opts.still == true
    -- `tight` forces the compact money form. Without it the grid is compact only where the spaced
    -- form does not fit.
    frame._forceTight = opts.tight == true or nil
    frame._tight = frame._forceTight
    local md = themeSpace("md", 8)
    local sm = themeSpace("sm", 4)

    -- nil while no width is known.
    local function gridWidth(self)
        local ok, w = call(self, "GetWidth")
        if ok and type(w) == "number" and w == w and w > 1 then return w end
        if type(self._textWidth) == "number" then return self._textWidth end
        if type(opts.width) == "number" and opts.width > 1 then return opts.width end
        return nil
    end

    local function valueWidth()
        if type(opts.valueWidth) == "number" then return opts.valueWidth end
        if type(UI.MoneyColumnWidth) == "function" then
            local ok, w = pcall(UI.MoneyColumnWidth, frame._tight == true)
            if ok and type(w) == "number" then return w end
        end
        return UI.MONEY_COLUMN_FLOOR or 96
    end

    function frame:AddRow(id, spec)
        -- Rows are published as grid[id] below, so an id such as "Show" would replace the frame's
        -- own method.
        if id == nil or self._rows[id] ~= nil or self[id] ~= nil then return nil end
        spec = type(spec) == "table" and spec or {}
        local kind = spec.kind == "text" and "text"
            or (spec.kind == "control" and "control") or "money"
        local row = { id = id, kind = kind, shown = true }
        row.label = UI.Label(self, { font = "body", color = "text.mid" })
        if row.label then
            call(row.label, "SetWordWrap", false)
            if type(spec.labelResolver) == "function" then
                row.label:SetResolver(spec.labelResolver)
            elseif spec.labelKey ~= nil then
                row.label:SetKey(spec.labelKey, spec.labelFallback)
            end
        end
        if kind == "money" then
            row.value = UI.MoneyText(self, { mode = "table", justify = "RIGHT",
                tight = self._tight })
        elseif kind == "text" then
            row.value = UI.Label(self, { font = "body", color = "text.hi", justify = spec.inColumn and "RIGHT" or nil })
            if row.value then call(row.value, "SetWordWrap", false) end
        else
            row.control = spec.control
            row.controlWidth = tonumber(spec.controlWidth)
        end
        row.labelSpan, row.inColumn = tonumber(spec.labelSpan), spec.inColumn == true
        if spec.chip then
            local still = self._still
            if spec.still ~= nil then still = spec.still == true end
            row.chip = UI.SourceAgeChip(self, { figure = spec.figure, still = still })
            if row.chip then call(row.chip, "SetWordWrap", false) end
        end
        self._rows[id] = row
        self._order[#self._order + 1] = row
        -- Published under the row's id, because the tests that check drawn prices walk a frame's
        -- fields that have no leading underscore.
        self[id] = row
        self:Layout()
        return row
    end

    function frame:Row(id) return self._rows[id] end

    function frame:SetMoney(id, copper)
        local row = self._rows[id]
        if row == nil or row.kind ~= "money" or row.value == nil then return false end
        return row.value:SetCopper(copper)
    end

    -- `text` is trusted: a string the locale resolved.
    function frame:SetValueText(id, text)
        local row = self._rows[id]
        if row == nil or row.kind ~= "text" or row.value == nil then return false end
        if text == nil then return row.value:Clear() end
        return row.value:SetResolver(function() return text end)
    end

    -- For a string from disk, which is sanitized.
    function frame:SetUntrusted(id, text, maxBytes)
        local row = self._rows[id]
        if row == nil or row.kind ~= "text" or row.value == nil then return false end
        return row.value:SetUntrusted(text, maxBytes)
    end

    function frame:SetQuote(id, quote, figure)
        local row = self._rows[id]
        if row == nil or row.chip == nil then return nil end
        local text = row.chip:SetQuote(quote, figure)
        self:Layout()
        return text
    end

    function frame:SetLegend(id, name, asOf)
        local row = self._rows[id]
        if row == nil or row.chip == nil then return nil end
        local text = row.chip:SetLegend(name, asOf)
        self:Layout()
        return text
    end

    function frame:ShowRow(id, shown)
        local row = self._rows[id]
        if row == nil then return false end
        shown = shown ~= false
        if row.shown == shown then return true end
        row.shown = shown
        self:Layout()
        return true
    end

    function frame:LabelWidth()
        local widest = 0
        for i = 1, #self._order do
            local row = self._order[i]
            if row.shown and row.label and row.labelSpan == nil then
                local w = UI.TextWidth(row.label, 0)
                if w > widest then widest = w end
            end
        end
        widest = math.ceil(widest)
        if widest < self._labelMin then widest = self._labelMin end
        if widest > self._labelMax then widest = self._labelMax end
        return widest
    end

    -- For two grids that share one label column: each gets the other's `LabelWidth()`. Never past
    -- the column's maximum.
    function frame:SetLabelMin(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w < 0 then return false end
        if self._labelMin == w then return true end
        self._labelMin = w
        self:Layout()
        return true
    end

    -- The column's exact width, whatever its labels measure; nil gives it back to them.
    function frame:SetLabelWidth(width)
        local w = tonumber(width)
        if w ~= nil and (w ~= w or w < 0) then return false end
        if self._labelWidth == w then return true end
        self._labelWidth = w
        self:Layout()
        return true
    end

    -- A host of fixed height turns folding off where the folded lines would not fit; a source is
    -- then cut.
    function frame:SetFoldSource(fold)
        fold = fold == true
        if self._fold == fold then return true end
        self._fold = fold
        self:Layout()
        return true
    end

    -- true forces the compact form; false or nil leaves it to the room there is.
    function frame:SetTight(tight)
        tight = tight == true or nil
        if self._forceTight == tight then return false end
        self._forceTight = tight
        self:Layout()
        return true
    end

    -- The form drawn now, forced or not.
    function frame:IsTight() return self._tight == true end

    -- nil, for the spaced form, while the grid's width is unknown.
    local function needsTight(self, valueX)
        if self._forceTight then return true end
        local room = tonumber(opts.valueWidth)
        if room == nil then
            local gridW = gridWidth(self)
            if gridW == nil then return nil end
            room = gridW - valueX
        end
        local ok, spaced = pcall(UI.MoneyColumnWidth, false)
        if not ok or type(spaced) ~= "number" then return nil end
        return spaced > room + 0.5 or nil
    end

    local function applyForm(self, tight)
        if self._tight == tight then return end
        self._tight = tight
        for i = 1, #self._order do
            local row = self._order[i]
            if row.kind == "money" and row.value ~= nil then row.value:SetTight(tight) end
        end
    end

    function frame:IsFolded(id)
        local row = self._rows[id]
        return row ~= nil and row.folded == true
    end

    function frame:Layout()
        local rowH = themeRow(opts.density, 20)
        local labelW = self._labelWidth or self:LabelWidth()
        local valueX = labelW + md
        applyForm(self, needsTight(self, valueX))
        local moneyW = valueWidth()
        local gridW = self._fold and gridWidth(self) or nil
        local subH = themeRow("compact", 16)
        local y = 0
        local placedAny = false
        for i = 1, #self._order do
            local row = self._order[i]
            local parts = { row.label, row.value, row.chip, row.control }
            if not row.shown then
                for p = 1, 4 do if parts[p] then call(parts[p], "Hide") end end
            else
                if placedAny then y = y + self._gap end
                placedAny = true
                local mid = -(y + rowH / 2)
                if row.label then
                    call(row.label, "Show")
                    call(row.label, "ClearAllPoints")
                    call(row.label, "SetPoint", "LEFT", self, "TOPLEFT", 0, mid)
                    local w = labelW
                    if row.labelSpan ~= nil then
                        local column = row.kind == "money" and moneyW
                            or (row.controlWidth or moneyW)
                        w = math.max(labelW, labelW + md + column - row.labelSpan - sm)
                    end
                    call(row.label, "SetWidth", w)
                end
                local after, afterPoint = nil, nil
                -- The width of a value its source follows, the money's own but for a control's.
                local takes = row.kind == "money" and moneyW or row.controlWidth
                if row.inColumn then
                    takes = row.control and moneyW or math.max(moneyW, math.ceil(UI.TextWidth(row.value, 0)))
                end
                if row.kind == "money" and row.value then
                    call(row.value, "Show")
                    call(row.value, "ClearAllPoints")
                    call(row.value, "SetPoint", "LEFT", self, "TOPLEFT", valueX, mid)
                    call(row.value, "SetWidth", moneyW)
                    after, afterPoint = row.value, "RIGHT"
                elseif row.kind == "text" and row.value then
                    call(row.value, "Show")
                    call(row.value, "ClearAllPoints")
                    call(row.value, "SetPoint", "LEFT", self, "TOPLEFT", valueX, mid)
                    if row.inColumn then
                        call(row.value, "SetWidth", takes)
                        after, afterPoint = row.value, "RIGHT"
                    else
                        call(row.value, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, mid)
                    end
                elseif row.control then
                    call(row.control, "Show")
                    call(row.control, "ClearAllPoints")
                    call(row.control, "SetPoint", "LEFT", self, "TOPLEFT", valueX, mid)
                    if takes then
                        call(row.control, "SetWidth", takes)
                        after, afterPoint = row.control, "RIGHT"
                    else
                        call(row.control, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, mid)
                    end
                end
                local extra = 0
                if row.chip then
                    call(row.chip, "Show")
                    call(row.chip, "ClearAllPoints")
                    -- Measured whole: a chip that was cut once would otherwise measure its cut
                    -- width.
                    local folded, need = false, 0
                    if after and gridW ~= nil then
                        need = math.ceil(UI.TextWidth(row.chip, 0))
                        -- Half a unit toward folding, because the client's rounding can still cut a
                        -- source that only just fits.
                        folded = need > 0 and need > gridW - valueX - (takes or 0) - sm - 0.5
                    end
                    row.folded = folded
                    if folded then
                        local subMid = -(y + rowH + subH / 2)
                        local startX = (need <= gridW - valueX - 0.5) and valueX or 0
                        call(row.chip, "SetPoint", "LEFT", self, "TOPLEFT", startX, subMid)
                        call(row.chip, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, subMid)
                        extra = subH
                    else
                        if after then
                            call(row.chip, "SetPoint", "LEFT", after, afterPoint, sm, 0)
                        else
                            call(row.chip, "SetPoint", "LEFT", self, "TOPLEFT", valueX, mid)
                        end
                        call(row.chip, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, mid)
                    end
                end
                y = y + rowH + extra
            end
        end
        local height = math.max(y, 1)
        if self._height ~= height then
            self._height = height
            call(self, "SetHeight", height)
            local stack = self._stackOwner
            if type(stack) == "table" and type(stack.Reflow) == "function"
                and not self._inStackPass then
                pcall(stack.Reflow, stack)
            end
        end
        return height
    end

    function frame:ContentHeight() return self._height or self:Layout() end
    function frame:Height() return self._height or 0 end

    -- A stack hands the width over before it measures.
    function frame:SetTextWidth(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w <= 0 then return false end
        if self._textWidth == w then return true end
        self._textWidth = w
        local valueX = (self._labelWidth or self:LabelWidth()) + md
        if self._fold or needsTight(self, valueX) ~= self._tight then
            self._inStackPass = true
            self:Layout()
            self._inStackPass = nil
        end
        return true
    end

    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" and kind ~= "density" then return end
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end
    -- The client says what two anchors gave the grid only after the first layout, and folding and
    -- the money form depend on it.
    call(frame, "SetScript", "OnSizeChanged", function(self, w)
        local width = tonumber(w)
        if width == nil or self._seenWidth == width then return end
        self._seenWidth = width
        self:Layout()
    end)

    frame:Layout()
    return frame
end

-- A do-block, for Lua 5.1's limit of 200 locals in one chunk.
do
-- ── UI.ShortDate / UI.WhenText — one short stamp ────────────────────────────
--
-- Local time, or UTC where `prefix` is "!". Each month is a locale key that holds the whole short
-- date, day included. WhenText gives the clock for today, the date and the clock for another day,
-- and the date and the year for another year. nil where the stamp cannot be read.
local MONTH_DAY = {
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JAN", "Jan %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_FEB", "Feb %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAR", "Mar %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_APR", "Apr %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_MAY", "May %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUN", "Jun %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_JUL", "Jul %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_AUG", "Aug %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_SEP", "Sep %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_OCT", "Oct %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_NOV", "Nov %s", day) end,
    function(day) return BBB.FormatLabel("UI_DASH_DATE_DEC", "Dec %s", day) end,
}

local function formatDate(format, at)
    local fn = _G.date
    if type(fn) ~= "function" or type(at) ~= "number" or at ~= at then return nil end
    local ok, text = pcall(fn, format, at)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The day of the month with no leading zero.
function UI.DayText(at, prefix)
    local day = tonumber(formatDate((prefix or "") .. "%d", at))
    return day and tostring(day) or nil
end

function UI.ShortDate(at, prefix)
    local month = tonumber(formatDate((prefix or "") .. "%m", at))
    local day = UI.DayText(at, prefix)
    local render = month and MONTH_DAY[month]
    if render == nil or day == nil then return nil end
    local ok, text = pcall(render, day)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The Time Manager's setting. A client that does not answer keeps the 24-hour clock.
function UI.ClockMilitary()
    local cvar = _G.GetCVarBool
    local ok, answer = false, nil
    if type(cvar) == "function" then ok, answer = pcall(cvar, "timeMgrUseMilitaryTime") end
    return not (ok and answer == false)
end

-- `military` true or false asks for one form; nil takes the player's own.
function UI.ClockText(at, prefix, military)
    prefix = prefix or ""
    local hour, minute = tonumber(formatDate(prefix .. "%H", at)), formatDate(prefix .. "%M", at)
    if hour == nil or minute == nil then return nil end
    if military == nil then military = UI.ClockMilitary() end
    if military then return ("%02d:%s"):format(hour, minute) end
    local am, pm = _G.TIMEMANAGER_AM, _G.TIMEMANAGER_PM
    local marker = hour < 12 and (type(am) == "string" and am or "AM")
        or (type(pm) == "string" and pm or "PM")
    local twelve = hour % 12
    if twelve == 0 then twelve = 12 end
    return ("%d:%s %s"):format(twelve, minute, marker)
end

function UI.WhenText(at, now)
    local clock = UI.ClockText(at)
    if clock == nil then return nil end
    local today = type(now) == "number" and formatDate("%Y-%m-%d", now) or nil
    if today ~= nil and today == formatDate("%Y-%m-%d", at) then return clock end
    local date = UI.ShortDate(at)
    if date == nil then return clock end
    local year = formatDate("%Y", at)
    if type(now) == "number" and year ~= nil and year ~= formatDate("%Y", now) then
        return date .. " " .. year
    end
    return date .. " " .. clock
end

-- The width and text of the widest date and clock that WhenText can show, by the caller's
-- `measure(text)`, so that a date column fits every stamp. 0 and nil where nothing was measured.
local STAMP_SAMPLE_BASE = 1736942400 -- 2025-01-15 12:00 UTC; 30-day steps stay mid-month

local function widestOf(measure, patterns)
    local best, bestText, bestPattern = 0, nil, nil
    for pattern in pairs(patterns) do
        for digit = 0, 9 do
            local text = (pattern:gsub("0", tostring(digit)))
            local ok, width = pcall(measure, text)
            if ok and type(width) == "number" and width > best then
                best, bestText, bestPattern = width, text, pattern
            end
        end
    end
    return best, bestText, bestPattern
end

function UI.WidestStamp(measure, military)
    if type(measure) ~= "function" then return 0, nil end
    if military == nil then military = UI.ClockMilitary() end
    local dates, clocks = {}, {}
    for step = 0, 11 do
        local date = UI.ShortDate(STAMP_SAMPLE_BASE + step * 30 * 86400)
        if date ~= nil then dates[(date:gsub("%d", "0"))] = true end
    end
    for hour = 0, 23 do
        local clock = UI.ClockText(STAMP_SAMPLE_BASE + hour * 3600, nil, military)
        if clock ~= nil then clocks[(clock:gsub("%d", "0"))] = true end
    end
    local _, _, date = widestOf(measure, dates)
    local _, _, clock = widestOf(measure, clocks)
    if date == nil or clock == nil then return 0, nil end
    local width, text = widestOf(measure, { [date .. " " .. clock] = true })
    return width, text
end
end

-- The private names UI/Confirm.lua builds on. That file takes this table off UI as it loads.
UI._kit = {
    ctl = ctl, call = call, options = options, anchor = anchor,
    createFrame = createFrame, applyText = applyText, paintText = paintText,
    themeSpace = themeSpace, themeRow = themeRow, stateGlyph = stateGlyph,
    lineHeightOf = lineHeightOf, moneyWidthListener = moneyWidthListener,
}
