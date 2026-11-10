-- UI/Widgets.lua — the widget catalog: presentation factories over the design system.
-- UI/Confirm.lua holds the confirmation half, built on the private names UI._kit carries.
-- Every factory takes (parent, opts) and returns the frame, or nil where the client
-- refused to build it; nothing raises out of a caller's OnShow. Rules: ONE text sink
-- (applyText, the file's only SetText), off-disk strings routed through BBB.SafeEcho
-- and failing closed (applyUntrusted); every client call feature-detected and pcall'd;
-- every update path latched on its last value (rebinding a row allocates nothing); no
-- string captured at load (UI/*.lua load before Locales\enUS.lua).

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at call time. See rule 4.
local label = BBB.LocaleLabel

-- ── The design system, read at call time ────────────────────────────────────
--
-- Read, never captured: a build where Theme.lua failed to load still draws an
-- unpainted but working widget.
local function themeTable()
    local theme = UI.Theme
    if type(theme) ~= "table" then return nil end
    return theme
end

local function themeColor(token)
    local theme = themeTable()
    if not theme or type(theme.color) ~= "function" then return nil end
    return theme.color(token)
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

-- The state descriptor, or nil. Theme.state BUILDS a table per call, which is why
-- no update path below reaches it except behind its own change latch.
local function themeState(id)
    local theme = themeTable()
    if not theme or type(theme.state) ~= "function" then return nil end
    local ok, state = pcall(theme.state, id)
    if not ok or type(state) ~= "table" then return nil end
    return state
end

-- The ASCII glyph for a state, which is what every refusal renders instead of a
-- number. A theme this build did without still owes the caller a mark, so the
-- literal hyphen is the floor: a blank cell and a refused cell must not look alike.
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

-- THE CONTROL KIT'S PRIVATE HELPERS AND CONSTANTS, in one table: Lua allows a chunk
-- 200 locals and this file is close to it, so the controls (buttons, tabs, chips,
-- fields, dropdowns, steppers) keep theirs here rather than as file-level locals.
local ctl = {}
-- The width reads UI.TextWidth asks, in order: the whole string first (a bounded
-- region answers GetStringWidth with its cut width on a modern client).
ctl.WIDTH_READS = { "GetUnboundedStringWidth", "GetStringWidth" }

-- Re-tint the edge applyThemeBorder drew, through the theme's own repaint (no new
-- texture). A frame that never took a border, or a build without the repaint, keeps
-- the edge it had.
function ctl.paintBorder(frame, token, alpha)
    local theme = themeTable()
    if not theme or type(theme.paintBorder) ~= "function" then return nil end
    local ok, arm = pcall(theme.paintBorder, frame, token, alpha)
    if not ok then return nil end
    return arm
end

-- One of the three control heights (Theme.control: sm 20, md 22, lg 24).
function ctl.control(size, fallback)
    local theme = themeTable()
    if not theme or type(theme.control) ~= "function" then return fallback end
    local ok, height = pcall(theme.control, size)
    if not ok or type(height) ~= "number" then return fallback end
    return height
end

-- The selection mark's thickness (Theme.mark).
function ctl.mark(fallback)
    local theme = themeTable()
    if not theme or type(theme.mark) ~= "function" then return fallback end
    local ok, units = pcall(theme.mark, "select")
    if not ok or type(units) ~= "number" then return fallback end
    return units
end

-- A badge's word: a locale key and its fallback, or a resolver the caller holds (a
-- surface's state vocabulary, which spells each word once).
function ctl.setWord(region, key, fallback)
    if type(key) == "function" then return region:SetResolver(key) end
    return region:SetKey(key, fallback)
end

-- ── The one text sink ───────────────────────────────────────────────────────
--
-- RULE 1's mechanical half. Every string this file renders passes through here and
-- nothing else in the file names SetText, so "which call sites can draw a hyperlink
-- into our frame" has exactly one answer and a source guard can hold it.
-- Lead bytes of the scripts the shipped face has no glyphs for: Greek, Cyrillic, Hebrew
-- and Arabic, and every three-byte block but the Vietnamese letters and the general
-- punctuation it carries. A region whose text holds one is set in the client's own face
-- (Theme.SetClientFace), and back in the theme's when its text no longer does.
local FOREIGN_SCRIPT = "[\206-\223\224\227-\239]"

-- The face a region's text needs, switched only when its script changes.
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
        ctl.followScript(region, type(text) == "string" and text:find(FOREIGN_SCRIPT) ~= nil)
    end
    return ok
end

-- THE FORMATTED TWIN, and the file's only SetFormattedText: the client composes `fmt` with
-- the numbers itself, so a repaint builds no Lua string. Every format handed here is this
-- file's own or a locale value checked to hold one `%d`, and every argument a number, so
-- nothing off disk reaches the escape parser. False where the region has no
-- SetFormattedText or the client refused the call; the caller then draws the same text
-- through applyText.
local function applyFormatted(region, fmt, ...)
    local setter = region.SetFormattedText
    if type(setter) ~= "function" then return false end
    local ok = pcall(setter, region, fmt, ...)
    if ok then ctl.followScript(region, fmt:find(FOREIGN_SCRIPT) ~= nil) end
    return ok
end

-- The default admission bound for an untrusted string: it MIRRORS WorkflowPlan.lua's
-- MAX_WORKFLOW_TITLE_BYTES, so no valid multibyte title the plan validator accepted is
-- cut. A caller that knows its own bound states it.
UI.UNTRUSTED_DEFAULT_BYTES = 480

-- The ONLY route an off-disk string takes to the sink, and it fails CLOSED: SafeEcho
-- absent, raising or answering a non-string leaves the region cleared and hidden (a
-- stale title under a new task is worse than an empty cell). `hideOnRefusal` is false
-- for an edit box, the player's only way to replace the value.
local function applyUntrusted(region, value, maxBytes, hideOnRefusal)
    if type(region) ~= "table" then return false end
    local echo = BBB.SafeEcho
    local safe
    if type(echo) == "function" then
        local ok, result = pcall(echo, value, maxBytes or UI.UNTRUSTED_DEFAULT_BYTES)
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

-- ── The shared vocabularies ─────────────────────────────────────────────────
--
-- Column headers, button captions and refusal reasons, each declared ONCE and read by
-- id. Each entry is a function holding its literal key beside its literal fallback:
-- rule 4 forbids resolving at load, and test_locales reads only that shape.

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
}

-- The header text for a column id, or nil for an id this build does not ship. nil
-- rather than the id itself: a header that renders "VENDOR_VALEU" is a typo shipped
-- to a player, and a header that renders nothing is a typo caught in a test.
function UI.ColumnLabel(id)
    local entry = type(id) == "string" and COLUMN_LABELS[id] or nil
    if not entry then return nil end
    return entry()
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

-- The reasons a presentation control is greyed: CLIENT or BUILD facts, so they live
-- with the widgets. A greyed control always says why.
local REASON_TEXTS = {
    ADAPTER_OFF = function()
        return label("UI_REASON_ADAPTER_OFF", "this action is switched off in the addon.")
    end,
    -- The website's switch for this addon release (BBB:ActionFamilyReleaseOff).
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
    -- A stepper's end press, which is not offered past the end it would step to. A
    -- fragment like the others: the hover opens it on a capital.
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

-- The search box's own placeholder, published as a function for the same reason
-- every entry above is one: the literal key and the literal fallback have to sit
-- side by side at a resolver call, or the locale guards cannot see either.
function UI.SearchPlaceholder()
    return label("UI_SEARCH_PLACEHOLDER", "Search, or shift-click an item link")
end

-- The one word a search box shows where the sentence above does not fit it (the
-- section header's 220-unit box in German, or at a 1.4x text scale). The sentence
-- moves to the box's hover; the shift-click still works whichever hint is up.
function UI.SearchShortPlaceholder()
    return label("UI_SEARCH_PLACEHOLDER_SHORT", "Search")
end

-- The one sentence a loading view converts itself into when its deadline passes.
-- It is a WIDGET string rather than a section's, because the deadline is the
-- widget's rule: there is no indefinite spinner in this product.
function UI.TimedOutText()
    return label("UI_STATE_TIMED_OUT",
        "This took too long to answer, so the addon stopped waiting.")
end

-- The timed-out view's own title and next step. The view it replaces said it was
-- reading; once the deadline passed, a title that still said so contradicted the
-- sentence under it, so the converted view says what happened and what to do.
function UI.TimedOutTitle()
    return label("UI_STATE_TIMED_OUT_TITLE", "No answer in time")
end

function UI.TimedOutNext()
    return label("UI_STATE_TIMED_OUT_NEXT", "Close this and open it again to try once more.")
end

-- ── Frame construction ──────────────────────────────────────────────────────

-- The shared prologue every factory runs: CreateFrame is callability-checked and the
-- create is pcall'd, because it RAISES on a frame type or template the client does
-- not know.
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

-- One optional method call, with the callability check and the pcall the file's
-- rule 2 demands. Nothing here builds a table, so it is safe on an update path.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

-- THE PAINT REGISTRY: every texture this kit painted from a token, with the token and
-- the alpha it asked for, so UI.RepaintAll can re-read the palette under a live host
-- theme. Weak-keyed, and an entry is made once per texture and rewritten in place, so
-- a repaint on an update path allocates nothing. `vertex` marks a glyph, which is
-- tinted rather than filled; `state` a glyph in a state's hue rather than a token's.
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
    local r, g, b, a = themeColor(token)
    if r == nil then return false end
    local ok = call(texture, "SetColorTexture", r, g, b, alpha or a)
    if ok then ctl.recordPaint(texture, token, alpha) end
    return ok
end

-- A painted mark put away (transparent), and out of the registry, so a repaint cannot
-- light it again.
function ctl.clearPaint(texture)
    ctl.paints[texture] = nil
    return (call(texture, "SetColorTexture", 0, 0, 0, 0))
end

-- Re-read every registered texture's token and repaint it. Answers how many repainted.
function UI.RepaintAll()
    local count = 0
    for texture, entry in pairs(ctl.paints) do
        local r, g, b, a
        if entry.state ~= nil then
            local hue = themeState(entry.state)
            if hue ~= nil then r, g, b, a = hue.r, hue.g, hue.b, 1 end
        else
            r, g, b, a = themeColor(entry.token)
        end
        if r ~= nil then
            local method = entry.vertex and "SetVertexColor" or "SetColorTexture"
            if call(texture, method, r, g, b, entry.alpha or a) then count = count + 1 end
        end
    end
    return count
end

-- Held here, since the broadcast's registry is weak.
ctl.paintListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "colour" then UI.RepaintAll() end
    end,
}
if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(ctl.paintListener) end

-- `pixels` physical pixels on `axis` ("h", the default, or "w") through the theme's grid:
-- snapping off on a texture, and re-sized on every re-snap. A build without the grid
-- keeps the same count in units.
function ctl.pixelSize(region, pixels, axis)
    local theme = themeTable()
    if theme and type(theme.SetPixelSize) == "function" then
        local ok, size = pcall(theme.SetPixelSize, region, pixels, axis)
        if ok and size ~= nil then return size end
    end
    call(region, axis == "w" and "SetWidth" or "SetHeight", pixels)
    return pixels
end

-- One physical pixel of `frame` in its own units (1 without the grid).
function ctl.onePixel(frame)
    local theme = themeTable()
    if theme and type(theme.px) == "function" then
        local ok, size = pcall(theme.px, frame, 1)
        if ok and type(size) == "number" and size > 0 then return size end
    end
    return 1
end

-- A rule `pixels` (1) physical pixels thick on `axis`, in a token; the caller anchors it.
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

-- A flat background fill, as its own texture pinned to the frame. The theme draws
-- borders (four strips or a backdrop, whichever the client carries) and this draws
-- the ground, so a frame that got neither is still a frame.
local function fillBackground(frame, token)
    if token == nil then return nil end
    local texture = createTexture(frame, "BACKGROUND")
    if not texture then return nil end
    call(texture, "SetAllPoints", frame)
    paintTexture(texture, token)
    return texture
end

-- opts.point is either one anchor tuple or a list of them, because a panel pinned
-- on two corners and a badge pinned on one are both ordinary. A malformed tuple
-- costs that anchor and nothing else — SetPoint RAISES on a nil point string, and
-- the raise would land inside whatever was building the section.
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

-- ── UI.TextHeight — the one MEASURED metric this toolkit publishes ──────────
--
-- A wrapping cell's height is the client's to fold, so stacking code measures it. Zero
-- means nothing is rendered (a cleared row collapses); an unmeasurable region, or a
-- live client's 0 for a string not folded yet (Blizzard guards the same call with
-- `math.max(1, ...)`), falls back to `minimum`; a region with text never answers less
-- than `minimum`.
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

-- ── Native Blizzard templates ───────────────────────────────────────────────
--
--   opts.templates   an ORDERED ladder of candidates (no name is chosen by flavor),
--                    each tried through the pcall'd createFrame ("Couldn't find
--                    inherited node" raises); the first that builds AND carries the
--                    declared `needs` methods and `keys` fields wins. A candidate is a
--                    name or `{ name =, needs = { ... }, keys = { ... } }`.
--   opts.native      where a template was inherited, the theme draws no fill, border,
--                    font or text colour over it; the template-less last rung keeps
--                    the theme.
--
-- A discarded candidate is one leaked frame (WoW never frees one), bounded by the
-- ladder's length and paid once per surface per session.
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

-- Returns the frame and the template name that built it (nil where none did). A caller
-- naming ONE `opts.template` gets that template or a nil frame.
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
    -- THE LAST RUNG answers no template name: `fallbackTemplate` brings a capability,
    -- not art (BackdropTemplate, where SetBackdrop moved off the frame), so the theme
    -- still draws.
    if type(opts.fallbackTemplate) == "string" then
        local frame = createFrame(kind, parent, opts.fallbackTemplate, opts.name)
        if frame ~= nil then return frame, nil end
    end
    return createFrame(kind, parent, opts.template, opts.name), nil
end

-- ── What a template brings that is NOT art ──────────────────────────────────
--
-- Inheriting a template inherits its `<Scripts>`: Blizzard's tab families resize the
-- button on every show and resize (PanelTabButtonMixin), and the Classic family writes
-- into CharacterFrame (`UpdateTabBounds`) from our frame, under our taint. So a frame
-- built off a template gives back OnShow and OnEvent and unregisters its events;
-- OnLoad has already run, and OnEnter/OnLeave stay. Every call is guarded.
local TEMPLATE_SCRIPTS = { "OnShow", "OnEvent" }

local function clearTemplateScripts(frame)
    for i = 1, #TEMPLATE_SCRIPTS do
        call(frame, "SetScript", TEMPLATE_SCRIPTS[i], nil)
    end
    call(frame, "UnregisterAllEvents")
    return true
end

-- Blizzard's own selected-state art, toggled directly on a button WE created, so a
-- surface outside this file (the dock's toggle) can show its state without
-- `PanelTemplates_SetTab`. False where the template has neither set: draw your own.
local paintNativeTab

function UI.SetNativeTabSelected(button, active)
    if type(button) ~= "table" then return false end
    return paintNativeTab(button, active and true or false)
end

-- Which Blizzard template a frame of ours inherited, or nil: for tests and the
-- `/bbb verify` readout.
function UI.NativeTemplate(frame)
    if type(frame) ~= "table" then return nil end
    local name = frame._nativeTemplate
    if type(name) ~= "string" then return nil end
    return name
end

-- ── UI.TextWidth — the horizontal twin of UI.TextHeight ─────────────────────
--
-- For a control sized to its OWN WORD (a tab, a press). It reads the WHOLE string: a
-- modern client answers GetStringWidth with the cut width of a bounded region, so
-- GetUnboundedStringWidth goes first where the client has it. The harness's advance
-- over-estimates on purpose, so a width read off-client is a ceiling.
function UI.TextWidth(region, minimum)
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
    for _, method in ipairs(ctl.WIDTH_READS) do
        if measured == nil and type(region[method]) == "function" then
            local ok, value = pcall(region[method], region)
            if ok and type(value) == "number" and value == value and value >= 0 then
                measured = value
            end
        end
    end
    if measured == nil or measured < floor then return floor end
    return measured
end

-- A Blizzard panel template's own title, written through this file's ONE text sink
-- (never the mixin's SetTitle): TitledPanelMixin's `TitleContainer.TitleText`, or the
-- older family's bare `TitleText`. nil means the caller draws its own title.
function UI.NativeTitleRegion(frame)
    if type(frame) ~= "table" then return nil end
    local container = frame.TitleContainer
    local region = type(container) == "table" and container.TitleText or nil
    if region == nil then region = frame.TitleText end
    if type(region) ~= "table" then return nil end
    -- No probe for the setter here, deliberately: naming it would be a second
    -- `SetText` token in this directory and the one-sink guard counts tokens.
    -- `applyText` already refuses a region that has none.
    return region
end

function UI.SetNativeTitle(frame, text)
    local region = UI.NativeTitleRegion(frame)
    if region == nil then return nil end
    if type(text) ~= "string" then return nil end
    if not applyText(region, text) then return nil end
    return region
end

-- ── 1. UI.Frame — the base container ────────────────────────────────────────
--
-- Named only when the caller must publish a global (the window root): every named
-- frame is a _G key, which run.lua's leak net polices.
function UI.Frame(parent, opts)
    opts = options(opts) or {}
    local frame, template = createNative(opts.kind or "Frame", parent, opts)
    if not frame then return nil end
    sizeFrame(frame, opts.width, opts.height)
    anchor(frame, opts.point)
    if type(opts.level) == "number" then call(frame, "SetFrameLevel", opts.level) end
    if type(opts.strata) == "string" then call(frame, "SetFrameStrata", opts.strata) end
    -- The theme grounds and edges a frame Blizzard did not: see the native block
    -- above for why that is one condition rather than two paths.
    if not (opts.native and template ~= nil) then
        frame.bgTexture = fillBackground(frame, opts.bg)
        if opts.border then
            frame.borderArm = applyThemeBorder(frame, opts.border ~= true and opts.border or nil)
        end
    end
    return frame
end

-- ── 3. UI.Label — text that knows where it came from ────────────────────────
--
-- Declared before UI.Panel, whose title is one. Three trust claims:
--   :SetKey(key, fallback)    a locale-resolved string, TRUSTED, direct to the sink;
--   :SetResolver(fn)          the same for a vocabulary string whose literal key and
--                             fallback live inside `fn` (the shape test_locales reads);
--   :SetUntrusted(s, bytes)   anything off disk: sanitized, or nothing.
-- :Refresh() re-resolves after a locale arrives.
--
-- BOUNDED TEXT: a wrapping or untrusted label carries a `width` or two horizontal
-- anchors (an unbounded FontString runs over the game world; test_ui_widgets lints
-- call sites), and a wrapping label carries a line cap, `opts.maxLines` (default 2).
local DEFAULT_WRAP_LINES = 2

-- One line's height for a region: the client's own reading where it answers, else
-- the theme step's size at the ordinary 1.2 leading.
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

-- A label's methods, shared by every label: each reads its state off the region, so a
-- label carries no closure of its own and keeps none of its build options alive.

-- A refused untrusted value HIDES the cell, so every other setter has to be able to
-- bring it back: a label that once carried an unsanitizable title and is later given a
-- locale string would otherwise render it invisibly.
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

-- The cap is the ADMISSION bound (UI.UNTRUSTED_DEFAULT_BYTES). Latched on what is ON
-- SCREEN, not just the last argument: a recycled cell that drew a number must redraw the
-- same title when it is handed it again.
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

-- EMPTIES the label and forgets what put its text there, so SetUntrusted's latch cannot
-- skip the same string handed over after a clear.
local function labelClear(self)
    self._key, self._fallback, self._resolver = nil, nil, nil
    self._untrusted, self._untrustedBytes, self._untrustedOk = nil, nil, nil
    self._content = nil
    return applyText(self, nil)
end

function UI.Label(parent, opts)
    opts = options(opts) or {}
    local region = createFontString(parent, opts.layer, opts.inherits)
    if not region then return nil end
    applyThemeFont(region, opts.font or "body")
    paintText(region, opts.color or "text.hi")
    call(region, "SetJustifyH", opts.justify or "LEFT")
    if type(opts.width) == "number" then call(region, "SetWidth", opts.width) end
    call(region, "SetWordWrap", opts.wrap and true or false)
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

    if opts.key ~= nil then region:Refresh() end
    return region
end

-- ── 2. UI.Panel — a titled section panel ────────────────────────────────────
function UI.Panel(parent, opts)
    opts = options(opts) or {}
    -- `false` is a real answer for both — a panel inside a panel wants neither a
    -- second ground nor a second edge — so the default is filled in only for `nil`.
    local bg, border = opts.bg, opts.border
    if bg == nil then bg = "bg.panel" end
    if border == nil then border = "line.hard" end
    local frame = UI.Frame(parent, {
        kind = opts.kind, template = opts.template,
        width = opts.width, height = opts.height, point = opts.point,
        bg = bg or nil, border = border or nil,
        level = opts.level, strata = opts.strata,
    })
    if not frame then return nil end
    frame.padding = type(opts.padding) == "number" and opts.padding
        or themeSpace("md", 8)
    if opts.title ~= nil or opts.titleFallback ~= nil then
        -- text.hi, like every other panel heading: a Settings panel's title in
        -- text.mid read as a caption of its own rows rather than as their heading.
        frame.title = UI.Label(frame, {
            key = opts.title, fallback = opts.titleFallback,
            font = "head", color = "text.hi",
            point = { "TOPLEFT", frame, "TOPLEFT", frame.padding, -frame.padding },
        })
    end

    function frame:SetTitle(key, fallback)
        if not self.title then return false end
        return self.title:SetKey(key, fallback)
    end

    return frame
end

-- ── 4. UI.Value — a numeric cell ────────────────────────────────────────────
--
-- Never money: UI.MoneyText is the one money formatter's cell.
function UI.Value(parent, opts)
    opts = options(opts) or {}
    local region = UI.Label(parent, {
        layer = opts.layer, inherits = opts.inherits,
        font = opts.font or "num", color = opts.color or "text.hi",
        justify = opts.justify or "RIGHT", width = opts.width, point = opts.point,
    })
    if not region then return nil end

    -- A refused number renders the muted glyph, never 0: "none" and "unreadable"
    -- are different facts and a player reading a stock column cannot tell them
    -- apart once both say zero.
    function region:SetNumber(value)
        if self._content == "number" and self._value == value then
            return self._valueOk == true
        end
        self._value = value
        self._content = "number"
        self:Revive()
        local number = tonumber(value)
        if number == nil or number ~= number then
            -- The glyph landing is not the CALL succeeding: a caller that read the
            -- return as "the number rendered" would treat a refusal as a value.
            self._valueOk = false
            applyText(self, stateGlyph("muted"))
            ctl.markMuted(self, true)
            return false
        end
        self._valueOk = true
        ctl.markMuted(self, false)
        -- FLOORED, not formatted as-is: this cell renders quantities, and "%d" on a
        -- fraction is a truncation on Lua 5.1 and a raise on later ones, so doing
        -- it here states which of the two we meant.
        return applyText(self, ("%d"):format(math.floor(number)))
    end

    -- The untrusted sibling: a stored filter string, a plan-authored token. Same
    -- route, same fail-closed answer.
    function region:SetRaw(value, maxBytes)
        ctl.markMuted(self, false)
        return self:SetUntrusted(value, maxBytes)
    end

    region.BindCount = ctl.bindCount
    region._inkToken = opts.color or "text.hi"
    region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised

    return region
end

-- ── 5. UI.MoneyText — the one money formatter's one cell ────────────────────
--
-- Two modes over BBB:FormatMoneyIcons' one string: "line" (as every money line) and
-- "table" through UI.CompactMoney (gold grouped, icons at the number face, lower coins
-- padded so a column lines up). Full precision always: an omitted denomination
-- decides an undercut.

-- The coin escape's size fields as Bridge's `coin` writes them, with the space after
-- every coin but the last: one pattern, so one gsub per re-render.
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

-- Group the leading gold digits with the client's separator (Constants.lua's grouping
-- rule): "1.234" on German, "1234" on French, "1,234" where the client publishes none.
local function groupGold(text)
    if type(BBB.GroupDigits) ~= "function" then return text end
    return BBB.GroupDigits(text)
end

-- A one-digit silver or copper count that FOLLOWS a higher coin: the escape that
-- closed the coin before it, the digit, and the next coin's own escape.
local LONE_LOWER_DIGIT = "|t(%d)|TInterface\\MoneyFrame\\"
local PADDED_LOWER_DIGIT = "|t0%1|TInterface\\MoneyFrame\\"

-- The table form of a line-form money string, or nil for a nil/non-string input; a
-- string with no coin escape comes back unchanged. PADDED so the coins line up down a
-- column: a silver or copper count after a higher coin takes two digits ("8g 05s
-- 00c"); the leading denomination never does, and no digit is dropped. `unpadded`
-- keeps the short spelling for a lone figure.
function UI.CompactMoney(text, size, unpadded)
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
    -- Only a gold figure of four digits or more has anything to group, and the
    -- leading run is the gold whenever a gold coin is present.
    if out:find("^%d%d%d%d") and out:find("GoldIcon", 1, true) then
        out = groupGold(out)
    end
    return out
end

-- The one money column width, MEASURED: the worst case a column must hold,
-- 99,999g 99s 99c, rendered in table form on a probe wearing the number face, plus
-- sm of room on each side, never under 96. Measured once and cached; a scale
-- broadcast drops the cache, because the legibility floor may have raised the face.
UI.MONEY_COLUMN_FLOOR = 96
local WORST_CASE_COPPER = 999999999
local moneyColumnWidth = nil
local moneyProbe = nil
-- The face the cached width was measured in, as the probe wore it.
local moneyFacePath, moneyFaceSize = nil, nil

-- The listener that drops the cache, held here so the weak-keyed broadcast registry
-- does not collect it.
local moneyWidthListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "scale" then moneyColumnWidth = nil end
    end,
}

-- The probe's face as the client dresses it NOW, read without allocating. The probe
-- is dressed through the theme, and a broadcast re-dresses every dressed region
-- BEFORE it tells any listener, so this has moved by the time a listener asks.
local function moneyProbeFace()
    if not moneyProbe or type(moneyProbe.GetFont) ~= "function" then return nil, nil end
    local ok, path, size = pcall(moneyProbe.GetFont, moneyProbe)
    if not ok then return nil, nil end
    return path, size
end

function UI.MoneyColumnWidth()
    -- THE CACHE ANSWERS ONLY FOR THE FACE IT WAS MEASURED IN. Listeners hear a
    -- broadcast in no particular order, so one that re-lays itself (a list, a
    -- dashboard block) could ask before the listener above had dropped the cache,
    -- and lay itself out at the old face's width for the rest of the session.
    if moneyColumnWidth ~= nil then
        local path, size = moneyProbeFace()
        if path == moneyFacePath and size == moneyFaceSize then return moneyColumnWidth end
        moneyColumnWidth = nil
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
    applyText(moneyProbe, UI.CompactMoney(line))
    local measured = UI.TextWidth(moneyProbe, 0) + 2 * themeSpace("sm", 4)
    local width = math.ceil(measured)
    if width < floorWidth then width = floorWidth end
    moneyColumnWidth = width
    moneyFacePath, moneyFaceSize = moneyProbeFace()
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(moneyWidthListener) end
    return width
end

-- The string a money region draws for `copper`, or nil for a refused amount:
-- FormatMoneyIcons, else FormatMoney, which is also the VALIDATOR (nil means refused,
-- so the muted glyph is right rather than a zero). Table mode gets the table form.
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
        text = UI.CompactMoney(text, nil, region._unpadded) or text
    end
    return text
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
    -- Table money pads its silver and copper (UI.CompactMoney) so a column of them
    -- lines up; `pad = false` keeps a lone figure's short spelling.
    region._unpadded = opts.pad == false or nil

    -- The figure through ctl.moneyString, or the muted glyph for a refused amount.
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
            applyText(self, stateGlyph("muted"))
            ctl.markMuted(self, true)
            return false
        end
        self._copperOk = true
        ctl.markMuted(self, false)
        return applyText(self, text)
    end

    -- A SIGNED amount (a craft's profit can be a loss): the magnitude through the
    -- formatter after a minus, composed and written ONCE. The minus carries the sign on
    -- every ground; a caller on a panel ground may add a hue (Theme's rule L2).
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
            applyText(self, stateGlyph("muted"))
            ctl.markMuted(self, true)
            return false
        end
        self._copperOk = true
        ctl.markMuted(self, false)
        return applyText(self, "-" .. text)
    end

    function region:MoneyMode() return self._moneyMode end

    region.BindCopper = ctl.bindCopper
    region._inkToken = opts.color or "text.hi"
    region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised

    return region
end

-- ── 5a. The allocation-free binders ─────────────────────────────────────────
--
-- For a list that repaints hundreds of figures a second: each draws through
-- applyFormatted, a constant format and integer arguments, so a changed value costs no
-- string. Each latches like its sibling setter, and each falls back to that setter's
-- string where the client publishes no SetFormattedText. Padding and grouping use the
-- precision form (`%.2d`), the one the client's own frames exercise.

-- The muted glyph, read once: Theme.state builds a table per call, and a binder draws it
-- for every refused figure a scroll reveals.
function ctl.mutedGlyph()
    local glyph = ctl.mutedGlyphText
    if glyph == nil then
        glyph = stateGlyph("muted")
        ctl.mutedGlyphText = glyph
    end
    return glyph
end

-- THE MUTED INK of a figure cell (UI.Value, UI.MoneyText): the glyph a refused figure
-- draws takes the muted state's text.low (rule L2: the glyph carries the state's hue),
-- and the next figure takes the cell's own colour back. Rule L1 lifts a low ink to
-- text.mid while the row under the cell is raised (UI.List calls SetRaised). Only the
-- change into or out of the glyph paints, so a hue a caller laid on a figure stands.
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

-- region:SetInk(token): the cell's own colour, for a pooled cell a list dresses for the
-- column it serves now.
function ctl.cellSetInk(self, token)
    self._inkToken = type(token) == "string" and token or "text.hi"
    return paintText(self, ctl.cellInk(self))
end

-- region:SetRaised(raised): the row under the cell is hovered or selected (rule L1).
function ctl.cellSetRaised(self, raised)
    raised = raised and true or nil
    if self._raised == raised then return false end
    self._raised = raised
    if self._muted or self._inkToken == "text.low" then paintText(self, ctl.cellInk(self)) end
    return true
end

-- BindCopper's format strings for the number face's size and the client's digit-group
-- separator: UI.CompactMoney(FormatMoneyIcons(c)) byte for byte, as five shapes (copper
-- only, a silver lead, gold under a thousand, gold grouped once, gold grouped twice), each
-- padded for a column and in UI.CompactMoney's short spelling. An empty separator groups
-- nothing, so every gold figure takes the first gold shape. Rebuilt when the separator
-- moves and on every theme broadcast (a scale may raise the number face); a list that
-- re-binds before this listener hears the broadcast keeps the old size until it next does.
ctl.MAX_COPPER = 10 ^ 12

function ctl.moneyFormatSet()
    local separator = BBB.DigitGroupSeparator()
    local set = ctl.moneyFormats
    if set ~= nil and set.separator == separator then return set end
    local px = math.floor(numberFaceSize())
    local function coinTail(denomination)
        return ("|TInterface\\MoneyFrame\\UI-%sIcon:%d:%d:2:0|t"):format(denomination, px, px)
    end
    local gold, silver, copper = coinTail("Gold"), coinTail("Silver"), coinTail("Copper")
    local group = separator:gsub("%%", "%%%%") .. "%.3d"
    local function shapes(lower)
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
        padded = shapes("%.2d"), short = shapes("%d") }
    ctl.moneyFormats = set
    return set
end

-- region:BindCopper(copper) on UI.MoneyText's table mode: the figure SetCopper draws, or
-- the muted glyph for what FormatMoney refuses; answers true when a figure drew. Line
-- money, an icon-less cell and a client with no formatted setter take SetCopper itself.
function ctl.bindCopper(self, copper)
    if self._moneyMode ~= "table" or not self._icons
        or type(BBB.FormatMoneyIcons) ~= "function" or type(BBB.GroupDigits) ~= "function"
        or type(BBB.DigitGroupSeparator) ~= "function" then
        return self:SetCopper(copper)
    end
    local set = ctl.moneyFormatSet()
    if self._content == "boundMoney" and self._copper == copper and self._moneySet == set then
        return self._copperOk == true
    end
    self:Revive()
    local n = tonumber(copper)
    if n == nil or n ~= n or n < 0 or n > ctl.MAX_COPPER then
        self._content, self._copper, self._moneySet, self._copperOk =
            "boundMoney", copper, set, false
        applyText(self, ctl.mutedGlyph())
        ctl.markMuted(self, true)
        return false
    end
    ctl.markMuted(self, false)
    n = math.floor(n)
    local g = math.floor(n / 10000)
    local s = math.floor((n % 10000) / 100)
    local c = n % 100
    local shape = self._unpadded and set.short or set.padded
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

-- BindCount's formats per separator: up to three groups after the first, which covers
-- every count the client's 32-bit `%d` can print.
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

-- region:BindCount(n) on UI.Value: a count, floored, digit-grouped as BBB.GroupDigits
-- groups it; the muted glyph for anything that is not a count the client can print.
function ctl.bindCount(self, value)
    local set = ctl.countFormatSet()
    if self._content == "count" and self._value == value and self._countSet == set then
        return self._valueOk == true
    end
    self:Revive()
    local n = tonumber(value)
    if n == nil or n ~= n or n < 0 or n >= ctl.COUNT_LIMIT then
        self._content, self._value, self._countSet, self._valueOk = "count", value, set, false
        applyText(self, ctl.mutedGlyph())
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

-- The words an unnamed row draws, "Item %d" through the client's formatter: the locale
-- value is admitted only while it holds exactly one conversion and that one is `%d`, so
-- a translation cannot hand the formatter a shape its numeric argument does not fit.
-- Re-checked only when the value changes (a locale does not change within a session).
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

-- The binders' caches follow every theme broadcast. Held here, since the registry is weak.
ctl.binderListener = {
    OnThemeChanged = function()
        ctl.moneyFormats, ctl.mutedGlyphText = nil, nil
        ctl.qualityInks = {}
    end,
}
if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(ctl.binderListener) end

-- ── 21. UI.AttachTooltip — the shared hover ─────────────────────────────────
--
-- Declared here because UI.Button takes it at build time. AuctionTab.lua's
-- attachTooltip shape: `reasonFn` is a FUNCTION, so a greyed control explains its
-- state, and the dismissal is OURS-ONLY (the shared GameTooltip may carry another
-- addon's content). Three registers, each a palette token (Theme.lua tip.*): the head
-- in gold, the body in white, the reason in the warn hue; the literals below are the
-- floor without a theme.
ctl.TIP_HEAD = { 1, 0.82, 0 }
ctl.TIP_BODY = { 1, 1, 1 }
ctl.TIP_REASON = { 0.878, 0.639, 0.243 }

function ctl.tipColor(token, floor)
    local r, g, b = themeColor(token)
    if r == nil then return floor[1], floor[2], floor[3] end
    return r, g, b
end

-- A reason drawn as a tooltip's own line opens on a capital (the shared reasons are
-- fragments spliced after "because"). Raised at the draw: ASCII, Latin-1 accented
-- (U+00E0..U+00FE but U+00F7) and Cyrillic (U+0430..U+044F, U+0451); anything else, an
-- escape included, is left as it was.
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

-- Published for a surface that draws a spliced fragment as a line of its own (a
-- reason under a bar's title, a state line built from a shared clause): the same
-- raise the tooltip does, so no surface keeps a copy of the three alphabets. A
-- non-string answers nil; an empty string comes back empty.
function UI.OpenOnCapital(text)
    if type(text) ~= "string" then return nil end
    return ctl.openOnCapital(text)
end

local function drawTooltip(tip, owner, caption, body, reasonFn)
    tip:SetOwner(owner, "ANCHOR_RIGHT")
    if type(caption) == "string" and caption ~= "" then
        local r, g, b = ctl.tipColor("tip.head", ctl.TIP_HEAD)
        tip:AddLine(caption, r, g, b)
    end
    if type(body) == "string" and body ~= "" then
        local r, g, b = ctl.tipColor("tip.body", ctl.TIP_BODY)
        tip:AddLine(body, r, g, b, true)
    end
    local why = reasonFn and reasonFn()
    if type(why) == "string" and why ~= "" then
        local r, g, b = ctl.tipColor("tip.reason", ctl.TIP_REASON)
        tip:AddLine(ctl.openOnCapital(why), r, g, b, true)
    end
    tip:Show()
end

-- The client's own fade where the tooltip has one (D5): it ends hidden.
local function hideOurTooltip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        if ok and current ~= nil and current ~= owner then return end
    end
    if type(tip.FadeOut) == "function" and pcall(tip.FadeOut, tip) then return end
    pcall(tip.Hide, tip)
end

function UI.AttachTooltip(frame, opts)
    opts = options(opts)
    if type(frame) ~= "table" or not opts then return false end
    local wire = frame.HookScript or frame.SetScript
    if type(wire) ~= "function" then return false end
    local caption = opts.caption
    local captionKey, captionFallback = opts.captionKey, opts.captionFallback
    -- The head resolves PER HOVER, like the reason does: a control whose caption
    -- moved (a tab that changed, a dropdown that selected) would otherwise carry a
    -- tooltip titled with the word it wore when it was built.
    local captionFn = type(opts.captionFn) == "function" and opts.captionFn or nil
    local bodyKey, bodyFallback = opts.bodyKey, opts.bodyFallback
    -- The body as a RESOLVER, for a caller whose body is its own sentence (the
    -- launcher's two hints): the (key, fallback) pair above is a shape the locale
    -- scanner cannot read at a call site, a resolver holding its literal key is.
    local bodyFn = type(opts.bodyFn) == "function" and opts.bodyFn or nil
    local reasonFn = type(opts.reasonFn) == "function" and opts.reasonFn or nil
    -- A hover that exists only to say why a control is greyed: it draws nothing
    -- while the reason resolver has nothing to say, where a tooltip would only repeat
    -- the caption the player is already pointing at.
    local reasonOnly = opts.reasonOnly == true and reasonFn ~= nil
    local ok = pcall(wire, frame, "OnEnter", function(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.SetOwner) ~= "function" or type(tip.AddLine) ~= "function"
            or type(tip.Show) ~= "function" then
            return
        end
        if reasonOnly then
            local fine, why = pcall(reasonFn)
            if not fine or type(why) ~= "string" or why == "" then return end
        end
        local head = caption
        if head == nil and captionFn ~= nil then
            local resolved, text = pcall(captionFn)
            if resolved and type(text) == "string" then head = text end
        end
        if head == nil and captionKey ~= nil then
            head = label(captionKey, captionFallback)
        end
        local body
        if bodyFn ~= nil then
            local resolved, text = pcall(bodyFn)
            if resolved and type(text) == "string" then body = text end
        end
        if body == nil and (bodyKey ~= nil or bodyFallback ~= nil) then
            body = label(bodyKey, bodyFallback)
        end
        pcall(drawTooltip, tip, self, head, body, reasonFn)
    end)
    if not ok then return false end
    return (pcall(wire, frame, "OnLeave", hideOurTooltip))
end

-- ── 6. UI.Button — a caption, a click, and a reason when it cannot ──────────
--
-- The five kinds are FILLS AND EDGES, not behaviours: primary the accent, danger the
-- danger fill, secondary the raised ground, ghost an outline, flat neither (a row or a
-- word that shows only the hover ground). `danger.fill`, not the `danger` state hue,
-- which fails the caption's contrast floor. The secondary's ground is bg.hover, a step
-- under bg.active, so a pressable block and a SELECTED one (bg.active and its accent
-- mark) never wear the same fill.
local BUTTON_FILL = {
    primary = "accent",
    secondary = "bg.hover",
    danger = "danger.fill",
    ghost = nil,
    flat = nil,
}

local BUTTON_TEXT = {
    primary = "accent.text",
    secondary = "text.hi",
    danger = "text.hi",
    ghost = "text.mid",
    flat = "text.mid",
}

-- The kinds a caller may name. A table of its own because two of them have no fill,
-- and BUTTON_FILL[kind] ~= nil cannot tell "no fill" from "no such kind".
ctl.KINDS = { primary = true, secondary = true, danger = true, ghost = true,
    flat = true }

-- THE EDGE, per kind, at rest and greyed: one pixel on every kind but flat, the
-- primary's in the pressed accent and the secondary's and ghost's in `edge.press`, an
-- edge that still shows on the secondary's own ground. Greyed, every filled kind steps
-- down to `fill.disabled` with `text.disabled` (rule L1's floor); the primary keeps a
-- muted gold edge so its slot stays recognisable.
ctl.EDGE = {
    primary = "edge.primary",
    secondary = "edge.press",
    danger = "line.hard",
    ghost = "edge.press",
}

ctl.EDGE_OFF = {
    primary = "accent.muted",
    secondary = "line.hard",
    danger = "line.hard",
    ghost = "line.soft",
    -- A flat press has no edge of its own; one a field wears (a dropdown) fades.
    flat = "line.soft",
}

ctl.OFF_FILL = "fill.disabled"
ctl.OFF_TEXT = "text.disabled"
ctl.OFF_ALPHA = 0.7

-- THE HOVER GROUND, per kind: a texture on BACKGROUND (the client's HIGHLIGHT layer
-- would draw over the caption). Every hover LIFTS: the primary takes a text.hi veil
-- (its dark caption gains contrast), the danger fill its own lighter step (a veil would
-- wash its light caption under the floor), the secondary steps up to bg.active, ghost
-- and flat take bg.hover. `sublevel`: a filled kind's hover sits over its fill (1); a
-- ghost's goes UNDER (-2) the selection marks its callers draw at 0, so a selected row
-- under the pointer keeps both.
local BUTTON_HOVER = {
    primary = { token = "text.hi", alpha = 0.20, sublevel = 1 },
    secondary = { token = "bg.active", sublevel = 1 },
    danger = { token = "danger.hover", sublevel = 1 },
    ghost = { token = "bg.hover", sublevel = -2 },
    flat = { token = "bg.hover", sublevel = -2 },
}

-- THE PRESSED GROUND, shown only while the mouse is down on an offered press, so every
-- kind reads differently held than hovered: the primary's pressed accent and the danger
-- fill's darker step over their hover, the secondary sinking a step under its rest
-- ground, and bg.active under a ghost's or flat's marks.
ctl.PRESS = {
    primary = { token = "accent.dim", sublevel = 2 },
    secondary = { token = "bg.row", sublevel = 2 },
    danger = { token = "danger.press", sublevel = 2 },
    ghost = { token = "bg.active", sublevel = -1 },
    flat = { token = "bg.active", sublevel = -1 },
}

-- A press's hover ground comes up over this long (D5) and goes at once on the way out;
-- a list or a state view opening comes up over the second.
ctl.HOVER_FADE_SECONDS = 0.10
ctl.OPEN_FADE_SECONDS = 0.12

-- An alpha fade-in from 0 for `region`, built once and played by the caller; nil where
-- the client makes no animation group, which leaves the region to appear at once.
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

-- Play `region`'s fade from the start where it has one, without showing it.
function ctl.playFade(region)
    local fade = region._fade
    if fade == nil then return end
    call(fade, "Stop")
    call(fade, "Play")
end

-- Show `region` through its fade where it has one.
function ctl.showFaded(region)
    call(region, "Show")
    ctl.playFade(region)
end

function ctl.hideFaded(region)
    local fade = region._fade
    if fade ~= nil then call(fade, "Stop") end
    call(region, "Hide")
end

-- Whether a press answers a click now: one that does not offers neither hover nor
-- press (a declared-unsortable list header). Read at the pointer, not at build, since a
-- click can be bound or taken away later.
function ctl.clickable(button)
    local ok, click = call(button, "GetScript", "OnClick")
    return ok and click ~= nil
end

-- Shared by every button. The press offset is written only when it changes.
local function buttonHoverEnter(self)
    local clickable = ctl.clickable(self)
    if self._pressMoves ~= clickable then
        self._pressMoves = clickable
        call(self, "SetPushedTextOffset", clickable and 1 or 0, clickable and -1 or 0)
    end
    local ground = self.hoverTexture
    if ground ~= nil and clickable and self:IsUIEnabled() then ctl.showFaded(ground) end
end

local function buttonHoverLeave(self)
    local ground = self.hoverTexture
    if ground ~= nil then ctl.hideFaded(ground) end
    if self.pressTexture ~= nil then call(self.pressTexture, "Hide") end
end

function ctl.pressDown(self)
    local ground = self.pressTexture
    if ground == nil or self._pressToken == nil then return end
    if ctl.clickable(self) and self:IsUIEnabled() then call(ground, "Show") end
end

function ctl.pressUp(self)
    if self.pressTexture ~= nil then call(self.pressTexture, "Hide") end
end

-- A ground of the button's own on BACKGROUND at `sublevel`, hidden. Where a client
-- drew by creation order instead, the order agrees: made after the fill and before any
-- mark a caller adds.
function ctl.stateGround(frame, token, alpha, sublevel)
    local texture = createTexture(frame, "BACKGROUND")
    if not texture then return nil end
    call(texture, "SetDrawLayer", "BACKGROUND", sublevel)
    call(texture, "SetAllPoints", frame)
    if token ~= nil then paintTexture(texture, token, alpha) end
    call(texture, "Hide")
    return texture
end

local function hoverGround(frame, kind)
    local shape = BUTTON_HOVER[kind]
    if shape == nil then return nil end
    local texture = ctl.stateGround(frame, shape.token, shape.alpha, shape.sublevel)
    if not texture then return nil end
    texture._fade = ctl.fadeIn(texture, ctl.HOVER_FADE_SECONDS)
    -- Every kind gets a pressed ground, so a press re-kinded to the primary has one; a
    -- kind with none leaves it unpainted and never shows it.
    local press = ctl.PRESS[kind]
    frame._pressToken = press and press.token or nil
    frame.pressTexture = ctl.stateGround(frame, frame._pressToken, nil,
        press and press.sublevel or ctl.PRESS.primary.sublevel)
    local wire = type(frame.HookScript) == "function" and "HookScript" or "SetScript"
    call(frame, wire, "OnEnter", buttonHoverEnter)
    call(frame, wire, "OnLeave", buttonHoverLeave)
    call(frame, wire, "OnMouseDown", ctl.pressDown)
    call(frame, wire, "OnMouseUp", ctl.pressUp)
    return texture
end

local DEFAULT_BUTTON_HEIGHT = 22

-- A press sized to its own word (`opts.fit`): the caption's measured ink plus `lg` on
-- each side, never under the floor.
UI.BUTTON_FIT_FLOOR = 64

-- THE ONE TEXT INSET of every field and every off-centre caption (A3): an edit box's,
-- a search box's, a money box's, a dropdown's and a press's words all start `md` in.
function ctl.fieldInset()
    return themeSpace("md", 8)
end

-- A caption aligned off the centre (`opts.justify`), kept inside the press by the
-- field inset on both sides, plus `opts.captionRight` on the right where something
-- else of the button's own sits there (a dropdown's disclosure mark).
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
    -- BEFORE anything is measured or written: a template rung's own OnShow/OnEvent
    -- would re-size the button Blizzard's way on its next show.
    if template ~= nil then clearTemplateScripts(frame) end
    local kind = (type(opts.kind) == "string" and ctl.KINDS[opts.kind]) and opts.kind
        or "secondary"
    frame._kind = kind
    -- A NATIVE button keeps the template's own height unless the caller states one:
    -- Blizzard's tab and panel buttons carry their art's height (32 for the tab
    -- family, 22 for UIPanelButtonTemplate) and forcing this toolkit's 22 onto a 32px
    -- tab crops the art rather than resizing it.
    local native = opts.native == true and template ~= nil
    frame._native = native
    -- `opts.size` names one of the theme's control heights (sm 20, md 22, lg 24) for a
    -- caller that has no literal of its own; a stated height still wins.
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
    -- The caption's own register, for a press that is a row of content rather than a
    -- command (a check row's words, a menu row): a palette token and a font token,
    -- each defaulting to the kind's.
    frame._textToken = (type(opts.textColor) == "string" and opts.textColor)
        or BUTTON_TEXT[kind] or "text.hi"
    frame._font = type(opts.font) == "string" and opts.font or "body"
    if not native then
        frame.bgTexture = fillBackground(frame, BUTTON_FILL[kind])
        frame.hoverTexture = hoverGround(frame, kind)
        -- `border = false` is the opt-in for a row a caller grounds itself (a
        -- Dashboard character row, a To do line): rows get no border (spec 1.3).
        local edge = ctl.EDGE[kind]
        if opts.border ~= false and edge ~= nil then
            frame._edge = edge
            frame.borderArm = applyThemeBorder(frame, edge)
        end
        -- The press: the caption moves one unit down and right while the button is
        -- held, as every client button's does, until a hover finds no click to offer
        -- (buttonHoverEnter). A native template states its own.
        call(frame, "SetPushedTextOffset", 1, -1)
        frame._pressMoves = true
    end

    -- The caption region, if this client's button template gave it one. GetFontString
    -- is the client's own accessor; a button without one keeps the click and loses
    -- the word, which is a degraded button rather than an absent one.
    local caption = nil
    if type(frame.GetFontString) == "function" then
        local ok, region = pcall(frame.GetFontString, frame)
        if ok and type(region) == "table" then caption = region end
    end
    -- A NATIVE caption keeps the template's own font object and its own colours.
    -- Blizzard's tab art is drawn for its own gold-on-parchment text; repainting it in
    -- this theme's greys is the same mistake as painting our fill over the art.
    if caption and not native then
        applyThemeFont(caption, frame._font)
        paintText(caption, frame._textToken)
        ctl.placeCaption(frame, caption)
    end
    frame.caption = caption

    -- A template-less Button has NO caption region (GetFontString answers nil and
    -- SetText renders nothing), so the button makes one the first time it has a word,
    -- on demand because a caption can arrive later (the confirm surfaces' SetCaption).
    -- Registered through the client's SetFontString so SetText, GetText, the tooltip and
    -- the greyed repaint keep one route; `_ownCaption` is the arm for a client with no
    -- setter, where the word is written to the region directly.
    local function ensureCaption()
        if frame.caption ~= nil then return frame.caption end
        local region = createFontString(frame, "OVERLAY", nil)
        if region == nil then return nil end
        call(region, "SetJustifyH", "CENTER")
        call(region, "SetWordWrap", false)
        call(region, "SetPoint", "CENTER", frame, "CENTER", 0, 0)
        ctl.placeCaption(frame, region)
        -- A native button reached here only because its template published no font
        -- string at all, so there is no Blizzard font to preserve and the theme's is
        -- better than none. A caption made while the press is greyed (a confirm
        -- stage's word arriving after its SetUIEnabled) is made greyed.
        applyThemeFont(region, frame._font)
        paintText(region, frame._uiEnabled == false and ctl.OFF_TEXT or frame._textToken)
        if not call(frame, "SetFontString", region) then
            frame._ownCaption = region
        end
        frame.caption = region
        return region
    end

    -- Published because the confirm machinery (UI/Confirm.lua) writes a caption through
    -- `applyText` directly rather than through `Refresh` — it swaps the word per
    -- stage from its own state table — and a button whose word arrives that way needs
    -- the same region as one that declared it here.
    function frame:EnsureCaption()
        if self.caption ~= nil then return self.caption end
        return ensureCaption()
    end

    frame._key, frame._fallback = opts.key, opts.fallback
    frame._captionId = opts.caption

    -- Captions first, columns second: a header BUTTON is a real shape (a sortable
    -- column head) and shares the id space, but a button asking for "ACTION" means
    -- the caption before it means the column.
    function frame:Refresh()
        local text
        if self._captionId ~= nil then
            text = UI.ButtonCaption(self._captionId) or UI.ColumnLabel(self._captionId)
        end
        if text == nil and self._key ~= nil then
            text = label(self._key, self._fallback)
        end
        -- A caller's own resolver (`SetWords`), for a caption that carries a figure:
        -- resolved here, at call time, and written through the same one sink. A
        -- resolver that raises or answers a non-string declares no word.
        if text == nil and self._wordsFn ~= nil then
            local ok, resolved = pcall(self._wordsFn)
            if ok and type(resolved) == "string" then text = resolved end
        end
        -- A word OFF DISK or from the client (a character's name, a profession, a
        -- list name): the one sanitized route, and a refusal draws no word rather
        -- than the raw value. The press itself stays on screen: it is a control.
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
        -- NO WORD DECLARED MEANS NO WORD DRAWN, cleared through the same sink: a caption
        -- told it has none (the close control over Blizzard's own X glyph) must not
        -- keep its old string. A button with no caption region is left untouched.
        if text == nil then
            if self.caption ~= nil then
                applyText(self, nil)
                if self._ownCaption ~= nil then applyText(self._ownCaption, nil) end
            end
            return false
        end
        ensureCaption()
        local placed = applyText(self, text)
        -- The degraded arm: a client with no `SetFontString` never joined our region
        -- to the button, so the word has to be written to the region as well or the
        -- button renders the same empty box this branch exists to prevent.
        if self._ownCaption ~= nil then
            placed = applyText(self._ownCaption, text)
        end
        if self._fit then self:FitWidth() end
        return placed
    end

    -- The width this press needs for the word it carries now: the caption's measured
    -- ink plus `lg` each side (plus the room a right-hand mark reserves), never under
    -- the floor. A `fit` press takes it on every caption change; any caller may ask.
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

    -- The caption as an UNTRUSTED string (UI.Label:SetUntrusted's claim, for a press):
    -- sanitized on every Refresh, or no word at all.
    function frame:SetUntrusted(value, maxBytes)
        self._captionId, self._key, self._fallback, self._wordsFn = nil, nil, nil, nil
        self._untrustedText, self._untrustedBytes = value, maxBytes
        if value == nil then self._untrustedText = nil end
        return self:Refresh()
    end

    -- The words as a RESOLVER the caller owns, for a caption that carries a count
    -- ("Clear 2 older rows"): a key's own translation would render its "%d". The
    -- resolver is the caller's literal key-and-fallback call, so the locale scanner
    -- reads it where it is written, and every Refresh resolves it again.
    function frame:SetWords(fn)
        self._captionId, self._key, self._fallback = nil, nil, nil
        self._untrustedText, self._untrustedBytes = nil, nil
        self._wordsFn = type(fn) == "function" and fn or nil
        return self:Refresh()
    end

    -- ENABLED and REASONED are one state, not two: a control that greys without
    -- saying why is the silence invariant 9 forbids. SetReason takes either a
    -- vocabulary id or a (key, fallback) pair, so a caller with its own sentence is
    -- not forced through the shared list.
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

    -- The reason as a STRING, resolved now; the tooltip gets it as a function so the
    -- hover reads the current state.
    function frame:Reason()
        if self._reasonId ~= nil then return UI.ReasonText(self._reasonId) end
        if self._reasonKey ~= nil then
            return label(self._reasonKey, self._reasonFallback)
        end
        return nil
    end

    -- NOT named SetEnabled: modern clients publish Button:SetEnabled themselves, and
    -- shadowing a client method on a frame Blizzard's own code can reach is how an
    -- addon ends up debugging somebody else's call site. Enable/Disable underneath
    -- are the client's, and they are not shadowed.
    function frame:SetUIEnabled(enabled)
        enabled = enabled and true or false
        self._uiEnabled = enabled
        if enabled then
            call(self, "Enable")
            self._reasonId, self._reasonKey = nil, nil
        else
            call(self, "Disable")
            -- Greyed under the pointer: the hover and press grounds go with the offer.
            if self.hoverTexture ~= nil then ctl.hideFaded(self.hoverTexture) end
            if self.pressTexture ~= nil then call(self.pressTexture, "Hide") end
        end
        -- A NATIVE button greys itself (its template's disabled font and textures,
        -- swapped in by Disable): the theme's greys would paint over the client's art.
        if self._native then return enabled end
        if self.caption then
            paintText(self.caption, enabled and self._textToken or ctl.OFF_TEXT)
        end
        -- Marks drawn from the palette (a stepper's minus and plus, a dropdown's
        -- disclosure) are the caption's ink and grey with it.
        local marks = self._marks
        if marks ~= nil then
            local token = enabled and (self._markToken or self._textToken) or ctl.OFF_TEXT
            for i = 1, #marks do ctl.inkMark(marks[i], token) end
        end
        -- The ground and the edge follow the state (ctl.EDGE). Latched: the confirm
        -- machinery calls this on every stage.
        if self._groundEnabled ~= enabled then
            self._groundEnabled = enabled
            local fill = BUTTON_FILL[self._kind]
            if self.bgTexture ~= nil and fill ~= nil then
                paintTexture(self.bgTexture, enabled and fill or ctl.OFF_FILL)
            end
            -- A dead ghost or flat press has no ground to step down to, so the whole
            -- press recedes: its text.disabled caption alone sits too near its live
            -- text.mid.
            if fill == nil then call(self, "SetAlpha", enabled and 1 or ctl.OFF_ALPHA) end
            if self._edge ~= nil then
                ctl.paintBorder(self, enabled and self._edge
                    or (ctl.EDGE_OFF[self._kind] or self._edge))
            end
        end
        return enabled
    end

    function frame:IsUIEnabled()
        return self._uiEnabled ~= false
    end

    -- THE KIND, CHANGED IN PLACE (fill, hover, edge and caption ink) on the same press,
    -- so a surface whose leading action moves re-kinds one button instead of keeping a
    -- hidden twin. Painted for the state the press is in. Between the FILLED kinds
    -- only: a ghost, flat or native press answers false and changes nothing.
    function frame:SetKind(nextKind)
        if type(nextKind) ~= "string" or not ctl.KINDS[nextKind] then return false end
        if self._kind == nextKind then return true end
        local fill = BUTTON_FILL[nextKind]
        if self._native or self.bgTexture == nil or fill == nil then return false end
        local was = self._kind
        self._kind = nextKind
        local enabled = self._uiEnabled ~= false
        paintTexture(self.bgTexture, enabled and fill or ctl.OFF_FILL)
        local hover = BUTTON_HOVER[nextKind]
        if self.hoverTexture ~= nil and hover ~= nil then
            paintTexture(self.hoverTexture, hover.token, hover.alpha)
        end
        local press = ctl.PRESS[nextKind]
        self._pressToken = press and press.token or nil
        if self.pressTexture ~= nil then
            call(self.pressTexture, "Hide")
            if press ~= nil then
                paintTexture(self.pressTexture, press.token)
            else
                ctl.clearPaint(self.pressTexture)
            end
        end
        if self._edge ~= nil then
            self._edge = ctl.EDGE[nextKind] or self._edge
            ctl.paintBorder(self, enabled and self._edge
                or (ctl.EDGE_OFF[nextKind] or self._edge))
        end
        -- The caption's ink follows the kind unless the caller named its own.
        if self._textToken == (BUTTON_TEXT[was] or "text.hi") then
            self._textToken = BUTTON_TEXT[nextKind] or "text.hi"
        end
        if self.caption then
            paintText(self.caption, enabled and self._textToken or ctl.OFF_TEXT)
        end
        local marks = self._marks
        if marks ~= nil and self._markToken == nil then
            local token = enabled and self._textToken or ctl.OFF_TEXT
            for i = 1, #marks do ctl.inkMark(marks[i], token) end
        end
        return true
    end

    function frame:Kind() return self._kind end

    if type(opts.onClick) == "function" then
        call(frame, "SetScript", "OnClick", function(self, ...)
            -- A disabled button still receives motion scripts on some templates, so
            -- the enabled state is re-read at click time rather than trusted to the
            -- client's own disable.
            if not self:IsUIEnabled() then return end
            return opts.onClick(self, ...)
        end)
    end

    -- A GREYED BUTTON SAYS WHY ON HOVER, whoever built it: the client fires no OnEnter
    -- on a disabled button unless asked, so every button asks, and one built without a
    -- tooltip of its own still states its reason while greyed (nothing while offered).
    call(frame, "SetMotionScriptsWhileDisabled", true)
    if type(UI.AttachTooltip) == "function" then
        local tooltip = {
            captionFn = function() return frame:GetText() end,
            reasonFn = function() return frame:Reason() end,
        }
        if opts.tooltipKey ~= nil or opts.tooltipFallback ~= nil then
            tooltip.bodyKey, tooltip.bodyFallback = opts.tooltipKey, opts.tooltipFallback
        else
            tooltip.reasonOnly = true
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

-- ── UI.Glyph — one mark from the addon's own atlas (D6) ─────────────────────
--
-- A texture showing `name` (Theme.glyph) `size` units square at a whole number of the
-- parent's pixels, tinted with a palette token and registered for the live repaint.
-- nil where the atlas has no such name or the client refused the file: every caller
-- keeps the text or the palette bars it drew before as its fallback.
-- opts: size (12), token, alpha, layer ("ARTWORK"), point.
ctl.GLYPH_UNITS = 12
ctl.glyphCells = {}

-- The atlas cell for `name`, read once per name: Theme.glyph builds a table per call,
-- and a list rebinding a status must not.
function ctl.glyphCell(name)
    if type(name) ~= "string" then return nil end
    local cell = ctl.glyphCells[name]
    if cell ~= nil then return cell or nil end
    local theme = themeTable()
    local ok, found = false, nil
    if theme and type(theme.glyph) == "function" then ok, found = pcall(theme.glyph, name) end
    cell = (ok and type(found) == "table" and type(found.path) == "string") and found or false
    ctl.glyphCells[name] = cell
    return cell or nil
end

-- Point `texture` at `name`'s cell and show it, or hide it where there is none; latched
-- on the name, so a rebind to the same mark costs one comparison. Answers whether a
-- glyph shows.
function ctl.setGlyph(texture, name)
    if texture._glyphName == name then return texture._glyphShown == true end
    texture._glyphName = name
    local cell = ctl.glyphCell(name)
    local shown = false
    if cell ~= nil then
        if texture._glyphPath ~= cell.path then
            local ok, result = call(texture, "SetTexture", cell.path)
            if ok and result ~= false then texture._glyphPath = cell.path end
        end
        shown = texture._glyphPath == cell.path
            and call(texture, "SetTexCoord", cell.left, cell.right, cell.top, cell.bottom)
            or false
    end
    texture._glyphShown = shown
    call(texture, shown and "Show" or "Hide")
    return shown
end

function ctl.tintGlyph(texture, token, alpha)
    local r, g, b, a = themeColor(token)
    if r == nil then return false end
    local ok = call(texture, "SetVertexColor", r, g, b, alpha or a)
    if ok then ctl.recordPaint(texture, token, alpha, true) end
    return ok
end

-- A glyph in a state's own hue (Theme.state, or the descriptor a caller already read),
-- which a colour-vision change repaints.
function ctl.tintState(texture, state, hue)
    hue = hue or themeState(state)
    if hue == nil then return false end
    local ok = call(texture, "SetVertexColor", hue.r, hue.g, hue.b, 1)
    if ok then ctl.recordPaint(texture, nil, nil, true, state) end
    return ok
end

-- `units` cut to a whole number of `parent`'s pixels, never past the slot it was given.
function ctl.wholePixels(parent, units)
    local theme = themeTable()
    if theme and type(theme.pixelRatio) == "function" and type(theme.px) == "function" then
        local ok, ratio = pcall(theme.pixelRatio, parent)
        if ok and type(ratio) == "number" and ratio > 0 then
            local pixels = math.max(1, math.floor(units * ratio + 1e-6))
            local fine, size = pcall(theme.px, parent, pixels)
            if fine and type(size) == "number" and size > 0 then return size end
        end
    end
    return units
end

-- EVERY SIZE CUT TO WHOLE PIXELS AT BUILD (a glyph, a state mark, the scroll thumb) is
-- cut again on the "scale" broadcast, as Theme re-snaps its hairlines: a size cut at
-- one scale lands between pixels at the next. Weak-keyed, and the entry names no
-- frame, so it never pins its region; the ratio is read off the region's parent.
ctl.pixelCut = setmetatable({}, { __mode = "k" })

local function regionParent(region)
    local ok, parent = call(region, "GetParent")
    if ok and type(parent) == "table" then return parent end
    return nil
end

local function applyCut(region, entry)
    local size = ctl.wholePixels(regionParent(region), entry.units)
    if entry.w then call(region, "SetWidth", size) end
    if entry.h then call(region, "SetHeight", size) end
    return size
end

-- Size `region` to `units` cut to whole pixels on `axes` ("wh", "w" or "h") and keep it
-- cut. Answers the size applied.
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

-- THE ONE GLYPH BUILDER: an atlas cell on a square texture cut to whole pixels.
-- opts: size (units, ctl.GLYPH_UNITS), layer ("ARTWORK"), token and alpha (the tint),
-- point. A nil `name` builds the texture hidden for a caller that names the glyph later
-- (a state mark); nil where the atlas or the texture is not there.
function UI.Glyph(parent, name, opts)
    opts = options(opts) or {}
    if ctl.glyphCell(name or "check") == nil then return nil end
    local texture = createTexture(parent, opts.layer or "ARTWORK")
    if not texture then return nil end
    if name ~= nil and not ctl.setGlyph(texture, name) then return nil end
    ctl.cutToPixels(texture, tonumber(opts.size) or ctl.GLYPH_UNITS, "wh")
    if opts.token ~= nil then ctl.tintGlyph(texture, opts.token, opts.alpha) end
    anchor(texture, opts.point)
    if name == nil then call(texture, "Hide") end
    return texture
end

-- THE STATE MARKS (D6): each state's glyph in the atlas, and the two marks a task's
-- outcome adds, so a surface drawing a mixed list of tones and outcomes reads one map.
-- Ready (`ok`) and done keep different marks, so the mark alone tells them apart. The
-- ASCII marks stay beside them as the fallback and in every string a chat line or
-- tooltip carries.
ctl.STATE_GLYPHS = { ok = "plus", warn = "warn", danger = "close", info = "info",
    muted = "minus", done = "check", skipped = "chevronRight" }

-- The atlas glyph a state's mark draws, or nil for a state that has none.
function UI.StateGlyphName(state)
    return type(state) == "string" and ctl.STATE_GLYPHS[state] or nil
end

-- A STATE MARK's cell for a line in `token`'s face: the art fills about two thirds of
-- its cell, so a cell a tenth over the type size draws the mark at the cap height.
function ctl.markUnits(token)
    local size = 12
    local theme = themeTable()
    if theme and type(theme.font) == "function" then
        local ok, d = pcall(theme.font, token)
        if ok and type(d) == "table" and type(d.size) == "number" then size = d.size end
    end
    return size * 1.1
end

-- The texture a state mark draws in, centred on `region`, the ASCII mark it stands in
-- for (which stays the fallback and keeps its text), never wider than `slot`. Hidden
-- until ctl.showStateMark names a glyph; nil where the atlas or the texture is not there.
function ctl.stateMark(parent, region, token, slot)
    if region == nil then return nil end
    local units = ctl.markUnits(token)
    if type(slot) == "number" and units > slot then units = slot end
    return UI.Glyph(parent, nil, { size = units,
        point = { "CENTER", region, "CENTER", 0, 0 } })
end

-- Draw glyph `name` over `region` while `shown`, and fade the ASCII mark under it out
-- (alpha, so it stays laid out and readable); where no glyph draws, the ASCII shows.
function ctl.showStateMark(texture, region, name, shown)
    local drawn = false
    if texture ~= nil then
        if shown ~= false then drawn = ctl.setGlyph(texture, name) end
        call(texture, drawn and "Show" or "Hide")
    end
    if region ~= nil and region._markDrawn ~= drawn then
        region._markDrawn = drawn
        call(region, "SetAlpha", drawn and 0 or 1)
    end
    return drawn
end

-- A press's mark from the atlas, inked and greyed with its caption like a palette mark.
function ctl.glyphMark(button, name, size)
    local glyph = UI.Glyph(button, name, { size = size })
    if glyph == nil then return nil end
    button._marks = button._marks or {}
    button._marks[#button._marks + 1] = glyph
    ctl.inkMark(glyph, button._uiEnabled == false and ctl.OFF_TEXT
        or (button._markToken or button._textToken or "text.hi"))
    return glyph
end

-- A mark's ink: a glyph is tinted, a palette bar filled.
function ctl.inkMark(texture, token)
    if texture._glyphPath ~= nil then return ctl.tintGlyph(texture, token) end
    return paintTexture(texture, token)
end

-- A MARK DRAWN FROM THE PALETTE on a press: a flat texture in the caption's ink that
-- greys with it (SetUIEnabled paints `_marks`): the fallback for the stepper's minus
-- and plus and the dropdown's disclosure where the atlas draws nothing. The caller
-- sizes it.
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

-- THE DISCLOSURE MARK: the atlas's chevronDown, its art centred `inset + 4` in from a
-- press's right edge; where the atlas draws nothing, a down-pointing wedge of four flat
-- bars (8, 6, 4, 2 units wide, one unit each) centred there. Answers the marks, top
-- first.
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
            -- The wedge's centre sits `inset + 4` in from the right edge, and its
            -- four rows straddle the press's vertical centre.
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

-- ONE INK FOR A SET OF ICONS FROM DIFFERENT ART FAMILIES: desaturated, then tinted
-- with a palette token, so the nav rows' mixed client art reads as one set. Both calls
-- are feature-detected and pcall'd; latched on the token. Answers whether a tint landed.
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

-- Its own scope: Lua 5.1 allows 200 active locals in one chunk and this file's main
-- chunk sits near that limit, so a section whose locals nothing after it reads keeps
-- them inside a do-block. Its UI.* functions stay public.
do
-- ── 10. UI.TabBar — a row of tabs, each with a state badge ──────────────────
--
-- NATIVE TABS (`opts.native` with `opts.tabTemplates`): the tab is built off a
-- Blizzard tab template, and its selected state is shown by toggling the template's
-- own active and idle texture sets on our button, never through
-- `PanelTemplates_SetTab`; a template with neither set falls back to the bar's own
-- selection ground. The modern family's set is LeftActive/MiddleActive/RightActive;
-- the Classic `PanelTopTabButtonTemplate` (inheriting `TabButtonTemplate`) selects with
-- LeftDisabled/MiddleDisabled/RightDisabled. `caption` says whether the caption moves
-- with the set (the modern family's only); `middles` names the pieces whose WIDTH is
-- ours to set (`fitNativeTabArt`).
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

-- THE CAPTION MOVES WITH THE ART, as Blizzard's `PanelTemplates_SelectTab` /
-- `_DeselectTab` re-anchor it: +2 idle and -3 selected for a bottom tab, mirrored to -8
-- and -4 for a top tab (`isTopTab`), read from the fields the template published on our
-- button (`selectedTextX/Y`, `deselectedTextX/Y`), never from the flavor. Left at the
-- XML anchor, the caption sat above the top tab's art.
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

-- Returns true when the TEMPLATE drew the selected state, so the caller knows whether
-- our own ground still has to. Forward-declared beside `UI.SetNativeTabSelected`,
-- which publishes it: the dock's toggle is a tab of Blizzard's in Blizzard's own row
-- and needs the same writes, and a second copy of them would be a second answer.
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

-- The selected-art set this button's template published, by its first piece.
local function nativeTabSet(button)
    for i = 1, #NATIVE_TAB_ACTIVE_SETS do
        local set = NATIVE_TAB_ACTIVE_SETS[i]
        if button[set[1]] ~= nil then return set end
    end
    return nil
end

-- THE ART AS WIDE AS THE TAB. The Classic `TabButtonTemplate` chains fixed-width pieces
-- whose middle pair `PanelTemplates_TabResize` sized when our caption-less button was
-- built, so the middles arrived 0 wide. This is the resizer's arithmetic over our own
-- textures (the middles take the width less both caps, never under 1; the highlight
-- the whole width), run from OnSizeChanged and once at arming.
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

-- Arm a native tab whose art family sizes its middles piece by piece. A family that
-- names none (the modern one) gets no script at all.
local function armNativeTabArt(button)
    local set = nativeTabSet(button)
    if set == nil or set.middles == nil then return false end
    call(button, "SetScript", "OnSizeChanged", function(self, width)
        fitNativeTabArt(self, width)
    end)
    fitNativeTabArt(button)
    return true
end

-- THE THEMED TAB (every tab not wearing Blizzard's art): no box; the caption text.mid
-- idle and text.hi selected, a 2-unit `select.mark` underline under the selected tab,
-- and ONE line.hard rule under the whole bar. The hover is a LIFT, not a block: the
-- word lifts to text.hi over a 1-unit text.low line where the underline goes, visibly
-- weaker than the selection. A greyed tab offers neither; a greyed selected tab keeps
-- its underline over its text.disabled word.
ctl.TAB_FIT_FLOOR = 48

function ctl.tabUnderline(button)
    local mark = ctl.rule(button, "ARTWORK", nil, "h", ctl.mark(2))
    if not mark then return nil end
    call(mark, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    call(mark, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    ctl.clearPaint(mark)
    return mark
end

-- A themed tab's marks for its state: the underline (select.mark selected, clear
-- idle) and its word (text.hi under the pointer or selected, text.mid idle,
-- text.disabled greyed).
function ctl.paintTab(button)
    local enabled = button:IsUIEnabled()
    if button.selection then
        if button._tabActive then
            paintTexture(button.selection, "select.mark")
        else
            ctl.clearPaint(button.selection)
        end
    end
    if button.caption then
        local token = button._textToken
        if not enabled then
            token = ctl.OFF_TEXT
        elseif button._tabHovered then
            token = "text.hi"
        end
        paintText(button.caption, token)
    end
end

local function tabHoverEnter(self)
    if self:IsUIEnabled() then
        self._tabHovered = true
        ctl.paintTab(self)
    end
end

local function tabHoverLeave(self)
    if self._tabHovered then
        self._tabHovered = nil
        ctl.paintTab(self)
    end
end

-- Swaps the flat kind's ground for the tab's own hover (the block above): the line is
-- what buttonHoverEnter shows and SetUIEnabled hides, and the word's lift rides the
-- same two scripts. Greying repaints the marks.
function ctl.tabHover(button)
    local line = ctl.rule(button, "ARTWORK", nil, "h")
    if line then
        call(line, "SetDrawLayer", "ARTWORK", -1)
        call(line, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
        call(line, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
        paintTexture(line, "text.low")
        call(line, "Hide")
        line._fade = ctl.fadeIn(line, ctl.HOVER_FADE_SECONDS)
    end
    if button.hoverTexture ~= nil then call(button.hoverTexture, "Hide") end
    button.hoverTexture = line
    -- A tab is a word, never a block, pressed or not.
    if button.pressTexture ~= nil then call(button.pressTexture, "Hide") end
    button.pressTexture = nil
    ctl.hookScript(button, "OnEnter", tabHoverEnter)
    ctl.hookScript(button, "OnLeave", tabHoverLeave)
    local greyCaption = button.SetUIEnabled
    function button:SetUIEnabled(enabled)
        local result = greyCaption(self, enabled)
        if not enabled then self._tabHovered = nil end
        ctl.paintTab(self)
        return result
    end
    return line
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
                -- A native tab is built off Blizzard's template, which the theme
                -- leaves alone; a themed tab is flat (see the block above), and so is
                -- a native one whose ladder fell through to no template.
                kind = "flat", width = width,
                -- A native tab keeps its template's own height (32 for the tab
                -- family); a themed tab is the bar's row, as it always was.
                height = (not nativeTabs) and height or nil,
                native = nativeTabs or nil, templates = opts.tabTemplates,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", frame, "TOPLEFT", x, 0 },
                onClick = function()
                    frame:Select(spec.id)
                end,
            })
            if button then
                button._tabId = spec.id
                -- The selection mark is the TAB BAR's, not the button kind's. Painted
                -- transparent now, tinted on Select. A tab wearing Blizzard's own art
                -- gets none: its selected state is the template's, and a texture of
                -- ours over it is the very thing `native` exists to stop.
                if not button._native then
                    button.selection = ctl.tabUnderline(button)
                    ctl.tabHover(button)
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

    -- The rule the themed tabs stand on, the bar's full width, under the tabs (a
    -- child frame draws over its parent's textures).
    if themed then
        frame.rule = ctl.rule(frame, "BORDER", "line.hard", "h")
        if frame.rule then
            call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.rule, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
    end

    -- TABS AS WIDE AS THEIR WORDS (`opts.fit`): each themed tab takes its caption's ink
    -- plus `md` each side (never under 48), laid left to right; re-run on Refresh and
    -- SetTabShown. A HIDDEN TAB TAKES NO ROOM. Answers the bar's width; without `fit`
    -- only the places move.
    --
    -- THE TIGHT PASS (`opts.room`, a width or a function answering one, nil for none): a
    -- fitted row wider than its room takes `sm` each side of every word instead, each word
    -- still whole. A row that still overruns is its owner's to make room for.
    local function rowWidth(self, pad)
        local total, placed = 0, 0
        for i = 1, #self.order do
            local button = self.tabs[self.order[i]]
            local ok, visible = call(button, "IsShown")
            if not ok or visible ~= false then
                if placed > 0 then total = total + gap end
                if not button._native then
                    local ink = button.caption and UI.TextWidth(button.caption, 0) or 0
                    total = total + math.max(ctl.TAB_FIT_FLOOR, math.ceil(ink + 2 * pad))
                else
                    local fine, measured = call(button, "GetWidth")
                    total = total + ((fine and tonumber(measured)) or 0)
                end
                placed = placed + 1
            end
        end
        return total
    end

    function frame:TabPadding()
        local pad = themeSpace("md", 8)
        local room = opts.room
        if not opts.fit or room == nil then return pad end
        if type(room) == "function" then
            local ok, answer = pcall(room)
            room = ok and answer or nil
        end
        room = tonumber(room)
        if room ~= nil and rowWidth(self, pad) > room then return themeSpace("sm", 4) end
        return pad
    end

    function frame:Layout()
        local pad = self:TabPadding()
        local left = 0
        local placed = 0
        for i = 1, #self.order do
            local button = self.tabs[self.order[i]]
            local ok, visible = call(button, "IsShown")
            if not ok or visible ~= false then
                if placed > 0 then left = left + gap end
                local width
                if opts.fit and not button._native then
                    local ink = button.caption and UI.TextWidth(button.caption, 0) or 0
                    width = math.max(ctl.TAB_FIT_FLOOR, math.ceil(ink + 2 * pad))
                    call(button, "SetWidth", width)
                else
                    local fine, measured = call(button, "GetWidth")
                    width = (fine and tonumber(measured)) or 0
                end
                -- A native tab keeps the place its template's own layout gave it.
                if not button._native then
                    call(button, "ClearAllPoints")
                    call(button, "SetPoint", "TOPLEFT", self, "TOPLEFT", left, 0)
                end
                left = left + width
                placed = placed + 1
            end
        end
        if opts.fit then call(self, "SetWidth", left) end
        return left
    end

    -- Shows or hides one tab and lays the bar out again, so a fitted bar closes up
    -- round a tab that is not offered. A hidden tab that was selected stays the
    -- bar's selection: which tab the surface shows instead is the caller's call.
    function frame:SetTabShown(id, shown)
        local button = self.tabs[id]
        if button == nil then return false end
        call(button, shown and "Show" or "Hide")
        self:Layout()
        return true
    end

    -- The badge is a state PILL on the tab, not a colour on its caption: state is
    -- never carried by hue alone (Theme.lua rule 1), so it renders glyph + colour
    -- and a client that lost the glyph still shows the mark.
    function frame:SetBadge(id, state)
        local button = self.tabs[id]
        if not button then return false end
        if button._badgeState == state then return true end
        button._badgeState = state
        if state == nil then
            if button.badge then call(button.badge, "Hide") end
            return true
        end
        if not button.badge then
            button.badge = UI.Label(button, {
                font = "small",
                point = { "RIGHT", button, "RIGHT", -themeSpace("xs", 2), 0 },
            })
        end
        if not button.badge then return false end
        call(button.badge, "Show")
        local descriptor = themeState(state)
        if descriptor then
            call(button.badge, "SetTextColor", descriptor.r, descriptor.g, descriptor.b, 1)
        end
        return applyText(button.badge, stateGlyph(state))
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
            -- A native tab's caption keeps the template's own colours in both states,
            -- for the reason UI.Button states where it declines to paint one. A
            -- themed tab's word is half of how the selection reads, so it becomes the
            -- press's own register: a later SetUIEnabled(true) keeps it.
            if not painted and not button._native then
                button._tabActive = active
                button._textToken = active and "text.hi" or "text.mid"
                ctl.paintTab(button)
            elseif not painted and button.selection then
                if active then
                    paintTexture(button.selection, "select.mark")
                else
                    ctl.clearPaint(button.selection)
                end
            end
        end
        if type(opts.onSelect) == "function" then pcall(opts.onSelect, id) end
        return true
    end

    function frame:Selected() return self._selected end

    function frame:Refresh()
        for i = 1, #self.order do
            self.tabs[self.order[i]]:Refresh()
        end
        if opts.fit then self:Layout() end
    end

    if opts.fit then frame:Layout() end
    -- A requested tab that is not in the bar falls back to the first rather than
    -- leaving the bar with nothing selected: a caller restoring a stored section
    -- name from a previous build is exactly the case, and an empty selection there
    -- is a tab bar the player cannot get out of.
    if not frame:Select(opts.selected) then frame:Select(frame.order[1]) end
    return frame
end

end
-- ── 10b. UI.ChipGroup — one of a few, side by side ──────────────────────────
--
-- ONE CONTROL FOR EVERY ONE-OF CHOICE (a time range, a row height, a palette): a
-- segmented group, one line.hard outline around the set and a line.soft divider
-- between members, each as wide as its word plus `md` each side (never under
-- `minWidth`) or all `chipWidth` wide. The selected member takes the bg.active ground,
-- a text.hi word and the `select.mark` underline; the hover ground sits under it.
--
-- opts: chips = { { id, text = fn | key + fallback | caption = id | untrusted = s,
-- maxBytes } }, selected, onSelect(id), point, height (Theme.control "md"), minWidth
-- (UI.CHIP_MIN_WIDTH), chipWidth. The build's own selection is not reported. Methods:
-- Select(id[, quiet]), Selected(), Refresh(), Layout() -> width, SetChipShown(id,
-- shown), Chip(id).
UI.CHIP_MIN_WIDTH = 44

-- One member's marks for its two states. Selected and offered: the bg.active ground,
-- the select.mark underline and a text.hi word. Selected and GREYED: the greyed
-- press's own fill.disabled ground under its text.disabled word, because
-- text.disabled on bg.active is the 3.58:1 pair rule L1 forbids; the underline stays,
-- since which choice is current is still true while it cannot be changed. A member
-- that is not selected is clear in both states.
function ctl.paintChip(chip)
    local enabled = chip:IsUIEnabled()
    if chip.selection then
        if chip._chipActive then
            paintTexture(chip.selection, enabled and "bg.active" or ctl.OFF_FILL)
        else
            ctl.clearPaint(chip.selection)
        end
    end
    if chip.mark then
        if chip._chipActive then
            paintTexture(chip.mark, "select.mark")
        else
            ctl.clearPaint(chip.mark)
        end
    end
    if chip.caption then
        paintText(chip.caption, enabled and chip._textToken or ctl.OFF_TEXT)
    end
end

function UI.ChipGroup(parent, opts)
    opts = options(opts) or {}
    local specs = type(opts.chips) == "table" and opts.chips or nil
    if not specs then return nil end
    local height = tonumber(opts.height) or ctl.control("md", 22)
    local frame = UI.Frame(parent, { height = height, point = opts.point })
    if not frame then return nil end
    frame.borderArm = applyThemeBorder(frame, "line.hard")
    frame.buttons, frame.order, frame.dividers = {}, {}, {}
    -- The members sit inside the one-pixel outline and between one-pixel dividers, so
    -- the group's insets are physical pixels too (Layout re-reads them).
    local inner = height - 2 * ctl.onePixel(frame)
    for i = 1, #specs do
        local spec = specs[i]
        if type(spec) == "table" and spec.id ~= nil then
            local chip = UI.Button(frame, {
                kind = "flat", height = inner,
                width = tonumber(opts.chipWidth) or UI.CHIP_MIN_WIDTH,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", frame, "TOPLEFT", 1, -1 },
                onClick = function() frame:Select(spec.id) end,
            })
            if chip then
                -- A resolver the caller owns keeps its literal key beside its literal
                -- fallback where the locale scanner reads them; a client word goes the
                -- one sanitized route.
                if type(spec.text) == "function" then
                    chip:SetWords(spec.text)
                elseif spec.untrusted ~= nil then
                    chip:SetUntrusted(spec.untrusted, spec.maxBytes)
                end
                chip._chipId = spec.id
                chip.selection = createTexture(chip, "BACKGROUND")
                if chip.selection then
                    call(chip.selection, "SetAllPoints", chip)
                    ctl.clearPaint(chip.selection)
                end
                chip.mark = ctl.tabUnderline(chip)
                -- Greying a member repaints its selection marks too (ctl.paintChip).
                local greyCaption = chip.SetUIEnabled
                function chip:SetUIEnabled(enabled)
                    local result = greyCaption(self, enabled)
                    ctl.paintChip(self)
                    return result
                end
                frame.buttons[spec.id] = chip
                frame.order[#frame.order + 1] = spec.id
                -- A HANDLE as well as the map entry: the derived frame walk follows
                -- non-underscore keys, and a map under `buttons` is a table too deep.
                frame["chip" .. #frame.order] = chip
            end
        end
    end
    if #frame.order == 0 then return nil end

    local function divider(index)
        local line = frame.dividers[index]
        if line == nil then
            line = ctl.rule(frame, "BORDER", "line.soft", "w")
            if line == nil then return nil end
            frame.dividers[index] = line
        end
        return line
    end

    function frame:Chip(id) return self.buttons[id] end

    -- Places every shown member left to right inside the outline and answers the
    -- group's width. Runs at the build, on Refresh (a translation moves every width)
    -- and on SetChipShown.
    function frame:Layout()
        local pad = themeSpace("md", 8)
        local floor = tonumber(opts.minWidth) or UI.CHIP_MIN_WIDTH
        local one = ctl.onePixel(self)
        inner = height - 2 * one
        local x = one
        local shown = 0
        for i = 1, #self.order do
            local chip = self.buttons[self.order[i]]
            local ok, visible = call(chip, "IsShown")
            if not ok or visible ~= false then
                if shown > 0 then
                    local line = divider(shown)
                    if line then
                        call(line, "SetHeight", inner)
                        call(line, "ClearAllPoints")
                        call(line, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -one)
                        call(line, "Show")
                    end
                    x = x + one
                end
                local width = tonumber(opts.chipWidth)
                if width == nil then
                    local ink = chip.caption and UI.TextWidth(chip.caption, 0) or 0
                    width = math.max(floor, math.ceil(ink + 2 * pad))
                end
                call(chip, "SetWidth", width)
                call(chip, "SetHeight", inner)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -one)
                x = x + width
                shown = shown + 1
            end
        end
        for i = math.max(shown, 1), #self.dividers do
            call(self.dividers[i], "Hide")
        end
        x = x + one
        call(self, "SetWidth", x)
        self._width = x
        return x
    end

    function frame:Width() return self._width or 0 end

    function frame:Select(id, quiet)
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
        self:Layout()
        return true
    end

    function frame:Refresh()
        for i = 1, #self.order do
            self.buttons[self.order[i]]:Refresh()
        end
        return self:Layout()
    end

    -- A new scale moves the pixel the insets are made of.
    function frame:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then self:Layout() end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    frame:Layout()
    -- The same fallback the tab bar keeps: a stored choice this build no longer
    -- offers leaves the first member selected, never a group with none.
    if not frame:Select(opts.selected, true) then frame:Select(frame.order[1], true) end
    return frame
end

-- ── 11. UI.CheckBox ─────────────────────────────────────────────────────────
--
-- OUR flag is the source of truth and the client's checked state is MIRRORED from it:
-- CheckButton's own setter is not on every client shape.
-- The tick is the atlas's check in the accent; the client's own check art where the
-- atlas draws nothing, and the ok glyph "+" for a frame that cannot make a texture.
local CHECK_ART = "Interface\\Buttons\\UI-CheckBox-Check"

-- ── 11b. The check ROW — a box and its words as one press ───────────────────
--
-- `UI.CheckBox(parent, { row = true, ... })`: a row-high flat press carrying the box
-- (UI.CHECK_BOX_SIZE, mouse off) and its caption, so a click anywhere on the words
-- ticks it and nothing sits outside the frame that owns it.
--
-- opts: key + fallback | text (a resolver) | untrusted, checked, onToggle(checked),
-- point, width (or `fit`), height (Theme.control "md"), boxSize, font ("body"), color
-- ("text.hi"). The row is a UI.Button (SetReason greys it and says why); `row.box` is
-- the box, `row.text` the caption, and it answers SetChecked, GetChecked, SetKey,
-- SetWords, Refresh and Measure.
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
        onClick = function(self)
            local nextState = not self:GetChecked()
            self:SetChecked(nextState)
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

    -- The width the row needs: the box, the gap, the caption as it measures now,
    -- and the caption's own right inset.
    function row:Measure()
        local caption = self.caption and UI.TextWidth(self.caption, 0) or 0
        return math.ceil(boxSize + gap + caption + ctl.fieldInset())
    end

    -- Greyed, the box steps down with the words, so a box that cannot be changed does
    -- not look as live as one that can.
    local setEnabled = row.SetUIEnabled
    function row:SetUIEnabled(enabled)
        local result = setEnabled(self, enabled)
        -- The box greys itself and the caption takes the greyed ink, so the row does not
        -- also recede the way a dead flat press does: faded on top of greyed, the box's
        -- edge all but vanished.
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
    frame.box = fillBackground(frame, "bg.row")
    frame.borderArm = applyThemeBorder(frame, "line.control")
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

    -- Captured BEFORE the override (ours takes the client's name, so calling it from
    -- inside would recurse). The client's setter only mirrors our flag.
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

    -- The greyed press's own ground under a soft edge, rather than the live box faded:
    -- a box that cannot be changed reads as one. Answers the state.
    function frame:SetGreyed(greyed)
        greyed = greyed and true or false
        if self._greyed == greyed then return greyed end
        self._greyed = greyed
        if self.box then paintTexture(self.box, greyed and ctl.OFF_FILL or "bg.row") end
        ctl.paintBorder(self, greyed and "line.soft" or "line.control")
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
        if type(opts.onToggle) == "function" then pcall(opts.onToggle, next) end
    end)

    frame._checked = nil
    frame:SetChecked(opts.checked)
    return frame
end

-- ── 12. UI.EditBox ──────────────────────────────────────────────────────────
--
-- Escape clears FOCUS without closing the window. SetPropagateKeyboardInput is NOT
-- called: false is already the default, and insecure code may not call it in combat
-- (ADDON_ACTION_BLOCKED, which no pcall catches).
--
-- THE FOCUSED FIELD SAYS SO: its edge is `line.focus`, back to line.hard when it lets
-- go. The gain and loss are HOOKED so a caller's own handler keeps running; a caller
-- that REPLACES the loss handler has the un-light hooked again (ctl.keepUnlightHook);
-- lighting a box puts out the one lit before, and a hidden box puts itself out.
ctl.litField = nil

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
    ctl.paintBorder(box, lit and "line.focus" or "line.hard")
end

function ctl.hookScript(frame, script, fn)
    if type(frame.HookScript) == "function" then
        if call(frame, "HookScript", script, fn) then return true end
    end
    return (call(frame, "SetScript", script, fn))
end

function ctl.unlightField(box) ctl.lightField(box, false) end

-- The handler the client answers for `script` now, or nil.
function ctl.scriptOf(frame, script)
    local ok, handler = call(frame, "GetScript", script)
    if ok then return handler end
    return nil
end

-- A caller's SetScript cannot leave the edge lit: SetScript drops every hook on the
-- script it replaces, so each time the box lights, the loss handler the client answers
-- is compared with the one recorded at the last hook, and a different one is hooked
-- again. One comparison per focus.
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
    frame.bgTexture = fillBackground(frame, "bg.row")
    frame.borderArm = applyThemeBorder(frame, "line.hard")
    applyThemeFont(frame, "body")
    paintText(frame, "text.hi")
    call(frame, "SetAutoFocus", false)
    if type(opts.maxLetters) == "number" then
        call(frame, "SetMaxLetters", opts.maxLetters)
    end
    if opts.numeric then call(frame, "SetNumeric", true) end

    -- Pinned on BOTH edges, inside the box's padding: a hint pinned at its left alone
    -- ran past a narrow box's right edge, and one that does not fit is cut short
    -- inside the box instead. What the player types starts where the hint does, not
    -- on the box's own edge.
    local inset = ctl.fieldInset()
    call(frame, "SetTextInsets", inset, inset, 0, 0)
    frame.placeholder = UI.Label(frame, {
        key = opts.placeholderKey, fallback = opts.placeholderFallback,
        font = "body", color = "text.low",
        point = { { "LEFT", frame, "LEFT", inset, 0 },
            { "RIGHT", frame, "RIGHT", -inset, 0 } },
    })

    -- The placeholder is a separate region rather than text in the box, because
    -- text in the box is text the player would submit.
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

    -- Whether the focus edge is lit, for a test or a surface that wants to know.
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
    ctl.hookScript(frame, "OnEditFocusLost", ctl.unlightField)
    frame._lossHandler = ctl.scriptOf(frame, "OnEditFocusLost")
    ctl.hookScript(frame, "OnEditFocusGained", function(self)
        ctl.lightField(self, true)
        ctl.keepUnlightHook(self)
    end)
    ctl.hookScript(frame, "OnHide", ctl.unlightField)

    frame:UpdatePlaceholder()
    return frame
end

-- ── UI.ChainFocus — Tab moves between fields ────────────────────────────────
--
-- Chains edit boxes in reading order: Tab moves the focus to the next box that is
-- shown and enabled, Shift-Tab (where IsShiftKeyDown exists) to the one before,
-- wrapping at both ends. Hooked, so a box's own Tab handler keeps running. Answers how
-- many boxes were chained.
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

-- ── 12c. UI.LevelRange — the client's two level boxes ───────────────────────
--
-- The modern house's LevelRangeFrameTemplate and the legacy Browse pane's BrowseMinLevel
-- and BrowseMaxLevel: two numeric boxes of three digits, a dash between, Tab moving from
-- one to the other. A box is committed on Enter (which lets the keyboard go), when its
-- focus leaves and on Commit(); with `clamp`, a minimum above a set maximum comes down to
-- it at a commit, the modern house's FixLevelRange (the legacy house's boxes go as
-- typed). An empty box is 0, no bound.
-- opts: point, height (Theme.control "md"), boxWidth (UI.LEVEL_BOX_WIDTH), clamp,
-- onChange(min, max) after a commit that moved either, onEscape(range) for Escape in a box
-- (default: the box lets the keyboard go).
-- Methods: SetRange(min, max) shows a range and reports nothing, Range() -> the committed
-- min and max, Commit() -> whether it moved, SetClamp(on), Measure() -> the width the boxes
-- and the dash take, ClearFocus(); `min` and `max` are the boxes and `dash` the label
-- between.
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

-- ── 13. UI.SearchBox ────────────────────────────────────────────────────────
--
-- An edit box, a magnifier and a debounce: ONE timer in flight (a held key cannot
-- queue thirty callbacks); a shift-clicked item LINK reduces to the item's name; and it
-- ISSUES NO QUERY, it filters rows already in the list.
--
-- opts.onLink(itemId, link, name) makes the box a LINK TARGET: the client's inserter
-- puts a shift-clicked link only into its own boxes, so while this box holds the
-- keyboard the inserter's post-hook (the one UI.ItemDropTarget shares) shows the item's
-- name here and hands the item to onLink, which then stands for that query: onChange
-- does not hear it as well.
UI.SEARCH_DEBOUNCE_SECONDS = 0.18

-- FrameXML's own search glyph, the atlas's fallback. DOCUMENTED rather than verified
-- per flavor, like every path in Theme.icon: a client that does not resolve it draws
-- nothing and the box still takes text, the only degradation an icon can honestly have.
local SEARCH_ICON = "Interface\\Common\\UI-Searchbox-Icon"
ctl.SEARCH_GLYPH = 14

-- The bracketed NAME of the first item link in `text`, or nil. `%b[]` would balance
-- brackets in a name that contains one, but item names cannot, and the lazy capture
-- keeps a trailing "|h|r" out of the result. A Retail reagent's name carries its
-- quality tier as an inline atlas, which is no part of the name.
function ctl.linkName(text)
    if type(text) ~= "string" then return nil end
    local name = text:match("|Hitem:.-|h%[(.-)%]|h")
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return name:match("^%s*(.-)%s*$")
end

-- The item NAME out of a client hyperlink, or the string unchanged.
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
    -- The shipped placeholder goes through the vocabulary function rather than a
    -- key/fallback pair, so the literal key sits beside its literal fallback at a
    -- resolver call where the locale guards can read both. A caller that supplied
    -- its own pair keeps it.
    if box.placeholder and opts.placeholderKey == nil then
        box.placeholder:SetResolver(UI.SearchPlaceholder)
    end

    -- The magnifier is the atlas's glass in text.low, else the CLIENT's own file, and a
    -- client that has neither draws nothing: an ASCII stand-in would put a character in
    -- the corner of the box that reads as content the player typed.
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
        call(box.icon, "SetPoint", "RIGHT", box, "RIGHT", -inset, 0)
        -- Both the hint and the typed query stop short of the magnifier: the hint's
        -- right edge is the glyph's left, and the text insets keep what the player
        -- types from running under it.
        if box.placeholder then
            call(box.placeholder, "ClearAllPoints")
            call(box.placeholder, "SetPoint", "LEFT", box, "LEFT", inset, 0)
            call(box.placeholder, "SetPoint", "RIGHT", box.icon, "LEFT", -themeSpace("xs", 2), 0)
        end
        call(box, "SetTextInsets", inset, box._iconSize + 2 * inset, 0, 0)
    end

    -- The hint fits its box or steps down to one word ("Search", with the sentence on
    -- the hover). Only the shipped hint is fitted: a surface's own words stay as set.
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
        -- The hint's room: the box less its two insets, and less the magnifier and
        -- the gap before it where the box draws one (the hint's own anchors).
        local inset = ctl.fieldInset()
        local room = width - 2 * inset
        if self.icon then room = room - self._iconSize - themeSpace("xs", 2) end
        if current ~= UI.SearchPlaceholder then hint:SetResolver(UI.SearchPlaceholder) end
        -- The WHOLE sentence: the hint is bounded on both edges, and a modern client
        -- answers GetStringWidth with the width it already cut it to, which is never
        -- more than the room and would never step the hint down.
        local short = UI.TextWidth(hint, 0) > room
        if short then hint:SetResolver(UI.SearchShortPlaceholder) end
        self._hintShort = short
        return short
    end

    function box:IsHintShort() return self._hintShort == true end

    -- The sentence the one-word hint stands for, on the box's hover, only while the
    -- hint is cut to that word: a full hint already says it.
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
    -- A new type step re-measures the sentence.
    function box:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then self:FitPlaceholder() end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(box) end
    box:FitPlaceholder()

    function box:Query()
        return reduceItemLink(self:GetContents())
    end

    local function deliver()
        box._pending = false
        local query = box:Query()
        if box._delivered == query then return end
        box._delivered = query
        if type(opts.onChange) == "function" then pcall(opts.onChange, query) end
    end

    -- A client with no C_Timer delivers synchronously: a filter that never fires is
    -- worse than one that fires on every keystroke, and the debounce is a cost
    -- control rather than a correctness property.
    local function schedule()
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then
            return deliver()
        end
        if box._pending then return end
        box._pending = true
        local ok = pcall(timer.After, UI.SEARCH_DEBOUNCE_SECONDS, deliver)
        if not ok then
            box._pending = false
            deliver()
        end
    end

    call(box, "SetScript", "OnTextChanged", function(self)
        self:UpdatePlaceholder()
        schedule()
    end)
    -- Enter applies the query now and gives the keyboard back, as the client's own
    -- search box does: a movement key pressed next must not type into the filter.
    call(box, "SetScript", "OnEnterPressed", function(self)
        deliver()
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, self:Query()) end
        call(self, "ClearFocus")
    end)

    -- THE CLEAR PRESS takes the magnifier's place while the box holds text: one press
    -- empties the filter and gives the keyboard back. It covers the band the text insets
    -- already keep clear, so neither the hint nor the query moves.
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
        local holding = self:GetContents() ~= ""
        if self.clear == nil or self._clearShown == holding then return end
        self._clearShown = holding
        call(self.clear, holding and "Show" or "Hide")
        call(self.icon, holding and "Hide" or "Show")
    end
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
    end

    return box
end

-- The search box's clear press: as wide as the band its magnifier sits in and as tall
-- as the box, the atlas's close mark in the magnifier's ink and size, brightening under
-- the pointer. Hidden until the box holds text.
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
    call(press, "SetScript", "OnClick", function() onClear() end)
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
    call(press, "Hide")
    return press
end

-- ── 14. UI.Dropdown ─────────────────────────────────────────────────────────
--
-- A field plus a pooled popup list, NOT UIDropDownMenu: Blizzard's is a global-state
-- singleton every addon shares, a taint vector. The closed control wears an edit box's
-- ground and edge with the atlas's disclosure chevron; the popup's rows are nav rows
-- high and borderless, the current choice marked by the accent leading bar and
-- bg.active. The list lifts off the page by its ground, bg.hover one step over the
-- field's bg.row, inside a one-pixel line.hard edge (no shadow slab), and fades in
-- over 0.12 s as it opens.
--
-- SetItems replaces the list; the row pool GROWS ONCE and holds only the rows shown
-- (at most UI.DROPDOWN_MAX_ROWS, fewer where the screen has less room, never under
-- UI.DROPDOWN_MIN_ROWS), the wheel scrolls the rest and a scrollbar says there is
-- more. Item words may be untrusted (the sanitized route). A press anywhere else closes
-- an open list AND reaches what it landed on, as the client's own menus do; opening
-- another closes it; Escape closes it and leaves its window (UI.HoldEscape).
--
-- opts: items = { { id, key + fallback | caption = id | text = fn | untrusted = s,
-- maxBytes, level, glyph, count, open, keepOpen } }, selected, onSelect(id), width (140),
-- popupWidth, popupMaxWidth, height (Theme.control "md"), point, dynamic (may be built,
-- or emptied, with no items), emptyText (a resolver for the word shown while no item is
-- offered), maxRows, escape (false leaves Escape to the window).
-- A TREE IN THE LIST (any item naming a `level`): an item stands ctl.TREE_STEP in per
-- level past the first, every row keeps a disclosure glyph's slot, `glyph` names the
-- glyph ("chevronRight", "chevronDown"), `count` draws a dimmed count at the row's end
-- and `open` marks the open path's ink. A `keepOpen` item leaves the list open when it is
-- picked and is reported even when it is already the choice, so the caller can step back
-- to its parent and hand the list its new rows (SetItems, which brings the choice into view
-- on that refill; any other refill of an open list keeps its place unless the choice
-- moved). `indent = true` stands for level 2. An item's `quality` (an item quality, 0
-- Poor and up) draws its words in that quality's ink in the list.
-- Methods: Selected(), Select(id[, quiet]), SetItems(items[, selectedId]) -> count,
-- ItemCount(), IsOpen(), Open(), Close(), Toggle(), Refresh(), PopupSide() ("right" or
-- "left": which way the list opened, toward the room the window leaves it),
-- VisibleRows(), ScrollOffset(), ScrollTo(firstItem - 1).
UI.DROPDOWN_MAX_ROWS = 12
UI.DROPDOWN_MIN_ROWS = 4
UI.DROPDOWN_WHEEL_ROWS = 3

-- THE PRESS ELSEWHERE: while a list is open, the client's GLOBAL_MOUSE_DOWN closes it
-- when the press lands outside the list and its field, and the press goes on to what it
-- landed on (Blizzard_Menu closes its menus the same way), so a press beside an open
-- list is never spent on closing it. Registered only while a list is open. nil where the
-- client refuses the event; the catcher below stands in there.
function ctl.pressWatcher()
    if ctl.watcher ~= nil then return ctl.watcher or nil end
    ctl.watcher = false
    local watcher = createFrame("Frame", _G.UIParent)
    if not watcher or type(watcher.RegisterEvent) ~= "function" then return nil end
    if not pcall(watcher.RegisterEvent, watcher, "GLOBAL_MOUSE_DOWN") then return nil end
    call(watcher, "UnregisterEvent", "GLOBAL_MOUSE_DOWN")
    -- A hidden frame still hears its events, and draws and takes nothing.
    call(watcher, "Hide")
    call(watcher, "SetScript", "OnEvent", function()
        local open = ctl.openDropdown
        if open == nil then return end
        local _, onField = call(open, "IsMouseOver")
        local _, onList = call(open.popup, "IsMouseOver")
        -- A menu opened under its button leaves the press on that button to the button,
        -- which closes it; closed here first, the button's click would open it again.
        local onAnchor = open._anchor ~= nil and select(2, call(open._anchor, "IsMouseOver"))
        if onField ~= true and onList ~= true and onAnchor ~= true then open:Close() end
    end)
    ctl.watcher = watcher
    return watcher
end

-- The catcher under an open list where the client has no GLOBAL_MOUSE_DOWN or its frames
-- cannot say where the pointer is: parented to UIParent and as large, shown only while a
-- list is open, naming no global; a press on it closes the list and goes no further.
function ctl.dropCatcher()
    if ctl.catcher ~= nil then return ctl.catcher end
    local root = _G.UIParent
    if type(root) ~= "table" then return nil end
    local catcher = createFrame("Frame", root)
    if not catcher then return nil end
    call(catcher, "SetFrameStrata", "DIALOG")
    call(catcher, "SetAllPoints", root)
    call(catcher, "EnableMouse", true)
    call(catcher, "SetScript", "OnMouseDown", function()
        local open = ctl.openDropdown
        if open ~= nil then open:Close() end
    end)
    call(catcher, "Hide")
    ctl.catcher = catcher
    return catcher
end

-- ESCAPE CLOSES AN OPEN LAYER, NOT THE WINDOW UNDER IT. The client's Escape hides a shown
-- frame named in UIMenus before it closes any window, and UIMenus is a list of names:
-- ONE named stand-in, shown while any holder's layer is open, is entered there once, and
-- its hiding closes every holder's layer. Made at the first hold, so a session that opens
-- none publishes no global; a client with no UIMenus keeps Escape as it was. A kit
-- dropdown holds it while its list is open; any layer over a page may hold it so.
UI.ESCAPE_PROXY_NAME = "BootyBayBrokerMenuEscape"
ctl.escapeHolds = {}

function ctl.escapeProxy()
    if ctl.escape ~= nil then return ctl.escape end
    local menus = rawget(_G, "UIMenus")
    if type(menus) ~= "table" then return nil end
    local proxy = createFrame("Frame", _G.UIParent, nil, UI.ESCAPE_PROXY_NAME)
    if not proxy then return nil end
    call(proxy, "SetSize", 1, 1)
    call(proxy, "Hide")
    call(proxy, "SetScript", "OnHide", function(self)
        -- Hidden with UIParent rather than by Escape, it puts its own flag down too, or
        -- the next Escape would be spent on a stand-in that holds nothing.
        call(self, "Hide")
        local holds = ctl.escapeHolds
        if next(holds) == nil then return end
        ctl.escapeHolds = {}
        for owner, close in pairs(holds) do pcall(close, owner) end
    end)
    local listed = false
    for i = 1, #menus do
        if menus[i] == UI.ESCAPE_PROXY_NAME then listed = true end
    end
    if not listed then pcall(table.insert, menus, UI.ESCAPE_PROXY_NAME) end
    ctl.escape = proxy
    return proxy
end

-- `close(owner)` runs when Escape is pressed while `owner` holds; answers whether the
-- client offers the stand-in at all.
function UI.HoldEscape(owner, close)
    if owner == nil or type(close) ~= "function" then return false end
    local proxy = ctl.escapeProxy()
    if proxy == nil then return false end
    ctl.escapeHolds[owner] = close
    call(proxy, "Show")
    return true
end

-- The layer went by another road (a pick, a press beside it, its window hiding).
function UI.ReleaseEscape(owner)
    if owner == nil or ctl.escapeHolds[owner] == nil then return false end
    ctl.escapeHolds[owner] = nil
    if next(ctl.escapeHolds) == nil and ctl.escape ~= nil then call(ctl.escape, "Hide") end
    return true
end

-- Hoisted, so an opening list builds no closure for its hold.
function ctl.closeDropdown(drop) drop:Close() end

-- ── The choice row: the dropdown's list, the tree pane and the row menu ──────
--
-- ONE ROW for every list of choices the kit draws: a flat press a nav row high, its words
-- at the inset, the hover ground, and the current choice's pair (the bg.active ground and
-- the accent leading bar) hidden until a host marks it. A row in a tree carries a
-- disclosure glyph and a count, each made the first bind that names one, so a plain list
-- builds what it always did. Its words rest at `rest` (`treeRest` in a tree) and lift to
-- text.hi under the pointer, on the current choice and along the open path; an empty
-- node's words and every count rest at `low` and lift with the row (rule L1). Only the
-- pane's own ground (bg.panel) takes text.low; a list on bg.hover keeps `low` at text.mid.
-- opts: width, height, point, inset, onClick, hover = { token, alpha } (the flat press's
-- bg.hover when nil), rest ("text.hi"), treeRest ("text.mid"), low ("text.mid").
ctl.TREE_STEP = 12

function ctl.choiceRow(parent, opts)
    local rest = opts.rest or "text.hi"
    local row = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = opts.inset, textColor = rest,
        width = opts.width, height = opts.height, point = opts.point, onClick = opts.onClick,
    })
    if row == nil then return nil end
    if row.hoverTexture and opts.hover then
        paintTexture(row.hoverTexture, opts.hover[1], opts.hover[2])
    end
    row.selection = createTexture(row, "BACKGROUND")
    if row.selection then
        call(row.selection, "SetAllPoints", row)
        paintTexture(row.selection, "bg.active")
        call(row.selection, "Hide")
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
    return row
end

-- The row's inks for its state, each latched.
function ctl.inkChoice(row)
    local raised = row._hovered == true or row._current == true
    local words = row._rest
    if raised or row._open then
        words = "text.hi"
    elseif row._empty then
        words = row._low
    end
    -- An item quality's words keep its ink in every state, as an item's name does.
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

-- Whether the client cut the row's words short.
function ctl.choiceCut(row)
    local caption = row.caption
    if caption == nil then return false end
    local ok, cut = call(caption, "IsTruncated")
    if ok and type(cut) == "boolean" then return cut end
    local okWidth, width = call(caption, "GetWidth")
    return okWidth and type(width) == "number" and UI.TextWidth(caption, 0) > width + 0.5
end

-- Hoisted, shared by every choice row. A name cut short says itself whole on hover, as
-- the client's own category list does (TruncatedTooltipScript_OnEnter); a whole one draws
-- no tooltip at all.
function ctl.choiceEnter(row)
    row._hovered = true
    ctl.inkChoice(row)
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
    ctl.inkChoice(row)
end

-- Bind a row's shape: `level`'s indent (ctl.TREE_STEP a level), the disclosure `glyph`
-- ("chevronRight", "chevronDown" or nil) and the `count` (a number, or nil for none). In a
-- `tree` every row keeps the glyph's slot, so a node without children lines up with its
-- siblings. `open` is the open path's ink. The words are the caller's to bind after.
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

-- The width a list needs for a bound row's words whole: its lead, the words, its count's
-- room, the inset after and a unit of the list's edge each side.
function ctl.choiceNeed(row)
    local ink = row.caption and UI.TextWidth(row.caption, 0) or 0
    return math.ceil((row._captionLeft or row._inset) + ink + (row._captionRight or 0)
        + row._inset + 2)
end

-- How many rows fit between `field`'s foot and the screen's, or nil where the client
-- cannot say yet.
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
    -- The list hangs one unit under the field and carries a unit of edge each side.
    local room = (bottom * scale - rootBottom * rootScale) / scale - 3
    return math.floor(room / rowHeight)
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

-- A region's horizontal span in SCREEN units (its own units times its effective
-- scale), or nil where the client cannot place it yet.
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

-- The span a popup under `field` may use: the outermost of the field's ancestors that
-- still holds the field (its window; not a host it only hangs beside, as the dock
-- hangs beside the auction house), inside the screen (UIParent). nil where neither
-- can be measured.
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

-- Which way a list `want` units wide opens under `field`, and how wide it may be
-- (see UI.Dropdown's placePopup): "right" from the field's left edge, "left" from its
-- right edge, never under `floor` units.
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

-- The one place an item's word reaches a press, by the kind of claim it makes.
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
    -- Normalized on every hand-over: an entry with no id can never be selected, so a
    -- dropdown built over a list of them would be a field that opens onto nothing and
    -- answers nil forever. Malformed entries are dropped, and a list with none left is
    -- not a dropdown unless the caller said it fills it later (`dynamic`).
    local items = ctl.dropdownItems(opts.items)
    if #items == 0 and opts.dynamic ~= true then return nil end
    local width = type(opts.width) == "number" and opts.width or 140
    local popupWidth = math.max(width, tonumber(opts.popupWidth) or 0)
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local wedge = ctl.DISCLOSURE_WIDTHS[1]
    -- The list's edge is one physical pixel, and its rows sit inside it.
    local edge = ctl.onePixel(parent)

    local frame = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = inset,
        captionRight = wedge + themeSpace("sm", 4), textColor = "text.hi",
        width = width, height = opts.height or ctl.control("md", 22),
        point = opts.point,
        onClick = function(self) self:Toggle() end,
    })
    if not frame then return nil end
    frame.items = items
    -- The field: an edit box's ground under the hover and the press (sublevel -3, they
    -- are -2 and -1) and its edge, which fades to line.soft while the field is greyed.
    frame.field = createTexture(frame, "BACKGROUND")
    if frame.field then
        call(frame.field, "SetDrawLayer", "BACKGROUND", -3)
        call(frame.field, "SetAllPoints", frame)
        paintTexture(frame.field, "bg.row")
    end
    frame._edge = "line.hard"
    frame.borderArm = applyThemeBorder(frame, "line.hard")
    frame._markToken = "text.mid"
    frame.chevron = ctl.disclosureMark(frame, inset)

    local maxRows = math.floor(tonumber(opts.maxRows) or UI.DROPDOWN_MAX_ROWS)
    if maxRows < 1 then maxRows = 1 end
    -- The first item shown, less one, and how many rows show.
    frame._first, frame._visible = 0, math.min(#items, maxRows)
    frame._rowCap = maxRows

    local popup = UI.Frame(frame, {
        width = popupWidth, height = rowHeight * math.max(frame._visible, 1) + 2 * edge,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -edge },
        bg = "bg.hover", border = "line.hard", strata = "DIALOG",
    })
    frame.popup = popup
    if popup then
        call(popup, "Hide")
        popup.rows = {}
        -- A level the catcher can sit under.
        local okLevel, level = call(popup, "GetFrameLevel")
        if not okLevel or type(level) ~= "number" or level < 2 then
            call(popup, "SetFrameLevel", 2)
        end
        popup._fade = ctl.fadeIn(popup, ctl.OPEN_FADE_SECONDS)
    end

    local placePopup
    frame._popupSide = "right"

    -- The rows' width: the list's, less its two edges and the scrollbar's band while
    -- there is more than it shows.
    local function rowWidth(self, wide)
        local band = (#self.items > self._visible) and (UI.SCROLLBAR_WIDTH or 12) or 0
        return (wide or self._popupWidth or popupWidth) - 2 * edge - band
    end

    -- A pick: a `keepOpen` item stays open and is reported even when it is the choice
    -- already; any other is chosen and the list closes.
    local function pickRow(row)
        local spec = row._spec
        if spec ~= nil and spec.keepOpen == true then
            -- Select writes the choice before it reports, so the caller's refill finds it
            -- unchanged: the flag asks that refill to bring it into view.
            frame._pickRefill = true
            if frame._selectedId == row._itemId then
                if type(opts.onSelect) == "function" then pcall(opts.onSelect, row._itemId) end
            else
                frame:Select(row._itemId)
            end
            frame._pickRefill = nil
            return
        end
        frame:Select(row._itemId)
        frame:Close()
    end

    local function ensureRow(index)
        local row = popup.rows[index]
        if row ~= nil then return row end
        -- The list's ground is already bg.hover, so a row under the pointer steps half
        -- way on to bg.active: the whole step is the current choice's alone, and two rows
        -- never wear the same ground while one is only under the pointer.
        -- At the latched row width, so a row pooled while the list grows past its visible
        -- rows is as wide as the rows before it; the next applyWidth resizes them together.
        row = ctl.choiceRow(popup, {
            inset = inset, width = frame._rowWidth or rowWidth(frame), height = rowHeight,
            point = { "TOPLEFT", popup, "TOPLEFT", edge, -edge - (index - 1) * rowHeight },
            hover = { "bg.active", 0.5 }, onClick = pickRow,
        })
        if row == nil then return nil end
        popup.rows[index] = row
        -- A HANDLE as well as the pool entry, so the derived frame walk reaches it.
        popup["row" .. index] = row
        return row
    end

    -- The current choice's marks: the selected nav row's own pair, the bg.active ground
    -- over the hover and the accent bar at the leading edge.
    local function markRows(self)
        if not popup then return end
        for i = 1, #popup.rows do
            local row = popup.rows[i]
            local current = i <= self._visible and row._itemId == self._selectedId
            if row.selection then call(row.selection, current and "Show" or "Hide") end
            if row.mark then call(row.mark, current and "Show" or "Hide") end
            if row._current ~= current then
                row._current = current
                ctl.inkChoice(row)
            end
        end
    end

    -- Whether any item names a level: the list is a tree.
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
        -- The words' region may be made by the first words written: the ink after them.
        if row._quality ~= nil then
            row._words = nil
            ctl.inkChoice(row)
        end
    end

    -- The first item to show so the choice is in view, centred where the list has rows
    -- either side of it.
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

    -- Latched on the list's width AND the rows' (the band comes and goes with the
    -- item count, the list's width does not).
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

    -- The rows shown: items `_first + 1` to `_first + _visible`, each in the row at its
    -- place, the list as tall as they are, and the scrollbar ranged in rows.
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

    -- THE LIST OPENS TOWARD THE ROOM, measured as it opens: right from the field's left
    -- edge where the width fits, else left from its right edge, else the side with more
    -- room, cut to it (never under the field's width). Unmeasurable keeps the right.
    function placePopup(self)
        local want = self._wantWidth or popupWidth
        local side, wide = ctl.dropdownSide(self, want, popupWidth)
        applyWidth(self, wide)
        if side == self._popupSide then return end
        self._popupSide = side
        call(popup, "ClearAllPoints")
        if side == "left" then
            call(popup, "SetPoint", "TOPRIGHT", self, "BOTTOMRIGHT", 0, -edge)
        else
            call(popup, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -edge)
        end
    end

    -- A new scale moves the pixel the list's insets are made of: re-placed as it opens.
    local function placeEdges(self)
        local unit = ctl.onePixel(self)
        if unit == edge then return end
        edge = unit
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
        -- THE LIST IS AS WIDE AS ITS LONGEST WORD, up to `popupMaxWidth` (twice the
        -- field, never under 320), so the player reads each whole choice: its lead, its
        -- words and its count. Every item is measured before the shown rows bind, so the
        -- list never widens under the pointer.
        local widest = popupWidth
        local function measure(row)
            if row == nil then return end
            local need = ctl.choiceNeed(row)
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
        if count > self._visible then widest = widest + (UI.SCROLLBAR_WIDTH or 12) end
        local ceiling = tonumber(opts.popupMaxWidth) or math.max(2 * width, 320)
        if widest > ceiling then widest = ceiling end
        self._wantWidth = widest
        if self:IsOpen() then placePopup(self) else applyWidth(self, widest) end
    end

    function frame:VisibleRows() return self._visible end
    function frame:ScrollOffset() return self._first end

    -- Show the rows from item `first + 1` on (clamped to the list). Answers whether
    -- the window moved.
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

    -- A new list, and which of it is chosen. The choice stays where it was when that
    -- item is still offered, else lands on `selectedId`, else the first item; a list
    -- with none shows `emptyText`. The caller is driving, so nothing is reported. An open
    -- list keeps its place unless the choice moved or a drill-down pick asked for it.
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

    -- The list and the catcher go together, whichever way the list went (a press on a
    -- row, the field, the catcher, or the field's own window hiding).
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
        ctl.hideFaded(self.popup)
        -- A hidden row hears no leave, so none keeps the pointer's lift for the next open.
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
        -- As many rows as the screen under the field holds, then the current choice
        -- brought into view (centred where the list has rows either side of it).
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
        ctl.showFaded(self.popup)
        local shown = self:IsOpen()
        if shown then
            ctl.openDropdown = self
            if opts.escape ~= false then UI.HoldEscape(self, ctl.closeDropdown) end
            local watcher = type(self.popup.IsMouseOver) == "function"
                and type(self.IsMouseOver) == "function" and ctl.pressWatcher() or nil
            local catcher = watcher == nil and ctl.dropCatcher() or nil
            if watcher then call(watcher, "RegisterEvent", "GLOBAL_MOUSE_DOWN") end
            if catcher then
                -- Under the list.
                local okLevel, level = call(self.popup, "GetFrameLevel")
                if okLevel and type(level) == "number" and level >= 2 then
                    call(catcher, "SetFrameLevel", level - 1)
                end
                call(catcher, "Show")
            end
        end
        return shown
    end

    -- Which way the list opens now, for a test or a surface: "right" or "left".
    function frame:PopupSide() return self._popupSide end

    function frame:Toggle()
        if self:IsOpen() then return self:Close() end
        return self:Open()
    end

    -- Every word again, for a translation that arrived after the build.
    local buttonRefresh = frame.Refresh
    function frame:Refresh()
        if popup then
            for i = 1, math.min(self._visible, #popup.rows) do popup.rows[i]:Refresh() end
        end
        return buttonRefresh(self)
    end

    -- The popup goes when the field does, so it is never found standing open the
    -- next time the field is shown.
    ctl.hookScript(frame, "OnHide", function(self) self:Close() end)
    -- And a list that went with something above it (its window closed under it) takes
    -- the catcher along: the catcher is the screen's child, and left up it would
    -- swallow the next click anywhere.
    if popup then ctl.hookScript(popup, "OnHide", function() standDown(frame) end) end

    bindRows(frame)
    if #items == 0 then
        frame:SetItems(items)
    -- Same fallback rule the tab bar states: a stored selection naming an item this
    -- build no longer ships leaves the first one showing, never an empty control.
    elseif not frame:Select(opts.selected) then
        frame:Select(items[1].id)
    end
    return frame
end

-- ── 14b. UI.TreeList — a tree of choices, docked open ───────────────────────
--
-- The pane form of the tree a dropdown also opens: one pooled choice row per visible node
-- under an "All" row, the client's own selection rule (a pick filters to the node and
-- opens its children, a press on any node of the open path steps back to that node's
-- parent, only the picked path is open), its own scrollbar in a band it always keeps, and
-- no keyboard.
--
-- Nodes: { key, level (1..3), name (untrusted words), children = { node, .. } | nil,
-- parent = node | nil, hidden = true | nil }; a hidden node and everything under it never
-- shows. SetNodes(roots) takes the WHOLE tree (its level-1 nodes in order) and indexes it
-- by key; each selection flattens the open path into one reused array, so a paint after
-- the first allocates nothing.
-- opts: onPick(key | nil) when a pick moved the selection (nil is All), allText (the All
-- row's words as a resolver; MARKET_CATEGORY_ALL), bg and border (the card's ground and
-- edge: bg.panel and line.hard, false for none), width, height, point.
-- Methods: SetNodes(roots), SetSelected(key) -> moved, Selected() -> key | nil,
-- SetCounts(fn) (fn(node) a node's count, fn(nil) the All row's; a non-number shows no
-- count), ContentHeight(), VisibleRows(), ScrollOffset(), ScrollTo(first - 1), and
-- `rows[i]` the pooled rows, row._node the node each shows (nil on the All row).
function ctl.onPath(node, selected)
    local up = selected
    while up ~= nil do
        if up == node then return true end
        up = up.parent
    end
    return false
end

-- Every node a reader sees for `selected`, depth first, into `out` from `n + 1`; answers
-- the last index filled.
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
        point = opts.point, bg = ground or nil, border = border or nil })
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

    -- The display index `i` (1 is All) as a node, nil for All.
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
        -- The words are written only when they change: the untrusted route sanitizes, and a
        -- paint that only moved the selection writes none.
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
        local current = row._current
        if row.selection then call(row.selection, current and "Show" or "Hide") end
        if row.mark then call(row.mark, current and "Show" or "Hide") end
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

    -- THE POOL FOLLOWS THE CARD: as many rows as its height holds whole, each as wide as
    -- the card less its edges and the scrollbar's band. Latched on the size.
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

    -- The display index of `node` (All is 1), or nil where it is not shown.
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

    -- `top`: the client's forceSelectionIntoView, the picked node at the pane's top unless
    -- every row fits; otherwise it is only brought into view. All keeps the pane's place
    -- (the client's RetainScrollPosition), which bindWindow clamps.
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

    -- The client's OnFilterClicked holds every node of the open path picked, so a press on
    -- any of them steps back to its parent; a category it lands on comes to the top.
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

-- ── 14c. UI.Menu — a few presses at the pointer ─────────────────────────────
--
-- A menu over a row, opened where the player's pointer is: ONE pooled frame for the
-- session, built at the first Open and shared by every menu (one layer is open at a time),
-- its rows the kit's choice rows. It opens toward the room (right and down, else left or
-- up, inside the screen), as wide as its widest words (UI.MENU_MIN_WIDTH to
-- UI.MENU_MAX_WIDTH, cut words saying themselves on hover), and shares the dropdown's one
-- open layer: opening it closes an open list and the reverse. Escape closes it and leaves
-- the window (UI.HoldEscape); a press elsewhere closes it and goes on to what it landed
-- on (where the client has no GLOBAL_MOUSE_DOWN, the catcher closes it and takes that
-- press); its owner hiding closes it; a press on a row closes it, then runs the row. No
-- keyboard. A second Open moves it. Each Open draws it at its owner's effective scale.
-- UI.Menu(owner, opts) answers a handle and builds nothing.
-- Handle: Open(entries, at) -> shown, entries = { { text = words | resolver, onPress,
-- disabled }, .. } and `at` the point to open at in UIParent's units ({ x, y }), or
-- { below = region } to hang under that region from its left edge (above it where the
-- screen has no room below; a press on it is left to it), or nil for the pointer
-- (GetCursorPosition over the menu's effective scale), the owner's centre where the client
-- cannot say; Rebind(entries) lays a new list in the open menu without moving it; Close();
-- IsOpen(); OwnerIs(frame).
-- THE CLIENT'S FILTER MENU's entries beside the plain press: `kind = "title"`, words that
-- head the entries under them and take no press; `kind = "check"`, a box before the words,
-- `checked` (a boolean, or a function answering one) and onToggle(checked); `kind =
-- "radio"`, one choice among its neighbours, marked as the current choice while `checked`
-- answers true, its onPress run; `kind = "range"`, a UI.LevelRange showing `min` and `max`
-- with onChange(min, max) and its `clamp`, committed on Enter, when a box's focus leaves
-- and as the menu closes, Escape in a box closing the menu; `kind = "gap"`, a strip of
-- space between groups. A check, a radio and a press with `keepOpen` leave the menu open,
-- and every row reads its `checked` again after them. `quality` draws a check's or a
-- radio's words in that item quality's ink.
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

-- A press that keeps the menu open: a check flips (a plain `checked` flips in place), a
-- radio or a keepOpen press runs, and every row reads its state again.
function ctl.menuPress(row)
    local entry = row._entry
    if type(entry) ~= "table" then return end
    local kind = entry.kind
    if kind == "check" then
        local now = not ctl.menuChecked(entry)
        if type(entry.checked) ~= "function" then entry.checked = now end
        if type(entry.onToggle) == "function" then pcall(entry.onToggle, now) end
        ctl.menuMarks(ctl.menuFrame)
        return
    end
    if kind == "radio" or entry.keepOpen == true then
        if type(entry.onPress) == "function" then pcall(entry.onPress) end
        ctl.menuMarks(ctl.menuFrame)
        return
    end
    ctl.menuFrame:Close()
    if type(entry.onPress) == "function" then pcall(entry.onPress) end
end

-- Each shown check's box and each radio's current-choice pair, from its entry.
function ctl.menuMarks(frame)
    if frame == nil or not ctl.menuShown() then return end
    for i = 1, #frame.rows do
        local row = frame.rows[i]
        local entry = row._entry
        local kind = type(entry) == "table" and entry.kind or nil
        local checked = (kind == "check" or kind == "radio") and ctl.menuChecked(entry)
        if row.box ~= nil then row.box:SetChecked(kind == "check" and checked) end
        local current = kind == "radio" and checked
        if row.selection then call(row.selection, current and "Show" or "Hide") end
        if row.mark then call(row.mark, current and "Show" or "Hide") end
        if row._current ~= current then
            row._current = current
            ctl.inkChoice(row)
        end
    end
end

function ctl.buildMenu()
    local root = _G.UIParent
    if type(root) ~= "table" then return nil end
    local menu = UI.Frame(root, { bg = "bg.hover", border = "line.hard", strata = "DIALOG",
        width = UI.MENU_MIN_WIDTH, height = themeRow("nav", 24) })
    if menu == nil then return nil end
    call(menu, "Hide")
    local okLevel, level = call(menu, "GetFrameLevel")
    if not okLevel or type(level) ~= "number" or level < 2 then call(menu, "SetFrameLevel", 2) end
    menu._fade = ctl.fadeIn(menu, ctl.OPEN_FADE_SECONDS)
    -- The press watcher reads an open layer's field and list: the menu is both.
    menu.popup = menu
    menu.rows = {}
    function menu:Close()
        -- The level boxes' last words are the range's, as the client's own menu fixes its
        -- range as it hides.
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
        ctl.hideFaded(self)
        for i = 1, #self.rows do
            if self.rows[i]._hovered then ctl.choiceLeave(self.rows[i]) end
        end
    end
    -- However it went (a pick, Escape, its owner or the screen hiding), the layer goes.
    ctl.hookScript(menu, "OnHide", function(self)
        if ctl.openDropdown == self or ctl.menuOwner ~= nil then self:Close() end
    end)
    ctl.menuFrame = menu
    return menu
end

-- A region's effective scale, nil where the client cannot say.
function ctl.scaleOf(region)
    local ok, scale = call(region, "GetEffectiveScale")
    if not ok or type(scale) ~= "number" or scale <= 0 or scale ~= scale then return nil end
    return scale
end

-- The menu frame at `scale` (over UIParent's). Its edge and marks are one physical pixel
-- sized at the old scale, so a move re-sizes the hairlines on the new grid.
function ctl.scaleMenu(frame, scale)
    local ok, current = call(frame, "GetScale")
    if ok and type(current) == "number" and math.abs(current - scale) < 1e-6 then return end
    if not call(frame, "SetScale", scale) then return end
    local theme = themeTable()
    if theme and type(theme.ResnapHairlines) == "function" then pcall(theme.ResnapHairlines) end
end

-- Where the menu's top-left goes, in the menu frame's own units (its owner's scale): at
-- the point, toward the room.
function ctl.menuPoint(menu, at, width, height)
    local root = _G.UIParent
    local rootScale = ctl.scaleOf(root) or 1
    local scale = ctl.scaleOf(ctl.menuFrame) or rootScale
    -- UIParent's units over the menu's.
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

-- The menu hung on `region`: under it from its left edge, over it where the screen has no
-- room below, from its right edge where the screen has none to the right. Placed on the
-- screen where the client can say where the region is, as a menu at the pointer is (a
-- layer of its own over the window); anchored to the region where it cannot.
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

-- An entry's height in the menu: a nav row, a title a little less, the level boxes a
-- control and a step of space each side, a gap a step.
function ctl.menuEntryHeight(entry, rowHeight)
    local kind = entry.kind
    if kind == "range" then return ctl.control("md", 22) + 2 * themeSpace("sm", 4) end
    if kind == "title" then return rowHeight - themeSpace("sm", 4) end
    if kind == "gap" then return themeSpace("sm", 4) end
    return rowHeight
end

-- One pooled row bound to `entry`'s kind; answers the width its words need.
function ctl.bindMenuRow(frame, row, entry, inset)
    local kind = entry.kind
    row._entry = entry
    row._quality = (kind == "check" or kind == "radio") and tonumber(entry.quality) or nil
    row._restPlain = kind == "title" and "text.mid" or "text.hi"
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
    local pressable = kind ~= "title" and kind ~= "gap" and kind ~= "range"
    row:SetUIEnabled(not pressable or entry.disabled ~= true)
    call(row, "EnableMouse", pressable and entry.disabled ~= true)
    -- SetUIEnabled paints the words in the row's own token: the state's ink again.
    row._words = nil
    ctl.inkChoice(row)
    if kind == "range" then
        local range = frame.range
        return range and (range:Measure() + 2 * inset + 2) or 0
    end
    return ctl.choiceNeed(row)
end

-- The menu's level boxes, made at the first range entry and shared by every menu.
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

-- `entries` laid in the menu frame: rows bound, sized and placed, the level boxes on a
-- range entry's place. Answers the width and height, or nil where a row cannot be made.
function ctl.layMenu(frame, entries)
    local rowHeight = themeRow("nav", 24)
    local inset = themeSpace("md", 8)
    local edge = ctl.onePixel(frame)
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
        local need = ctl.bindMenuRow(frame, row, entry, inset)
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
            -- A gap is space, and the level boxes stand on the menu itself: no press
            -- lies under either.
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
    -- Another menu's level boxes are committed to their own entry before this one's
    -- rows take the frame.
    if ctl.menuOwner ~= nil and ctl.menuOwner ~= menu and ctl.menuShown() then frame:Close() end
    -- The one frame is UIParent's child: it takes its owner's scale, so a window the
    -- player scaled opens a menu as large as the rows it opens over.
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
    if not ctl.menuShown() then ctl.showFaded(frame) end
    if not ctl.menuShown() then return false end
    -- Shown: the boxes and the marks read now.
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

-- A new list in the open menu, its top-left kept (raised only as far as the screen's foot
-- needs). The level boxes keep the words being typed in them.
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

-- ── 15. UI.ProgressBar ──────────────────────────────────────────────────────
--
-- A StatusBar where the client knows the type, a plain frame with a fill texture where
-- it does not (CreateFrame raises on an unknown type). A non-finite or out-of-range
-- pair renders an INDETERMINATE track, never a clamped number.
local DEFAULT_BAR_HEIGHT = 8

function UI.ProgressBar(parent, opts)
    opts = options(opts) or {}
    local height = type(opts.height) == "number" and opts.height or DEFAULT_BAR_HEIGHT
    local width = type(opts.width) == "number" and opts.width or 120
    local frame = createFrame("StatusBar", parent, opts.template)
    local usesStatusBar = frame ~= nil
    if not frame then
        frame = createFrame("Frame", parent, opts.template)
    end
    if not frame then return nil end
    frame._statusBar = usesStatusBar
    sizeFrame(frame, width, height)
    anchor(frame, opts.point)
    -- The track is the theme's bar.track, a graphic at 3:1 on the bar's ground, so the
    -- share still to read shows where the bar ends.
    frame.track = fillBackground(frame, "bar.track")

    local fillColor = opts.color or "accent"
    if usesStatusBar then
        call(frame, "SetMinMaxValues", 0, 1)
        call(frame, "SetValue", 0)
        -- A client StatusBar draws its fill FROM A TEXTURE, and SetStatusBarColor
        -- tints that texture: a bar given a colour and no texture draws no fill at
        -- all, so Shopping's run bar sat on the client as an empty track. The flat
        -- white, tinted below.
        call(frame, "SetStatusBarTexture", "Interface\\Buttons\\WHITE8X8")
        local r, g, b, a = themeColor(fillColor)
        if r ~= nil then call(frame, "SetStatusBarColor", r, g, b, a) end
    else
        frame.fill = createTexture(frame, "ARTWORK")
        if frame.fill then
            paintTexture(frame.fill, fillColor)
            call(frame.fill, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
            call(frame.fill, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.fill, "SetWidth", 0)
        end
    end
    -- NOT `_width`: a frame's own bookkeeping field names are the client's, and a
    -- widget that parks its geometry on one is a widget whose arithmetic silently
    -- follows somebody else's resize.
    frame._barWidth = width

    -- Latched on BOTH inputs, so a list rebinding the same pair to the same bar
    -- does no arithmetic and no client call at all.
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
        if self._statusBar then
            call(self, "SetValue", valid and fraction or 0)
        elseif self.fill then
            call(self.fill, "SetWidth", valid and (self._barWidth * fraction) or 0)
        end
        -- The track only changes colour when VALIDITY changes, so it is latched
        -- separately from the pair: repainting the same colour on every tick is a
        -- client call per row per frame, bought for nothing.
        local trackToken = valid and "bar.track" or "line.soft"
        if self.track and self._trackToken ~= trackToken then
            self._trackToken = trackToken
            paintTexture(self.track, trackToken)
        end
        return valid
    end

    function frame:Fraction() return self._fraction end
    function frame:IsIndeterminate() return self._indeterminate == true end

    -- The first pair is always READ, a missing one included: a fresh bar's nil/nil
    -- latch must not match "no pair" and claim a determinate 0%.
    frame._done = frame
    frame:SetProgress(opts.done, opts.total)
    return frame
end

-- ── 16. UI.Divider ──────────────────────────────────────────────────────────
--
-- `thickness` is in physical pixels (1). The caller's own `point` REPLACES the default
-- pair rather than adding to it: a rule pinned on its own two corners and also on the
-- parent's midline takes its thickness from the anchors, not from the grid.
function UI.Divider(parent, opts)
    opts = options(opts) or {}
    local vertical = opts.orientation == "V"
    local texture = ctl.rule(parent, "OVERLAY", opts.color or "line.soft",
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

-- Its own scope: Lua 5.1 allows 200 active locals in one chunk and this file's main
-- chunk sits near that limit, so a section whose locals nothing after it reads keeps
-- them inside a do-block. Its UI.* functions stay public.
do
-- ── 17. UI.Badge — the state pill ───────────────────────────────────────────
--
-- Glyph, then colour, then a short word: state is never carried by hue alone.
-- `opts.wordColor`: "state" (the default) paints the word in the state's colour, which
-- clears 4.5:1 on a panel or window ground; "text" paints it text.hi and leaves the hue
-- to the glyph, the shape a list row needs (rule L2).
--
-- THE GLYPH SITS IN A FIXED SLOT (UI.BADGE_GLYPH_SLOT), centred, one type step above
-- the word, so every word in a column starts at one x whatever the mark's advance. The
-- slot starts at the badge's own edge, so a 14-wide glyph-only badge holds it whole.
--
-- ONE STATUS VOCABULARY (UI.STATUS_IDS): ready, queued, waiting, blocked, attention,
-- done, skipped, each ONE tone and ONE word on every surface. `SetStatus(id, reason)`
-- draws the reason after the word in text.mid ("! Blocked · bank closed");
-- `SetState(state, key, fallback)` (or `SetState(state, resolver)`) is the free form;
-- `SetCount(n)` draws a count after the mark (a nav row's "! 2").
UI.BADGE_GLYPH_SLOT = 12

-- One function per word, the literal key beside its fallback where the locale
-- scanner reads the pair; resolved at call time (rule 4). A status word is a label:
-- capitalised, no full stop. `glyph` is a status's own mark where it shares its tone
-- with another status (Done with Ready, Skipped with Queued), so a column tells them
-- apart without the word; ASCII, like every state mark.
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

-- The vocabulary's ids, in the order a legend lists them.
UI.STATUS_IDS = { "ready", "queued", "waiting", "blocked", "attention", "done", "skipped" }

-- The theme state (tone) a status id renders in, or nil for an id this build does
-- not ship.
function UI.StatusState(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    return entry and entry.state or nil
end

-- The word for a status id, or nil (never the id itself: "BLOKCED" on screen is a
-- typo shipped to a player).
function UI.StatusWord(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.word()
end

-- The mark for a status id: its own where it has one, else its tone's; nil for an id
-- this build does not ship.
function UI.StatusGlyph(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.glyph or stateGlyph(entry.state)
end

-- The atlas glyph a status id's mark draws: its own where it has one, else its tone's.
function UI.StatusGlyphName(id)
    local entry = type(id) == "string" and STATUS[id] or nil
    if not entry then return nil end
    return entry.glyphName or UI.StateGlyphName(entry.state)
end

function UI.Badge(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("compact", 16),
        point = opts.point, bg = opts.bg,
    })
    if not frame then return nil end
    local xs = themeSpace("xs", 2)
    frame.glyph = UI.Label(frame, {
        font = "body", width = UI.BADGE_GLYPH_SLOT, justify = "CENTER",
        point = { "LEFT", frame, "LEFT", 0, 0 },
    })
    -- The mark the slot shows: the atlas's glyph in the state's hue, over the ASCII
    -- mark it stands in for.
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "body", UI.BADGE_GLYPH_SLOT)
    frame.text = UI.Label(frame, {
        font = "small",
        point = { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT", xs, 0 },
    })
    if not frame.glyph and not frame.text then return nil end
    frame._wordColor = opts.wordColor == "text" and "text" or "state"
    -- A reason is bounded by the badge's right edge only when the badge HAS one: a
    -- width, or two horizontal anchors the caller declares with `bounded`.
    frame._bounded = type(opts.width) == "number" or opts.bounded == true
    frame._baseWidth = type(opts.width) == "number" and opts.width or nil
    frame._wordCut = false

    -- The hues for the current state, painted unconditionally: the state's latch is
    -- SetState's business, and a colour-vision broadcast has to be able to repaint a
    -- state that did not change.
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

    -- What follows the mark, in order: the word, the count, the reason. Each anchors
    -- to the last one SHOWN, so a badge with no word puts its count right after the
    -- mark. Latched on the shape, so a rebind that keeps it re-anchors nothing.
    local function hasText(region)
        if region == nil then return false end
        local ok, text = call(region, "GetText")
        return ok and type(text) == "string" and text ~= ""
    end
    -- THE WORD STOPS AT THE BADGE'S EDGE where the badge has one (`_bounded`): a word
    -- with nothing after it is pinned on both edges and the client cuts it with its
    -- ellipsis; a word with a count or reason after it keeps its own width unless it
    -- alone is wider than the badge, when it is cut the same way and they stand down.
    local function wordCut(self, word, tailed)
        if not self._bounded or self.text == nil then return false end
        local ok, width = call(self, "GetWidth")
        if not ok or type(width) ~= "number" or width ~= width or width <= 0 then
            width = self._baseWidth
        end
        -- The room the word has: the badge less the glyph's slot and the gap after it
        -- (the column gap follows the cell's edge). A mark-only badge has none, and its
        -- word region keeps its one anchor.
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
        local shape = (word and 1 or 0) + (count and 2 or 0) + (reason and 4 or 0)
            + (cut and 8 or 0)
        if self._tailShape == shape then return end
        self._tailShape = shape
        if self.text ~= nil and self._wordCut ~= cut then
            self._wordCut = cut
            call(self.text, "ClearAllPoints")
            call(self.text, "SetPoint", "LEFT", self.glyph or self,
                self.glyph and "RIGHT" or "LEFT", xs, 0)
            if cut then call(self.text, "SetPoint", "RIGHT", self, "RIGHT", 0, 0) end
        end
        -- A cut word leaves its tail no room: the count and the reason stand down
        -- (off the screen, still held by the badge) until the word fits again.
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
        local last = word and self.text or self.glyph or self
        local lastPoint = (last == self) and "LEFT" or "RIGHT"
        if self.count then
            call(self.count, "ClearAllPoints")
            call(self.count, "SetPoint", "LEFT", last, lastPoint, xs, 0)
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

    -- `statusId`, one of UI.STATUS_IDS, draws that status's own mark under a word a surface
    -- resolves itself (the Auctioning queue's "Skipped" wears the kit's ">").
    function frame:SetState(state, key, fallback, statusId)
        if self._status == nil and self._state == state and self._key == key
            and self._statusId == statusId then
            if key == nil then
                -- NO WORD MEANS NO WORD, whoever wrote the one standing there: a caller
                -- may write `badge.text` after a keyless SetState, and this latch
                -- watches only its own arguments. Read off the region, so a blank
                -- badge costs no write.
                if hasText(self.text) then
                    self.text:Clear()
                    if self._bounded or self.count or self.reason then placeTail(self) end
                end
                return true
            end
            -- A locale may have arrived since; the word re-resolves, the colour
            -- does not need to.
            if self.text then ctl.setWord(self.text, key, fallback) end
            return true
        end
        local hadStatus = self._status ~= nil
        self._status, self._statusReason = nil, nil
        self._state, self._key, self._statusId = state, key, statusId
        if self.glyph then applyText(self.glyph, statusId and UI.StatusGlyph(statusId) or stateGlyph(state)) end
        ctl.showStateMark(self.glyphMark, self.glyph,
            statusId and UI.StatusGlyphName(statusId) or UI.StateGlyphName(state))
        if self.text then
            -- No word CLEARS the word region and leaves it shown: a caller that writes
            -- its own word afterwards (the Tasks State column) must find it visible, and
            -- Label:SetResolver re-shows only a region an untrusted refusal hid.
            if key == nil then
                self.text:Clear()
                call(self.text, "Show")
            else
                call(self.text, "Show")
                ctl.setWord(self.text, key, fallback)
            end
        end
        paintHues(self)
        -- A status's reason belongs to that status: the free form says only what it
        -- was handed.
        if hadStatus and self._reason ~= nil then self:SetReason(nil) end
        if self._bounded or self.count or self.reason then placeTail(self) end
        return true
    end

    -- One of UI.STATUS_IDS, with an optional reason (a resolver, a locale-resolved
    -- string, or nil). An unknown id renders the quiet muted mark with no word and
    -- answers false. Latched on both arguments, so a list rebinding the same row to
    -- the same status allocates nothing.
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
        if self.glyph then applyText(self.glyph, UI.StatusGlyph(id)) end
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

    -- The reason after the word, text.mid, one line (bounded by the badge's right
    -- edge where it has one), led by a middle dot so it never runs on from the word.
    -- A resolver or a locale-resolved string; nil clears it. Built on first use, so
    -- the hundred badges of a list that gives no reasons build nothing.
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
            self.reason = UI.Label(self, { font = "small", color = "text.mid" })
            if self.reason == nil then return false end
            -- ONE resolver per badge, reading the reason off the badge, so a row
            -- rebound to a new reason allocates no closure.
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

    -- A count after the word (or the mark), in text.mid, not the state's hue: on a
    -- selected or hovered row `danger` and `info` fall under the 4.5:1 a figure needs
    -- (rule L2). The mark carries the hue. nil clears it.
    function frame:SetCount(n)
        n = tonumber(n)
        if n ~= nil and (n ~= n or n == math.huge or n == -math.huge) then n = nil end
        if n ~= nil then n = math.floor(n) end
        if self._count == n then return true end
        self._count = n
        if n == nil then
            if self.count then self.count:Clear() end
            placeTail(self)
            if self._baseWidth ~= nil then call(self, "SetWidth", self._baseWidth) end
            return true
        end
        if self.count == nil then
            self.count = UI.Label(self, { font = "small", color = "text.mid" })
            if self.count == nil then return false end
        end
        local digits = tostring(n)
        if type(BBB.GroupDigits) == "function" then digits = BBB.GroupDigits(digits) end
        applyText(self.count, digits)
        placeTail(self)
        -- A badge built to a width (a nav row's 14) grows to hold its count, so the
        -- figure is inside the frame it belongs to rather than hanging past its edge.
        if self._baseWidth ~= nil then
            local need = UI.BADGE_GLYPH_SLOT + xs
            if hasText(self.text) then need = need + UI.TextWidth(self.text, 0) + xs end
            need = math.ceil(need + UI.TextWidth(self.count, 0) + xs)
            call(self, "SetWidth", math.max(self._baseWidth, need))
        end
        return true
    end

    function frame:StateKey() return self._state end
    function frame:StatusId() return self._status end
    function frame:Count() return self._count end
    function frame:WordColor() return self._wordColor end

    -- The theme broadcast: a colour-vision change repaints the hue of the state
    -- already on screen.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" then return end
        paintHues(self)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end
    -- A bounded badge follows its own width: a list re-sizes its cells when a column
    -- gives way, and the word that fitted beside its reason may no longer.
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

-- ── 18. UI.ItemCell — icon, name, quality, and the three link conventions ───
--
-- Each feature-detected and pcall'd, each degrading to "the row still selects":
--   click  — HandleModifiedItemClick(link): shift inserts the link, ctrl dresses.
--   hover  — GameTooltip:SetHyperlink(link), or SetItemByID(id) before the link is
--            known, behind the ours-only dismissal.
--   search — UI.SearchBox reduces the link the client inserts.
-- opts.interactive = false turns all three off (a dropdown's cell must SELECT).
--
-- THE ASYNC HALF: GetItemInfo answers nil for an uncached item, so the cell renders the
-- caller's name (else placeholder, else the id) and waits for the data. Both event
-- spellings are registered, each pcall'd (RegisterEvent raises on one the client does
-- not publish); neither registering means the placeholder stands. No poll, no spinner.
local ITEM_DATA_EVENTS = { "ITEM_DATA_LOAD_RESULT", "GET_ITEM_INFO_RECEIVED" }

local itemWatcher = nil
local itemWaiters = nil

-- THE NAMESPACE'S TYPE before its first index: `_G.C_Item and _G.C_Item.Member` raises
-- on a non-table another addon left there, before any pcall. NAMESPACED FIRST, the
-- bare global as the fallback: the bare GetItemIcon, GetItemInfo and
-- GetItemQualityColor are Blizzard_DeprecatedItemScript aliases (behind the
-- loadDeprecationFallbacks CVar) due to retire.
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

-- The icon with no item-info read: the icon reader, else GetItemInfoInstant's fifth
-- return. Both answer from the client's own data whether or not the item is cached.
function ctl.instantIcon(id)
    local path = itemIcon(id)
    if path ~= nil then return path end
    local instant = itemApi("GetItemInfoInstant") or _G.GetItemInfoInstant
    if type(instant) ~= "function" then return nil end
    local ok, _, _, _, _, icon = pcall(instant, id)
    if not ok then return nil end
    return icon
end

-- A QUALITY'S INK: the client's colour (its reader, else ITEM_QUALITY_COLORS) lifted to
-- the text floor on bg.active, the lightest ground a row takes (Theme.liftInk), so a
-- rare or epic name reads on a selected row as well as at rest. Memoized per quality on
-- the client's colour (a client may let the player recolour qualities), dropped on a
-- theme broadcast (a host ground moves bg.active). nil where neither answers.
ctl.qualityInks = {}

function ctl.qualityInk(quality)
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
    local ink = ctl.qualityInks[quality]
    if ink ~= nil and ink.r == r and ink.g == g and ink.b == b then
        return ink[1], ink[2], ink[3]
    end
    local lr, lg, lb = r, g, b
    local theme = themeTable()
    if theme and type(theme.liftInk) == "function" then
        local ok, nr, ng, nb = pcall(theme.liftInk, r, g, b, "bg.active")
        if ok and type(nr) == "number" then lr, lg, lb = nr, ng, nb end
    end
    ink = ink or {}
    ink.r, ink.g, ink.b, ink[1], ink[2], ink[3] = r, g, b, lr, lg, lb
    ctl.qualityInks[quality] = ink
    return lr, lg, lb
end

-- A name in its quality's ink. False where the quality has none, and the caller paints
-- the ordinary text colour.
function ctl.paintQuality(region, quality)
    local r, g, b = ctl.qualityInk(quality)
    if r == nil then return false end
    return (call(region, "SetTextColor", r, g, b, 1))
end

-- An item cell's name in the low ink, text.mid while its row is raised (SetRaised).
function ctl.paintLowInk(cell)
    cell._lowInk = true
    return paintText(cell.text, cell._raised and "text.mid" or "text.low")
end

-- The waiting set is bounded (a list of ten thousand uncached items would hold every
-- cell): at the cap the whole set is dropped, the documented no-retry state. The
-- watcher's memory of refused ids shares the cap.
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
    -- The ids the client answered with a FAILED load: see the handler.
    frame._unloadable, frame._unloadableCount = {}, 0
    call(frame, "SetScript", "OnEvent", function(_, _, first, loaded)
        local id = tonumber(first)
        if id == nil then return end
        local waiting = itemWaiters[id]
        if waiting == nil then return end
        itemWaiters[id] = nil
        -- A FAILED load (success = false on either event) wakes no waiter and the id is
        -- not asked for again, or a refused id would repaint and re-ask forever. A
        -- client that sends no second argument is read as a load.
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
        -- A waiter is a cell, repainted while it still shows that item, or a
        -- function (UI.ItemName's `onArrive`) called with the id.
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
    -- The client already refused this id: the placeholder stands, and nothing waits.
    if watcher._unloadable[id] then return false end
    if itemWaiters[id] == nil then
        local distinct = 0
        for _ in pairs(itemWaiters) do distinct = distinct + 1 end
        if distinct >= MAX_ITEM_WAITERS then itemWaiters = {} end
        itemWaiters[id] = {}
    end
    itemWaiters[id][cell] = true
    -- Ask, where the client publishes an asker. Where it does not we only observe:
    -- the data arrives when something else asks for it, and a poll would be the
    -- spinner this product does not ship.
    local loader = itemApi("RequestLoadItemDataByID")
    if type(loader) == "function" then pcall(loader, id) end
    return true
end

--- The client's name for item `id`, or nil while it has not cached the item, for a
--- surface that draws a name as plain text rather than through a cell. With
--- `onArrive`, a nil answer also waits for the item's data, on the same watcher, bound
--- and events as a cell, and calls `onArrive(id)` once it arrives; never on a failed
--- load, after which the id answers nil and nothing waits for it again.
--- `onArrive` should be one stable function per surface: it keys the waiting set, so a
--- repaint asking again adds nothing, and it runs inside the event, so it repaints on
--- its own debounce.
function UI.ItemName(id, onArrive)
    local n = tonumber(id)
    if n == nil then return nil end
    local name = itemInfo(n)
    if type(name) == "string" and name ~= "" then return name end
    if type(onArrive) == "function" then awaitItem(onArrive, n) end
    return nil
end

-- opts.mouse = false keeps the cell off the mouse: a list row owns the mouse (its
-- selection click, double-click and tooltip) and routes the modified click itself.
--
-- opts.iconSlot: "keep" (the default) holds the icon's room whether or not an icon
-- shows, so every name in a column starts at one x; "fit" gives it back while no icon
-- shows, for a cell that stands alone or a column with no icons.
-- `cell:SetIconSlot(mode)` moves it later; `cell:NameInset()` / `cell:ShowsIcon()`
-- answer where the name starts and why.
function UI.ItemCell(parent, opts)
    opts = options(opts) or {}
    local size = type(opts.size) == "number" and opts.size or DEFAULT_ICON_SIZE
    local frame = UI.Frame(parent, {
        kind = "Button", width = opts.width, height = opts.height or size,
        point = opts.point,
    })
    if not frame then return nil end
    frame._interactive = opts.interactive ~= false
    -- opts.placeholder(id): the caller's words for an uncached item nobody named
    -- ("item 8831"), a locale string; without one the cell shows the bare id.
    frame._placeholder = type(opts.placeholder) == "function" and opts.placeholder or nil
    frame._showName = opts.showName ~= false
    frame._quality = opts.quality ~= false
    frame._iconSize = size
    frame._iconSlot = opts.iconSlot == "fit" and "fit" or "keep"
    -- Nothing is drawn in the slot until an item says what: a fresh "fit" cell starts
    -- its name at its own edge.
    frame._iconShown = false
    frame._cellWidth = type(opts.width) == "number" and opts.width or nil
    if opts.mouse == false then call(frame, "EnableMouse", false) end

    frame.icon = createTexture(frame, "ARTWORK")
    if frame.icon then
        call(frame.icon, "SetPoint", "LEFT", frame, "LEFT", 0, 0)
        call(frame.icon, "SetWidth", size)
        call(frame.icon, "SetHeight", size)
    end
    if frame._showName then
        -- Bounded on BOTH edges: an item name is the widest thing in most rows, and a
        -- name with no right edge ran on under the next column. placeName moves its
        -- left edge with the slot.
        frame.text = UI.Label(frame, {
            font = "body", color = "text.hi",
            point = { { "LEFT", frame, "LEFT", 0, 0 }, { "RIGHT", frame, "RIGHT", 0, 0 } },
        })
    end

    -- Where the name starts: after the icon's room, or at the cell's own edge while a
    -- "fit" cell shows no icon. A client that made no icon region keeps the gap it
    -- always had.
    function frame:NameInset()
        local sm = themeSpace("sm", 4)
        if self.icon == nil then return sm end
        if self._iconSlot == "fit" and not self._iconShown then return 0 end
        return self._iconSize + sm
    end

    function frame:ShowsIcon() return self._iconShown == true end

    -- The name's left edge at the inset and its width the cell's less it, so a client
    -- (and the harness) truncates it at the column's edge. Latched on both, so a
    -- rebind that moves nothing re-anchors nothing.
    local function placeName(self)
        local text = self.text
        if text == nil then return end
        local inset = self:NameInset()
        if self._nameInset ~= inset then
            self._nameInset = inset
            call(text, "ClearAllPoints")
            call(text, "SetPoint", "LEFT", self, "LEFT", inset, 0)
            call(text, "SetPoint", "RIGHT", self, "RIGHT", 0, 0)
        end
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

    -- The icon shown or hidden, and the name placed for it.
    local function showIcon(self, shown)
        if self.icon then call(self.icon, shown and "Show" or "Hide") end
        self._iconShown = shown and self.icon ~= nil or false
        placeName(self)
    end

    function frame:SetIconSlot(mode)
        local slot = mode == "fit" and "fit" or "keep"
        if self._iconSlot == slot then return false end
        self._iconSlot = slot
        placeName(self)
        return true
    end
    placeName(frame)

    -- AS TALL AS THE TALLER OF ITS TWO PARTS. A compact row's icon is 12 and the name
    -- beside it is a 14.4-unit line of the body face: a cell that took the icon's
    -- height hung its name out of its own box, top and bottom.
    local function cellHeight(self, icon)
        local h = icon
        if self.text ~= nil then
            local line = lineHeightOf(self.text, "body")
            if line > h then h = line end
        end
        return h
    end
    if opts.height == nil then call(frame, "SetHeight", cellHeight(frame, size)) end

    -- A list re-sizes its cells when its columns lay out; the name's own width
    -- follows, so a client (and the harness) truncates it at the column's edge.
    function frame:SetCellWidth(width)
        local w = tonumber(width)
        if w == nil then return false end
        call(self, "SetWidth", w)
        self._cellWidth = w
        placeName(self)
        return true
    end

    -- A density change re-sizes the icon a pooled cell already carries, and the name
    -- beside it moves with the slot.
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

    -- The item NAME is client-supplied, not off-disk, so it takes the trusted path:
    -- section 9.2a draws the boundary at "did this string come from disk", and the
    -- client's own item cache is the one string source on this cell that did not.
    function frame:Invalidate()
        local id = self._itemId
        if id == nil then return false end
        local name, link = itemInfo(id)
        self._link = link
        if self.icon then
            local path = itemIcon(id)
            if path ~= nil then call(self.icon, "SetTexture", path) end
            showIcon(self, path ~= nil)
        end
        if not self.text then return name ~= nil end
        if name == nil then
            -- Not cached yet: the name the caller holds for it (a ledger row's, a
            -- link's), else the caller's placeholder, else the id. The data event
            -- repaints it with the client's own.
            if self._fallbackName ~= nil
                and applyUntrusted(self.text, self._fallbackName, nil, false) then
                self._lowInk = false
                paintText(self.text, "text.hi")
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
        self._lowInk = false
        if not (self._quality and ctl.paintQuality(self.text, self._itemQuality)) then
            paintText(self.text, "text.hi")
        end
        return true
    end

    -- Latched on the id: rebinding a recycled row to the same item costs one
    -- comparison.
    --
    -- `name` is the caller's own name for the item, OFF DISK (sanitized path): shown
    -- for an item with no id at all (a sale booked from a mailbox invoice) and until an
    -- uncached item's data arrives. A link carries its name between its brackets.
    -- `isTitle` marks the name as the caller's own words for the row (a plan's title):
    -- drawn as a name, never looked up, so it cannot take some item's link and tooltip.
    function frame:SetItem(itemKeyOrId, quality, name, isTitle)
        local id = tonumber(itemKeyOrId)
        if id == nil and type(itemKeyOrId) == "string" then
            id = tonumber(itemKeyOrId:match("item:(%d+)"))
            if name == nil then name = itemKeyOrId:match("|h%[(.-)%]|h") end
        end
        if type(name) ~= "string" or name == "" then name = nil end
        if id == nil and name ~= nil and isTitle ~= true then
            -- A cached name answers with the item's link. THE LIMIT: a name answers
            -- ONE id, and Retail's quality-tier reagents share one name, so a caller
            -- that knows the id passes it.
            local _, link = itemInfo(name)
            id = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        end
        -- The latch also holds the name: a fresh cell and an id-less row both carry a
        -- nil id, and a latch on the id alone drew the first such row as nothing.
        if self._latched and self._itemId == id and self._itemQuality == quality
            and self._fallbackName == name then
            return self._resolved == true
        end
        self._latched = true
        if self._bindLatched then self._bindLatched, self._boundName = false, nil end
        self._itemId, self._itemQuality, self._fallbackName = id, quality, name
        self._resolved = false
        if id == nil then
            -- Nothing links or tooltips an item the cell cannot name by id, and the
            -- last item's link must not stay behind for the hover and shift-click.
            self._link = nil
            showIcon(self, false)
            if self.text then
                if name ~= nil and applyUntrusted(self.text, name, nil, false) then
                    self._lowInk = false
                    paintText(self.text, "text.hi")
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

    -- A name the caller already read from the client's own cache (a list's warmer that
    -- asks the item API itself), drawn with its quality colour and icon and NO item-info
    -- read, so a scroll asks the client nothing per row; a nil name draws "Item <id>" in
    -- the low text (the client composes it, so the row allocates nothing) and waits for
    -- nothing. Latched on all three; the link is read on first ask.
    function frame:BindItem(id, name, quality)
        if type(name) ~= "string" or name == "" then name = nil end
        if self._bindLatched and self._itemId == id and self._boundName == name
            and self._itemQuality == quality then
            return name ~= nil
        end
        local iconStale = not self._bindLatched or self._itemId ~= id
        self._bindLatched, self._latched = true, false
        self._itemId, self._itemQuality, self._boundName = id, quality, name
        self._fallbackName, self._resolved = nil, name ~= nil
        self._link, self._linkAsked = nil, false
        if iconStale and self.icon then
            local path = nil
            if id ~= nil then path = ctl.instantIcon(id) end
            if path ~= nil then call(self.icon, "SetTexture", path) end
            showIcon(self, path ~= nil)
        end
        if self.text then
            if name == nil then
                local fmt = type(id) == "number" and id == math.floor(id) and id >= 0
                    and id < ctl.COUNT_LIMIT and ctl.itemFallbackFormat() or nil
                if not (fmt and applyFormatted(self.text, fmt, id)) then
                    applyText(self.text, ctl.mutedGlyph())
                end
                ctl.paintLowInk(self)
            else
                applyText(self.text, name)
                self._lowInk = false
                if not (self._quality and ctl.paintQuality(self.text, quality)) then
                    paintText(self.text, "text.hi")
                end
            end
        end
        return name ~= nil
    end

    -- Rule L1 for a name drawn in the low ink (the "Item N" fallback, a placeholder, the
    -- muted glyph): UI.List says whether the row under it is raised, and the low ink
    -- rises to text.mid with it. A quality's ink already reads on the raised grounds.
    function frame:SetRaised(raised)
        raised = raised and true or false
        if self._raised == raised then return false end
        self._raised = raised
        if self._lowInk and self.text then ctl.paintLowInk(self) end
        return true
    end

    -- A bound cell reads its link on the first ask (a hover, a click), and only for a
    -- named item: an unnamed one has nothing to link yet, and asking would start the
    -- client's load outside the caller's own pacing.
    function frame:ItemLink()
        if self._link == nil and self._bindLatched and not self._linkAsked
            and self._boundName ~= nil and self._itemId ~= nil then
            self._linkAsked = true
            local _, link = itemInfo(self._itemId)
            if type(link) == "string" then self._link = link end
        end
        return self._link
    end

    -- A cell built off the mouse (a list row's, which owns the click, the hover and
    -- the tooltip itself) carries no mouse script at all: none of the three could
    -- ever fire, and a script left on a mouse-less Button still reads as a control
    -- to anything that asks what the player can click.
    if opts.mouse == false then
        if opts.item ~= nil then frame:SetItem(opts.item, opts.itemQuality) end
        return frame
    end

    call(frame, "SetScript", "OnClick", function(self, ...)
        local link = self._interactive and self:ItemLink() or nil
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

-- ── 19. UI.StateView — six variants, one model ──────────────────────────────
--
-- `refused` is its own variant: `unsupported` is MUTED on purpose, and an action the
-- client just refused must fail VISIBLY. No indefinite spinner: `loading` carries a
-- deadline and converts itself to `error` through ONE timer per loading state, latched
-- by a generation counter; `working` is a long job of the player's own (a scan), with
-- a bar where it can count and no deadline.
--
-- Three lines in falling strength (title text.hi, reason text.mid, next step text.low),
-- then the next-step press where an in-game action exists (`model.action`). The
-- register is carried by the MARK: the danger variants lead with the danger glyph in a
-- fixed slot, the muted ones draw none (a dash before "Nothing here yet" reads as a
-- row), though the muted glyph is still WRITTEN to the hidden region for readers.
--
-- Two placements: "top" (the default), inset by `opts.inset`, for a short pane; and
-- "center", about two fifths down and at most UI.STATE_CENTER_MAX_WIDTH wide, where the
-- view stands in for a list or a section. Rows advance by what each MEASURED.
UI.STATE_LOADING_TIMEOUT = 8
UI.STATE_GLYPH_SLOT = 14
UI.STATE_CENTER_MAX_WIDTH = 440
UI.STATE_PROGRESS_WIDTH = 220
-- The most lines a TOP-placed view's reason takes, where the view is tall enough to
-- hold its whole block at that cap (Layout); a shorter view keeps two.
UI.STATE_TOP_REASON_LINES = 4

local STATE_VARIANTS = {
    empty = { state = "muted", muted = true },
    loading = { state = "muted", muted = true, deadline = true },
    working = { state = "info", muted = false, progress = true },
    error = { state = "danger", muted = false, glyph = true },
    unsupported = { state = "muted", muted = true },
    refused = { state = "danger", muted = false, glyph = true },
}

local STATE_PLACEMENTS = { top = true, center = true }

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
    frame.glyph = UI.Label(frame, {
        font = "head", width = UI.STATE_GLYPH_SLOT, justify = "CENTER",
    })
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "head", UI.STATE_GLYPH_SLOT)
    -- The view comes up over 0.12 s as it appears and when its variant changes (D5);
    -- the same variant set again, a refresh, does not flicker.
    frame._fade = ctl.fadeIn(frame, ctl.OPEN_FADE_SECONDS)
    ctl.hookScript(frame, "OnShow", ctl.playFade)
    frame.title = UI.Label(frame, { font = "head", color = "text.hi" })
    -- BOUNDED on both edges to the block's width: two lines at most for the reason,
    -- three for the next step (the longest sentence a view says, in German).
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

    -- How far a row pushes the next: a whole nav row at least, more when it folded; a
    -- folded row keeps a paragraph's gap (`pad`) under it, not the 4-unit `gap`.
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

    -- Every region of the block, re-placed from what is shown and what it measured.
    -- Runs on Set and when the view's own size moves (the client folds the sentences
    -- at the new width, and a centred block re-centres).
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
        local glyphShown = shape.glyph == true and self.glyph ~= nil
        if self.glyph then call(self.glyph, glyphShown and "Show" or "Hide") end
        ctl.showStateMark(self.glyphMark, self.glyph, UI.StateGlyphName(shape.state),
            glyphShown)
        local progressShown = self.progress ~= nil and self._progressShown == true
        local actionShown = self.action ~= nil and self._actionShown == true

        -- Pass one: the block's height, for a centred block's vertical placement.
        local blockH = 0
        if titled or glyphShown then blockH = blockH + rowStep end
        -- The sentences fold at the block width, so it is set before they measure. A
        -- centred block stands in for a whole list and has the room: its reason may
        -- take three lines where a pane's top-left state keeps two.
        if center and blockW then
            call(self.because, "SetWidth", blockW)
            call(self.nextStep, "SetWidth", blockW)
        elseif not center and width then
            -- A top-placed block spans the view less its insets. Its anchors say so
            -- only once it is placed, below, so the first measure would fold the
            -- sentences at no width at all and under-count their lines.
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
        -- The press's note (SetActionNote) goes with the press.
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
        -- A TOP-PLACED VIEW WITH THE ROOM TAKES MORE LINES: where the view's height
        -- holds the block with the reason at UI.STATE_TOP_REASON_LINES, the reason takes
        -- them; a short pane keeps two.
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

        local y = inset
        if center then
            local height = measured(self, "GetHeight") or tonumber(opts.height)
            if height and height > blockH + 2 * inset then
                y = math.max(inset, math.floor((height - blockH) * 0.4))
            end
        end

        -- The title row: the danger mark in its slot, then the title. A hidden mark
        -- keeps an anchor at the row's start, so it is never an unplaced region.
        if self.glyph and not glyphShown then
            call(self.glyph, "ClearAllPoints")
            call(self.glyph, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
        end
        if titled or glyphShown then
            local slot = UI.STATE_GLYPH_SLOT
            if center then
                local titleW = 0
                if titled then
                    -- Whole units and one to spare, as the kit's other measured widths:
                    -- a title set to its exact fractional measure can be cut by a face
                    -- that draws a hair wider. A title too long is cut at the block's edge.
                    titleW = math.ceil(UI.TextWidth(self.title, 0)) + 1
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
            -- No title row: both regions still carry an anchor, on the row the
            -- reason now takes, so nothing in the view is left unplaced.
            if self.glyph then
                call(self.glyph, "ClearAllPoints")
                call(self.glyph, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -y)
            end
            place(self, self.title, y, false)
        end
        place(self, self.because, y, center, blockW)
        if becauseShown then y = y + advance(self.because) end
        if self.progress then
            call(self.progress, progressShown and "Show" or "Hide")
            call(self.progress, "ClearAllPoints")
            if center then
                call(self.progress, "SetPoint", "TOP", self, "TOP", 0, -(y + gap))
            else
                call(self.progress, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -(y + gap))
            end
            if progressShown then y = y + rowStep end
        end
        place(self, self.nextStep, y, center, blockW)
        if nextShown then y = y + advance(self.nextStep) end
        if self.action then
            call(self.action, "ClearAllPoints")
            if center then
                call(self.action, "SetPoint", "TOP", self, "TOP", 0, -(y + gap))
            else
                call(self.action, "SetPoint", "TOPLEFT", self, "TOPLEFT", inset, -(y + gap))
            end
        end
        if self.actionNote then
            place(self, self.actionNote, y + gap + rowStep + gap, center, blockW)
        end
        self._blockHeight = blockH
        return blockH
    end

    -- A line under the next-step press saying why it is greyed and when it comes back,
    -- for a reason the player must see without hovering (a fight). nil takes it down.
    -- Built on first use; shown only while the press is.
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

    -- The height the block takes, for a caller sizing a short host around it.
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
            applyText(self.glyph, stateGlyph(shape.state))
            if descriptor then
                call(self.glyph, "SetTextColor", descriptor.r, descriptor.g,
                    descriptor.b, 1)
            end
        end
        if self.glyphMark and descriptor then
            ctl.tintState(self.glyphMark, shape.state, descriptor)
        end
        -- The title at full strength in EVERY variant: the register is the mark's job.
        if self.title then paintText(self.title, "text.hi") end
    end

    -- One row, three ways to fill it, in the order a caller means them: a
    -- vocabulary function this file owns, a locale key pair the caller owns, or
    -- nothing at all — and "nothing at all" CLEARS, so a variant that carries no
    -- `next` cannot leave the previous variant's next step under it.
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
        if changed then ctl.playFade(self) end
        self._model = model
        paintVariant(self, variant)
        setRow(self.title, model and model.titleResolver,
            model and model.titleKey, model and model.titleFallback)
        setRow(self.because, model and model.becauseResolver,
            model and model.becauseKey, model and model.becauseFallback)
        if variant == "unsupported" then
            -- An unsupported capability has no next step, and a button that
            -- implied otherwise would be offering the player something they cannot
            -- do about a call their client does not publish.
            setRow(self.nextStep, nil, nil, nil)
        else
            setRow(self.nextStep, model and model.nextResolver,
                model and model.nextKey, model and model.nextFallback)
        end
        self:ShowProgress(STATE_VARIANTS[variant].progress == true,
            model and type(model.progress) == "table" and model.progress.done or nil,
            model and type(model.progress) == "table" and model.progress.total or nil)
        self:SetAction(variant ~= "unsupported" and model and model.action or nil)
        -- AN INDEFINITE WAIT ARMS NO DEADLINE: the player reading Blizzard's own
        -- confirmation window must never read as "given up on". Every other loading
        -- view keeps its deadline.
        self._indefinite = variant == "loading" and model ~= nil and model.indefinite == true
        if STATE_VARIANTS[variant].deadline and not self._indefinite then self:ArmDeadline() end
        self:Layout()
        return true
    end

    function frame:IsIndefinite() return self._indefinite == true end

    -- The working variant's bar: `done` of `total`, or an indeterminate track when
    -- either is unknown. Built on first use. Answers whether the pair was readable.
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
            -- The bar's own fill texture is UI.ProgressBar's (the accent, on the flat
            -- white a client StatusBar needs to draw anything).
            self.progress = UI.ProgressBar(self, { width = UI.STATE_PROGRESS_WIDTH, height = 6 })
            if self.progress == nil then return false end
        end
        self._progressShown = true
        call(self.progress, "Show")
        return self.progress:SetProgress(done, total)
    end

    -- Move the working view's bar without re-setting the view: a scan reporting its
    -- page count every page must not re-resolve three sentences each time.
    function frame:SetProgress(done, total)
        if self._variant ~= "working" or self.progress == nil then return false end
        return self.progress:SetProgress(done, total)
    end

    -- The next-step press: `{ caption = <a locale-resolved string> | captionResolver
    -- = fn | key = <locale key>, fallback = <its English>, onClick = fn }`. One
    -- secondary press under the last line, sized to its caption; it acts in game and
    -- never opens anything outside it. `reason` (a UI.ReasonText id or a locale key,
    -- with `reasonFallback`) offers it GREYED, saying why on hover. A model without one
    -- lifts only a reason a model gave; one the surface wrote is the surface's to lift.
    function frame:SetAction(action)
        if type(action) ~= "table" or type(action.onClick) ~= "function" then
            self._actionShown = false
            if self.action then call(self.action, "Hide") end
            return false
        end
        if not self.action then
            self.action = UI.Button(self, { kind = "secondary", width = 140 })
        end
        if not self.action then return false end
        if type(action.captionResolver) == "function" then
            self.action:SetWords(action.captionResolver)
        elseif type(action.caption) == "string" then
            local caption = action.caption
            self.action:SetWords(function() return caption end)
        else
            self.action:SetKey(action.key, action.fallback)
        end
        -- Sized to its caption, never narrower than the old fixed press.
        local need = UI.TextWidth(self.action.caption, 0) + 2 * themeSpace("lg", 12)
        call(self.action, "SetWidth", math.max(140, math.ceil(need)))
        -- Through the button's OWN enabled reading rather than around it: a
        -- re-arm affordance a surface greyed with SetReason must not fire from a
        -- template that still delivers clicks to a disabled control.
        call(self.action, "SetScript", "OnClick", function(button)
            if not button:IsUIEnabled() then return end
            pcall(action.onClick)
        end)
        if action.reason ~= nil then
            self._actionReasoned = true
            self.action:SetReason(action.reason, action.reasonFallback)
        elseif self._actionReasoned then
            self._actionReasoned = nil
            self.action:SetReason(nil)
        end
        self._actionShown = true
        call(self.action, "Show")
        return true
    end

    -- THE TIMED-OUT VIEW SAYS WHAT HAPPENED: titled UI.TimedOutTitle and ending with
    -- UI.TimedOutNext, unless the loading model names its own: `timeoutTitleResolver`
    -- (or `timeoutTitleKey` + `timeoutTitleFallback`), `timeoutNextResolver` (or
    -- `timeoutNextKey` + `timeoutNextFallback`), and `timeoutAction` ({ caption | key,
    -- onClick }) for a caller that can read again on the player's press.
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

    -- The theme broadcast: a colour-vision change repaints the variant on screen.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" and kind ~= "scale" then return end
        if STATE_VARIANTS[self._variant or ""] == nil then return end
        if kind ~= "scale" then paintVariant(self, self._variant) end
        -- A new type step re-measures the block.
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- A view whose size moved re-places its block: the client folds the sentences at
    -- the new width, and a centred block re-centres.
    call(frame, "SetScript", "OnSizeChanged", function(self)
        if self._variant ~= nil then self:Layout() end
    end)

    if opts.variant ~= nil then frame:Set(opts.variant, opts.model) end
    return frame
end

end

-- ════════════════════════════════════════════════════════════════════════════
-- THE LAYOUT PRIMITIVES — UI.ScrollBar, UI.Stack, UI.TextBlock
-- ════════════════════════════════════════════════════════════════════════════
--
-- What every section is built on (spec 2026-09-22 sections 2.1, 2.5, 2.6). None
-- installs an OnUpdate: a drag is the client's own Slider, a reflow one
-- C_Timer.After(0) per frame.

local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- The band is the bar's whole hit area, wide enough for the pointer-target floor (WCAG
-- 2.5.8) on a high-density display, since the rows abut it.
UI.SCROLLBAR_WIDTH = 13
UI.SCROLLBAR_MIN_THUMB = 20
-- The thumb's width inside the band: a slim strip centred in a gutter, the way the rows
-- beside it read, rather than a box filling the band edge to edge. It is a GRAPHIC a
-- player has to find and grab, so its tokens (`thumb`, `thumb.hover` under the pointer,
-- `thumb.drag` while held) clear the 3:1 non-text floor on the gutter's ground.
UI.SCROLLBAR_THUMB_WIDTH = 4

-- The thumb in the token for its state: held, under the pointer, or at rest. A build
-- without a drag token holds it at the hover's.
function ctl.paintThumb(bar)
    local thumb = bar.thumb
    if thumb == nil then return end
    local token = (bar._thumbDrag and "thumb.drag") or (bar._thumbHover and "thumb.hover")
        or "thumb"
    if bar._thumbToken == token then return end
    bar._thumbToken = token
    if not paintTexture(thumb, token) and token == "thumb.drag" then
        paintTexture(thumb, "thumb.hover")
    end
end

function ctl.thumbEnter(bar) bar._thumbHover = true; ctl.paintThumb(bar) end
function ctl.thumbLeave(bar) bar._thumbHover = nil; ctl.paintThumb(bar) end
function ctl.thumbDown(bar) bar._thumbDrag = true; ctl.paintThumb(bar) end
function ctl.thumbUp(bar) bar._thumbDrag = nil; ctl.paintThumb(bar) end

-- ── UI.ScrollBar ────────────────────────────────────────────────────────────
--
-- A themed Slider with a real thumb (a bare Slider has none); the client's own thumb
-- drag drives OnValueChanged. UNITS ARE THE CALLER'S (rows for a list, pixels for a
-- stack). Every setter LATCHES: a list calls SetRange on every refresh.
function UI.ScrollBar(parent, opts)
    opts = options(opts) or {}
    local width = tonumber(opts.width) or UI.SCROLLBAR_WIDTH
    local frame = createFrame("Slider", parent)
    if not frame then return nil end
    frame._count, frame._visible, frame._offset, frame._limit = 0, 0, 0, 0
    frame._onChange = type(opts.onChange) == "function" and opts.onChange or nil
    call(frame, "SetOrientation", "VERTICAL")
    call(frame, "SetWidth", width)
    -- THE GUTTER: the panel ground over the band, and nothing drawn round it: a
    -- table's scrollbar is a lane beside the rows, the thumb its only mark, and the
    -- whole band goes while there is nothing to scroll.
    frame.track = fillBackground(frame, "bg.panel")
    call(frame, "SetValueStep", 1)
    call(frame, "SetObeyStepOnDrag", true)
    call(frame, "SetMinMaxValues", 0, 0)
    call(frame, "SetValue", 0)

    -- The thumb is the client's own region once SetThumbTexture made it, which is
    -- why it is painted and sized rather than built: the client moves it along the
    -- track and centres it across it, so a slim thumb sits in the middle of the band.
    if call(frame, "SetThumbTexture", WHITE_TEXTURE) then
        local ok, thumb = call(frame, "GetThumbTexture")
        if ok and type(thumb) == "table" then
            frame.thumb = thumb
            call(thumb, "SetDrawLayer", "ARTWORK")
            ctl.paintThumb(frame)
            local thumbWidth = UI.SCROLLBAR_THUMB_WIDTH
            if thumbWidth > width - 2 then thumbWidth = width - 2 end
            -- A whole number of pixels, so its two edges draw alike.
            ctl.cutToPixels(thumb, thumbWidth, "w")
            call(thumb, "SetHeight", UI.SCROLLBAR_MIN_THUMB)
            ctl.hookScript(frame, "OnEnter", ctl.thumbEnter)
            ctl.hookScript(frame, "OnLeave", ctl.thumbLeave)
            ctl.hookScript(frame, "OnMouseDown", ctl.thumbDown)
            ctl.hookScript(frame, "OnMouseUp", ctl.thumbUp)
        end
    end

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

    -- The track's own length, where the caller knows it better than the client has
    -- said yet (a list knows its body height the moment it sizes its pool).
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
        end
        sizeThumb(self)
        return needed
    end

    -- Moves the thumb WITHOUT announcing it: the client's SetValue dispatches
    -- OnValueChanged, and the writing latch is what stops a scroll from writing the
    -- bar that writes the scroll.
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
    -- The track follows the frame: installed BEFORE the anchors, so the first
    -- layout reaches it, and every later resize re-sizes the thumb.
    call(frame, "SetScript", "OnSizeChanged", function(self, _, h)
        local track = tonumber(h)
        if track ~= nil and track > 0 and self._track ~= track then
            self._track = track
            sizeThumb(self)
        end
    end)
    if type(opts.height) == "number" then call(frame, "SetHeight", opts.height) end
    anchor(frame, opts.point)
    -- Nothing to scroll until a range says otherwise.
    frame._needed = false
    call(frame, "Hide")
    return frame
end

-- ── UI.Stack — the measured stack (spec section 2.1, D5) ────────────────────
--
-- Children stacked top-down, each anchored on BOTH horizontal edges, spaced by a token,
-- and at most one FILLS the remainder (a section's list fills its pane).
--
--   stack:Add(child, { height = n })            a fixed-height child
--   stack:Add(child, { measure = true, min })   height = child:ContentHeight(), else
--                                               UI.TextHeight(child, min)
--   stack:Add(child, { fill = true, min = 60 }) takes the remainder; SetListSize
--                                               where the child publishes it
--   stack:Add(child, { fill = true, fit = true, min = 60 })
--                                               takes what it needs (child:NeedHeight(),
--                                               never under `min`), at most the remainder
--   stack:Add(child, { pin = "bottom" })        this child and every one after it sit
--                                               at the stack's foot
--   stack:Add(child, { gap = "md" })            overrides the gap BEFORE this child
--   stack:Reflow() -> contentHeight
--
-- THE CARD'S OWN ROWS FOLLOW IT: a list card ends at its content, so a fill child
-- that keeps the whole remainder leaves its hint, totals, detail and bar adrift at the
-- window's foot. A fitted fill child is as tall as its card, and what follows it starts
-- under the card; the space it leaves goes after the last child, or above the first
-- pinned one. A bar whose presses move money is PINNED: it holds its place at the foot
-- while the list grows and shrinks, and only the rows between the card and it follow.
-- A fitted child tells its stack when what it needs moved (UI.List does, from its
-- refresh), and the stack reflows once on the next frame.
--
-- A hidden child, or one that measures ZERO, takes no space and no gap; one that sets
-- `_stackAnchorEmpty` (the action bar) is still anchored where it would start. The
-- reflow runs on OnSizeChanged, debounced to one C_Timer.After(0) per frame, and on
-- demand. `scroll = true` puts the children on a canvas in a ScrollFrame with a
-- UI.ScrollBar shown only when the content outgrows the frame (three nav rows a notch).
--
-- THE SCROLLBAR'S BAND: `scrollBand = "always"` (the default) keeps UI.SCROLLBAR_WIDTH
-- beside the canvas whether or not the bar shows; `"auto"` takes it only on overflow
-- (laid out at full width first, then again inside the band) and gives it back only
-- when the content fits BESIDE it, so a folding last line cannot flip it every reflow.
-- `stack:ScrollBand()` answers this pass's band; `onBandChanged(stack, band)` runs once
-- at the end of a reflow that took or gave it back.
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

-- What a fitted fill child says it needs, in units, or nil where it cannot say (it
-- then takes the remainder, as an unfitted one does).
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
    -- The band beside the canvas: the scrollbar's width, or 0 while an "auto" stack
    -- has nothing to scroll (it starts without one and takes it on the first reflow
    -- that overflows).
    frame._autoBand = frame._scroll and opts.scrollBand == "auto"
    frame._band = (frame._scroll and not frame._autoBand) and UI.SCROLLBAR_WIDTH or 0
    frame._onBand = frame._autoBand and type(opts.onBandChanged) == "function"
        and opts.onBandChanged or nil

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
        -- Exactly ONE fill child: two children that both take "the remainder" is a
        -- layout that has not decided which one the player sees more of.
        if spec.fill then
            for i = 1, #self._entries do
                local entry = self._entries[i]
                if entry.spec.fill and entry.child ~= child then return false end
            end
        end
        self:Remove(child)
        self._entries[#self._entries + 1] = { child = child, spec = spec }
        -- A measured child whose height moves on its own (an action bar growing for a
        -- diff) re-flows its stack in the same call, never a frame later.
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
        if spec.gap ~= nil then return spaceValue(spec.gap, self._gap) end
        return self._gap
    end

    -- Anchor a child at a stacked offset, LATCHED: a reflow that lands every child
    -- where it already is re-anchors nothing.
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

    -- One layout pass at the band in hand: measure, then place. Answers the
    -- content's height.
    local function pass(self)
        local host = self:Host()
        local pad = self._padding
        local rightInset = pad
        local height = self:Height()
        local width = self:Width()
        local entries = self._entries
        -- THE CANVAS FIRST, so a sentence that folds at the new width is measured at
        -- it. `inner` is the width the children are laid out in: the canvas's, less the
        -- padding.
        local canvasWidth = width
        if self._scroll and width ~= nil then
            canvasWidth = width - self._band
            self:SizeCanvas(width)
        end
        local inner = canvasWidth ~= nil and (canvasWidth - pad - rightInset) or nil
        -- Pass 1: what every shown, non-fill child needs, and the gaps between the
        -- children that will be placed at all.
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
                    -- A sentence block is TOLD its width before it is measured: its own
                    -- size script hears it only on the client's next layout pass.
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
                -- A `_stackAnchorEmpty` child measuring zero (an action bar holding
                -- nothing) is anchored where it would start, at no height and no gap, so
                -- whatever hangs on it has a place. Every other zero child stays unplaced.
                entry.anchorOnly = h == 0 and child._stackAnchorEmpty == true
                    and child._stackTop == nil or nil
            end
        end
        local spare = 0
        if fillEntry ~= nil and fillEntry.h ~= nil then
            local floor = tonumber(fillEntry.spec.min) or 0
            local remainder = height - 2 * pad - used - gaps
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
        -- Pass 2: place them. The space a fitted child left goes above the first pinned
        -- child, or after the last.
        local y, first = pad, true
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
                    -- The fill child is handed the width it is ANCHORED to: the
                    -- canvas's, which in a scrolling stack is the stack's less the
                    -- scrollbar band. The stack's own width laid a list's columns
                    -- out twelve units wider than the rows they sit on.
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
        local content = y + pad
        if first then content = 0 end
        self._contentHeight = content
        return content
    end

    -- A fitted child whose need moved since the last pass asks for one reflow. Compared
    -- floored to its `min`, as the pass stores it: a need that moves under the floor
    -- places nothing.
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

    -- Take the band or give it back: the scroll frame's right edge moves, and the
    -- canvas follows on the next pass.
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

    -- The band reserved for the pass in hand: 0, or the scrollbar's width.
    function frame:ScrollBand() return self._band end

    -- How far the content runs past the frame, in whole units, BOTH ENDS ROUNDED THE
    -- SAME WAY, so content that exactly fits a fractional frame draws no one-unit
    -- scrollbar. The bar's range, the band and the scroll's reach all read this figure.
    local function overrun(content, height)
        local past = math.floor(content + 0.5) - math.floor(height + 0.5)
        if past < 0 then return 0 end
        return past
    end

    function frame:Reflow()
        local bandBefore = self._band
        local content = pass(self)
        local height = self:Height()
        if self._autoBand then
            local over = overrun(content, height) > 0
            if over and self._band == 0 then
                setBand(self, UI.SCROLLBAR_WIDTH)
                content = pass(self)
            elseif not over and self._band > 0 then
                setBand(self, 0)
                content = pass(self)
                -- Wider is never taller for a sentence, but a child may size itself
                -- otherwise: a page that only fits beside the band keeps it.
                if overrun(content, height) > 0 then
                    setBand(self, UI.SCROLLBAR_WIDTH)
                    content = pass(self)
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
        -- Once per reflow and only for a net move: a band given back and taken again
        -- inside one pass moved nothing a section has to lay out again.
        if self._onBand ~= nil and self._band ~= bandBefore then
            pcall(self._onBand, self, self._band)
        end
        return content
    end

    function frame:ScrollTo(offset)
        if not self._scroll then return false end
        -- The whole of what runs past the frame where anything does: a remainder under
        -- half a unit rounds to no scroll, as it rounds to no bar.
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
        return true
    end

    function frame:ScrollOffset() return self._scrollOffset end

    -- One reflow per frame however many size events arrive, through a closure
    -- hoisted once per stack. No timer means the reflow happens in the call.
    frame._reflowFn = function()
        frame._reflowArmed = false
        frame:Reflow()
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

    -- The scroll canvas takes the stack's width less the scrollbar band (the band in
    -- hand: an "auto" stack with nothing to scroll has none). Latched, so a reflow
    -- that follows a size notice sizes nothing twice.
    function frame:SizeCanvas(width)
        local w = tonumber(width)
        if not self._scroll or self.canvas == nil or w == nil then return false end
        w = w - self._band
        if self._canvasWidth == w then return true end
        self._canvasWidth = w
        return (call(self.canvas, "SetWidth", w))
    end

    -- Installed BEFORE the stack is sized or anchored, so the client's first layout
    -- reaches it. The CANVAS follows at once, not on the debounced reflow: a section
    -- that measures its own blocks before asking for a reflow must see the new width.
    call(frame, "SetScript", "OnSizeChanged", function(self, w, h)
        self._boxW, self._boxH = tonumber(w), tonumber(h)
        self:SizeCanvas(self._boxW)
        self:ScheduleReflow()
    end)
    sizeFrame(frame, opts.width, opts.height)
    anchor(frame, opts.point)
    return frame
end

-- Its own scope: Lua 5.1 allows 200 active locals in one chunk and this file's main
-- chunk sits near that limit, so a section whose locals nothing after it reads keeps
-- them inside a do-block. Its UI.* functions stay public.
do
-- ── UI.TextBlock — the sentence widget (spec section 2.5) ───────────────────
--
-- A bounded label: two horizontal anchors, wrapping to at most `maxLines` (default 2;
-- 1 truncates), and when the client cuts it short the block takes the HOVER (motion
-- only, so a click still reaches what is beneath) and shows the whole string.
-- `ContentHeight()` is what a UI.Stack measures; cleared, it measures zero. The same
-- trust claims as UI.Label: SetKey / SetResolver, or SetUntrusted (sanitized or nothing).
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

    -- The text's own width follows the block's, so a client (and the harness) that
    -- folds at the region's width folds at the block's.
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
        if h > cap then return cap end
        return h
    end

    function frame:IsTruncated()
        local ok, truncated = call(self.text, "IsTruncated")
        return ok and truncated == true
    end

    -- Size the block to its text and take the hover only while there is more to
    -- show than fits: a block that always took the mouse would sit over its pane.
    function frame:Fit()
        local h = self:ContentHeight()
        if self._fitHeight ~= h then
            self._fitHeight = h
            call(self, "SetHeight", h)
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

    -- Through the label's own Clear, which drops its setters' latches with the text:
    -- the same sentence set again after a clear renders again.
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

    -- The overflow tooltip: the whole string, only while it is cut short, and the
    -- dismissal is ours-only like every other hover in this file.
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
        local r, g, b = ctl.tipColor("tip.body", ctl.TIP_BODY)
        pcall(tip.AddLine, tip, text, r, g, b, true)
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

-- ════════════════════════════════════════════════════════════════════════════
-- THE LOCAL-FIRST PRIMITIVES — UI.ArmPriceRetraction, UI.MoneyInput, UI.Stepper,
-- UI.ItemDropTarget, UI.SourceAgeChip
-- ════════════════════════════════════════════════════════════════════════════

-- ── UI.ArmPriceRetraction — a price surface's one scheduled repaint ─────────
--
-- A priced figure outlives the read that authorized it, and the client sends no event
-- when a window's clock runs out. Bags.lua's `armRetraction`, hoisted: ONE callback at
-- `BBB:PriceSurfaceExpiresAt()` (the earliest open window's end) that RECOMPUTES
-- through the surface's own repaint, which arms the next deadline.
--   * ONE pending callback per owner: C_Timer cannot cancel, so a pending callback is
--     reused by any later-or-equal deadline and only an EARLIER one replaces it.
--   * ONLY WHILE SHOWN: the hide stands it down; the show repaints a deadline that
--     passed while hidden (or that the hide could not state) and re-arms one ahead.
--   * EVERY STATE WITHOUT A DEADLINE TO SCHEDULE ON takes the coarse tick, one repaint
--     RETRACTION_TICK_SECONDS after the latest arm: an open-ended Forever source whose
--     ages keep counting, an unstateable deadline (`nil, false`), no clock, or a
--     deadline already past. The tick is ONE pending timer per owner, which a re-arm
--     only moves later; a private child frame's OnUpdate only where the client takes no
--     timer. Never the repaint in the arming call itself, which would recurse from a
--     surface that re-arms in its repaint.
--   * `ownAges` (true): the surface moves its own ages, so an open-ended source, which
--     has nothing else to retract, arms nothing here.
--   * NO SOURCE OPEN AT ALL (the accessor's third return, false) arms no tick: there is
--     no figure to retract, and the announcement of a source opening repaints the owner.
-- Answers true when a repaint is scheduled (or already was).
UI.RETRACTION_TICK_SECONDS = 30

local retractions = setmetatable({}, { __mode = "k" })

local function ownerShown(owner)
    local ok, shown = call(owner, "IsShown")
    return ok and shown == true
end

-- The frame clock the coarse tick measures its due time on, or nil.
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

-- The deadline callback alone, leaving a pending tick for the next arm to move. A
-- callback whose deadline the realm's clock has reached (`now`) is kept: that clock
-- counts whole seconds, so the callback is due within the second, and its repaint
-- takes the closed window's figures down long before the coarse tick would.
local function standDownPending(state, now)
    local pending = state.pending
    if pending and pending.live and now ~= nil and now >= pending.deadline then return end
    if pending then pending.live = false end
    state.pending = nil
end

--- Stand down whatever retraction `owner` has pending. The hide does this on its own;
--- a surface that stops drawing prices while shown calls it.
function UI.StandDownPriceRetraction(owner)
    local state = retractions[owner]
    if state then
        standDownRetraction(state)
        state.owed = nil
        state.awaitingSource = nil
    end
end

-- The server clock, or nil where it cannot answer a number (absent, raising, NaN).
local function retractionNow()
    if type(BBB.ServerNow) ~= "function" then return nil end
    local ok, now = pcall(BBB.ServerNow, BBB)
    if ok and type(now) == "number" and now == now then return now end
    return nil
end

-- What the hide leaves owed: the pending callback's deadline, or `false` for a tick
-- (whose deadline is unknown, or measured on every tick) and for an owner waiting on a
-- source to open, whose show repaints as a tick would. nil when nothing was armed.
local function owedAtHide(state)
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
        -- A surface that re-reads on every show re-armed before this hook runs (its
        -- own OnShow hook came first), which cleared `owed`; this settles the rest.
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

-- A price source opened or moved: every owner the retraction stood down with no source
-- open repaints (its repaint arms whatever the new source needs), or owes that repaint to
-- its next show. Gathered first, since a repaint can stand an owner down again.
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

-- Whether a source opening will wake a stood-down owner, registered once: a delivery,
-- a paste or a peer snapshot announce themselves through NotifyPriceSourcesChanged, the
-- player's own sweep through the scan snapshot's listeners. Wherever no announcement
-- can reach it, the retraction keeps its poll.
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

-- The coarse tick. `deadline` is the window's end where one is known, nil where the
-- accessor could not state one; with no deadline, or no clock to prove it still
-- ahead, every tick repaints — the conservative poll — and the repaint re-arms.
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
            -- Woken before the due time a later arm moved it to.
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
        -- A point and a size of its own, so the tick is a frame with a place like
        -- every other on the surface; it draws nothing and takes no mouse.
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
    -- A fresh arm supersedes whatever an earlier hide left owed.
    state.owed = nil
    state.awaitingSource = nil
    local deadline, openEnded, anyOpen
    if type(BBB.PriceSurfaceExpiresAt) == "function" then
        local ok, d, o, a = pcall(BBB.PriceSurfaceExpiresAt, BBB)
        if ok then deadline, openEnded, anyOpen = d, o, a end
    end
    local now = retractionNow()
    if deadline == nil and not openEnded and anyOpen == false and wireSourceWake() then
        -- No source open, so no figure to retract and nothing to poll for: the source
        -- that opens next wakes the owner. A deadline callback already due is kept.
        standDownPending(state, now)
        standDownTick(state)
        state.awaitingSource = true
        return state.pending ~= nil
    end
    if openEnded then
        -- No deadline, but an age that keeps counting: the tick repaints it, unless the
        -- surface's own age tick already does.
        if ownAges == true then
            standDownPending(state, now)
            standDownTick(state)
            return true
        end
        standDownPending(state, now)
        return fallbackTick(owner, state, nil)
    end
    if type(deadline) ~= "number" or deadline ~= deadline then
        -- No deadline the accessor could state, for a surface that just drew: the
        -- conservative poll, never silence.
        standDownPending(state, now)
        return fallbackTick(owner, state, nil)
    end
    if now == nil then
        standDownPending(state, now)
        return fallbackTick(owner, state, deadline)
    end
    local delay = deadline - now
    if delay ~= delay or delay <= 0 then
        -- Closed between the draw and this line: the repaint is owed, and the tick
        -- owes it rather than this call, whose caller is mid-paint.
        standDownPending(state, now)
        return fallbackTick(owner, state, deadline)
    end
    local pending = state.pending
    if pending and pending.live and pending.deadline <= deadline then return true end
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
        return true
    end
    standDownRetraction(state)
    return fallbackTick(owner, state, deadline)
end

-- ── UI.MoneyInput — money the player types ──────────────────────────────────
--
-- One edit box and one echo: `BBB:ParseMoneyText` (Bridge.lua) reads what the player
-- types ("12g 40s 5c", the client's coin marks, bare copper) and the echo states the
-- amount in coin icons, or says the box cannot read it. An EMPTY box is "no amount"
-- (`GetCopper` answers nil); an unreadable one is INVALID (`IsValid` false), never zero.
--
-- opts: width, height, point, copper (the starting amount), onChange(copper, valid),
-- onEnter(copper, valid), echoWidth.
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
    box.echo = UI.Label(box, {
        font = "body", color = "text.mid", width = opts.echoWidth,
        point = { "LEFT", box, "RIGHT", themeSpace("sm", 4), 0 },
    })

    -- Parse and echo, latched on the text so an unchanged box formats nothing.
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
            if copper ~= nil then
                local ok, icons = pcall(BBB.FormatMoneyIcons, BBB, copper)
                applyText(self.echo, ok and icons or nil)
            elseif not valid then
                applyText(self.echo, BBB.FormatLabel("UI_MONEY_INPUT_INVALID",
                    "That is not an amount this box can read. Type it like %s.",
                    moneyExample()))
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

    -- The box's own spelling of an amount: FormatMoney's form with leading zero
    -- denominations dropped ("12s 0c", never "0g 12s 0c"), interior zeros kept; the
    -- parser reads every form back to the same copper. Nil or false empties the box.
    function box:SetCopper(copper)
        local text = ""
        if copper ~= nil and copper ~= false then
            local ok, plain, _, gold, silver = pcall(BBB.FormatMoney, BBB, copper)
            if not ok or type(plain) ~= "string" then return false end
            text = plain
            -- Only the three-denomination shape FormatMoney writes is trimmed; a unit
            -- mark this pattern cannot split keeps the whole chat form, which still
            -- parses.
            local _, _, sd, su, cd, cu = plain:match("^(%d+)(%S*) (%d+)(%S*) (%d+)(%S*)$")
            if cd ~= nil and gold == 0 then
                text = (silver ~= 0) and (sd .. su .. " " .. cd .. cu) or (cd .. cu)
            end
        end
        self:SetContents(text)
        self:Reparse()
        return true
    end

    call(box, "SetScript", "OnTextChanged", function(self)
        self:UpdatePlaceholder()
        local copper, valid = self:Reparse()
        if type(opts.onChange) == "function" then pcall(opts.onChange, copper, valid) end
    end)
    call(box, "SetScript", "OnEnterPressed", function(self)
        local copper, valid = self:Reparse()
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, copper, valid) end
        call(self, "ClearFocus")
    end)

    if opts.copper ~= nil then box:SetCopper(opts.copper) else box:Reparse() end
    return box
end

end
-- ── UI.Stepper — a whole number with a minus and a plus ─────────────────────
--
-- A numeric box between two presses, ALWAYS inside [min, max]: a typed value is clamped
-- when committed (Enter, or leaving the box), and a press past either end is NOT
-- OFFERED (it greys and says why on hover). The minus and plus are the atlas's glyphs
-- in the caption's ink (ctl.glyphMark; the palette's bars where the atlas draws
-- nothing), so they match on every locale and grey with the press.
--
-- opts: min (1), max, step (1), value, width (96), height (Theme.control "md"), point,
-- onChange(value), format(value) -> string (the read-out's words, for a value that is
-- not a bare count, such as "100%"; an editable box always shows the bare number it
-- parses back), editable (true; false shows the read-out as a label between the
-- presses, for a value the player only steps).
ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK = 8, 2
ctl.STEPPER_GLYPH = 12

function UI.Stepper(parent, opts)
    opts = options(opts) or {}
    local low = tonumber(opts.min) or 1
    local high = tonumber(opts.max)
    local step = tonumber(opts.step) or 1
    if step < 1 then step = 1 end
    local press = tonumber(opts.height) or ctl.control("md", 22)
    local frame = UI.Frame(parent, {
        width = (opts.width or 96), height = press, point = opts.point,
    })
    if not frame then return nil end
    frame.minus = UI.Button(frame, {
        kind = "secondary", width = press, height = press,
        point = { "LEFT", frame, "LEFT", 0, 0 },
        onClick = function() frame:Nudge(-step) end,
    })
    frame.plus = UI.Button(frame, {
        kind = "secondary", width = press, height = press,
        point = { "RIGHT", frame, "RIGHT", 0, 0 },
        onClick = function() frame:Nudge(step) end,
    })
    local function bar(button, width, height)
        if not button then return nil end
        local mark = ctl.pressMark(button, "ARTWORK")
        if not mark then return nil end
        call(mark, "SetWidth", width)
        call(mark, "SetHeight", height)
        call(mark, "SetPoint", "CENTER", button, "CENTER", 0, 0)
        return mark
    end
    -- The atlas's minus and plus, the palette bars where it draws nothing.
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
    -- The value between them: a box the player may type into, or a read-out.
    local between = { { "LEFT", frame, "LEFT", press + 2, 0 },
        { "RIGHT", frame, "RIGHT", -(press + 2), 0 } }
    if opts.editable ~= false then
        frame.box = UI.EditBox(frame, {
            numeric = true, maxLetters = 7, height = press, point = between,
        })
        if frame.box then call(frame.box, "SetJustifyH", "CENTER") end
    else
        frame.readout = UI.Label(frame, {
            font = "num", color = "text.hi", justify = "CENTER", point = between,
        })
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

    -- Each end's press is offered while a step that way would move the value.
    local function offerEnds(self)
        local value = self._value or low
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

    function frame:SetValue(value, quiet)
        local clamped = clamp(value) or self._value or low
        local changed = clamped ~= self._value
        self._value = clamped
        -- The format is the READ-OUT's: the box is numeric and its commit parses a
        -- bare number back, so "100%" there would refuse its own value on focus loss.
        if self.box then self.box:SetContents(tostring(clamped)) end
        if self.readout then applyText(self.readout, words(clamped)) end
        offerEnds(self)
        if changed and not quiet and type(opts.onChange) == "function" then
            pcall(opts.onChange, clamped)
        end
        return clamped
    end

    function frame:Nudge(delta)
        return self:SetValue((self._value or low) + delta)
    end

    function frame:SetRange(newLow, newHigh)
        low = tonumber(newLow) or low
        high = tonumber(newHigh)
        return self:SetValue(self._value, false)
    end

    -- The read-out's words again, for a format that reads a translation.
    function frame:Refresh()
        if self.readout and self._value ~= nil then
            applyText(self.readout, words(self._value))
        end
        if self.minus then self.minus:Refresh() end
        if self.plus then self.plus:Refresh() end
    end

    if frame.box then
        local function commit(self)
            frame:SetValue(self:GetContents())
        end
        call(frame.box, "SetScript", "OnEnterPressed", function(self)
            commit(self)
            call(self, "ClearFocus")
        end)
        -- Hooked, so the box's own focus edge still goes out when it lets go.
        ctl.hookScript(frame.box, "OnEditFocusLost", commit)
    end

    frame:SetValue(opts.value or low, true)
    return frame
end

-- ── UI.ItemDropTarget — an item handed to a menu ────────────────────────────
--
--   * DRAG: an item released over the box, read through `GetCursorInfo()` ("item",
--     itemId, link); `ClearCursor()` puts it back in its slot, so nothing is dropped.
--     A surface whose LIST takes drops too calls `TakeCursorItem()` from its own
--     OnReceiveDrag.
--   * SHIFT-CLICK while the box has focus: the client's link inserter is post-hooked,
--     `ChatFrameUtil.InsertLink` where the client has it, with the deprecated
--     `ChatEdit_InsertLink` beside it only where that global is a copy of it, else the
--     Classic global alone (ctl.hookLinkInsert: one click is one delivery). A typed or
--     pasted link is read the same way.
--
-- opts: width, height, point, placeholderKey/placeholderFallback, onItem(itemId, link).
local dropTargetFocus = nil
local linkHooked = {}

local function linkItemId(text)
    if type(text) ~= "string" then return nil end
    local ok, id = pcall(function() return tonumber(text:match("|Hitem:(%d+)")) end)
    if ok and id and id > 0 then return id end
    return nil
end

local function deliverItem(target, itemId, link)
    if type(itemId) ~= "number" or itemId <= 0 then return false end
    target._itemId, target._link = itemId, link
    if type(target._onItem) == "function" then pcall(target._onItem, itemId, link) end
    return true
end

-- Whether the client has a chat line open: it inserts a link there itself, so the link
-- is the player's message. A client that cannot say leaves the question to the focus.
function ctl.chatLineOpen()
    local util = _G.ChatFrameUtil
    local read = type(util) == "table" and util.GetActiveWindow or nil
    if type(read) ~= "function" then read = _G.ChatEdit_GetActiveWindow end
    if type(read) ~= "function" then return false end
    local ok, line = pcall(read)
    return not ok or line ~= nil
end

-- The focused search box that takes links (UI.SearchBox's onLink) shows the item's
-- name through its own sanitized setter and hands the item on.
function ctl.searchLink(link)
    local box = ctl.linkSearch
    if box == nil then return end
    local ok, focused = call(box, "HasFocus")
    if not (ok and focused == true) or ctl.chatLineOpen() then return end
    local id, name = linkItemId(link), ctl.linkName(link)
    if id == nil or name == nil then return end
    -- Marked delivered before the set too: the client's SetText fires OnTextChanged, which
    -- delivers at once where there is no timer.
    box._delivered = name
    name = box:SetContents(name)
    box._delivered = box:Query()
    pcall(box._onLink, id, link, name)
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
    ctl.searchLink(link)
end

-- Post-hook the client's link inserter, each name once per session. The namespace
-- first. The deprecated global is hooked beside it only while it is the very function
-- the namespace held before the hook (the client loads it as a copy, not a wrapper), so
-- a call through either runs exactly one hook; a global that wraps the namespace already
-- reaches the namespace's hook and is left alone. The Classic global alone where there
-- is no namespace.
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

-- The drop target's own hint, a function for the reason UI.SearchPlaceholder is one:
-- the literal key sits beside its literal fallback at a resolver call.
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

    --- Take the item the cursor is holding, if it is one, and put it back where it
    --- came from. Answers the item id, or nil when the cursor held no item.
    function box:TakeCursorItem()
        local info = _G.GetCursorInfo
        if type(info) ~= "function" then return nil end
        local ok, kind, itemId, link = pcall(info)
        if not ok or kind ~= "item" then return nil end
        local id = tonumber(itemId) or linkItemId(link)
        if not id or id <= 0 then return nil end
        if type(_G.ClearCursor) == "function" then pcall(_G.ClearCursor) end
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
    -- The box takes items, not typing: Enter gives the keyboard back, as a search does.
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
-- Every price on a menu names its source and age in the tooltip's own words
-- (`BBB:PriceAgeText`). While VISIBLE the chip re-reads: once a second for a continuous
-- (WoW Forever) age, every SOURCE_AGE_COARSE_SECONDS for a finite one; the chain ends
-- off screen or at the next quote, and the parent's show re-reads at once.
--
-- THE ONE RENDERER OF A FIGURE'S ATTRIBUTION: `SetQuote` for a price the surface read
-- through the quote, `SetLegend(name, asOf)` for a figure a task list carries (a source
-- token, or the player's custom source, drawn through the sanitized route). Tokens are
-- said in the player's words (`BBB.SourceDisplayName`), "your price · 10 m ago"; no raw
-- token reaches the screen. Neither input reads a price.
--
-- opts: point, width, font, color, figure ("market" for the market value's own age),
-- still (true: the still phrase and no re-read chain of its own, for a surface that
-- quotes the chip again on its own clock; the parent's show still re-reads).
UI.SOURCE_AGE_COARSE_SECONDS = 60

function UI.SourceAgeChip(parent, opts)
    opts = options(opts) or {}
    local chip = UI.Label(parent, {
        font = opts.font or "small", color = opts.color or "text.low",
        width = opts.width, point = opts.point,
    })
    if not chip then return nil end
    chip._figure = opts.figure
    chip._still = opts.still == true

    local function render(self)
        local text, ticking, trusted = nil, false, true
        if self._quote ~= nil then
            local ok, t, tick = pcall(BBB.PriceAgeText, BBB, self._quote, self._figure,
                self._still)
            if ok then text, ticking = t, tick == true end
        elseif self._legendName ~= nil and type(BBB.SourceAttributionText) == "function" then
            local ok, t, builtIn = pcall(BBB.SourceAttributionText, BBB, self._legendName,
                self._legendAsOf)
            if ok and type(t) == "string" then text, trusted = t, builtIn == true end
        end
        -- The latch is `_sourceText`, never `_shown`: that is the field a frame double
        -- keeps its visibility in (mock_wow), so a chip latched there answered IsShown
        -- with its text and Text() with a boolean after any Show or Hide.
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

    -- On screen: the chip AND every frame above it, where the client can say so. A
    -- chip whose window closed is still IsShown on its own flag.
    local function visible(self)
        local ok, shown = call(self, "IsVisible")
        if not ok then ok, shown = call(self, "IsShown") end
        return ok and shown == true
    end

    -- ONE chain per chip, latched by the generation: a new quote or a show starts a
    -- new one and the old one dies at its next wake.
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

    -- Hooked on the parent, because a font string runs no scripts of its own: the
    -- window's show reaches every shown frame under it.
    if type(parent) == "table" and type(parent.HookScript) == "function" then
        call(parent, "HookScript", "OnShow", function()
            if chip._quote ~= nil or chip._legendName ~= nil then reread(chip) end
        end)
    end

    --- Show the sentence for `quote` (an `ItemPriceQuote` answer), or clear the chip
    --- for nil. Answers the text shown.
    function chip:SetQuote(quote, figure)
        if figure ~= nil then self._figure = figure end
        self._quote = quote
        self._legendName, self._legendAsOf = nil, nil
        return reread(self)
    end

    --- Show "<source> · <age>" for a task list's legend entry: its `name` and its
    --- `asOf` (epoch seconds). nil clears the chip. Answers the text shown.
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

-- ── UI.SectionHeader — one header band for every section ───────────────────
--
-- Spec 2026-09-22 section 1.3's section chrome:
--   row 1 (UI.SECTION_TITLE_ROW, 24)  the title in font.title text.hi on the left; the
--                                     meta line in font.small text.mid right-aligned;
--                                     the search box, where there is one, far right.
--   row 2 (UI.SECTION_SUB_ROW, 22)    tabs or range chips on the left (slots.tabs),
--                                     the section's own presses on the right
--                                     (slots.actions).
--   hint                              one or two lines of text.mid under the rows.
-- `sm` between rows; an empty row takes no room; `compact = true` (no title: the dock's
-- tab names the surface) keeps only what it mounts.
--
-- BUILT TO SIT OUTSIDE A SCROLL FRAME, so the title and controls stay put while the
-- content scrolls. It publishes `ContentHeight()` and `SetTextWidth(w)` for a UI.Stack
-- `measure` slot and re-flows the stack it sits in. The title is font.title, one step
-- above every heading under it (`titleFont` for a nested band). `keepRow = true` (or
-- header:SetKeepRow) holds row 1's height while its title and meta are empty, so the
-- list below does not jump.
--
-- opts: point, titleKey + titleFallback | titleResolver, titleFont, metaResolver,
-- hintResolver | hintKey + hintFallback, compact, keepRow, rule (a line.soft rule
-- under the band), search = { width, onChange, onEnter, placeholderKey,
-- placeholderFallback } (builds a UI.SearchBox into slots.search).
UI.SECTION_TITLE_ROW = 24
UI.SECTION_SUB_ROW = 22
UI.SECTION_SEARCH_WIDTH = 220
-- The room the title keeps on row 1 before the meta may take any of it (or the
-- title's own width, when that is less). THE META YIELDS FIRST: a long meta, a German
-- one, or one at 1.4 text scale beside a 220-unit search truncates rather than
-- squeezing the section's name to nothing.
UI.SECTION_TITLE_MIN = 120

-- The meta is measured whole (UI.TextWidth): a meta truncated once would
-- otherwise measure its cut width ever after on a modern client.
function UI.SectionHeader(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, { point = opts.point, width = opts.width,
        height = UI.SECTION_TITLE_ROW })
    if not frame then return nil end
    local md = themeSpace("md", 8)
    local sm = themeSpace("sm", 4)
    frame._compact = opts.compact == true
    frame._keepRow = opts.keepRow == true
    frame.title = UI.Label(frame, {
        font = type(opts.titleFont) == "string" and opts.titleFont or "title",
        color = "text.hi" })
    if frame.title then call(frame.title, "SetWordWrap", false) end
    frame.meta = UI.Label(frame, { font = "small", color = "text.mid", justify = "RIGHT" })
    if frame.meta then call(frame.meta, "SetWordWrap", false) end
    frame.hint = UI.Label(frame, { font = "body", color = "text.mid", wrap = true,
        maxLines = 2 })
    frame.slots = {
        tabs = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
        actions = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
        search = UI.Frame(frame, { height = UI.SECTION_SUB_ROW, width = 1 }),
    }
    frame._mounted = {}
    if opts.rule then
        frame.rule = ctl.rule(frame, "BORDER", "line.soft", "h")
        if frame.rule then
            call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.rule, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
    end

    local function hasText(region)
        if region == nil then return false end
        local ok, text = call(region, "GetText")
        return ok and type(text) == "string" and text ~= ""
    end

    local function slotShown(self, name)
        return self._mounted[name] ~= nil
    end

    -- The band's width: what the client laid it out at, else what a stack handed it
    -- (SetTextWidth), else the width it was built with. nil when none is known yet.
    local function bandWidth(self)
        local ok, w = call(self, "GetWidth")
        if ok and type(w) == "number" and w == w and w > 0 then return w end
        if type(self._textWidth) == "number" then return self._textWidth end
        if type(opts.width) == "number" and opts.width > 0 then return opts.width end
        return nil
    end

    -- The meta's width: its own text's, cut down to what row 1 has left once the
    -- search and the title's reserve are out (UI.SECTION_TITLE_MIN, or less for a
    -- shorter title). With no band width known yet it keeps its own; the band
    -- re-lays itself out when its size arrives.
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
                local reserve = math.min(math.ceil(UI.TextWidth(self.title, 0)),
                    UI.SECTION_TITLE_MIN)
                room = room - reserve - md
            end
            if width > room then width = room end
        end
        if width < 1 then width = 1 end
        call(self.meta, "SetWidth", width)
        self._metaWidth = width
        return width
    end

    -- Re-place every part from what is shown. Answers the band's height and sets it;
    -- a stack the band sits in re-flows when the height moved.
    function frame:Layout()
        local titled = not self._compact and hasText(self.title)
        local meta = hasText(self.meta)
        local search = slotShown(self, "search")
        local tabs = slotShown(self, "tabs")
        local actions = slotShown(self, "actions")
        local slots = self.slots
        local y = 0
        if self.title then call(self.title, self._compact and "Hide" or "Show") end
        if meta then boundMeta(self, titled, search) end
        local row1 = titled or meta or search or self._keepRow
        -- Row 1 is UI.SECTION_TITLE_ROW, or the title's own line where that is taller:
        -- the title step at a 1.4 text scale draws a line of about 27 units, and a
        -- 24-unit row would hang it over the row under it.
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
            if self.title then
                call(self.title, "ClearAllPoints")
                call(self.title, "SetPoint", "LEFT", self, "TOPLEFT", 0, -(y + half))
                call(self.title, "SetPoint", "RIGHT", rightEdge, rightPoint,
                    rightEdge == self and 0 or -md, rightY)
            end
            y = y + rowH
        else
            -- Nothing on row 1: every part keeps an anchor, at the band's top.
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

    -- The width a stack will draw the band at, handed over before it measures: the
    -- hint folds at it.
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

    -- Hold (or release) row 1 while nothing is on it. Answers whether it is held.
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

    -- The meta line: a resolver (re-run by Refresh), or nil to clear it.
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

    -- Re-resolve every word (a locale or a figure in the meta moved) and re-place.
    function frame:Refresh()
        if self.title then self.title:Refresh() end
        if self.meta then self.meta:Refresh() end
        if self.hint then self.hint:Refresh() end
        return self:Layout()
    end

    -- Put a widget the section built into a slot ("tabs", "actions" or "search"): it
    -- is anchored inside the slot, the slot takes the widget's width (or `width`),
    -- and the band re-lays itself out. nil empties the slot.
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
        -- A widget that never sized itself (a tab bar built without a width) takes
        -- the slot's, so the presses inside it sit inside their own parent.
        local okOwn, own = call(widget, "GetWidth")
        own = okOwn and tonumber(own) or nil
        if own == nil or own <= 0 then call(widget, "SetWidth", w) end
        call(widget, "ClearAllPoints")
        if name == "actions" then
            call(widget, "SetPoint", "RIGHT", slot, "RIGHT", 0, 0)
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

    -- A band whose width arrived or moved re-bounds its meta. Latched, because the
    -- Layout it runs may set the band's own height, which fires this again.
    call(frame, "SetScript", "OnSizeChanged", function(self)
        if self._inSizePass then return end
        self._inSizePass = true
        pcall(self.Layout, self)
        self._inSizePass = nil
    end)

    -- A new type step re-measures the rows and the hint.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    return frame
end

-- ── UI.FieldRows — label | figure | source, on one grid ─────────────────────
--
--   label   font.body text.mid, in a column as wide as the widest label, clamped to
--           UI.FIELD_LABEL_MIN .. UI.FIELD_LABEL_MAX (a longer label truncates);
--   value   md after it: money right-aligned in UI.MoneyColumnWidth() (full precision,
--           table form), text left-aligned, or a control the section built;
--   source  sm after a money value: the figure's UI.SourceAgeChip.
-- Rows are UI.Theme.row() tall with `xs` between; a hidden row takes no room. The grid
-- READS NO PRICE: the surface hands it copper and the quote (or legend) it already read.
--
-- Two grids one over the other share a label column through `SetLabelMin` (a floor) or
-- `SetLabelWidth` (exact; nil releases it). `foldSource = true`: a source that does not
-- fit after its figure goes on a compact line of its own under it (from the value
-- column, or the grid's left edge), and the grid grows by that line; opt-in, since a
-- host with a fixed height under the grid must give it up.
--
-- opts: point, labelMin, labelMax, valueWidth, gap (a spacing token), density,
-- foldSource, still (every chip the grid builds is a still UI.SourceAgeChip).
-- grid:AddRow(id, { labelKey + labelFallback | labelResolver, kind = "money" | "text"
--   | "control", control = <widget>, controlWidth, chip = true, figure, still }) -> row
--   (a row's own `still` wins over the grid's)
-- grid:SetMoney(id, copper) · grid:SetValueText(id, text) · grid:SetUntrusted(id, text)
-- grid:SetQuote(id, quote, figure) · grid:SetLegend(id, name, asOf)
-- grid:ShowRow(id, shown) · grid:Layout() -> height · grid:ContentHeight()
-- grid:SetLabelMin(n) · grid:SetLabelWidth(n | nil) · grid:IsFolded(id)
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
    local md = themeSpace("md", 8)
    local sm = themeSpace("sm", 4)

    -- The grid's own width, for a folding grid: what the client laid it out at, else
    -- what a stack handed it, else what it was built with. nil while none is known.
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
            local ok, w = pcall(UI.MoneyColumnWidth)
            if ok and type(w) == "number" then return w end
        end
        return UI.MONEY_COLUMN_FLOOR or 96
    end

    function frame:AddRow(id, spec)
        -- An id the grid already answers to is refused: rows are published as
        -- grid[id] below, and an id such as "Layout" or "Show" would replace the
        -- frame's own method with a row table.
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
            row.value = UI.MoneyText(self, { mode = "table", justify = "RIGHT" })
        elseif kind == "text" then
            row.value = UI.Label(self, { font = "body", color = "text.hi" })
            if row.value then call(row.value, "SetWordWrap", false) end
        else
            row.control = spec.control
            row.controlWidth = tonumber(spec.controlWidth)
        end
        if spec.chip then
            local still = self._still
            if spec.still ~= nil then still = spec.still == true end
            row.chip = UI.SourceAgeChip(self, { figure = spec.figure, still = still })
            if row.chip then call(row.chip, "SetWordWrap", false) end
        end
        self._rows[id] = row
        self._order[#self._order + 1] = row
        -- Published on the grid under the row's own id, so a frame walk (the price
        -- fences follow non-underscore handles) reaches every figure.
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

    -- A locale-resolved string (trusted) for a text row.
    function frame:SetValueText(id, text)
        local row = self._rows[id]
        if row == nil or row.kind ~= "text" or row.value == nil then return false end
        if text == nil then return row.value:Clear() end
        return row.value:SetResolver(function() return text end)
    end

    -- An off-disk string for a text row, through the sanitized route.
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

    -- The label column's width: the widest shown label, clamped.
    function frame:LabelWidth()
        local widest = 0
        for i = 1, #self._order do
            local row = self._order[i]
            if row.shown and row.label then
                local w = UI.TextWidth(row.label, 0)
                if w > widest then widest = w end
            end
        end
        widest = math.ceil(widest)
        if widest < self._labelMin then widest = self._labelMin end
        if widest > self._labelMax then widest = self._labelMax end
        return widest
    end

    -- The column's floor, for two grids that share one column: each is handed the
    -- other's `LabelWidth()` (or one figure for both). Never past the ceiling.
    function frame:SetLabelMin(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w < 0 then return false end
        if self._labelMin == w then return true end
        self._labelMin = w
        self:Layout()
        return true
    end

    -- The column's exact width, whatever its labels measure (a longer label is cut
    -- with the client's ellipsis). nil gives the column back to its labels.
    function frame:SetLabelWidth(width)
        local w = tonumber(width)
        if w ~= nil and (w ~= w or w < 0) then return false end
        if self._labelWidth == w then return true end
        self._labelWidth = w
        self:Layout()
        return true
    end

    -- Whether a source that does not fit beside its figure folds under it (the grid
    -- grows) or is cut beside it: a host whose height is held gives the folds up
    -- when they would not fit.
    function frame:SetFoldSource(fold)
        fold = fold == true
        if self._fold == fold then return true end
        self._fold = fold
        self:Layout()
        return true
    end

    -- Whether a row's source is drawn on its own line under the figure.
    function frame:IsFolded(id)
        local row = self._rows[id]
        return row ~= nil and row.folded == true
    end

    function frame:Layout()
        local rowH = themeRow(opts.density, 20)
        local labelW = self._labelWidth or self:LabelWidth()
        local moneyW = valueWidth()
        local valueX = labelW + md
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
                    call(row.label, "SetWidth", labelW)
                end
                local after, afterPoint = nil, nil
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
                    call(row.value, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, mid)
                elseif row.control then
                    call(row.control, "Show")
                    call(row.control, "ClearAllPoints")
                    call(row.control, "SetPoint", "LEFT", self, "TOPLEFT", valueX, mid)
                    if row.controlWidth then
                        call(row.control, "SetWidth", row.controlWidth)
                        after, afterPoint = row.control, "RIGHT"
                    else
                        call(row.control, "SetPoint", "RIGHT", self, "TOPRIGHT", 0, mid)
                    end
                end
                local extra = 0
                if row.chip then
                    call(row.chip, "Show")
                    call(row.chip, "ClearAllPoints")
                    -- What the row has left after its figure, against what the
                    -- source needs (measured whole: a chip cut once would otherwise
                    -- measure its cut width).
                    local folded, need = false, 0
                    if after and gridW ~= nil then
                        need = math.ceil(UI.TextWidth(row.chip, 0))
                        local taken = row.kind == "money" and moneyW or (row.controlWidth or 0)
                        -- Half a unit toward folding: a source that only just fits
                        -- by the measure is one a client's rounding can still cut.
                        folded = need > 0 and need > gridW - valueX - taken - sm - 0.5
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

    -- The width a stack will draw the grid at, handed over before it measures. Only
    -- a folding grid's layout depends on it.
    function frame:SetTextWidth(width)
        local w = tonumber(width)
        if w == nil or w ~= w or w <= 0 then return false end
        if self._textWidth == w then return true end
        self._textWidth = w
        if self._fold then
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
    -- A folding grid follows its own width: the client says what two anchors gave it
    -- only after the first layout ran.
    if frame._fold then
        call(frame, "SetScript", "OnSizeChanged", function(self, w)
            local width = tonumber(w)
            if width == nil or self._seenWidth == width then return end
            self._seenWidth = width
            self:Layout()
        end)
    end

    frame:Layout()
    return frame
end

-- Its own scope (the 200-local ceiling): the month table is read by nothing after it.
do
-- ── UI.ShortDate / UI.WhenText — one short stamp ────────────────────────────
--
--   UI.ShortDate(at)       "Oct 12" in the player's language: each month is a locale
--                          key holding the whole short date, day included
--   UI.WhenText(at, now)   the clock for a stamp from today; the short date and the
--                          clock for another day; the short date and the year for
--                          another year
-- Local time (the Dashboard keeps its own UTC table). `date()` is feature-detected and
-- pcall'd; each answers nil where the stamp cannot be read. `now` is the caller's
-- (BBB:ServerNow), so a test and a surface agree on what "today" is.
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

-- The day of the month with no leading zero ("Sep 3"). `prefix` is date()'s "!" for UTC.
function UI.DayText(at, prefix)
    local day = tonumber(formatDate((prefix or "") .. "%d", at))
    return day and tostring(day) or nil
end

function UI.ShortDate(at)
    local month = tonumber(formatDate("%m", at))
    local day = UI.DayText(at)
    local render = month and MONTH_DAY[month]
    if render == nil or day == nil then return nil end
    local ok, text = pcall(render, day)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Whether the player's clock is the 24-hour one: the Time Manager's switch in the game's
-- own clock settings, read where the client answers it; a client that does not keeps the
-- 24-hour clock.
function UI.ClockMilitary()
    local cvar = _G.GetCVarBool
    local ok, answer = false, nil
    if type(cvar) == "function" then ok, answer = pcall(cvar, "timeMgrUseMilitaryTime") end
    return not (ok and answer == false)
end

-- The time of day on the clock the player chose (`military` true or false asks for one
-- form instead). The AM and PM words are the client's own.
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

-- UI.WidestStamp(measure[, military]) -> width, text: the widest short date and clock
-- (UI.WhenText's form for another day) by the caller's `measure(text) -> width`, so a date
-- column fits every stamp it can show: each month on a two-digit day, every hour on the
-- player's clock (or the form `military` names), each digit. 0 and nil where nothing was
-- measured.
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

-- The kit's private names UI/Confirm.lua builds the confirmation half on, published
-- once: the definitions stay here, and that file takes this table off UI as it loads.
UI._kit = {
    ctl = ctl, call = call, options = options, anchor = anchor,
    createFrame = createFrame, applyText = applyText, paintText = paintText,
    themeSpace = themeSpace, themeRow = themeRow, stateGlyph = stateGlyph,
    lineHeightOf = lineHeightOf, moneyWidthListener = moneyWidthListener,
}
