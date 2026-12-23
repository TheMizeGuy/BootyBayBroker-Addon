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

-- `region`, where given, is what the token is painted on: under a hue scope it takes
-- that hue's twin (Theme.color).
local function themeColor(token, region)
    local theme = themeTable()
    if not theme or type(theme.color) ~= "function" then return nil end
    return theme.color(token, region)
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

-- Whether the client keeps `value` secret: a secret raises on any comparison, so it is
-- asked about before it is looked at. A predicate that raises cannot vouch for it.
function ctl.secret(value)
    local predicate = rawget(_G, "issecretvalue")
    if type(predicate) ~= "function" then return false end
    local ok, flagged = pcall(predicate, value)
    return not ok or flagged == true
end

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
    -- The lists' sold per day column: a short head, the tooltip's term on its hover
    -- (COLUMN_HINTS).
    SOLD = function() return label("UI_COL_SOLD", "Sold/day") end,
}

-- A column head's hover by the same ids, where the head is a short form of a longer term:
-- UI.List takes it for a column that declares this id and no hover of its own.
local COLUMN_HINTS = {
    SOLD = function()
        return UI.OpenOnCapital(label("TOOLTIP_SOLD_PER_DAY", "est. sold per day"))
    end,
}

-- The header text for a column id, or nil for an id this build does not ship. nil
-- rather than the id itself: a header that renders "VENDOR_VALEU" is a typo shipped
-- to a player, and a header that renders nothing is a typo caught in a test.
function UI.ColumnLabel(id)
    local entry = type(id) == "string" and COLUMN_LABELS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The hover resolver of a column id (a function answering its words), or nil.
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
    local r, g, b, a = themeColor(token, texture)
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
            r, g, b, a = themeColor(entry.token, texture)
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
        if ok and not ctl.secret(value) then text = value end
    end
    if type(text) ~= "string" or text == "" then return 0 end
    local measured
    for _, method in ipairs(ctl.WIDTH_READS) do
        if measured == nil and type(region[method]) == "function" then
            local ok, value = pcall(region[method], region)
            if ok and not ctl.secret(value) and type(value) == "number" and value == value
                and value >= 0 then
                measured = value
            end
        end
    end
    if measured == nil or measured < floor then return floor end
    return measured
end

-- THE ROOM A WIDER FACE TAKES: a client that cannot load the shipped face draws its own,
-- wider one, so words laid out at their measured width keep FACE_ROOM of it, and a unit,
-- past it. Answers that room for a measured width, none for no words.
UI.FACE_ROOM = 0.06

function UI.FaceRoom(width)
    width = tonumber(width)
    if width == nil or width ~= width or width <= 0 then return 0 end
    return math.ceil(width * UI.FACE_ROOM) + 1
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

-- ── Materials, read at call time ────────────────────────────────────────────
--
-- A named surface on `frame` (UI.Material.surface), or nil where this build carries no
-- material module or the theme no such name: the caller then draws without one.
function ctl.surface(frame, name, opts)
    local material = UI.Material
    if type(material) ~= "table" or type(material.surface) ~= "function" then return nil end
    local ok, surface = pcall(material.surface, frame, name, opts)
    if not ok or type(surface) ~= "table" then return nil end
    return surface
end

-- One piece of a material by its builder's name (fill, ring, pill, lip, wash, spinner,
-- ...), or nil.
function ctl.piece(builder, frame, opts)
    local material = UI.Material
    local build = type(material) == "table" and material[builder] or nil
    if type(build) ~= "function" then return nil end
    local ok, handle = pcall(build, frame, opts)
    if not ok or type(handle) ~= "table" then return nil end
    return handle
end

-- A named surface's recipe (Theme.material), or nil.
function ctl.recipe(name)
    local theme = themeTable()
    if not theme or type(theme.material) ~= "function" then return nil end
    local ok, recipe = pcall(theme.material, name)
    if not ok or type(recipe) ~= "table" then return nil end
    return recipe
end

-- Whether a dressed caption casts its shadow (dark ink on a light plate casts none).
function ctl.textShadow(region, on)
    local theme = themeTable()
    if not theme or type(theme.SetTextShadow) ~= "function" then return false end
    return (pcall(theme.SetTextShadow, region, on))
end

-- Put `frame` on a named surface. `bgTexture` answers the ground's first piece and
-- `borderArm` whichever outline the surface drew, so a caller that only asks whether
-- the frame has a ground or an edge reads what it read before.
function ctl.wear(frame, name)
    local surface = ctl.surface(frame, name)
    if surface == nil then return nil end
    frame.surface, frame._material = surface, name
    local fill = surface.parts.fill
    frame.bgTexture = fill and fill.regions[1] or nil
    frame.borderArm = frame._borderPath or (surface.parts.edge ~= nil and "ring") or nil
    return surface
end

-- ── 1. UI.Frame — the base container ────────────────────────────────────────
--
-- Named only when the caller must publish a global (the window root): every named
-- frame is a _G key, which run.lua's leak net polices.
--
-- `opts.material` names one of the theme's surfaces (Theme.material: "card", "well",
-- "chrome", ...) and the frame wears it as `frame.surface`; `opts.bg` and `opts.border`
-- are the lower-level pair, a flat ground and a four-strip edge, drawn when no material
-- is named or this build cannot make one.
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
    -- A list's text cell (`opts.cell`) takes its ink per row and lifts on a raised row,
    -- as the figure cells do.
    if opts.cell then
        region._inkToken = opts.color or "text.hi"
        region.SetInk, region.SetRaised = ctl.cellSetInk, ctl.cellSetRaised
    end

    if opts.key ~= nil then region:Refresh() end
    return region
end

-- ── 2. UI.Panel — a titled section panel ────────────────────────────────────
--
-- A panel is the `card` surface: raised by tone and a lit top, with no outline.
-- `opts.material` names another surface ("well" for a recessed one). A caller that
-- states a ground or an edge of its own (`bg`, `border`: palette tokens) gets that flat
-- pair instead, and `false` for either still means none.
function UI.Panel(parent, opts)
    opts = options(opts) or {}
    local bg, border, material = opts.bg, opts.border, opts.material
    if type(material) ~= "string" then
        -- Only a panel that states neither a ground nor an edge takes the surface.
        material = (material == nil and bg == nil and not border) and "card" or nil
    end
    -- The flat pair, which is also what a build without the material module draws.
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
        -- The heading register: a panel's title is told from its rows by hue.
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

    -- A refused number renders the missing figure's mark, never 0: "none" and
    -- "unreadable" are different facts and a player reading a stock column cannot tell
    -- them apart once both say zero.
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
            applyText(self, UI.MONEY_MISSING)
            ctl.markMuted(self, true)
            return false
        end
        self._valueOk = true
        ctl.markMuted(self, false)
        -- FLOORED, not formatted as-is: this cell renders quantities, and "%d" on a
        -- fraction is a truncation on Lua 5.1 and a raise on later ones, so doing
        -- it here states which of the two we meant. "%.0f", since the Windows client's
        -- "%d" goes through a 32-bit long; a floored zero is written without its sign.
        local floored = math.floor(number)
        if floored == 0 then floored = 0 end
        return applyText(self, ("%.0f"):format(floored))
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
local COIN_THEN_DIGIT, SPACED_COIN_DIGIT = "|t(%d)", "|t %1"

-- The table form of a line-form money string, or nil for a nil/non-string input; a
-- string with no coin escape comes back unchanged. PADDED so the coins line up down a
-- column: a silver or copper count after a higher coin takes two digits ("8g 05s
-- 00c"); the leading denomination never does, and no digit is dropped. `unpadded`
-- keeps the short spelling for a lone figure; `tight` sets each coin against the next
-- figure, for a compact cell (a dock's, a narrow bar's) where every unit is a name's.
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
    -- A space after every coin another denomination follows, as the client's own coin
    -- strings carry, so a digit never stands against the coin before it.
    if tight ~= true then out = out:gsub(COIN_THEN_DIGIT, SPACED_COIN_DIGIT) end
    -- Only a gold figure of four digits or more has anything to group, and the
    -- leading run is the gold whenever a gold coin is present.
    if out:find("^%d%d%d%d") and out:find("GoldIcon", 1, true) then
        out = groupGold(out)
    end
    return out
end

-- The one money column width, MEASURED: the worst case a column must hold,
-- 99,999g 99s 99c, rendered in table form on a probe wearing the number face, plus
-- sm of room on each side, never under 96; `tight` measures the compact cell's form.
-- Measured once per form and cached; a scale broadcast drops the cache, because the
-- legibility floor may have raised the face.
UI.MONEY_COLUMN_FLOOR = 96
local WORST_CASE_COPPER = 999999999
-- Each form's cached width beside the face it was measured in, as the probe wore it:
-- one stamp per form, so measuring one form never vouches for the other.
local moneyColumns = { [true] = {}, [false] = {} }
local moneyProbe = nil

-- The listener that drops the cache, held here so the weak-keyed broadcast registry
-- does not collect it.
local moneyWidthListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "scale" then
            moneyColumns[true].width, moneyColumns[false].width = nil, nil
        end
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

function UI.MoneyColumnWidth(tight)
    tight = tight == true
    -- THE CACHE ANSWERS ONLY FOR THE FACE IT WAS MEASURED IN. Listeners hear a
    -- broadcast in no particular order, so one that re-lays itself (a list, a
    -- dashboard block) could ask before the listener above had dropped the cache,
    -- and lay itself out at the old face's width for the rest of the session.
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
        text = UI.CompactMoney(text, ctl.coinSize(region), region._unpadded, region._tight)
            or text
    end
    return text
end

-- A FIGURE'S COINS ARE THE TABLE'S COINS: named at the size of the face its digits wear,
-- and never over the number face's. A client was seen drawing a coin named at the
-- headline face's size about a third larger than named, well over its digits and into
-- the line under them. The number face's own size for a `size` that is none.
function UI.CoinSize(size)
    -- Read with nothing built: a bound cell asks on every bind.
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

-- The size a cell's coins are named at (UI.CoinSize of its own face). nil (the number
-- face) where the region cannot say.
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
    -- Table money pads its silver and copper (UI.CompactMoney) so a column of them
    -- lines up; `pad = false` keeps a lone figure's short spelling, `tight = true` the
    -- compact cell's coins set against the next figure.
    region._unpadded = opts.pad == false or nil
    region._tight = opts.tight == true or nil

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
            ctl.moneyMissing(self)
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
            ctl.moneyMissing(self)
            return false
        end
        self._copperOk = true
        ctl.markMuted(self, false)
        return applyText(self, "-" .. text)
    end

    function region:MoneyMode() return self._moneyMode end

    -- The compact cell's form (UI.CompactMoney's `tight`), switched in place: the figure
    -- it holds is drawn again in the new form.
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

-- A FIGURE CELL WITH NO FIGURE (money, a number or a count: none handed to it, or one
-- refused) draws the em dash every table writes for a missing figure, never a zero, in the
-- muted ink. Not a state's glyph: a state mark keeps its ASCII hyphen.
UI.MONEY_MISSING = "\226\128\148"

function ctl.moneyMissing(region)
    applyText(region, UI.MONEY_MISSING)
    ctl.markMuted(region, true)
end

-- region:SetUntrusted on a figure cell: words in a figure's place take the cell's own ink, whatever
-- it drew before.
function ctl.moneyWords(self, value, maxBytes)
    ctl.markMuted(self, false)
    return labelSetUntrusted(self, value, maxBytes)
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

function ctl.moneyFormatSet(size)
    local separator = BBB.DigitGroupSeparator()
    size = tonumber(size)
    local sets = ctl.moneyFormats
    if sets == nil then
        sets = {}
        ctl.moneyFormats = sets
    end
    -- Keyed by the coin's size, or "num" for the number face's (read only at a build).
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

-- region:BindCopper(copper) on UI.MoneyText's table mode: the figure SetCopper draws, or
-- the muted glyph for what FormatMoney refuses; answers true when a figure drew. Line
-- money, an icon-less cell and a client with no formatted setter take SetCopper itself.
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
-- groups it; the missing figure's mark for anything that is not a count it can print.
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
-- addon's content). A control's tooltip wears the client's own control-tooltip inks
-- (GameTooltip_SetTitle, GameTooltip_AddNormalLine, GameTooltip_AddErrorLine): its title
-- in white (tip.body), what it does in the client's gold (tip.head), why a greyed control
-- is refused in the client's red (tip.refusal), and a warning on a live one in the warn
-- hue (tip.reason); the literals below are the floor without a theme.
ctl.TIP_TITLE = { 1, 1, 1 }
ctl.TIP_LINE = { 1, 0.82, 0 }
ctl.TIP_REASON = { 0.878, 0.639, 0.243 }
ctl.TIP_REFUSAL = { 1, 0.125, 0.125 }

function ctl.tipColor(token, floor)
    local r, g, b = themeColor(token)
    if r == nil then return floor[1], floor[2], floor[3] end
    return r, g, b
end

-- Whether the control a tooltip is about is greyed: the kit's own state where it keeps
-- one, else the client button's.
function ctl.tipRefused(owner)
    if type(owner) ~= "table" then return false end
    if owner._uiEnabled ~= nil then return owner._uiEnabled == false end
    local ok, enabled = call(owner, "IsEnabled")
    return ok and enabled == false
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

-- THE ONE TOOLTIP WRITER: every line of ours on the shared tooltip goes through it by
-- ROLE, so no caller picks an ink and every tooltip in the window reads one way, the
-- client's: `title` white (GameTooltip_SetTitle); `line`, what a thing is or does, gold
-- (GameTooltip_AddNormalLine); `pair`, a label in text.mid with its figure white at the
-- right edge; `note`, a note on the line above in text.low; `reason`, a warning on a live
-- control in the warn hue; `refusal`, why a greyed control is refused, in the client's red
-- (GameTooltip_AddErrorLine). `figure` puts a white figure at the right edge of any role;
-- `indent` sets the line one step in. Answers whether a line was written.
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

-- `anchorFn(tip, owner)` owns and places the tooltip and answers true; without one, or where
-- it answers anything else, the tooltip opens to the owner's right.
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

-- Hidden at once, as the client hides a control's tooltip (its FadeOut is for the
-- world cursor's).
local function hideOurTooltip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        -- An owner the client will not name is not ours to hide.
        if ok and current ~= nil then
            current = BBB.PlainValue(current)
            if current == nil or current ~= owner then return end
        end
    end
    pcall(tip.Hide, tip)
end

-- Whether the shared tooltip is up and `owner`'s.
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

-- An item's tooltip owned by `owner`: by its link where one is held (a version's own),
-- else by its id. Answers whether the client took it.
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
    -- Where the tooltip opens, for a control that stands near a screen edge (the minimap
    -- button); drawTooltip's `anchorFn`.
    local anchorFn = type(opts.anchorFn) == "function" and opts.anchorFn or nil
    -- A hover that exists only to say why a control is greyed: it draws nothing
    -- while the reason resolver has nothing to say, where a tooltip would only repeat
    -- the caption the player is already pointing at.
    local reasonOnly = opts.reasonOnly == true and reasonFn ~= nil
    local function show(self)
        local tip = _G.GameTooltip
        if type(tip) ~= "table" then return end
        if type(tip.SetOwner) ~= "function" or type(tip.AddLine) ~= "function"
            or type(tip.Show) ~= "function" then
            return
        end
        -- A press whose caption the client cut says it whole, as a tab does.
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
        if head == nil and captionFn ~= nil then
            local resolved, text = pcall(captionFn)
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

--- Draw `frame`'s hover again while it is the one on screen: a press that changed what the
--- hover says is answered under the pointer. `under`: the pointer is on `frame` though its
--- hover drew nothing on entry (a press with nothing to say until it is pressed), so it
--- draws now. Answers whether it drew.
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

-- ── 6. UI.Button — a caption, a click, and a reason when it cannot ──────────
--
-- THE FIVE KINDS ARE SURFACES, not behaviours. primary, secondary and danger stand on a
-- plate (Theme.material "plate.<kind>"): a rounded fill lit from its top, lighter under
-- the pointer, darker and without its lip while held, stepped down to fill.disabled
-- while greyed. ghost has no plate at rest and takes one under the pointer. flat has no
-- shape at all: a row or a word, over a square hover ground. Every state is the
-- surface's own (surface:SetState) on pieces made at build, and shows at once.
--
--   opts.material  a surface to wear in place of the kind's plate (a tab wears "tab");
--                  false for none at all, where the builder draws its own states.
--   opts.border    false on a ghost makes it a row its caller grounds: no plate, the
--                  flat kind's square grounds.
--   opts.sound     the UI.Sound key an accepted click plays on its way to
--                  `opts.onClick`: "press" when absent, false for none (a control built
--                  on this one, a tab or a check row, plays its own). A caller that
--                  binds OnClick itself calls `button:Sound()` where it accepts one.

-- The kinds that stand on a fill of their own, which SetKind moves between.
local BUTTON_FILL = { primary = true, secondary = true, danger = true }

-- A caption's ink at rest per kind, where its surface names none.
local BUTTON_TEXT = {
    primary = "accent.text",
    secondary = "text.hi",
    danger = "text.hi",
    ghost = "text.mid",
    flat = "text.mid",
}

ctl.KINDS = { primary = true, secondary = true, danger = true, ghost = true,
    flat = true }

-- The plate each kind stands on.
ctl.PLATE = {
    primary = "plate.primary",
    secondary = "plate.secondary",
    danger = "plate.danger",
    ghost = "plate.ghost",
}

-- A flat press has no edge of its own; one a field wears (a dropdown's) fades greyed.
ctl.EDGE_OFF = { flat = "line.soft" }

ctl.OFF_FILL = "fill.disabled"
ctl.OFF_TEXT = "text.disabled"
ctl.OFF_ALPHA = 0.7
-- The kinds whose greyed press recedes whole to OFF_ALPHA. A ghost or flat press has no
-- ground to step down to. On Retail and WoW Forever a greyed secondary or danger press
-- recedes with them: on its greyed plate at full strength it read brighter than the receded
-- ghost beside it. The primary keeps full strength: its greyed edge (accent.muted) still
-- marks the slot the next action lands in.
ctl.RECEDES = { ghost = true, flat = true }
ctl.RECEDES_FILLED = { secondary = true, danger = true }

function ctl.recedes(kind)
    return ctl.RECEDES[kind] == true
        or (BBB.FIRST_OPEN == true and ctl.RECEDES_FILLED[kind] == true)
end

-- `was`: the kind a press just left, which may have receded it.
function ctl.recedeGreyed(press, was)
    local recedes = ctl.recedes(press._kind)
    if not recedes and not (was ~= nil and ctl.recedes(was)) then return end
    call(press, "SetAlpha", (recedes and press._uiEnabled == false) and ctl.OFF_ALPHA or 1)
end

-- THE SQUARE GROUNDS of a shapeless press (flat, or a ghost built as a row): bg.hover
-- under the pointer and bg.active while held, both UNDER the selection marks a caller
-- draws at sublevel 0, so a selected row under the pointer keeps them.
local BUTTON_HOVER = { token = "bg.hover", sublevel = -2 }
ctl.PRESS = { token = "bg.active", sublevel = -1 }

-- A list or a state view opening comes up over this long.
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

-- One of the client's interface sounds by its kit key (UI.Sound), where this build
-- carries the helper; never raising.
function ctl.sound(key)
    local play = UI.Sound
    if type(play) ~= "function" then return false end
    local ok, played = pcall(play, key)
    return ok and played == true
end

-- Whether a press answers a click now: one that does not offers neither hover nor
-- press (a declared-unsortable list header). Read at the pointer, not at build, since a
-- click can be bound or taken away later.
function ctl.clickable(button)
    local ok, click = call(button, "GetScript", "OnClick")
    return ok and click ~= nil
end

-- The state a press's surface wears: greyed first, then held, then under the pointer.
function ctl.pressState(self)
    if self._uiEnabled == false then return "disabled" end
    if self._held then return "press" end
    if self._hovered then return "hover" end
    return nil
end

-- The caption's ink for the state the press is in, and whether it casts its shadow:
-- the greyed ink, else the caller's own, else what the surface names for a caption on
-- it. The marks drawn in the caption's ink follow it. Latched on each.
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

-- Dress a press for the state it is in: its surface, or a shapeless press's two square
-- grounds, then its caption. A re-tint of what the build made, never a new region.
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

-- A builder made of a press (a tab, a segment, a stepper's end) names its own painter.
function ctl.repaintPress(self)
    local paint = self._painter or ctl.paintPress
    paint(self)
end

-- The caption's offset while held: one unit down and right on a press that answers a
-- click, none on one that does not or that stands still (`_pressStill`, the chosen tab).
-- Written only when it changes.
function ctl.pressOffset(self, clickable)
    local moves = clickable and not self._pressStill
    if self._pressMoves ~= moves then
        self._pressMoves = moves
        call(self, "SetPushedTextOffset", moves and 1 or 0, moves and -1 or 0)
    end
end

-- Shared by every button.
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

-- A shapeless press's two grounds; answers the hover one.
local function hoverGround(frame)
    local texture = ctl.stateGround(frame, BUTTON_HOVER.token, nil, BUTTON_HOVER.sublevel)
    if not texture then return nil end
    frame.pressTexture = ctl.stateGround(frame, ctl.PRESS.token, nil, ctl.PRESS.sublevel)
    return texture
end

-- A press hidden while held or under the pointer comes back at rest, as the client's
-- own do: no mouse-up or leave reaches a hidden frame.
function ctl.pressRest(self)
    if self._held == nil and self._hovered == nil then return end
    self._held, self._hovered = nil, nil
    ctl.repaintPress(self)
end

-- The scripts that move a press between its states, hooked so a caller's own stay.
function ctl.wirePress(frame)
    local wire = type(frame.HookScript) == "function" and "HookScript" or "SetScript"
    call(frame, wire, "OnEnter", buttonHoverEnter)
    call(frame, wire, "OnLeave", buttonHoverLeave)
    call(frame, wire, "OnMouseDown", ctl.pressDown)
    call(frame, wire, "OnMouseUp", ctl.pressUp)
    call(frame, wire, "OnHide", ctl.pressRest)
end

-- The flat look of a filled press with no plate: its recipe's ground and flat edge, the
-- greyed ground and edge while it is greyed. Paints in place; builds them the first time.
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
        -- `border = false` on a ghost is a row a caller grounds itself (a Dashboard
        -- character row, a list head): rows get no plate and no border.
        local material = opts.material
        if material == nil and not (kind == "ghost" and opts.border == false) then
            material = ctl.PLATE[kind]
        end
        if type(material) == "string" and ctl.wear(frame, material) ~= nil
            and not frame._filled then
            frame.bgTexture = nil
        end
        if frame.surface == nil and material ~= false then
            -- No plate could be made (a build without the material module): a filled
            -- kind keeps the flat ground and edge its plate's recipe names.
            if frame._filled then ctl.flatPlate(frame, kind) end
            frame.hoverTexture = hoverGround(frame)
        end
        ctl.wirePress(frame)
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
        ctl.placeCaption(frame, caption)
    end
    frame.caption = caption
    ctl.inkPress(frame)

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
            -- A reason with figures of its own hands its sentence's resolver as the fallback.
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
            -- Greyed under the pointer: the hover and the press go with the offer.
            self._hovered, self._held = nil, nil
        end
        -- A NATIVE button greys itself (its template's disabled font and textures,
        -- swapped in by Disable): the theme's greys would paint over the client's art.
        if self._native then return enabled end
        -- Latched: the confirm machinery calls this on every stage.
        if self._groundEnabled ~= enabled then
            self._groundEnabled = enabled
            ctl.recedeGreyed(self)
            if self._filled and self.surface == nil then ctl.flatPlate(self, self._kind) end
            -- An edge a caller drew on a shapeless press (a dropdown's field).
            if self._edge ~= nil then
                ctl.paintBorder(self, enabled and self._edge
                    or (ctl.EDGE_OFF[self._kind] or self._edge))
            end
        end
        -- The surface steps down and the caption and its marks take the greyed ink.
        ctl.repaintPress(self)
        return enabled
    end

    function frame:IsUIEnabled()
        return self._uiEnabled ~= false
    end

    -- THE KIND, CHANGED IN PLACE on the same press, so a surface whose leading action
    -- moves re-kinds one button instead of keeping a hidden twin: the plate takes the
    -- other kind's recipe, in the state the press is in. Between the FILLED kinds
    -- only: a ghost, flat or native press answers false and changes nothing.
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
        -- The caption's ink follows the kind unless the caller named its own.
        if not self._ownInk then self._textToken = BUTTON_TEXT[nextKind] or "text.hi" end
        ctl.recedeGreyed(self, was)
        ctl.repaintPress(self)
        return true
    end

    function frame:Kind() return self._kind end

    -- The sound this press makes when a click is accepted; nothing while greyed.
    function frame:Sound()
        if self._sound == nil or self._uiEnabled == false then return false end
        return ctl.sound(self._sound)
    end

    if type(opts.onClick) == "function" then
        call(frame, "SetScript", "OnClick", function(self, ...)
            -- A disabled button still receives motion scripts on some templates, so
            -- the enabled state is re-read at click time rather than trusted to the
            -- client's own disable.
            if not self:IsUIEnabled() then return end
            self:Sound()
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
            -- A body its owner sets after the build (`_hintFn`, a list's column title):
            -- the hover then opens on it, not only on a reason.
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

-- ── UI.Glyph — one mark from the addon's own atlas (D6) ─────────────────────
--
-- A texture showing `name` (Theme.glyph) `size` units square at a whole number of the
-- parent's pixels, tinted with a palette token and registered for the live repaint.
-- nil where the atlas has no such name or the client refused the file: every caller
-- keeps the text or the palette bars it drew before as its fallback.
-- opts: size (12), token, alpha, layer ("ARTWORK"), point.
ctl.GLYPH_UNITS = 12
ctl.glyphCells = {}

-- The atlas cell for `name` on the sheet for a cell `pixels` physical pixels across
-- (Theme.glyph; the largest sheet when nil), read once per name and sheet: a list
-- rebinding a status must not build a table.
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

-- A sheet's file on a glyph texture: the theme's loader (the smoothest filter the client
-- takes), else a plain SetTexture.
local function loadGlyphFile(texture, path)
    local theme = themeTable()
    if theme and type(theme.loadGlyph) == "function" then
        local ok, loaded = pcall(theme.loadGlyph, texture, path)
        return ok and loaded == true
    end
    local ok, result = call(texture, "SetTexture", path)
    return ok and result ~= false
end

-- Point `texture` at `name`'s cell on the sheet for the pixels its cut spans
-- (ctl.cutToPixels) and show it, or hide it where there is none; latched on the name
-- and the sheet, so a rebind to the same mark costs two comparisons. Answers whether a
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

-- The sheet and texcoords alone, visibility untouched: what a re-cut needs, since a
-- glyph its owner hid (an unchecked box, a mark whose column is off) stays hidden.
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

-- Another file's arm of a texture that also shows glyphs (a section mark falling back
-- to the client's icon): forget the glyph, so the next ctl.setGlyph loads its sheet
-- again.
function ctl.forgetGlyph(texture)
    texture._glyphName, texture._glyphPixels, texture._glyphShown = nil, nil, false
    texture._glyphPath = nil
end

-- The same two for a texture another file points (a section mark): UI.SetGlyph answers
-- whether the glyph shows, kept on its sheet through every later cut.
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

-- A glyph's cut also names its sheet: a cut that moves to another number of pixels
-- points the glyph it shows at the sheet for them.
local function applyCut(region, entry)
    local parent = regionParent(region)
    local size = ctl.wholePixels(parent, entry.units)
    if entry.w then call(region, "SetWidth", size) end
    if entry.h then call(region, "SetHeight", size) end
    local theme = themeTable()
    if theme and type(theme.glyphPixels) == "function" then
        local ok, pixels = pcall(theme.glyphPixels, parent, size)
        entry.pixels = ok and pixels or nil
    end
    if region._glyphName ~= nil and region._glyphPixels ~= entry.pixels then
        ctl.pointGlyph(region, region._glyphName, entry.pixels)
    end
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
    -- Cut before the cell is named: the cut's pixels choose the sheet.
    ctl.cutToPixels(texture, tonumber(opts.size) or ctl.GLYPH_UNITS, "wh")
    if name ~= nil and not ctl.setGlyph(texture, name) then return nil end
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
ctl.STATE_GLYPHS = { ok = "ok", warn = "warn", danger = "close", info = "info",
    muted = "minus", done = "check", skipped = "chevronRight" }
-- Ready's own mark where the atlas carries it; the plus it shared with the stepper's
-- increment where it does not.
ctl.STATE_GLYPH_FALLBACK = { ok = "plus" }

-- The atlas glyph a state's mark draws, or nil for a state that has none.
function UI.StateGlyphName(state)
    if type(state) ~= "string" then return nil end
    local name = ctl.STATE_GLYPHS[state]
    local fallback = ctl.STATE_GLYPH_FALLBACK[state]
    if fallback ~= nil and ctl.glyphCell(name) == nil then return fallback end
    return name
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
-- for (the fallback), never wider than `slot`. The region keeps one line's height, so
-- it holds its box (and the glyph its anchor) while it carries no text. Hidden until
-- ctl.showStateMark names a glyph; nil where the atlas or the texture is not there.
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

-- The ASCII mark `region` stands in with: kept on the region and written only while no
-- glyph draws over it. A region's text and its alpha are not two layers on every client
-- (a SetTextColor can bring back what a SetAlpha put away), so the stand-in under a
-- drawn glyph is empty rather than faded.
function ctl.markText(region, text)
    if region == nil then return end
    region._markText = text
    if region._markDrawn ~= true then applyText(region, text) end
end

-- Draw glyph `name` over `region` while `shown`, and empty the ASCII mark under it;
-- where no glyph draws, the ASCII (ctl.markText) is written back.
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

-- A PRESS THAT IS ONE GLYPH: a square UI.Button (`opts.size` units, the theme's md control
-- height by default) with an atlas glyph centred in the caption's ink, greyed with the
-- press. A press with no word says what it does on hover: `opts.tooltipFn` answers the
-- body, else `tooltipKey`/`tooltipFallback`. opts: glyph, glyphSize, kind ("ghost"),
-- point, onClick, enabled. Nil where the button is not made.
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

-- THE THEMED TAB (every tab not wearing Blizzard's art) is a plate with a rounded top
-- (Theme.material "tab"): the chosen tab takes the tone of the surface it opens into,
-- a `select.mark` line along its top and the surface's lit ink; an idle tab is sunk a
-- step, lifted under the pointer. The bar's rule runs under the idle tabs (each carries
-- its own stretch of it) and the chosen tab breaks it. A greyed tab offers no lift; a
-- greyed chosen one keeps its plate and its mark over a text.disabled word. The bar
-- plays the tab sound for a tab the player newly chooses, and a tab whose word the
-- client cut says it whole on hover. `opts.ground` (a palette token; `SetGround` later) is
-- the tone of the surface under the bar, which the chosen tab wears, where it is not the
-- recipe's own; a bar given one draws no rule and no feet, that surface's edge being the line.
ctl.TAB_FIT_FLOOR = 48

-- The chosen tab's line: the selection mark along the plate's top, between its corners.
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

-- An idle tab's stretch of the bar's rule, along its foot.
function ctl.tabFoot(button)
    local foot = ctl.rule(button, "ARTWORK", "line.hard", "h")
    if not foot then return nil end
    call(foot, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    call(foot, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    return foot
end

-- A themed tab for its state: the plate (chosen, under the pointer, or idle), the mark
-- and the foot, and the word in the plate's ink (text.disabled greyed).
function ctl.paintTab(button)
    local enabled = button:IsUIEnabled()
    local active = button._tabActive == true
    local surface = button.surface
    if surface ~= nil then
        local state = active and "selected" or ((enabled and button._hovered) and "hover" or nil)
        surface:SetState(state)
        -- The surface the bar opens into where its owner named one, else the state's own.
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
    -- A bar standing on a named surface draws no rule of its own: that surface's edge is
    -- the line.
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

-- A TAB WHOSE WORD CHANGES (the bar's SetTabWords): its own caption, from the id or the key it
-- was built with, and what it reads now, which is `_words` only while the row holds the width
-- of its widest word (`_keepsWidest`, the row's own; `_held` is the press's).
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

-- THE TAB'S MARK (the bar's SetBadge), one size, taking no room: after the word, on its line,
-- where the tab holds more width than the word needs, else on the tab's top corner, high enough
-- to clear the word's last letter whatever it is.
ctl.TAB_BADGE = 10

function ctl.placeTabBadge(button)
    for _, mark in ipairs({ button.badge or false, button.spinner or false }) do
        if mark then
            mark = mark.frame or mark
            call(mark, "ClearAllPoints")
            if button._keepsWidest and button.caption ~= nil then
                call(mark, "SetPoint", "LEFT", button.caption, "RIGHT", themeSpace("sm", 4), 0)
            else
                -- Past the tab's edge on purpose, so no part of its layout.
                mark._decoration = true
                if button.badgeMark ~= nil then button.badgeMark._decoration = true end
                call(mark, "SetPoint", "TOPRIGHT", button, "TOPRIGHT", 1, 4)
            end
        end
    end
end

-- "busy" turns (a client that turns nothing draws the mark standing), "paused" is the same mark
-- standing still, and any other state draws its own glyph and hue over its ASCII mark.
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

-- Whether the client cut a press's caption short.
function ctl.captionCut(button)
    local caption = button.caption
    if caption == nil then return false end
    local ok, cut = call(caption, "IsTruncated")
    if ok and type(cut) == "boolean" then return cut end
    local okWidth, width = call(caption, "GetWidth")
    return okWidth and type(width) == "number" and width > 0
        and UI.TextWidth(caption, 0) > width + 0.5
end

-- A tab whose word the client cut says it whole on hover, as the client's own tabs do;
-- a greyed one already says why, under its whole word.
function ctl.tabEnter(button)
    if not button:IsUIEnabled() or not ctl.captionCut(button) then return end
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    pcall(drawTooltip, tip, button, button:GetText(), nil, nil)
end

-- The shared tooltip put away where `owner` holds it, and only then.
function ctl.dropOwnedTip(owner)
    local tip = _G.GameTooltip
    local ok, current = call(tip, "GetOwner")
    if ok and current ~= nil and owner ~= nil and BBB.PlainValue(current) == owner then
        call(tip, "Hide")
    end
end

-- `ids` as a fresh list where it holds each id of `order` once and nothing else, else nil:
-- the one new order a tab bar or a chip group takes (`SetOrder`).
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
    -- The tabs told a widest word (SetTabWords), in the order they were told.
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
                -- A native tab is built off Blizzard's template, which the theme
                -- leaves alone; a themed tab wears the tab plate (see the block
                -- above), and so does a native one whose ladder fell through.
                kind = "flat", material = "tab", width = width,
                -- A native tab keeps its template's own height (32 for the tab
                -- family); a themed tab is the bar's row, as it always was.
                height = (not nativeTabs) and height or nil,
                native = nativeTabs or nil, templates = opts.tabTemplates,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", frame, "TOPLEFT", x, 0 },
                -- The bar plays the tab's sound, and only for a tab newly chosen.
                sound = false,
                onClick = function()
                    if frame._selected ~= spec.id then ctl.sound("tab") end
                    frame:Select(spec.id)
                end,
            })
            if button then
                button._tabId = spec.id
                -- The marks are the TAB BAR's, not the button kind's. A tab wearing
                -- Blizzard's own art gets none: its selected state is the template's,
                -- and a texture of ours over it is the very thing `native` exists to
                -- stop.
                if not button._native then
                    button._painter = ctl.paintTab
                    button._tabGround = type(opts.ground) == "string" and opts.ground or nil
                    button.selection = ctl.tabMark(button)
                    button.foot = ctl.tabFoot(button)
                    -- A tab of a stated width bounds its word, so the client cuts one
                    -- that is too long; a fitted tab is as wide as its word.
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

    -- The rule the themed tabs stand on, the bar's full width: it shows between and
    -- past the tabs, each idle tab draws its own stretch, and the chosen one covers it.
    -- Made either way and shown only while the bar names no surface it opens into.
    if themed then
        frame.rule = ctl.rule(frame, "BORDER", "line.hard", "h")
        if frame.rule then
            call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.rule, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
            if type(opts.ground) == "string" then call(frame.rule, "Hide") end
        end
    end

    -- THE SURFACE THE BAR OPENS INTO, changed in place (a pane whose ground moved): every
    -- themed tab's ground repainted, the chosen tab's in it; nil goes back to
    -- `opts.ground`, else to the recipe's own. Draws the rule and the feet only without one.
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

    -- TABS AS WIDE AS THEIR WORDS (`opts.fit`): each themed tab takes its caption's ink
    -- plus `md` each side (never under 48), laid left to right; re-run on Refresh and
    -- SetTabShown. A HIDDEN TAB TAKES NO ROOM. Answers the bar's width; without `fit`
    -- only the places move.
    --
    -- THE TIGHT PASS (`opts.room`, a width or a function answering one, nil for none): a
    -- fitted row wider than its room takes `sm` each side of every word instead, each word
    -- still whole. A row that still overruns is its owner's to make room for, unless the
    -- bar FOLDS (`opts.wrap`): it then gives up the 48 floor, and where the words still
    -- do not fit one row it stands them in as many rows as its room needs, at `md` where
    -- that takes no more rows and overruns nothing. Every word stays whole; only a word
    -- wider than the room overruns it, alone on its row.
    local function tabWidth(button, pad, floor)
        if button._native then
            local fine, measured = call(button, "GetWidth")
            return (fine and tonumber(measured)) or 0
        end
        local ink = (button._keepsWidest and button._widestInk) or button._plainInk
            or (button.caption and UI.TextWidth(button.caption, 0)) or 0
        return math.max(floor, math.ceil(ink + 2 * pad))
    end

    -- A word's width in the tabs' face, on one hidden label that keeps no word once it is
    -- read: a word nobody sees is still a word on the frame tree.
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

    -- The row's width on one line; folded inside `room`, the rows it takes and the widest.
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

    -- The padding and floor the row is laid at, and the room it folds inside (nil for one
    -- row).
    function frame:TabFit()
        local pad, floor, fold = fitRow(self)
        return pad, floor, fold
    end

    -- Which told tabs keep the width of their widest word: each one the row holds in no more
    -- lines than it takes without, a tab that yields tried after the others.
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

    -- How many rows the last layout stood the tabs in, how tall they came to, and the
    -- widest row.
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
                -- A native tab keeps the place its template's own layout gave it.
                if not button._native then
                    call(button, "ClearAllPoints")
                    call(button, "SetPoint", "TOPLEFT", self, "TOPLEFT", left, -top)
                end
                left = left + width
            elseif opts.fit and not button._native then
                -- A hidden tab is fitted at the row's padding too, so the width it shows
                -- at is the row's own, whichever pass last hid it.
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

    -- A TAB WHOSE WORD CHANGES WHILE IT STANDS (a percentage, a count): `words` answers what tab
    -- `id` reads now (nil for its own caption), and `widest` the widest it will ever read, told
    -- with the first call. The tab keeps that width whatever it reads, so its word moves no
    -- other tab. A folding row that would take one more line for it keeps the tab as wide as
    -- its own caption instead, and the tab then reads that (HoldsWidest answers false);
    -- `yields` marks the tab that gives way before the others. Answers whether the tab took it.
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

    -- Whether the last layout kept tab `id` as wide as its widest word.
    function frame:HoldsWidest(id)
        local button = self.tabs[id]
        return button ~= nil and button._keepsWidest == true
    end

    -- The same tabs in another order, laid out again; false, and nothing moves, for a list
    -- that is not the built ids once each. The selection stays where it is.
    function frame:SetOrder(ids)
        local order = ctl.permutation(self.order, ids)
        if order == nil then return false end
        self.order = order
        self:Layout()
        return true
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

    -- The badge is a MARK on the tab, not a colour on its caption: state is never carried by
    -- hue alone (Theme.lua rule 1). A theme state draws its glyph in its hue, "busy" the
    -- turning mark of a wait, "paused" the same mark standing still; nil puts it away.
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
            -- A native tab's caption keeps the template's own colours in both states,
            -- for the reason UI.Button states where it declines to paint one. A
            -- themed tab's word is half of how the selection reads, so it becomes the
            -- press's own register: a later SetUIEnabled(true) keeps it.
            if not painted and not button._native then
                button._tabActive = active
                button._textToken = active and "text.hi" or "text.mid"
                -- The chosen tab is not pressed again: its word stays put under a press.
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
        -- As the client's own: a tab chosen takes away the tooltip it holds.
        ctl.dropOwnedTip(self.tabs[id])
        if type(opts.onSelect) == "function" then pcall(opts.onSelect, id) end
        return true
    end

    function frame:Selected() return self._selected end

    -- The chosen tab marked as chosen, or not, while the surface shows something that is no
    -- one tab's (the Settings page's search). The choice itself stands.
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
-- segmented control. One recessed trough (Theme.material "field") holds the members
-- side by side, each as wide as its word plus `md` each side (never under `minWidth`)
-- or all `chipWidth` wide and as tall as the track, so the whole track answers the
-- pointer. ONE raised thumb (the secondary plate) stands inside the chosen member,
-- whose word is text.hi over the others' text.mid; the pointer lifts another member's
-- word to text.hi and nothing else. The thumb is made at the build and only moved.
--
-- opts: chips = { { id, text = fn | key + fallback | caption = id | untrusted = s,
-- maxBytes } }, selected, onSelect(id), point, height (Theme.control "md"), minWidth
-- (UI.CHIP_MIN_WIDTH), chipWidth. The build's own selection is not reported. Methods:
-- Select(id[, quiet]) (nil chooses none, until a press chooses one), Selected(), Refresh(),
-- Layout() -> width, SetChipShown(id, shown), SetOrder(ids), Chip(id). `group.thumb` is the
-- plate and `thumb._chip` the member it stands in.
UI.CHIP_MIN_WIDTH = 44
-- How far a plate stands inside its member, in units.
ctl.CHIP_INSET = 2

-- The plate of the group's own under its members: a frame the members draw over, moved
-- into one of them at a time.
function ctl.chipPlate(group, material)
    local plate = createFrame("Frame", group)
    if not plate then return nil end
    -- Scenery under a member, never in the mouse's way.
    plate._decoration = true
    call(plate, "EnableMouse", false)
    local ok, level = call(group, "GetFrameLevel")
    if ok and type(level) == "number" then call(plate, "SetFrameLevel", level + 1) end
    plate.surface = ctl.surface(plate, material)
    call(plate, "Hide")
    return plate
end

-- Stand a plate on a member (nil puts it away). Latched on the member.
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

-- The group's thumb and one member's word for the state it is in. The thumb stands in
-- the chosen member and steps down with it when it is greyed (which choice is current
-- is still true while it cannot be changed); an offered member that is not the chosen
-- one lifts its word under the pointer.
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
    -- A greyed member recedes as a dead flat press does, but the chosen one keeps its
    -- word at full strength on the greyed thumb, where it clears the text floor.
    if not enabled then call(chip, "SetAlpha", chip._chipActive and 1 or ctl.OFF_ALPHA) end
end

function UI.ChipGroup(parent, opts)
    opts = options(opts) or {}
    local specs = type(opts.chips) == "table" and opts.chips or nil
    if not specs then return nil end
    local height = tonumber(opts.height) or ctl.control("md", 22)
    -- The trough is a field, so the control reads as one family with an edit box beside it.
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
                -- The group plays the choice's sound, and only for a member newly chosen.
                sound = false,
                onClick = function()
                    if frame._selected ~= spec.id then ctl.sound("tab") end
                    frame:Select(spec.id)
                end,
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
                chip._chipId, chip._group = spec.id, frame
                chip._painter = ctl.paintChip
                -- Over the thumb, whatever level the client gave it.
                local ok, level = call(frame, "GetFrameLevel")
                if ok and type(level) == "number" then
                    call(chip, "SetFrameLevel", level + 2)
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

    function frame:Chip(id) return self.buttons[id] end

    -- Places every shown member left to right inside the track and answers the
    -- group's width. Runs at the build, on Refresh (a translation moves every width)
    -- and on SetChipShown.
    function frame:Layout()
        local pad = themeSpace("md", 8)
        local floor = tonumber(opts.minWidth) or UI.CHIP_MIN_WIDTH
        local x = 0
        for i = 1, #self.order do
            local chip = self.buttons[self.order[i]]
            local ok, visible = call(chip, "IsShown")
            if not ok or visible ~= false then
                local width = tonumber(opts.chipWidth)
                if width == nil then
                    local ink = chip.caption and UI.TextWidth(chip.caption, 0) or 0
                    width = math.max(floor, math.ceil(ink + 2 * pad))
                end
                call(chip, "SetWidth", width)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, 0)
                x = x + width
            end
        end
        call(self, "SetWidth", x)
        self._width = x
        if self.surface ~= nil then self.surface:Recut() end
        -- A new scale moves the pixel the thumb's inset is made of.
        local thumb = self.thumb
        if thumb ~= nil and thumb._chip ~= nil then
            local chip = thumb._chip
            thumb._chip = nil
            ctl.seatPlate(thumb, chip)
            local ok, visible = call(chip, "IsShown")
            if ok and visible == false then call(thumb, "Hide") end
        end
        return x
    end

    function frame:Width() return self._width or 0 end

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
        -- The thumb is the group's, so it goes with a chosen member that is put away.
        local thumb = self.thumb
        if thumb ~= nil and thumb._chip == chip then call(thumb, shown and "Show" or "Hide") end
        self:Layout()
        return true
    end

    -- The same members in another order, laid out again with the thumb on the chosen one;
    -- false, and nothing moves, for a list that is not the built ids once each.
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
    -- The same fallback the tab bar keeps: a stored choice this build no longer
    -- offers leaves the first member selected, never a group with none.
    if opts.selected == nil or not frame:Select(opts.selected, true) then
        frame:Select(frame.order[1], true)
    end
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
-- ("text.hi"), faceRoom (the caption keeps UI.FaceRoom past its words). The row is a UI.Button (SetReason greys it and says why); `row.box` is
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
        -- The row says which way it went, in place of a press's one sound.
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

    -- The width the row needs: the box, the gap, the caption as it measures now (and,
    -- with `faceRoom`, the room a wider face takes past it), and the caption's own right inset.
    function row:Measure()
        local caption = self.caption and UI.TextWidth(self.caption, 0) or 0
        local room = opts.faceRoom and UI.FaceRoom(caption) or 0
        return math.ceil(boxSize + gap + caption + room + ctl.fieldInset())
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
    -- A sunk box on the field's own ground and corners, inside a ring that is all an
    -- unticked box shows, so it reads as one family with the fields beside it; where
    -- the build has no material module, the flat ground and four strips.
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

-- ── 12. UI.EditBox ──────────────────────────────────────────────────────────
--
-- Escape clears FOCUS without closing the window. SetPropagateKeyboardInput is NOT
-- called: false is already the default, and insecure code may not call it in combat
-- (ADDON_ACTION_BLOCKED, which no pcall catches).
--
-- THE FIELD is the theme's sunk `field` surface (UI.Material): a rounded well with the
-- light on its rim, no outline at rest. THE FOCUSED FIELD SAYS SO: its rounded accent
-- ring lights (on the flat arm its edge turns `line.focus` from line.hard), and its text
-- is selected, as the client's own boxes select theirs (InputBoxScriptTemplate), so a
-- figure typed over a filled box replaces it; letting go deselects it. The gain and loss
-- are HOOKED so a caller's own handler keeps running; a caller that REPLACES the loss
-- handler has the un-light hooked again (ctl.keepUnlightHook); lighting a box puts out
-- the one lit before, and a hidden box puts itself out.
ctl.litField = nil

-- The field's surface in its state: focus while lit.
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
    -- A money field the switch could not change while it held the keyboard changes now.
    local c = rawget(box, "_coin")
    if c ~= nil and c.owed then ctl.coinRemode(box) end
end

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
    -- A LOCKED box gives the keyboard back and takes neither the mouse nor the keyboard
    -- (the client's own Disable where the box has one, and a focus gained while locked
    -- is given back at once), its text in the muted ink; unlocking restores all three.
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
-- A field with the client's layout (SearchBoxTemplate): the magnifier at the left, dim at
-- rest and lit while the box holds the keyboard or a query, and a clear press at the
-- right while it holds a query (the hint, shown only while it holds none, keeps that
-- band). The query reaches the list ON THE KEYSTROKE'S FRAME, as the
-- client's own in-memory filters do, and at most once a frame: a keystroke later in a
-- frame that already delivered is held for one timer to the next. A shift-clicked item
-- LINK reduces to the item's name; and it ISSUES NO QUERY, it filters rows already in the
-- list. opts.delay (seconds) holds every delivery that long after the last keystroke
-- instead, for a filter too dear to run per frame; no shipped caller passes one.
--
-- opts.onLink(itemId, link, name) makes the box a LINK TARGET: the client's inserter
-- puts a shift-clicked link only into its own boxes, so while this box holds the
-- keyboard the inserter's post-hook (the one UI.ItemDropTarget shares) shows the item's
-- name here and hands the item to onLink, which then stands for that query: onChange
-- does not hear it as well.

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

-- ── UI.FoldText — the search fold the Market and Watch's finder share ───────
--
-- string.lower lowers ASCII alone, and the client ships German, French, Spanish, Italian,
-- Portuguese and Russian names: Latin-1 capitals (U+00C0..U+00DE but the multiplication
-- sign), the French Œ and Ÿ, and Cyrillic capitals (U+0410..U+042F and U+0401) are
-- lowered by their two UTF-8 bytes. Ÿ and the Cyrillic capitals from U+0420 lower into
-- another lead byte; a two-byte letter the table does not name is kept as it is.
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

    -- What a search reads both of its sides through: the fold above with the accents off, so
    -- "epee" finds "Épée" and "елка" "Ёлка". For searches alone: two characters' names may
    -- differ by an accent and nothing else.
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

    -- The magnifier is the atlas's glass, else the CLIENT's own file, and a client that
    -- has neither draws nothing: an ASCII stand-in would put a character in the box that
    -- reads as content the player typed.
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
        -- The hint and the typed query start after the magnifier; the query stops short
        -- of the clear press's band at the right, and the hint short of its mark.
        local lead = inset + box._iconSize + themeSpace("xs", 2)
        local band = box._iconSize + 2 * inset
        ctl.placeHint(box)
        call(box, "SetTextInsets", lead, band, 0, 0)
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
        -- The hint's room: the box less its two insets, less the magnifier and the gap
        -- after it where the box draws one, and less the clear mark and the gap before
        -- it while that shows (the hint's own anchors, ctl.placeHint).
        local inset = ctl.fieldInset()
        local room = width - 2 * inset
        if self.icon then room = room - self._iconSize - themeSpace("xs", 2) end
        if self._clearShown then room = room - self._iconSize - themeSpace("xs", 2) end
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

    -- SetText may synchronously announce a change. A caller that already produced
    -- the results must not have that same query reset the highlight on Enter.
    function box:SetQuery(text, quiet)
        if quiet then self._delivered = reduceItemLink(text) end
        local _, current = call(self, "GetText")
        if ctl.secret(current) or current ~= text then self:SetContents(text) end
        if quiet then self._delivered = self:Query() else deliver() end
    end

    -- The keystroke's frame delivers; a second keystroke in that frame waits one timer
    -- for the next. A client with no C_Timer delivers every keystroke: a filter that
    -- never fires is worse than one that fires twice in a frame.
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
    -- Enter applies the query now and gives the keyboard back, as the client's own
    -- search box does: a movement key pressed next must not type into the filter.
    call(box, "SetScript", "OnEnterPressed", function(self)
        deliver()
        if type(opts.onEnter) == "function" then
            local ok, action = pcall(opts.onEnter, self:Query())
            if ok and action == "keepFocus" then return end
        end
        call(self, "ClearFocus")
    end)

    -- THE CLEAR PRESS stands at the right while the box holds the keyboard or a query:
    -- one press empties the filter and gives the keyboard back. It covers the band the
    -- text insets keep clear, and while it shows the hint stops short of its mark.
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
        -- opts.takesDrops: an item released over the box is taken as a shift-click is,
        -- and the cursor puts it back in its slot.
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

-- The frame clock (GetTime answers one value for a whole frame), or nil.
function ctl.frameTime()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if not ok or type(now) ~= "number" then return nil end
    return now
end

-- The click handler still enforces its own deadline if the timer runs late.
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

-- The magnifier lit and the clear press shown while the box holds the keyboard or a
-- query, as the client's search box does: letting the keyboard go puts both out only
-- when the box is empty. Latched.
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

-- A search box's hint: after the magnifier, and short of the clear mark while that
-- shows, so the hint never sits under it; re-anchored only when the mark comes or goes.
function ctl.placeHint(box)
    local hint = box.placeholder
    if hint == nil then return end
    local inset = ctl.fieldInset()
    local lead = inset + box._iconSize + themeSpace("xs", 2)
    call(hint, "ClearAllPoints")
    call(hint, "SetPoint", "LEFT", box, "LEFT", lead, 0)
    call(hint, "SetPoint", "RIGHT", box, "RIGHT", -(box._clearShown and lead or inset), 0)
end

-- The search box's clear press: as wide as the band at the box's right and as tall as
-- the box, the atlas's close mark in the magnifier's size, brightening under the pointer.
-- Hidden while the box is idle and empty; a press plays the client's click.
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
    -- Held, the mark sinks one unit right and down, as the client's clear mark does; a
    -- press hidden while held or hovered (a clear hides it under the pointer) comes back
    -- at rest, its hover tooltip gone with it.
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

-- The clear press's mark at rest or sunk under a press; latched.
function ctl.sinkMark(press, down)
    local glyph = press.glyph
    if glyph == nil or (press._sunk == true) == down then return end
    press._sunk = down or nil
    local x, y = -ctl.fieldInset(), 0
    if down then x, y = x + 1, -1 end
    call(glyph, "ClearAllPoints")
    call(glyph, "SetPoint", "RIGHT", press, "RIGHT", x, y)
end

-- ── 14. UI.Dropdown ─────────────────────────────────────────────────────────
--
-- A field plus a pooled popup list, NOT UIDropDownMenu: Blizzard's is a global-state
-- singleton every addon shares, a taint vector. The closed control is the theme's sunk
-- field surface with the atlas's disclosure chevron, lifting a step under the pointer
-- and lighting its ring while its list is open; the list is the OVERLAY (ctl.overlay):
-- a raised rounded card with one edge and a soft shadow, over every window
-- (FULLSCREEN_DIALOG, as the client's menus are), opened at once. Its rows are nav rows
-- high (ctl.choiceRow), lit by an instant added wash under the pointer, the current
-- choice marked by the accent leading bar and a gold wash from it. The client's own menu
-- sounds play as the player opens and closes it.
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
-- offered), maxRows, escape (false leaves Escape to the window), bindRow(row, item) (a
-- view's own cells on a row, at each bind). The list's floor and ceiling follow the
-- field's width as it opens, not the width it was built at.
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

-- THE OVERLAY every layer that opens over the page wears (a dropdown's list, a menu, a
-- popup list): the theme's `overlay` surface where the material module draws it, else
-- the flat bg.hover ground inside a line.hard edge. Its rows stand ctl.popupInset in
-- from every side, clear of the rounded corners. Answers the surface or nil.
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

-- The overlay's inner margin, a whole number of `frame`'s pixels.
function ctl.popupInset(frame)
    return ctl.wholePixels(frame, themeSpace("sm", 4))
end

-- How far a list hangs under its field.
function ctl.popupGap(frame)
    return ctl.wholePixels(frame, themeSpace("xs", 2))
end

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
        if onField ~= true and onList ~= true and onAnchor ~= true then ctl.dismiss(open) end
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

-- ESCAPE CLOSES AN OPEN LAYER, NOT THE WINDOW UNDER IT. The client's CloseMenus answers
-- nothing, so its Escape chain always goes on to CloseAllWindows; the layer takes the key
-- before the binding runs, on every client, as the client's own dialogs do: ONE keyboard
-- frame, shown only while a layer is held, that takes Escape and passes every other key
-- on. Nothing goes into the client's Escape handler list: it walks that list outside a
-- secure call, so an addon's entry would taint every later Escape (stop-casting
-- included). Passing keys on may not be changed in combat, so a fight leaves the flag as
-- it stands, and a frame that cannot pass keys on is not shown in one: there Escape is
-- the client's, closing the window and its layer with it, as on a client whose frames
-- take no keyboard. Made at the first hold; nothing is named in a global. Any layer over
-- a page may hold it.
ctl.escapeHolds = {}

-- Close every held layer; answers whether one was held.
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

-- The keyboard frame's flag, set only outside a fight; answers whether keys pass now.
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

-- The road this client offers, settled at the first hold: "keys" or false.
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

-- `close(owner)` runs when Escape is pressed while `owner` holds; answers whether this
-- client lets the layer take Escape at all.
function UI.HoldEscape(owner, close)
    if owner == nil or type(close) ~= "function" then return false end
    if ctl.escapeRoad() ~= "keys" then return false end
    if not ctl.passKeys(ctl.escapeKeys, true) then return false end
    ctl.escapeHolds[owner] = close
    call(ctl.escapeKeys, "Show")
    return true
end

-- The layer went by another road (a pick, a press beside it, its window hiding).
function UI.ReleaseEscape(owner)
    if owner == nil or ctl.escapeHolds[owner] == nil then return false end
    ctl.escapeHolds[owner] = nil
    if next(ctl.escapeHolds) == nil and ctl.escapeKeys then call(ctl.escapeKeys, "Hide") end
    return true
end

-- A layer the player put away (Escape, a press beside it, its own field again): it
-- closes with the client's menu-close sound. A layer closed by the code that drives it
-- (another opening, its window hiding, its items emptying) closes in silence.
function ctl.dismiss(layer)
    if layer == nil then return end
    local ok, open = call(layer, "IsOpen")
    if ok and open == false then return end
    layer:Close()
    ctl.sound("menuClose")
end

-- Hoisted, so an opening list builds no closure for its hold.
function ctl.closeDropdown(drop) ctl.dismiss(drop) end

-- ── The choice row: the dropdown's list, the tree pane and the row menu ──────
--
-- ONE ROW for every list of choices the kit draws: a flat press a nav row high, its words
-- at the inset, and two pieces of LIGHT made with it and only shown or hidden: the wash
-- the pointer adds (Material.wash, at once, as the client's menu rows light), and the
-- current choice's pair, the accent leading bar and a gold wash fading from it
-- (`wash.select`), hidden until a host marks it. The press's own hover and press grounds
-- are put away where the wash draws, so the row carries no square slab. Where the
-- material module is absent the press keeps its hover ground (`hover`) and the choice
-- its bg.active ground, as before. A row in a tree carries a disclosure glyph and a
-- count, each made the first bind that names one. Its words rest at `rest` (`treeRest`
-- in a tree) and lift to text.hi under the pointer, on the current choice and along the
-- open path; an empty node's words and every count rest at `low` and lift with the row
-- (rule L1). Only the pane's own ground (bg.panel) takes text.low.
-- opts: width, height, point, inset, onClick, hover = { token, alpha } (the flat press's
-- bg.hover when nil; the fallback arm's), rest ("text.hi"), treeRest ("text.mid"),
-- low ("text.mid").
ctl.TREE_STEP = 12

function ctl.choiceRow(parent, opts)
    local rest = opts.rest or "text.hi"
    -- Silent as a press: each list, menu and tree sounds its own pick, or none.
    -- Built with no grounds of its own: the light takes their place, and only a build
    -- without the material module gives the press its square two.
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
    -- A hidden row hears no leave: its light goes with it, as the press's state does.
    ctl.hookScript(row, "OnHide", ctl.choiceLeave)
    return row
end

-- The current choice's pair shown or hidden, on either arm. Words in a quality's ink
-- take the bar alone: the gold wash over the overlay's ground would take them under the
-- text floor (UI.QualityInk is lifted for a list row's lightest ground).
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

-- A greyed row's light under the pointer, as a share of a live row's: the client's menu
-- lights a disabled entry faintly (MenuVariants.DisabledHighlightOpacity).
ctl.OFF_LIGHT = 0.4

function ctl.dimWash(row, dim)
    if row._washDim == dim then return end
    row._washDim = dim
    local regions = row.wash.regions
    for i = 1, #regions do call(regions[i], "SetAlpha", dim and ctl.OFF_LIGHT or 1) end
end

-- Hoisted, shared by every choice row. A name cut short says itself whole on hover, as
-- the client's own category list does (TruncatedTooltipScript_OnEnter); a whole one draws
-- no tooltip at all. A greyed row takes a faint light and no press.
function ctl.choiceEnter(row)
    row._hovered = true
    if row.wash ~= nil then
        ctl.dimWash(row, row._uiEnabled == false)
        row.wash:Show()
    end
    ctl.inkChoice(row)
    -- A choice that is an item (`item` on its spec: an id, a link or an item string)
    -- answers with the item's tooltip, which names it whole.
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
-- room, the inset after and the list's margin (`edge`, a unit when nil) each side.
function ctl.choiceNeed(row, edge)
    local ink = row.caption and UI.TextWidth(row.caption, 0) or 0
    return math.ceil((row._captionLeft or row._inset) + ink + (row._captionRight or 0)
        + row._inset + 2 * (edge or 1))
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
    -- The list hangs its gap under the field and carries its margin above and below.
    local room = (bottom * scale - rootBottom * rootScale) / scale
        - ctl.popupGap(field) - 2 * ctl.popupInset(field)
    return math.floor(room / rowHeight)
end

-- How many rows fit between `field`'s top and the screen's, or nil where the client
-- cannot say yet.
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

-- The dropdown's field in its state: greyed, lit while its list is open, a step lighter
-- under the pointer. Re-tints the pieces made at build.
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

-- The field's painter in place of a press's: the field owns every state it draws, so a
-- press going down or up never sets one its recipe lacks over its open-list ring.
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
    -- The list's rows stand its margin in from every side, and it hangs its gap under
    -- the field; both whole pixels, re-cut as it opens.
    local edge = ctl.popupInset(parent)
    local gap = ctl.popupGap(parent)

    local frame = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = inset,
        captionRight = wedge + themeSpace("sm", 4), textColor = "text.hi",
        width = width, height = opts.height or ctl.control("md", 22),
        point = opts.point,
        -- Toggle plays the client's menu sounds, so the press plays none of its own.
        sound = false, material = false,
        onClick = function(self) self:Toggle() end,
    })
    if not frame then return nil end
    frame.items = items
    frame._dropField = true
    -- The field: the theme's sunk field surface, the press making no square grounds of
    -- its own. Where the material module is absent, an edit box's ground under the
    -- press's two (sublevel -3, they are -2 and -1) and its edge, which fades to
    -- line.soft while the field is greyed.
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
    -- The first item shown, less one, and how many rows show.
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
        -- A level the catcher and the overlay's shadow can sit under.
        local okLevel, level = call(popup, "GetFrameLevel")
        if not okLevel or type(level) ~= "number" or level < 2 then
            call(popup, "SetFrameLevel", 2)
        end
        -- The overlay is dressed as the list first opens: a field never opened costs none.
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
            ctl.markChoice(row, current)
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
        if type(opts.bindRow) == "function" then pcall(opts.bindRow, row, spec) end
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

    -- The list's floor and its ceiling from the field's width NOW (a field its host
    -- resized since the build): never narrower than the field or `popupWidth`, never
    -- wider than `popupMaxWidth` (twice the field, never under 320).
    local function listBounds(self)
        local ok, live = call(self, "GetWidth")
        local field = (ok and type(live) == "number" and live > 0 and live == live) and live
            or width
        local floor = math.max(field, tonumber(opts.popupWidth) or 0)
        local ceiling = tonumber(opts.popupMaxWidth) or math.max(2 * field, 320)
        -- The scrollbar's band goes beside the widest of the two, so a row keeps it.
        local want = math.max(floor, self._wordsWidth or 0) + (self._wordsBand or 0)
        if want > ceiling then want = ceiling end
        return want, floor
    end

    -- THE LIST OPENS TOWARD THE ROOM, measured as it opens: right from the field's left
    -- edge where the width fits, else left from its right edge, else the side with more
    -- room, cut to it (never under the field's width). Unmeasurable keeps the right.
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

    -- A new scale moves the pixels the list's margin and gap are made of: re-placed as it
    -- opens.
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
        -- THE LIST IS AS WIDE AS ITS LONGEST WORD, up to `popupMaxWidth` (twice the
        -- field, never under 320), so the player reads each whole choice: its lead, its
        -- words and its count. Every item is measured before the shown rows bind, so the
        -- list never widens under the pointer.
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
        call(self.popup, "Hide")
        if self._listOpen then
            self._listOpen = nil
            ctl.paintDropField(self)
        end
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

    -- The player's own press on the field: the client's menu sounds go with it.
    function frame:Toggle()
        if self:IsOpen() then
            ctl.dismiss(self)
            return true
        end
        local opened = self:Open()
        if opened then ctl.sound("menuOpen") end
        return opened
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
-- edge: bg.panel and line.hard, false for none), material (a named surface the pane wears
-- in their place, such as "well"; bg and border stay its flat arm), width, height, point.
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
-- radio's words in that item quality's ink. `hint`, a function answering words, is the
-- row's hover under its own words, read as the pointer comes.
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
-- radio or a keepOpen press runs, and every row reads its state again. Each plays the
-- client's sound for its kind once: a check its on or off, any other press its click;
-- a press that closes the menu closes it in silence.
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
        call(self, "Hide")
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
    -- A disabled entry still hears the pointer (it lights faintly and says a cut name
    -- whole) and takes no press: the greyed press refuses the click.
    local pressable = kind ~= "title" and kind ~= "gap" and kind ~= "range"
    row:SetUIEnabled(not pressable or entry.disabled ~= true)
    call(row, "EnableMouse", pressable)
    -- SetUIEnabled paints the words in the row's own token: the state's ink again.
    row._words = nil
    ctl.inkChoice(row)
    if kind == "range" then
        local range = frame.range
        return range and (range:Measure() + 2 * inset + 2 * (edge or 1)) or 0
    end
    return ctl.choiceNeed(row, edge)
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
    local opening = not ctl.menuShown()
    if opening then call(frame, "Show") end
    if not ctl.menuShown() then return false end
    if opening then ctl.sound("menuOpen") end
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

-- ── 14d. UI.PopupList — the kit's popup list for a picker a view draws itself ──
--
-- The dropdown's list without its field, for a view whose own control opens a list of
-- choices (the Dashboard's scope picker): the OVERLAY surface on
-- FULLSCREEN_DIALOG under `owner`, opened at once; pooled choice rows a nav row high (the
-- added wash under the pointer, the current choice's accent bar and gold wash); at most
-- `maxRows` shown, the wheel and a scrollbar reaching the rest; the one open layer the
-- kit allows (opening it closes an open dropdown or menu); a press elsewhere, or Escape,
-- closes it and not the window (UI.HoldEscape), a press on `owner` is left to `owner`.
-- Toggle() is the player's press and plays the client's menu sounds; a pick plays its
-- close. It builds its rows on the first SetItems that needs them, and never on a hover.
-- opts: width (owner's), maxRows (UI.DROPDOWN_MAX_ROWS), point (an anchor tuple; under
-- `owner` from its left edge by the overlay's gap), onPick(id, item) (the list closes
-- first), bindRow(row, item) (a view's own cells on a row, at each bind), escape (false
-- leaves Escape to the window).
-- Items: { id, text = resolver | untrusted = words | caption = id | key + fallback }.
-- Methods: SetItems(items[, selectedId]) -> count, Select(id), Selected(), Open() ->
-- shown, Close(), Toggle(), IsOpen(), Row(i), VisibleRows(), ScrollTo(first - 1);
-- `rows` the pooled rows (row._item the item each shows), `surface` the overlay. An
-- `owner` that is a kit dropdown field stays lit while the list is open, as its own does.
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

    -- The list's own width as it stands (a view may size it to its rows after the build).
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

    -- The first item to show so the current choice is in view, centred where the list
    -- has rows either side of it.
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

    -- THE LIST PLACES ITSELF ON THE SCREEN as it opens, as the dropdown's does: as many
    -- rows as the room under its owner holds, never under UI.DROPDOWN_MIN_ROWS; where
    -- even those do not fit below and the room above holds them, it hangs above its
    -- owner instead (the caller's anchor mirrored, and put back at the next opening).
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
        -- Placed on the screen, then the current choice brought into view.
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

    -- However it went (its owner or its window hiding), the layer goes with it, its own
    -- shown flag included, so it never stands open again when its window comes back.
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
-- A round-ended track and a round-ended fill on it, both the kit's own art
-- (UI.Material.pill: two caps and the run between) on plain frames, so the bar draws
-- alike on every client and needs no StatusBar. The fill is a frame as wide as the share
-- done, never narrower than the bar is tall nor than its two whole-pixel caps while
-- anything is done (round ends need that much), and the run between the caps is drawn only
-- where it spans a physical pixel. A non-finite or out-of-range pair renders an
-- INDETERMINATE track, never a clamped number.
local DEFAULT_BAR_HEIGHT = 8

-- The least the fill is drawn: as tall as the bar, and never under its pill's two caps.
local function fillLeast(bar)
    local shape = bar.fill and bar.fill.shape
    local cap = shape ~= nil and not shape.flat and tonumber(shape.corner) or nil
    if cap ~= nil and 2 * cap > bar._barHeight then return 2 * cap end
    return bar._barHeight
end

-- The width a share is drawn at: a pill whose run would be under a physical pixel gives the run
-- up, so its caps meet with nothing showing between them; one held as wide as the bar is tall
-- draws a run of one whole pixel instead.
local function fillWidth(bar, drawn)
    local shape = bar.fill.shape
    local cap = shape ~= nil and not shape.flat and tonumber(shape.corner) or nil
    if cap == nil then return drawn end
    local run, pixel = drawn - 2 * cap, ctl.onePixel(bar.fill)
    if run <= 1e-6 or run >= pixel - 1e-6 then return drawn end
    if 2 * cap < bar._barHeight then return 2 * cap + pixel end
    return 2 * cap
end

-- The run between the fill's caps, drawn only where it spans a physical pixel: at the least
-- fill the caps meet, and a run of nothing between them draws a seam.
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
    -- Read by callers that dressed a client StatusBar themselves: this bar is never one.
    frame._statusBar = false
    sizeFrame(frame, width, height)
    anchor(frame, opts.point)
    -- The track is the theme's bar.track inside a one-pixel capsule rim (bar.rim), a
    -- graphic at 3:1 on the bar's ground, so the share still to read shows where the bar
    -- ends.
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
    -- NOT `_width`: a frame's own bookkeeping field names are the client's, and a
    -- widget that parks its geometry on one is a widget whose arithmetic silently
    -- follows somebody else's resize. The build width stands in only until the bar
    -- has a drawn width of its own.
    frame._barWidth, frame._barHeight = width, height

    -- The fill for the latched share at the width the bar is DRAWN at: a bar its host
    -- stretches between two anchors fills against that span, not the width it was
    -- built with. Latched on the share and the width, so a repeat writes nothing.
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
    -- A size hook, never a poll: the client says when the span moved.
    ctl.hookScript(frame, "OnSizeChanged", function(self) self:FillToWidth() end)
    -- A new scale cuts the pill's caps again (UI.Material), and the fill follows them.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        self._fillSpan = nil
        self:FillToWidth()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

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
        self:FillToWidth()
        -- The track only changes colour when VALIDITY changes, so it is latched
        -- separately from the pair: repainting the same colour on every tick is a
        -- client call per row per frame, bought for nothing.
        local trackToken = valid and "bar.track" or "line.soft"
        if self.track and self._trackToken ~= trackToken then
            self._trackToken = trackToken
            if self.rail ~= nil then
                self.rail:Paint(trackToken)
                -- The rim says where a counted bar ends; a bar with no count has no end.
                if self.rail.rim ~= nil then self.rail.rim:SetShown(valid) end
            else
                paintTexture(self.track, trackToken)
            end
        end
        return valid
    end

    function frame:Fraction() return self._fraction end
    function frame:IsIndeterminate() return self._indeterminate == true end
    -- The share the fill draws, 0 while there is none to draw: what a client status bar
    -- answered when the bar was one.
    function frame:GetValue() return self._fraction or 0 end

    -- The first pair is always READ, a missing one included: a fresh bar's nil/nil
    -- latch must not match "no pair" and claim a determinate 0%.
    frame._done = frame
    frame:SetProgress(opts.done, opts.total)
    return frame
end

-- ── 16. UI.Divider ──────────────────────────────────────────────────────────
--
-- THE ONE DIVIDER: a quiet rule (line.soft) between two groups on one surface, where
-- space alone does not part them. `thickness` is in physical pixels (1). The caller's
-- own `point` REPLACES the default pair rather than adding to it: a rule pinned on its
-- own two corners and also on the parent's midline takes its thickness from the
-- anchors, not from the grid. opts: color, orientation ("V"), thickness, inset, layer
-- ("OVERLAY"), point.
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
-- `SetCount(n)` draws a count after the mark (a nav row's "! 2") and stands the badge
-- on a pill while it carries one, the mark and the figure `sm` in from its round ends
-- wherever its width holds that padding. `PaddedWidth()` answers the width the badge
-- needs for what it shows now, the padding included: a caller sizes a badge to it
-- rather than adding up the parts. A badge built to a width grows only as far as its
-- parts need, so a caller that lays out by the parts keeps its layout.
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

-- A MARK OF ITS OWN for a surface's word in a status's tone that is not that status,
-- named where SetState takes a status id: a note to read is info beside Waiting, under
-- lines of text, and a task the player makes by hand in the game's own window under the
-- mark that points out of this one, so a column tells the three apart without the word.
-- ASCII beside each.
local OWN_MARKS = {
    toRead = { glyph = "=", glyphName = "menu" },
    byHand = { glyph = "^", glyphName = "external" },
}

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
    -- The mark the slot shows: the atlas's glyph in the state's hue, over the ASCII
    -- mark it stands in for.
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "body", UI.BADGE_GLYPH_SLOT)
    -- The words' type step (`opts.font`, "small"): a badge in a list cell takes the row's
    -- body step, so its word sits on the line its neighbours' words do.
    frame._font = type(opts.font) == "string" and opts.font or "small"
    frame.text = UI.Label(frame, {
        font = frame._font,
        point = { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT", xs, 0 },
    })
    if not frame.glyph and not frame.text then return nil end
    frame._wordColor = opts.wordColor == "text" and "text" or "state"
    -- A reason is bounded by the badge's right edge only when the badge HAS one: a
    -- width, or two horizontal anchors the caller declares with `bounded`.
    frame._bounded = type(opts.width) == "number" or opts.bounded == true
    frame._baseWidth = type(opts.width) == "number" and opts.width or nil
    frame._wordCut, frame._wordLead, frame._lead = false, 0, 0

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
        local last = word and self.text or (not bare and self.glyph) or self
        local lastPoint = (last == self) and "LEFT" or "RIGHT"
        if self.count then
            -- After a word the count stands a word's gap off, so "Ready 2" never reads
            -- "Ready2"; after the mark alone it keeps the mark's gap, and with no mark it
            -- stands where the mark did.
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

    -- `statusId`, one of UI.STATUS_IDS, draws that status's own mark under a word a surface
    -- resolves itself (the Auctioning queue's "Skipped" wears the kit's ">"); an OWN_MARKS
    -- id draws that mark.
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
        local own = statusId ~= nil and OWN_MARKS[statusId] or nil
        ctl.markText(self.glyph, own and own.glyph
            or (statusId and UI.StatusGlyph(statusId)) or stateGlyph(state))
        ctl.showStateMark(self.glyphMark, self.glyph, own and own.glyphName
            or (statusId and UI.StatusGlyphName(statusId)) or UI.StateGlyphName(state))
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
            self.reason = UI.Label(self, { font = self._font, color = "text.mid" })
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

    local function onPill(self)
        return self.pill ~= nil and self._count ~= nil and self.pill:IsShown()
    end

    -- The mark's slot, then the word, the count and the reason at their gaps.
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

    -- Draws a count with its mark or without (`on` false), for a caller with no room for both:
    -- the count then takes the mark's place too. Undrawn, never forgotten: the state stands.
    function frame:ShowMark(on)
        local bare = on == false or nil
        if self._bare == bare then return end
        self._bare = bare
        for _, region in pairs({ a = self.glyph, b = self.glyphMark }) do
            call(region, "SetAlpha", bare and 0 or 1)
        end
        placeTail(self)
    end

    -- THE PADDED NATURAL WIDTH: the parts, then the pill's padding at both round ends
    -- while the badge stands on one, else the gap after its last part. Whole units.
    function frame:PaddedWidth()
        if onPill(self) then return math.ceil(partsWidth(self) + 2 * themeSpace("sm", 4)) end
        return math.ceil(partsWidth(self) + xs)
    end

    -- The mark stands its pill's padding in from the badge's left edge while the badge
    -- stands on one and its width holds the padded parts; at the edge otherwise, so a
    -- badge its caller sized tighter keeps every part inside it.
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

    -- How far the mark stands in from the badge's left edge at the width it has now: the
    -- pill's padding while it stands on its pill with room for the padded parts, else
    -- none. Read after a SetWidth, it places the mark first, ahead of the size hook.
    function frame:MarkLead()
        fitLead(self)
        return self._lead or 0
    end

    -- THE PILL GROWS WITH THE COUNT'S LINE: below the legible floor the count's type steps
    -- up (Theme.fontSize) and its line outgrew the badge's own height, so the figure stood
    -- over the pill's top. The pill takes what the step added to that line, keeping the
    -- room it gives the count at its own step; its own height again with no count.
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
            -- The round ends are cut to half the height.
            if self.pill ~= nil and type(self.pill.Recut) == "function" then self.pill:Recut() end
        end
    end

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
            -- A badge that counts is a pill: a quiet lit ground under the mark and its
            -- figure, made with the count's own region the first time one is drawn.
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
        -- A badge built to a width (a nav row's 14) grows to hold its count, so the
        -- figure is inside the frame it belongs to rather than hanging past its edge.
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

    -- The theme broadcast: a colour-vision change repaints the hue of the state
    -- already on screen; a scale change re-dresses the count, whose line the pill follows.
    function frame:OnThemeChanged(kind)
        if kind == nil or kind == "scale" then fitHeight(self) end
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
-- THE ICON is cropped of the art's own edge, as the client's lists crop it, and FRAMED
-- in its quality's colour by the client's own Interface\Common\WhiteIconFrame laid over
-- it (the frame the client's item buttons tint), shown only for a quality the bags frame
-- (Uncommon and up) whose ink the client answers, and only where the file loads.
-- opts.size: units, or "large" (UI.ITEM_CELL_LARGE) for a detail's heading; opts.font: the
-- name's type step ("body"; "head" for a heading). Never a price.
--
-- THE ASYNC HALF: GetItemInfo answers nil for an uncached item, so the cell renders the
-- caller's name (else placeholder, else the id) and waits for the data. Both event
-- spellings are registered, each pcall'd (RegisterEvent raises on one the client does
-- not publish); neither registering means the placeholder stands. No poll, no spinner.
local ITEM_DATA_EVENTS = { "ITEM_DATA_LOAD_RESULT", "GET_ITEM_INFO_RECEIVED" }

UI.ITEM_CELL_LARGE = 32
ctl.ICON_CROP_LOW, ctl.ICON_CROP_HIGH = 0.08, 0.92
ctl.QUALITY_FRAME = "Interface\\Common\\WhiteIconFrame"
ctl.QUALITY_FRAMED = 2

-- The quality frame over a cell's icon in the quality's ink, or put away: shown only
-- while the icon is, for a framed quality, where the client answers its colour.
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

-- A QUALITY'S INK: the client's colour (its reader, else ITEM_QUALITY_COLORS) lifted
-- toward white in whole-percent steps, as Theme.liftInk lifts, until it reads at the
-- text floor on the lightest ground a list row's words stand on (ctl.rowLightest), so a
-- rare or epic name reads on a chosen row under the pointer as well as at rest.
-- Memoized per quality on the client's colour (a client may let the player recolour
-- qualities) and on that ground (a host ground moves it), so a listener reading it
-- inside a broadcast never reads a stale one. nil where neither answers. Published as
-- UI.QualityInk: an item's name, its icon's frame and any surface naming a quality wear
-- this one ink.
ctl.qualityInks = {}
ctl.TEXT_FLOOR = 4.5
-- A list row's two grounds and the light it adds over them, chosen and under the pointer.
ctl.ROW_GROUNDS = { "bg.row", "bg.rowAlt" }
ctl.ROW_WASHES = { "wash.row.select", "wash.row" }

function ctl.linear(c)
    if c <= 0.04045 then return c / 12.92 end
    return ((c + 0.055) / 1.055) ^ 2.4
end

function ctl.luminance(r, g, b)
    return 0.2126 * ctl.linear(r) + 0.7152 * ctl.linear(g) + 0.0722 * ctl.linear(b)
end

-- The lightest ground a row's words stand on: the theme's own answer where it publishes
-- one, else each row ground under the chosen row's wash and the pointer's, added as the
-- client adds them, and never darker than bg.active, the opaque selection's ground.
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

-- `r, g, b` mixed toward white until it reads at the text floor on the ground `gr, gg, gb`.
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

-- A name in its quality's ink. False where the quality has none, and the caller paints
-- the ordinary text colour.
function ctl.paintQuality(region, quality)
    local r, g, b = ctl.qualityInk(quality)
    if r == nil then return false end
    return (call(region, "SetTextColor", r, g, b, 1))
end

-- An item cell's name in the low ink, text.mid while its row is raised (SetRaised).
-- `muting`: a muted cell's (SetMuted), which keeps the ink its name had for when it is let go.
function ctl.paintLowInk(cell, muting)
    if not muting then cell._nameLow = true end
    cell._lowInk, cell._qualityName = true, false
    return paintText(cell.text, cell._raised and "text.mid" or "text.low")
end

-- An item cell's name in its quality's ink where the cell names qualities and the
-- quality has one, else text.hi; remembered, so a colour broadcast can re-tint it. A muted
-- cell keeps the low ink until it is let go.
function ctl.inkName(cell, quality)
    cell._nameLow, cell._nameQuality = false, quality
    if cell._muted then return ctl.paintLowInk(cell, true) end
    cell._lowInk = false
    cell._qualityName = (cell._quality and ctl.paintQuality(cell.text, quality)) == true
    if not cell._qualityName then paintText(cell.text, "text.hi") end
end

ctl.ELLIPSIS = "..."

-- How wide the client draws the head's words cut to `room`: the longest start that fits
-- with the ellipsis after it, cut between characters with no space before the ellipsis;
-- 0 where none fits. Measured on the head itself, which is left holding its whole words.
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

-- The END of a variant's tail that fits `room` behind `lead` (" " after a cut head, whose
-- own ellipsis marks the omission; " ... " after a whole head; "... " with no head): its
-- last whole words, as many as fit; with `glyphs`, where not one word fits, its last glyphs
-- against the ellipsis.
-- The end is what tells two variants apart ("с защитой от огня", "с защитой от льда"), so
-- a tail too long for its room loses its beginning. Answers the text and its width, nil
-- where nothing fits. Leaves the tail holding `full`.
function ctl.tailCut(tail, full, room, lead, glyphs)
    local best, bestW = nil, 0
    local function try(start, mark)
        local kept = (full:sub(start):gsub("^%s+", ""))
        if kept == "" or not applyText(tail, mark .. kept) then return false end
        local w = UI.TextWidth(tail, 0)
        -- The unit the box keeps past its words has to fit too.
        if math.ceil(w) + 1 > room then return false end
        best, bestW = mark .. kept, w
        return true
    end
    -- From the longest end: the first that fits is the most words.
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

-- A name whose end must stay whole (a gear variant's " of the Bear"): the tail at its
-- natural width, the head in what is left of the cell, cut there. The tail starts where
-- the head's words end, whole or cut, so an uncut name looks as one string does; each box
-- keeps a unit past its words, which the client measures a little wider than the read.
-- Without this the client cuts a name at its end, and two variants of one item draw the
-- same text.
--
-- WHERE THE TAIL LEAVES THE HEAD NOTHING (under `TAIL_HEAD_LEAST`, two or three letters and
-- the ellipsis), in the order tried:
--   the tail without its first word (the connector every variant of a language opens
--     with: "of", "des", "с"), where that leaves the head its least: "Abju... arkanen
--     Zorns". A row that says only "des arkanen Zorns" does not say which item it is.
--   the whole tail and no head, where the tail fits the cell by itself: "of Arcane
--     Protection" stays whole, since "Protection" alone names five variants.
--   a tail longer than the cell: its END (`ctl.tailCut`) beside a head at its floor, or
--     at its least where that lets a whole word in; in a cell under two floors, no head.
-- A head with no room for its ellipsis draws nothing.
ctl.TAIL_HEAD_FLOOR = 40
ctl.TAIL_HEAD_LEAST = 24

-- The head in `room`: its drawn width and whether that is the whole of it (0 for none).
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
                    -- Without its connector, only where the head it buys is a cut head
                    -- that draws: the head's own ellipsis marks what went.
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
                    -- Whole words beside the floored head, then beside its least; then the
                    -- tail's last glyphs beside the floored head.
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
                -- A font string of width 0 is not bounded at all: the hidden head keeps one.
                headBox, tailX, drawn = 1, 0, false
            end
            -- The tail takes all the head left.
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

-- The tail region painted in the head's ink, shown or put away with the binding.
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

--- The whole link the chat box and the dressing room take, for an item id, a link or an
--- item string (a version's): what is no link yet is resolved through the client, a
--- version the client cannot answer for as its item's, and nil where it answers neither.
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
    local size = type(opts.size) == "number" and opts.size
        or (opts.size == "large" and UI.ITEM_CELL_LARGE) or DEFAULT_ICON_SIZE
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
    -- The name's type step (a detail's heading names its item in "head").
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
        -- Bounded on BOTH edges: an item name is the widest thing in most rows, and a
        -- name with no right edge ran on under the next column. placeName moves its
        -- left edge with the slot.
        frame.text = UI.Label(frame, {
            font = frame._font, color = "text.hi",
            point = { { "LEFT", frame, "LEFT", 0, 0 }, { "RIGHT", frame, "RIGHT", 0, 0 } },
        })
    end

    -- Where the name starts: after the icon's room, or at the cell's own edge while a
    -- "fit" cell shows no icon. A client that made no icon region keeps the gap it
    -- always had.
    function frame:NameInset()
        local sm = themeSpace("sm", 4)
        if self.icon == nil then return sm end
        if self._iconHeld or (self._iconSlot == "fit" and not self._iconShown) then return 0 end
        return self._iconSize + sm
    end

    function frame:ShowsIcon() return self._iconShown == true end

    -- The whole name the cell is bound to, a variant's tail included, whatever of it the
    -- cell's width lets it draw; nil while the name is still the client's to answer.
    function frame:BoundName() return self._boundName end

    -- The whole name of a variant where the cell draws less than all of it (a cut or
    -- hidden head, a tail without its connector or cut to its end), nil where it draws it
    -- whole: what a row's hover says, never the head joined to a cut tail.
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

    -- The name's left edge at the inset and its width the cell's less it, so a client
    -- (and the harness) truncates it at the column's edge. Latched on both, so a
    -- rebind that moves nothing re-anchors nothing.
    local function placeName(self)
        local text = self.text
        if text == nil then return end
        local inset = self:NameInset()
        local tail = self._boundTail ~= nil and self.tailText or nil
        local tailed = tail ~= nil
        if self._nameInset ~= inset or (self._nameTailed or false) ~= tailed then
            if (self._nameTailed or false) ~= tailed then
                self._nameWidth = nil
                -- The head's own width goes with its tail: the two anchors size it again.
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

    -- The icon shown or hidden, its quality frame with it, and the name placed for it.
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

    -- `held`: the icon and its room give way to the name (a list column too narrow for
    -- both, UI.List's `want`); let go, the icon the item has comes back.
    function frame:SetIconHeld(held)
        held = held == true
        if (self._iconHeld == true) == held then return false end
        self._iconHeld = held or nil
        showIcon(self, self._iconWanted == true)
        return true
    end
    placeName(frame)

    -- AS TALL AS THE TALLER OF ITS TWO PARTS. A compact row's icon is 12 and the name
    -- beside it is a 14.4-unit line of the body face: a cell that took the icon's
    -- height hung its name out of its own box, top and bottom.
    local function cellHeight(self, icon)
        local h = icon
        if self.text ~= nil then
            local line = lineHeightOf(self.text, self._font)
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
        -- A bound name is the caller's (a variant's, whose link names it): put back as
        -- bound, never the item id's own name and link.
        local bound, tail = self._bindLatched and self._boundName or nil, self._boundTail
        if bound ~= nil and self.text ~= nil then
            applyText(self.text, tail ~= nil and bound:sub(1, #bound - #tail) or bound)
            -- Placed again: the box was sized for what the cell drew of the tail.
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
            -- Not cached yet: the name the caller holds for it (a ledger row's, a
            -- link's), else the caller's placeholder, else the id. The data event
            -- repaints it with the client's own.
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

    -- Latched on the id: rebinding a recycled row to the same item costs one
    -- comparison.
    --
    -- `name` is the caller's own name for the item, OFF DISK (sanitized path): shown
    -- for an item with no id at all (a sale booked from a mailbox invoice) and until an
    -- uncached item's data arrives. A link carries its name between its brackets.
    -- `isTitle` marks the name as the caller's own words for the row (a plan's title):
    -- drawn as a name, never looked up, so it cannot take some item's link and tooltip.
    function frame:SetItem(itemKeyOrId, quality, name, isTitle)
        self._exactLink = nil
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
        if self._boundTail ~= nil then
            self._boundTail, self._boundLink = nil, nil
            ctl.inkTail(self)
            placeName(self)
        end
        self._itemId, self._itemQuality, self._fallbackName = id, quality, name
        self._resolved = false
        if id == nil then
            -- Nothing links or tooltips an item the cell cannot name by id, and the
            -- last item's link must not stay behind for the hover and shift-click.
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

    -- A name the caller already read from the client's own cache (a list's warmer that
    -- asks the item API itself), drawn with its quality colour and icon and NO item-info
    -- read, so a scroll asks the client nothing per row; a nil name draws "Item <id>" in
    -- the low text (the client composes it, so the row allocates nothing) and waits for
    -- nothing. Latched on all three; the link is read on first ask.
    --
    -- `link`, optional: the exact item the name is (a gear variant's own link), answered
    -- by ItemLink at once, so the hover and a modified click carry it. `tail`, optional:
    -- the end of `name` that is never cut (ctl.placeTail).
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

    -- Rule L1 for a name drawn in the low ink (the "Item N" fallback, a placeholder, the
    -- muted glyph): UI.List says whether the row under it is raised, and the low ink
    -- rises to text.mid with it. A quality's ink already reads on the raised grounds.
    function frame:SetRaised(raised)
        raised = raised and true or false
        if self._raised == raised then return false end
        self._raised = raised
        if self._lowInk and self.text then ctl.paintLowInk(self, self._muted) end
        if self._muted and self._boundTail ~= nil then ctl.inkTail(self) end
        return true
    end

    -- A row the player set aside (`on`): the name in the low ink, lifted with its row by
    -- rule L1, and the icon greyed; let go, the name takes its own ink again.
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

    -- The exact item a SetItem row is (a gear variant's own link), answered by ItemLink in
    -- place of the item id's until the next SetItem or BindItem; nil for the id's.
    function frame:SetExactLink(link)
        local id = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
        if id == nil or id ~= self._itemId then link = nil end
        self._exactLink = link
    end

    -- A bound cell reads its link on the first ask (a hover, a click), and only for a
    -- named item: an unnamed one has nothing to link yet, and asking would start the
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

    -- A host ground moves the quality ink: the frame and a name in that ink re-tint.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" then return end
        self._frameInk = nil
        ctl.frameQuality(self)
        if self._qualityName and self.text then ctl.paintQuality(self.text, self._itemQuality) end
        if self._boundTail ~= nil then ctl.inkTail(self) end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- A cell built off the mouse (a list row's, which owns the click, the hover and
    -- the tooltip itself) carries no mouse script at all: none of the three could
    -- ever fire, and a script left on a mouse-less Button still reads as a control
    -- to anything that asks what the player can click.
    if opts.mouse == false then
        if opts.item ~= nil then frame:SetItem(opts.item, opts.itemQuality) end
        return frame
    end

    call(frame, "SetScript", "OnClick", function(self, ...)
        -- A version's item string shows its tooltip; the router takes its whole link.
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

-- ── 18b. UI.ItemHover — an item's tooltip where the item is drawn outside a cell ──
--
-- A pane's heading (the item's art beside a title in the caller's own words), a material's
-- line: the item is on screen, so the pointer over it answers as it does over a cell, with
-- the item's tooltip and the modified click (shift links it, ctrl dresses). One frame over
-- what `opts.point` names, on screen only while it holds an item. It paints nothing and is
-- no control: art it covers (a head's item cell, built off the mouse) is made its child,
-- so the two never stand as siblings over one spot.
--
-- hover:SetItem(item): an item id, or a link or item string (a version's own tooltip);
-- nil puts the hover away. `opts.clicks = false` takes the pointer alone, for a hover
-- inside the game's own window: a click there falls through to what is under it.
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
        -- The pointer may be resting on it: its tooltip follows the item, or goes with it.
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

    -- The left button let go over the hover with a link modifier held, nothing else.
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

    -- A hover put away under the pointer hears no leave on every client.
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
-- `refused` is its own variant: `unsupported` is MUTED on purpose, and an action the
-- client just refused must fail VISIBLY. A wait on the game is never open-ended: `loading`
-- carries a deadline and converts itself to `error` through ONE timer per loading state,
-- latched by a generation counter; `working` is a long job of the player's own (a scan):
-- the spinner turns while it runs, with no deadline, and its bar shows from the first count.
--
-- ONE GEOMETRY for every variant: a large quiet MARK leads a centred block (the state's glyph
-- from the addon's atlas: the danger hue on error and refused, a quiet text.low on the
-- rest; while `loading` waits it is the turning spinner, which stops at the deadline as
-- the view becomes the timed-out one), then three lines in falling strength (title in
-- the heading register text.head, reason text.mid, next step text.low), then the
-- next-step press where an in-game action exists (`model.action`). The view draws no
-- outline; `opts.well` sets it on the theme's sunk well where its caller gives it no
-- ground. Where the atlas does not draw the large mark, the danger variants lead the
-- title with their glyph in a fixed slot and the muted ones draw none (a dash before
-- "Nothing here yet" reads as a row), the muted glyph still WRITTEN for readers.
--
-- It appears at once with the page around it; only a variant change while it is on
-- screen fades the new one in. Two placements: "top" (the default), inset by
-- `opts.inset`, for a short pane; and "center", about two fifths down and at most
-- UI.STATE_CENTER_MAX_WIDTH wide, where the view stands in for a list or a section.
-- Rows advance by what each MEASURED. `opts.control` ("md", or "lg") is the next-step
-- press's height through Theme.control, so a view in the window stands its press 24 high.
UI.STATE_LOADING_TIMEOUT = 8
UI.STATE_GLYPH_SLOT = 14
UI.STATE_MARK_SIZE = 28
UI.STATE_CENTER_MAX_WIDTH = 440
UI.STATE_PROGRESS_WIDTH = 220
-- The most lines a TOP-placed view's reason takes, where the view is tall enough to
-- hold its whole block at that cap (Layout); a shorter view keeps two.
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

-- A centred view's turning spinner, made the first time it waits (most views never do)
-- and kept; asked for once, so a client that cannot turn one is not asked again.
-- A CENTRED PARAGRAPH'S LINES, BALANCED: where every line but the last fills the width
-- and the last holds under a quarter of it (a word or two alone), the width narrows to the
-- least that keeps the line count, found on the client's own wrap in a few tries (no
-- region made, nothing cut: a try the line cap would cut counts as too narrow). Answers
-- the width set.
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

-- The next-step press in `view[slot]` ("action", or "alsoAction" beside it): `{ caption =
-- <a locale-resolved string> | captionResolver = fn | key = <locale key>, fallback = <its
-- English>, onClick = fn }`. One secondary press under the last line, sized to its
-- caption; it acts in game and never opens anything outside it. `reason` (a UI.ReasonText
-- id or a locale key, with `reasonFallback`) offers it GREYED, saying why on hover. A model
-- without one lifts only a reason a model gave; one the surface wrote is the surface's to
-- lift. `over(press)` is the surface that lays a press of its own over this one: told the press
-- each time it stands, and nil once another step, or none, takes the place.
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
        -- Sized to its caption by the one rule every fitted press keeps, never
        -- narrower than the old fixed press.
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
    -- Through the button's OWN enabled reading rather than around it: a
    -- re-arm affordance a surface greyed with SetReason must not fire from a
    -- template that still delivers clicks to a disabled control.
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
    -- The next-step press's height (Theme.control): "md", or "lg" for a view in the window.
    frame._control = opts.control == "lg" and "lg" or "md"
    frame.glyph = UI.Label(frame, {
        font = "head", width = UI.STATE_GLYPH_SLOT, justify = "CENTER",
    })
    frame.glyphMark = ctl.stateMark(frame, frame.glyph, "head", UI.STATE_GLYPH_SLOT)
    -- The large mark, made with the view and only shown, hidden and re-tinted after; the
    -- wait's spinner at the first wait (ctl.stateSpinner).
    frame.mark = UI.Glyph(frame, "info", { size = UI.STATE_MARK_SIZE, token = "text.low",
        layer = "ARTWORK" })
    if frame.mark ~= nil and frame.mark._glyphPath == nil then frame.mark = nil end
    if opts.well == true then frame.surface = ctl.surface(frame, "well") end
    -- A variant change while the view is on screen fades the new one in over 0.12 s;
    -- the same variant set again, a refresh, does not flicker, and showing it does not.
    frame._fade = ctl.fadeIn(frame, ctl.OPEN_FADE_SECONDS)
    frame.title = UI.Label(frame, { font = "head", color = "text.head" })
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
        local progressShown = self.progress ~= nil and self._progressShown == true
        -- A working view's bar shows from its first count; with none yet (an indefinite
        -- read, or none of N done) its row is held empty, so nothing moves when it fills.
        local counted = progressShown and (self.progress:Fraction() or 0) > 0
        -- The large mark heads a CENTRED block, the view that stands in for a list or a
        -- section; a pane's own short top-placed state and a lone sentence keep their
        -- rows as they were.
        local spinning = center and shape.spinner == true and ctl.stateSpinner(self) ~= nil
        local marked = spinning or (center and titled and shape.mark ~= nil and self.mark ~= nil)
        local glyphShown = shape.glyph == true and self.glyph ~= nil and not marked
        if self.glyph then call(self.glyph, glyphShown and "Show" or "Hide") end
        ctl.showStateMark(self.glyphMark, self.glyph, UI.StateGlyphName(shape.state),
            glyphShown)
        local actionShown = self.action ~= nil and self._actionShown == true

        -- Pass one: the block's height, for a centred block's vertical placement.
        local markSize = UI.STATE_MARK_SIZE
        local blockH = 0
        if marked then blockH = blockH + markSize + gap end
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
        -- A centred paragraph whose last line would hold a word alone is narrowed to its
        -- own balanced width, keeping its lines.
        local becauseW, nextW = blockW, blockW
        if center and blockW then
            if becauseShown then becauseW = ctl.balanceLines(self.because, blockW, "body") end
            if nextShown then nextW = ctl.balanceLines(self.nextStep, blockW, "small") end
        end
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
        -- What the view asks for counts its mark; a host that gives it less room (a card
        -- too short for the block) gets the rows without the mark, so nothing leaves it.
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

        -- A CENTRED BLOCK'S TOP IS ONE POINT FOR EVERY VARIANT: the mark's top two fifths
        -- of the way down the room around it, the rows growing down from it, so loading
        -- turning to error moves nothing. A block too tall for that point rises only as
        -- far as it must to end inside the view.
        local y = inset
        if center then
            local height = measured(self, "GetHeight") or tonumber(opts.height)
            if height then
                y = math.floor((height - markSize) * 0.4)
                if y + blockH + inset > height then y = math.floor(height - blockH - inset) end
                if y < inset then y = inset end
            end
        end

        -- The large mark (or the spinner) leads the block, centred or at the inset.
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
                    -- Whole units and the room a wider face takes (UI.FaceRoom): a title set
                    -- to its measure is cut by a client that draws its own face wider. A
                    -- title too long is cut at the block's edge.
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
            -- No title row: both regions still carry an anchor, on the row the
            -- reason now takes, so nothing in the view is left unplaced.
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
        -- The second press stands after the first on its row; a centred pair is centred
        -- whole.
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
        -- The title in the heading register in EVERY variant: the register is the mark's.
        if self.title then paintText(self.title, "text.head") end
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
        self:SetAlsoAction(variant ~= "unsupported" and model and model.alsoAction or nil)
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
        -- Shown by Layout, and only once it has a count to draw.
        return self.progress:SetProgress(done, total)
    end

    -- Move the working view's bar without re-setting the view: a scan reporting its
    -- page count every page must not re-resolve three sentences each time. The first
    -- count (and a count going back to none) re-lays the block: the bar fills its held
    -- row.
    function frame:SetProgress(done, total)
        if self._variant ~= "working" or self.progress == nil then return false end
        local before = (self.progress:Fraction() or 0) > 0
        local valid = self.progress:SetProgress(done, total)
        if ((self.progress:Fraction() or 0) > 0) ~= before then self:Layout() end
        return valid
    end

    -- The next-step press (ctl.statePress has its shape).
    function frame:SetAction(action)
        return ctl.statePress(self, "action", action)
    end

    -- A second press beside the first (`model.alsoAction`, the same shape), for a state
    -- with two next steps in game. Laid on the first's row, after it.
    function frame:SetAlsoAction(action)
        return ctl.statePress(self, "alsoAction", action)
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
-- The thumb's width inside the band, and the trough's: a rounded thumb (a pill) riding a
-- rounded trough wider than it, centred in the band, so the two read as a control. The
-- thumb is a GRAPHIC a player has to find and grab, so its tokens (`thumb`, `thumb.hover`
-- under the pointer, `thumb.drag` while held) clear the 3:1 non-text floor on the grounds
-- a track stands on; the track is the theme's `track` ground, sunk under the page.
UI.SCROLLBAR_THUMB_WIDTH = 8
UI.SCROLLBAR_TRACK_WIDTH = 11

-- The thumb in the token for its state: held, under the pointer, or at rest. A build
-- without a drag token holds it at the hover's. The pill where the material drew it,
-- else the client's thumb texture itself.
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
-- The press takes the thumb (the client's Slider jumps it under the pointer): it holds,
-- and plays the client's scroll click.
function ctl.thumbDown(bar)
    bar._thumbDrag = true
    ctl.paintThumb(bar)
    if bar._needed then ctl.sound("page") end
end
function ctl.thumbUp(bar) bar._thumbDrag = nil; ctl.paintThumb(bar) end

-- The theme's `track` and `thumb` surfaces drawn as pills, the thumb riding the client's
-- thumb texture (round-ended capsules, three pieces each), or nil where the material
-- module draws neither (the band keeps the flat gutter then).
function ctl.scrollMaterial(bar, thumb, width, token)
    local rail = createFrame("Frame", bar)
    if not rail then return nil end
    call(rail, "SetPoint", "TOP", bar, "TOP", 0, 0)
    call(rail, "SetPoint", "BOTTOM", bar, "BOTTOM", 0, 0)
    call(rail, "SetWidth", width)
    call(rail, "EnableMouse", false)
    local track = ctl.surface(rail, "track", { pill = "v" })
    -- The flat arm is the flat gutter, not a square stick.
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

-- The track and the thumb show only along a band at least as long as they are wide:
-- their round ends would stand outside a shorter one. Each re-cuts its corners to its
-- length as it shows. The band's length is the one OnSizeChanged handed over last, read
-- off the client only where none (or none yet laid out) was: a hidden bar's GetHeight
-- need not be current.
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
-- A themed Slider with a real thumb (a bare Slider has none); the client's own thumb
-- drag drives OnValueChanged. UNITS ARE THE CALLER'S (rows for a list, pixels for a
-- stack). Every setter LATCHES: a list calls SetRange on every refresh. The band is the
-- hit area; what it draws is a rounded track and a rounded thumb (`grip`) riding the
-- client's own thumb texture, which stays the drag handle and draws nothing itself;
-- the thumb lifts under the pointer and holds while pressed, and a press on it plays the
-- client's scroll click. The wheel step and the absence of smoothing are the client's
-- own default. Where the material module draws no pill, the band is the flat panel
-- gutter with the client's thumb texture painted in the thumb tokens, as before.
-- opts: width (UI.SCROLLBAR_WIDTH), height, point, onChange(offset), track (the track's
-- token; the theme's `track` ground).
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

    -- The thumb is the client's own region once SetThumbTexture made it, which is
    -- why it is painted and sized rather than built: the client moves it along the
    -- track and centres it across it, so a slim thumb sits in the middle of the band.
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
    -- THE GUTTER where no rounded track draws: the panel ground over the band, and
    -- nothing round it.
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
            if needed then ctl.fitRail(self) end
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
        ctl.fitRail(self, h)
    end)
    if type(opts.height) == "number" then call(frame, "SetHeight", opts.height) end
    anchor(frame, opts.point)
    ctl.fitRail(frame)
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
-- at the end of a reflow that took or gave it back. `gapsYield = true` on a scrolling stack:
-- where laying every wider gap at the stack's own gap (or `yieldGap`) ends a scroll, the
-- gaps take it (`stack:GapsYielded()`), so a page holds its words before its spacing;
-- `gapsYield = "always"`: wherever the page runs past its frame, scroll or not, so a
-- page that scrolls shows as much of itself as it can. `yieldDeeper = n` beside it: where the
-- yielded gaps still leave a scroll, up to n deeper levels in turn, the first that ends it
-- kept (under "always", the deepest where none does): from level 2 the padding above and
-- below the children takes the yielded gap too, and `stack:YieldDepth()` (0 at rest, 1
-- with the gaps yielded) tells a child how far its own spacing may yield.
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

    -- `other` takes the place and the spec of `child`: for two that stand in for each other, since
    -- one child alone may fill the stack. Answers whether `child` had a place to give.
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
        -- A yielding pass (`gapsYield`) lays every wider gap at the yielded one.
        if self._tight and gap > self._yieldGap then return self._yieldGap end
        return gap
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
        local padY = self._depth >= 2 and math.min(pad, self._yieldGap) or pad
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
                -- whatever hangs on it has a place, on every pass: left where it last
                -- stood with something in it, it lies past a host that has since shrunk.
                -- Every other zero child stays unplaced.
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
        -- Pass 2: place them. The space a fitted child left goes above the first pinned
        -- child, or after the last.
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
        local content = y + padY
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

    function frame:GapsYielded() return self._tight == true end
    function frame:YieldDepth() return self._depth end

    -- Where a child of this stack starts on its canvas, or nil before it is placed.
    function frame:ChildTop(child)
        if type(child) ~= "table" or child._stackOwner ~= self then return nil end
        return child._stackTop
    end

    -- The least scroll that brings the canvas from `top` to `bottom` into view: all of it
    -- where it fits, else its top. Answers whether the page moved.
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

    -- How far the content runs past the frame, in whole units, BOTH ENDS ROUNDED THE
    -- SAME WAY, so content that exactly fits a fractional frame draws no one-unit
    -- scrollbar. The bar's range, the band and the scroll's reach all read this figure.
    local function overrun(content, height)
        local past = math.floor(content + 0.5) - math.floor(height + 0.5)
        if past < 0 then return 0 end
        return past
    end

    -- One layout at the band in hand. GAPS YIELD BEFORE THE PAGE SCROLLS (`gapsYield`):
    -- where the content runs past the frame and laying every wider gap at the stack's own
    -- ends that, the gaps take it; where it scrolls either way, they keep their width.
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
        -- Past the frame at every level: "always" keeps the deepest, which scrolls least.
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
            -- The band folds sentences too: a page its gaps hold without the band gives it back.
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
                -- Wider is never taller for a sentence, but a child may size itself
                -- otherwise: a page that only fits beside the band keeps it.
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
        ctl.fadeStackEdges(self, value, limit)
        return true
    end

    function frame:ScrollOffset() return self._scrollOffset end

    -- One reflow per frame however many size events arrive, through a closure
    -- hoisted once per stack. No timer means the reflow happens in the call. A Flush
    -- that ran the reflow early leaves the timer already in flight nothing to do.
    frame._reflowSkips = 0
    frame._reflowFn = function()
        if frame._reflowSkips > 0 then
            frame._reflowSkips = frame._reflowSkips - 1
            return
        end
        frame._reflowArmed = false
        frame:Reflow()
    end

    -- Laid now at the size its parent handed it in this call (a stack anchored to fill a
    -- frame its parent just sized), not on the client's size notice, which reaches a
    -- two-point child on its next layout pass and then lays nothing new.
    function frame:LayAt(width, height)
        local w, h = tonumber(width), tonumber(height)
        if w ~= nil then
            self._boxW = w
            self:SizeCanvas(w)
        end
        if h ~= nil then self._boxH = h end
        return self:Reflow()
    end

    -- The reflow a size notice armed for the next frame, run now (a dock's tab switch
    -- shows its surface laid out in the frame it switched). Answers whether one was owed.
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

-- A SCROLLED PAGE FADES AT THE EDGE THAT HAS MORE, as the client's ScrollBox does
-- (SetEdgeFadeLength): an alpha gradient UI.STACK_EDGE_FADE long over the scroll frame's
-- top while it is scrolled down and over its foot while more lies below, each growing
-- with the distance left to scroll, so a line cut by the edge melts into it. Where the
-- client has no SetAlphaGradient or CreateVector2D the edge stays a cut. Two vectors per
-- stack, made at the first scroll and re-set in place after.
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

-- Its own scope: Lua 5.1 allows 200 active locals in one chunk and this file's main
-- chunk sits near that limit, so a section whose locals nothing after it reads keeps
-- them inside a do-block. Its UI.* functions stay public.
do
-- ── UI.TextBlock — the sentence widget (spec section 2.5) ───────────────────
--
-- A bounded label: two horizontal anchors, wrapping to at most `maxLines` (default 2;
-- 1 truncates), and when the client cuts it short the block takes the HOVER (motion
-- only, so a click still reaches what is beneath) and shows the whole string. A wrapping
-- block leads its lines (`opts.spacing`, the theme's xs step), and measures them so.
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
    -- Shown by the first Fit that gives the block words (and so a height).
    call(frame.text, "Hide")
    frame._lineSpacing = 0
    if maxLines > 1 then
        local spacing = tonumber(opts.spacing) or themeSpace("xs", 2)
        if spacing > 0 and call(frame.text, "SetSpacing", spacing) then
            frame._lineSpacing = spacing
        end
    end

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
            + (self._maxLines - 1) * self._lineSpacing
        if h > cap then return cap end
        return h
    end

    function frame:IsTruncated()
        local ok, truncated = call(self.text, "IsTruncated")
        return ok and truncated == true
    end

    -- A tighter line cap, never over the one it was built with (nil: that one back). A
    -- sentence cut by it keeps the whole on the hover. Answers whether the cap moved.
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

    -- Size the block to its text and take the hover only while there is more to
    -- show than fits: a block that always took the mouse would sit over its pane.
    function frame:Fit()
        local h = self:ContentHeight()
        if self._fitHeight ~= h then
            self._fitHeight = h
            call(self, "SetHeight", h)
            -- An empty block is a frame of no height, which the game gives no rectangle:
            -- its words region stands down with it rather than hang from nothing.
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
--   * A DEADLINE WHOSE SOURCE'S AGES STILL COUNT (the accessor's fourth return, true:
--     BootyBayBroker Data's ceiling) keeps the coarse tick beside it, unless `ownAges`,
--     and a hide owes the show a repaint as a tick does.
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
    local deadline, openEnded, anyOpen, counting
    if type(BBB.PriceSurfaceExpiresAt) == "function" then
        local ok, d, o, a, c = pcall(BBB.PriceSurfaceExpiresAt, BBB)
        if ok then deadline, openEnded, anyOpen, counting = d, o, a, c end
    end
    local ages = counting == true and ownAges ~= true
    state.counting = ages or nil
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
-- One edit box and one echo: `BBB:ParseMoneyText` (Bridge.lua) reads what the player
-- types ("12g 40s 5c", the client's coin marks, bare copper) and the echo states the
-- amount in coin icons, or says the box cannot read it. An EMPTY box is "no amount"
-- (`GetCopper` answers nil); an unreadable one is INVALID (`IsValid` false), never zero.
--
-- opts: width, height, point, copper (the starting amount), onChange(copper, valid),
-- onEnter(copper, valid), echoWidth, goldDigits and onMode(box, coins, late) (the coin boxes,
-- below). inlineEcho puts a short amount or error in the row beside the field.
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

    -- The box's own spelling of an amount: FormatMoney's form with leading zero
    -- denominations dropped ("12s 0c", never "0g 12s 0c"), interior zeros kept; the
    -- parser reads every form back to the same copper. Nil or false empties the box.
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
        -- Text the field itself was given (the client's SetText) goes into its coin boxes.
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

-- The box's own spelling of an amount: FormatMoney's form with leading zero
-- denominations dropped ("12s 0c", never "0g 12s 0c"), interior zeros kept; the parser
-- reads every form back to the same copper. nil for an amount FormatMoney refuses.
function ctl.moneySpelling(copper)
    local ok, plain, _, gold, silver = pcall(BBB.FormatMoney, BBB, copper)
    if not ok or type(plain) ~= "string" then return nil end
    -- Only the three-denomination shape FormatMoney writes is trimmed; a unit mark this
    -- pattern cannot split keeps the whole chat form, which still parses.
    local _, _, sd, su, cd, cu = plain:match("^(%d+)(%S*) (%d+)(%S*) (%d+)(%S*)$")
    if cd ~= nil and gold == 0 then
        return (silver ~= 0) and (sd .. su .. " " .. cd .. cu) or (cd .. cu)
    end
    return plain
end

-- ── Coin boxes: the money field typed as gold, silver and copper ────────────
--
-- On Retail and WoW Forever a money field is three numeric boxes, gold, silver and
-- copper, each followed by its coin, unless the player picked one box in copper
-- (Settings, `money.copper`); the Classic manifests keep the one box above. The field
-- stays the ONE EditBox its caller holds: the three are its children, its own text and
-- well stand down, and its focus, text, colour, lock and scripts answer for the three
-- (ctl.COIN_FACE). The caller's focus loss runs once, when the keyboard leaves the
-- three; Tab walks them and then leaves through the field's own Tab, which a caller's
-- chain answers. Three empty boxes are no amount; a digit in any makes the others zero.
-- Text written into the field (SetContents, or the client's own SetText) fills the boxes
-- with the amount it parses to, and empty text empties them. Flipping the switch re-modes
-- every built field (UI.MoneyEntryChanged), keeping its amount; `opts.onMode(box, coins,
-- late)` then lets its caller lay itself out again (`late`: the field changed after the
-- switch's own press, when it was let go).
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

-- The clients updates reach, where FirstOpen.lua loads.
function ctl.coinsOffered() return BBB.FIRST_OPEN == true end

function ctl.coinsOn(box)
    local c = type(box) == "table" and rawget(box, "_coin") or nil
    return c ~= nil and c.on == true
end

-- Whether a money field built now is three boxes.
function UI.MoneyEntryCoins()
    if not ctl.coinsOffered() then return false end
    if type(BBB.Preference) ~= "function" then return true end
    local ok, single = pcall(BBB.Preference, BBB, "money.copper")
    return not (ok and single == true)
end

-- Whether `box` (a UI.MoneyInput) is three boxes now.
function UI.MoneyInCoins(box) return ctl.coinsOn(box) end

-- The width `box` takes: its three boxes and coins where it is three boxes, else
-- `single`, the width its caller gives the one box.
function UI.MoneyInputWidth(box, single)
    if not ctl.coinsOn(box) then return single end
    return box._coin.width or single
end

-- The house's price grain (BBB:AHPostPriceGrain): over 1, the house posts whole silver
-- and the field has no copper box; 1 or unreadable, it has one. Answers whether the field
-- took it.
function UI.MoneyInputGrain(box, grain)
    local c = type(box) == "table" and rawget(box, "_coin") or nil
    if c == nil then return false end
    local whole = type(grain) == "number" and grain > 1
    if c.wholeSilver ~= whole then
        c.wholeSilver = whole
        if c.on then
            ctl.coinLayout(box)
            -- Filled again for the boxes that now show: silver is written where copper went.
            local _, focused = call(box, "HasFocus")
            if focused ~= true then ctl.coinFill(box, box:GetCopper()) end
        end
    end
    return true
end

-- Every built money field in the mode the switch now asks for.
function UI.MoneyEntryChanged()
    for box in pairs(ctl.moneyFields) do ctl.coinRemode(box) end
end

-- One field into the mode the switch asks for, unless the player is typing in it or its
-- one box holds text no money reading accepts: that field is owed the change and takes it
-- when the keyboard leaves it or its text reads again, so the switch commits nothing half
-- typed and empties no draft.
function ctl.coinRemode(box)
    local c = box._coin
    local coins = UI.MoneyEntryCoins()
    if c.on == coins then
        c.owed = nil
        return
    end
    -- Late: after the switch's own press, whose surface has already laid itself out.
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

-- The field's scripts the three boxes run for it, kept by the field itself: what SetScript
-- gave each and every hook after it, in order. GetScript is no replay: a client that keeps
-- HookScript's hooks apart answers the handler alone, dropping a caller's hooked commit.
-- The kit's own are read here, before any caller holds the field; SetScript drops hooks.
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

-- Every handler the field keeps for `script`, in order.
function ctl.coinRun(box, script, ...)
    local kept = box._coin.handlers[script]
    for i = 1, #kept do kept[i](box, ...) end
end

-- A scale broadcast changes the faces the boxes are measured in.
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

-- The three boxes and their coins, made the first time the field is three boxes.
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
        -- The field's own hover (a tooltip a caller attached) is the three boxes'.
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

-- A box wide enough for its widest run of digits in the box's own face, with its insets
-- and the caret.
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
        -- Measured, it holds nothing: a hidden figure is still a figure on the frame tree.
        applyText(probe, nil)
    end
    return math.ceil(widest) + 2 * ctl.fieldInset() + ctl.STEPPER_CARET
end

-- The boxes and coins from the field's left edge, a coin xs after its box and the next
-- box md after the coin; the field takes their width. Answers it.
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

-- The field as three boxes, holding the amount the one box read.
function ctl.coinOn(box)
    local c = box._coin
    if c.on then return true end
    local _, focused = call(box, "HasFocus")
    if focused then call(box, "ClearFocus") end
    -- Read after the keyboard left: its own commit may have changed what the box holds.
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
    -- The field's own text, well and mouse stand down under the boxes.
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

-- The field as the one box again, holding the amount the three read.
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

-- The field's own well (its surface, or the flat arm's ground and edge), shown or not.
function ctl.coinGround(box, shown)
    if box.surface ~= nil then
        box.surface:SetShown(shown)
        return
    end
    call(box.bgTexture, shown and "Show" or "Hide")
    if shown then ctl.paintField(box) else ctl.paintBorder(box, "line.hard", 0) end
end

-- The field's own text stays empty under the boxes, so nothing of it is drawn.
function ctl.coinClear(box)
    local c = box._coin
    c.quiet = true
    applyText(box, "")
    c.quiet = nil
end

-- The amount as the boxes hold it, spelled as the one box would; "" with all three empty.
-- Text the client's own SetText put on the field fills the boxes first.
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
    -- Past what FormatMoney spells, the bare copper: no money reading takes it, so the field
    -- reads unreadable rather than empty, which a caller would take as no amount.
    return ctl.moneySpelling(total) or ("%.0f"):format(total)
end

-- The text the field itself holds, taken into the boxes: an amount fills them, nothing or
-- what no money reading accepts empties them.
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

-- The boxes holding `copper` as its coins read: a leading zero coin empty, the lowest
-- box always written, an inner zero kept. With no copper box the copper still sits in
-- it, so a figure painted in reads back whole until the player types.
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
    -- A figure past the gold box's digits is written whole, never cut to them.
    call(c.boxes.gold, "SetMaxLetters", math.max(c.goldDigits, #parts.gold))
    for _, key in ipairs(ctl.COIN_KEYS) do
        local sub = c.boxes[key]
        if sub:GetContents() ~= parts[key] then sub:SetContents(parts[key]) end
    end
    c.sync = nil
end

-- What the player typed in one box is the field's change.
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

-- The box of the three holding the keyboard, or nil.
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

-- Run `fn(...)` with one of the field's flags up, putting it down even when fn raises.
function ctl.coinWith(c, flag, fn, ...)
    c[flag] = true
    local ok, err = pcall(fn, ...)
    c[flag] = nil
    if not ok then error(err, 0) end
end

function ctl.coinGained(sub)
    sub._coinField._coin.pending = nil
end

-- A box of the three let go: the field's own loss, unless the keyboard is moving to
-- another of the three (Tab between them, or a press on one).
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
                -- The client hands the pressed box the keyboard right after this.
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

-- A press that took none of the three after all is the field's loss, a frame late.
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

-- Tab walks gold, silver, copper (Shift-Tab back) and then leaves through the field's
-- own Tab; a field nobody chained keeps it among the three.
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

-- What the field answers for while it is three boxes; the one box's own come back when
-- it is one box again.
ctl.COIN_FACE = {}

function ctl.COIN_FACE.GetContents(self) return ctl.coinText(self) end

function ctl.COIN_FACE.SetContents(self, value)
    ctl.coinFill(self, ctl.coinParse(value))
    if self._coin.owed then ctl.coinRemode(self) end
    return self:GetContents()
end

-- No hint beside three labelled boxes, the one box's example amount least of all.
function ctl.COIN_FACE.UpdatePlaceholder(self) call(self.placeholder, "Hide") end

-- A press moving the keyboard between the three has not let go.
function ctl.COIN_FACE.HasFocus(self)
    return ctl.coinFocused(self) ~= nil or self._coin.pending == true
end

-- The keyboard to the first box, or the last where Shift-Tab brought it here.
function ctl.COIN_FACE.SetFocus(self)
    if ctl.coinFocused(self) ~= nil then return end
    local order = ctl.coinOrder(self)
    local target = self._coin.boxes[order[ctl.shiftDown() and #order or 1]]
    target:SetFocus()
end

function ctl.COIN_FACE.ClearFocus(self)
    local sub = ctl.coinFocused(self)
    if sub ~= nil then return ctl.coinWith(self._coin, "leaving", sub.ClearFocus, sub) end
    -- Let go while a press hands the keyboard between the three: the field's loss runs now,
    -- for the text it holds now, not a frame later.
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
-- ONE SEGMENTED CONTROL ON ONE PLATE (the secondary plate): the minus end, the value,
-- the plus end. The value is ALWAYS inside [min, max]: a typed value is clamped when
-- committed (Enter, or leaving the box for another control; Escape, or the box hidden,
-- puts the committed value back), and an end that cannot step is NOT OFFERED (it
-- steps down to the greyed ground and says why on hover). An end lights under the
-- pointer and darkens held in the plate's own shape on its side. The minus and plus are
-- the atlas's glyphs in the caption's ink (ctl.glyphMark; the palette's bars where the
-- atlas draws nothing), so they match on every locale and grey with the end.
--
-- A HELD END REPEATS, as the client's own spinner does: one step on the press, the next
-- after ctl.STEPPER_HOLD.delay, then one an interval that closes to STEPPER_HOLD.floor
-- over STEPPER_HOLD.ramp seconds. The per-frame script stands on the end only between
-- its mouse-down and its mouse-up (or its hide, or the limit). It moves an input and
-- commits nothing.
--
-- opts: min (1), max, step (1), value, width (96), height (Theme.control "md"), point,
-- onChange(value), format(value) -> string (the read-out's words, for a value that is
-- not a bare count, such as "100%"; an editable box always shows the bare number it
-- parses back), editable (true; false shows the read-out as a label between the
-- ends, for a value the player only steps), snap (each end moves to the next multiple
-- of the step that way, so a value off the grid, typed or clamped at a bound, steps back
-- onto it), fit (the stepper widens until its largest value shows whole in the box: an
-- edit box scrolls a text wider than itself and shows only its tail, and the face that
-- loaded may be wider than the one the width was drawn for).
ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK = 8, 2
ctl.STEPPER_GLYPH = 12
ctl.STEPPER_HOLD = { delay = 0.5, floor = 0.075, ramp = 3 }
-- Room for the box's caret beside its last digit.
ctl.STEPPER_CARET = 4

-- Escape and a hidden box put the committed value back only on the clients updates reach.
function ctl.stepperRestores()
    return BBB.FIRST_OPEN == true
end

-- An end for its state: its side of the plate lit, darkened or greyed, and its mark.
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
        -- The greyed ground and mark say it; the end does not also fade into the plate.
        call(button, "SetAlpha", 1)
        -- A greyed end gets no click to end its press in.
        button._stepped = nil
    end
    ctl.inkPress(button)
end

function ctl.stepperRelease(button)
    if button._holdWait == nil then return end
    button._holdWait, button._holdFor = nil, nil
    call(button, "SetScript", "OnUpdate", nil)
end

-- The held end's frame: counts down to the next step and takes it.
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

-- The figure a stepper's box shows, where it reads as one inside the stepper's range: what a
-- step starts from. A figure out of the range is no figure, as an unreadable one is.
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

-- A figure typed into the box is the value a press steps from: the box lets go of the
-- keyboard first, and its focus loss commits what it holds. Whatever that commit did, the
-- figure the box shows is the one stepped from. A box holding no figure shows the value again
-- first, so letting go commits nothing and the step starts from the value.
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

-- The mouse going down on an end: the step, its sound, and the repeat armed.
function ctl.stepperPress(button, mouse)
    if mouse ~= nil and mouse ~= "LeftButton" then return end
    local stepper = button._stepper
    if stepper == nil or not button:IsUIEnabled() then return end
    ctl.stepperTyped(stepper)
    if not button:IsUIEnabled() then return end
    -- The click this press ends in has had its step.
    button._stepped = true
    ctl.sound("press")
    stepper:Nudge(button._stepBy)
    if button:IsUIEnabled() then
        button._holdFor, button._holdWait = 0, ctl.STEPPER_HOLD.delay
        call(button, "SetScript", "OnUpdate", ctl.stepperHold)
    end
end

-- One end of a stepper: a bare press on the stepper's plate with that side's shape.
function ctl.stepperEnd(stepper, side, size, by)
    local button = UI.Button(stepper, {
        kind = "flat", material = false, textColor = "text.hi",
        width = size, height = size,
        point = { side, stepper, side, 0, 0 },
        -- The end sounds once per press, on the mouse going down.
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

-- A stepper whose height moves (a bar re-heights the slot it is mounted across) keeps its
-- ends square at that height and the value between them, as built.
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
    -- The value between the ends: a box the player may type into, the plate's middle
    -- segment sunk the plate's whole height, or a read-out standing on the plate between
    -- two short rules.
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

    -- Each end is offered while a step that way would move the value the box shows (the
    -- figure typed into it, else the value); a locked stepper leaves both greyed with the
    -- lock's reason.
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

    -- With `fit`, never narrower than the largest value needs in the box's own face, and
    -- never narrower than built. Answers the stepper's width.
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
        -- Measured, it holds nothing: a hidden figure is still a figure on the frame tree.
        applyText(probe, nil)
        local width = math.max(built, 2 * (self._press or press) + need)
        if width ~= self._fitWidth then
            self._fitWidth = width
            call(self, "SetWidth", width)
        end
        return width
    end

    -- The read-out's words again, for a format that reads a translation, and each end's
    -- own reason derived again.
    function frame:Refresh()
        if self.readout and self._value ~= nil then
            applyText(self.readout, words(self._value))
        end
        self._atLow, self._atHigh = nil, nil
        offerEnds(self)
        if self.minus then self.minus:Refresh() end
        if self.plus then self.plus:Refresh() end
    end

    -- Locked: the box locked and both ends greyed with the caller's reason; unlocking
    -- derives the ends' own reasons again.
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
        -- A box hidden with the keyboard lets go of it too: a half-typed figure is not kept.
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
        -- Elsewhere the box's own Escape stands: it lets go, and letting go commits.
        if ctl.stepperRestores() then
            call(frame.box, "SetScript", "OnEscapePressed", function(self)
                restore()
                call(self, "ClearFocus")
            end)
        end
        -- Hooked, so the box's own focus edge still goes out when it lets go.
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

-- The item the cursor holds, put back in its slot by ClearCursor: its id and link, or
-- nil when the cursor holds no item.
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

-- Whether the client has a chat line open: it inserts a link there itself, so the link
-- is the player's message. A client that cannot say leaves the question to the focus.
function ctl.chatLineOpen()
    local util = _G.ChatFrameUtil
    local read = type(util) == "table" and util.GetActiveWindow or nil
    if type(read) ~= "function" then read = _G.ChatEdit_GetActiveWindow end
    if type(read) ~= "function" then return false end
    local ok, line = pcall(read)
    if not ok then return true end
    -- A line the client keeps secret is a line it will not name: still open.
    if BBB.PlainValue(line) == nil then return type(line) ~= "nil" end
    return true
end

-- The focused search box that takes links (UI.SearchBox's onLink) shows the item's
-- name through its own sanitized setter and hands the item on.
function ctl.searchLink(link)
    local box = ctl.linkSearch
    if box == nil then return false end
    local ok, focused = call(box, "HasFocus")
    if not (ok and focused == true) or ctl.chatLineOpen() then return false end
    return ctl.handLink(box, link)
end

-- The item of `link` handed to a search box that takes links: its name shown through the
-- box's own sanitized setter, then the item. Answers whether it was handed over.
function ctl.handLink(box, link)
    local id, name = linkItemId(link), ctl.linkName(link)
    if id == nil or name == nil then return false end
    -- Marked delivered before the set too: the client's SetText fires OnTextChanged, which
    -- delivers at once where there is no timer.
    box._delivered = name
    name = box:SetContents(name)
    box._delivered = box:Query()
    pcall(box._onLink, id, link, name)
    return true
end

-- Search boxes that take a shift-clicked link with no click on them first, in the order they
-- were registered, each while its `inView` answers true and it is on screen
-- (UI.TakeLinksInView).
ctl.linkSinks = {}

-- The edit box holding the keyboard: nil where none does, false where the client will not
-- say (no answer, or a secret one).
function ctl.keyboardHolder()
    local current = rawget(_G, "GetCurrentKeyBoardFocus")
    if type(current) ~= "function" then return nil end
    local ok, holder = pcall(current)
    if not ok then return false end
    if type(holder) == "nil" then return nil end
    return BBB.PlainValue(holder) or false
end

-- Whether the game's own auction house shows one of its Buy pages, where its own search box
-- takes the link (AuctionHouseFrameMixin:SetSearchText). A shown house whose page cannot be
-- read counts as one: the link is never taken twice.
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

-- Whether a merchant's window is up, where a shift-click buys or splits a stack: the game's
-- gesture there is left whole, and a window that cannot be read counts as up.
function ctl.merchantOpen()
    local frame = rawget(_G, "MerchantFrame")
    if type(frame) ~= "table" then return false end
    local ok, visible = call(frame, "IsVisible")
    if not ok then return true end
    visible = BBB.PlainValue(visible)
    return visible == nil or visible == true
end

-- Whether `holder`, the box holding the keyboard, is one of `sink`'s surface's own.
function ctl.sinkOwns(sink, holder)
    if holder == sink.box then return true end
    if type(sink.owns) ~= "function" then return false end
    local ok, mine = pcall(sink.owns, holder)
    return ok and mine == true
end

-- Whether the game's split-stack window stands shown, read and nothing more: a window that
-- cannot be read counts as not shown.
function ctl.splitShown()
    local frame = rawget(_G, "StackSplitFrame")
    if type(frame) ~= "table" then return false end
    local ok, shown = call(frame, "IsShown")
    return ok and BBB.PlainValue(shown) == true
end

-- A link no box of ours held the keyboard for: where no chat line is open, the game's own
-- auction house search does not take it and no merchant's window is up, the sink on screen
-- whose surface is in view takes it: the one whose surface holds the keyboard, else, with no
-- edit box holding it, the first. A shift-click on a stack in the bags opens the game's
-- split-stack window after the inserter returns, so the link is handed over on the next frame,
-- and not at all where that click opened the window: the click was a split (a window up
-- before it is the player's and counts for nothing). The window is never touched.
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

--- A search box built with `onLink` takes a shift-clicked link while `inView()` answers true
--- and it is on screen, with no click on it first, and while the keyboard is held by no edit
--- box or by one `owns(box)` answers true for (the surface's own fields).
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
-- quotes the chip again on its own clock; the parent's show still re-reads), bare (true: the
-- still phrase without its verb, "2 m ago"), lead (a resolver for whose figure it is, said
-- first: "set by your task list · market value").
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
--                                     the search box, where there is one, far right;
--                                     a status (slots.status), where one is mounted,
--                                     from past the title's own width to the meta.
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
-- above every heading under it (`titleFont` for a nested band, whose title is a group
-- heading in text.head). `keepRow = true` (or
-- header:SetKeepRow) holds row 1's height while its title and meta are empty, so the
-- list below does not jump.
--
-- opts: point, titleKey + titleFallback | titleResolver, titleFont, metaResolver,
-- hintResolver | hintKey + hintFallback, compact, keepRow, rule (the kit's divider
-- under the band), search = { width, onChange, onEnter, placeholderKey,
-- placeholderFallback } (builds a UI.SearchBox into slots.search).
-- A STATUS ON ROW 1 TAKES NO ROOM OF ITS OWN: a widget mounted in "status" stands on the
-- title's row, no taller than it, so mounting, emptying or repainting it moves nothing
-- under the band; it is handed the row's width left past the title (SetTextWidth).
UI.SECTION_TITLE_ROW = 24
UI.SECTION_SUB_ROW = 22
UI.SECTION_SEARCH_WIDTH = 220
-- The room the title keeps on row 1 before the meta may take any of it (or the
-- title's own width, when that is less). THE META YIELDS FIRST: a long meta, a German
-- one, or one at 1.4 text scale beside a 220-unit search truncates rather than
-- squeezing the section's name to nothing.
UI.SECTION_TITLE_MIN = 120

-- The units a band's text of `width` units may draw past its measure: a twentieth of it
-- and two more.
function UI.SectionTextSlack(width)
    local w = tonumber(width) or 0
    if w ~= w or w < 0 then w = 0 end
    return math.ceil(w / 20) + 2
end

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
    -- The page's title is the loudest text in the window; a nested band's title (a
    -- group heading under it, `titleFont`) is told from it by the heading register.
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
                local own = math.ceil(UI.TextWidth(self.title, 0))
                local reserve = math.min(own, UI.SECTION_TITLE_MIN)
                -- A width read is the client's measure, and a face can draw a few units
                -- wider than it measures: where the row has room past both texts, the
                -- meta takes up to its slack of it, the title keeping its own.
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

    -- Re-place every part from what is shown. Answers the band's height and sets it;
    -- a stack the band sits in re-flows when the height moved.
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
            if status then
                -- The title keeps its own width and its slack; the status has the rest.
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

    -- Put a widget the section built into a slot ("tabs", "actions", "search" or "status"): it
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
-- foldSource, still (every chip the grid builds is a still UI.SourceAgeChip), tight (the
-- compact money form, for a mount under 480 units; grid:SetTight(tight) switches it).
-- grid:AddRow(id, { labelKey + labelFallback | labelResolver, kind = "money" | "text"
--   | "control", control = <widget>, controlWidth, chip = true, figure, still, labelSpan })
--   -> row (a row's own `still` wins over the grid's; `labelSpan`, the most a value at the
--   column's right edge ever takes: the label is not measured into the column and runs on
--   across the column's empty part, `row.labelSpan` read at each layout)
-- grid:SetMoney(id, copper) · grid:SetValueText(id, text) · grid:SetUntrusted(id, text)
-- grid:SetQuote(id, quote, figure) · grid:SetLegend(id, name, asOf)
-- grid:ShowRow(id, shown) · grid:Layout() -> height · grid:ContentHeight()
-- grid:SetLabelMin(n) · grid:SetLabelWidth(n | nil) · grid:IsFolded(id)
-- grid:SetTight(tight) · grid:IsTight()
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
    -- `tight` forces the compact form; without it the grid spaces its coins wherever the
    -- spaced column fits and sets them compact only where it does not (`_tight`, the form
    -- drawn).
    frame._forceTight = opts.tight == true or nil
    frame._tight = frame._forceTight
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
            local ok, w = pcall(UI.MoneyColumnWidth, frame._tight == true)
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
            row.value = UI.MoneyText(self, { mode = "table", justify = "RIGHT",
                tight = self._tight })
        elseif kind == "text" then
            row.value = UI.Label(self, { font = "body", color = "text.hi" })
            if row.value then call(row.value, "SetWordWrap", false) end
        else
            row.control = spec.control
            row.controlWidth = tonumber(spec.controlWidth)
        end
        row.labelSpan = tonumber(spec.labelSpan)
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

    -- The compact money form forced (true) or left to need (false or nil): the column and
    -- every money figure follow, in place.
    function frame:SetTight(tight)
        tight = tight == true or nil
        if self._forceTight == tight then return false end
        self._forceTight = tight
        self:Layout()
        return true
    end

    -- The form drawn: compact where forced or where the spaced column does not fit.
    function frame:IsTight() return self._tight == true end

    -- BY NEED: compact only where the spaced column overruns the money column's room (a
    -- stated valueWidth, else the grid's width past the labels); a grid whose width is not
    -- known yet spaces its coins.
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

    -- Whether a row's source is drawn on its own line under the figure.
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
    -- A grid follows its own width (its sources fold by it, its money form goes by it):
    -- the client says what two anchors gave it only after the first layout ran.
    call(frame, "SetScript", "OnSizeChanged", function(self, w)
        local width = tonumber(w)
        if width == nil or self._seenWidth == width then return end
        self._seenWidth = width
        self:Layout()
    end)

    frame:Layout()
    return frame
end

-- Its own scope (the 200-local ceiling): the month table is read by nothing after it.
do
-- ── UI.ShortDate / UI.WhenText — one short stamp ────────────────────────────
--
--   UI.ShortDate(at, prefix)  "Oct 12" in the player's language: each month is a locale
--                          key holding the whole short date, day included; `prefix` "!"
--                          reads a UTC day
--   UI.WhenText(at, now)   the clock for a stamp from today; the short date and the
--                          clock for another day; the short date and the year for
--                          another year
-- Local time unless `prefix` is "!" (the Dashboard keeps its own UTC table). `date()` is feature-detected and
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

function UI.ShortDate(at, prefix)
    local month = tonumber(formatDate((prefix or "") .. "%m", at))
    local day = UI.DayText(at, prefix)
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
