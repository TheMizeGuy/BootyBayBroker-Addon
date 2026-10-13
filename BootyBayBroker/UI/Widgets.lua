-- UI/Widgets.lua — the presentation half of the widget catalog: nineteen factories
-- over the design system, and the two rules that keep nineteen surfaces speaking one
-- language.
--
-- Every factory takes (parent, opts) and returns the frame, or NIL when this client
-- refused to build it. `nil` is a real answer here, not an error path: the shipped
-- auction panel already treats an unbuilt widget as "this cell is not here"
-- (AuctionTab.lua's `cell`), and a factory that raised instead would take out whatever
-- OnShow was building the section around it.
--
-- FOUR RULES DECIDE EVERY SHAPE IN THIS FILE.
--
-- 1. ONE TEXT SINK, AND ONE SANITIZED ROUTE INTO IT. `FontString:SetText`
--    interprets the same escape sequences a chat line does, so a website-authored
--    task title, an APP_INFO field or a stored filter reaching it unfiltered draws
--    coloured, clickable text inside our own frame under our own name. This
--    codebase already states both halves of the rule — the note above Bridge.lua's
--    `PrintWorkflowTasks` and AuctionTab.lua's `appVersionLine` — and this file
--    makes it mechanical: there is exactly ONE `SetText` call site in the file
--    (applyText), and the only way an off-disk string reaches it is applyUntrusted,
--    which routes through BBB.SafeEcho FIRST and FAILS CLOSED — no text, no cell —
--    when SafeEcho is not callable. A locale-resolved string is the trusted path and
--    stays direct: the boundary is "did this string come from disk", not "is this
--    string dynamic".
--
-- 2. EVERY CLIENT CALL IS FEATURE-DETECTED AND pcall'd, AND EVERY DEGRADATION IS
--    LOCAL. A client with no CreateFrame builds nothing; a client whose button has
--    no caption region loses the caption and keeps the button; a client with no
--    HandleModifiedItemClick loses the shift-click and keeps the row. What is never
--    allowed is a raise out of somebody else's OnShow.
--
-- 3. NOTHING IS FORMATTED TWICE. Every update path latches on the value it was
--    last given and returns immediately when it is unchanged, so a surface that
--    rebinds a hundred rows to the same numbers allocates nothing at all. That is
--    the property the virtualized list's zero-allocation budget rests on, and it
--    has to hold in the WIDGETS or the list can only measure its own half.
--
-- 4. NO STRING IS CAPTURED AT LOAD. UI/*.lua load BEFORE Locales\enUS.lua in every
--    TOC, deliberately (the louder side of the hazard AuctionTab.lua's
--    locale-label note describes), so every label resolves at CALL time through
--    BBB.LocaleLabel and every widget carrying one publishes a Refresh that
--    re-resolves it.
--
-- THE CONFIRMATION HALF IS BELOW, under its own banner, and it plays by two more
-- rules the presentation half does not need: `perform` is dereferenced at exactly
-- ONE place in this file, inside the handler the single OnClick registration
-- installs, and `revalidate` may not issue a query. Both are held by source guards
-- in addon/tests/test_ui_confirm.lua rather than by intention.
--
-- THE KILL SWITCH IS NOT READ HERE EITHER. BBB.UI_SHELL_ENABLED severs the window,
-- the dock and the launcher (UI/Theme.lua's header); it does not sever the toolkit,
-- because the existing auction panel is re-skinned through these same factories and
-- the switch has never governed that surface.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as a FUNCTION at load and resolved to a string at call time. See rule 4.
local label = BBB.LocaleLabel

-- ── The design system, read at call time ────────────────────────────────────
--
-- Read rather than captured for the reason Theme.ShellEnabled is a function: a file
-- that captured the table at load would be holding a stale one on any build where
-- Theme.lua failed to load, and would index a nil instead of drawing an unpainted
-- but working widget.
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

-- ── The one text sink ───────────────────────────────────────────────────────
--
-- RULE 1's mechanical half. Every string this file renders passes through here and
-- nothing else in the file names SetText, so "which call sites can draw a hyperlink
-- into our frame" has exactly one answer and a source guard can hold it.
local function applyText(region, text)
    if type(region) ~= "table" then return false end
    local setter = region.SetText
    if type(setter) ~= "function" then return false end
    return (pcall(setter, region, text))
end

-- The default admission bound for an untrusted string, and it MIRRORS
-- Bridge.lua:617's MAX_WORKFLOW_TITLE_BYTES rather than inventing a display bound:
-- a smaller display cap silently cuts valid multibyte titles the plan validator
-- already accepted, which is the reasoning Bridge.lua:2331-2335 gives. Every caller
-- that knows its own bound states it; this is what a caller that does not gets.
UI.UNTRUSTED_DEFAULT_BYTES = 480

-- The ONLY route an off-disk string takes to the sink. Three refusals, and all
-- three are the same refusal: no text, no cell.
--
--   * SafeEcho not callable  — FAIL CLOSED, exactly as AuctionTab.lua's version
--     cell does. Never an unsanitized fallback: a co-resident addon can overwrite
--     a namespace field, and "the sanitizer is missing" is the one state in which
--     rendering the raw value is worst.
--   * SafeEcho raising       — same answer, for the same reason.
--   * a non-string result    — same again.
--
-- On every refusal the region is CLEARED and hidden rather than left carrying
-- whatever it last held: a stale title under a new task is a lie the player cannot
-- see, which is worse than an empty cell they can. `hideOnRefusal` is false for the
-- one region kind where hiding is the wrong answer — an EDIT BOX is a control the
-- player types into, and taking it off the screen because a stored value could not
-- be sanitized removes the only affordance they had for replacing it.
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
-- Column headers, button captions, refusal reasons and filter labels, each declared
-- ONCE and consumed by id everywhere else. Three properties come out of that and
-- none of them survives letting each surface mint its own key:
--
--   * one Qty column reads "Qty" in every section, in every language;
--   * test_locales.every_shipped_key_has_a_reader sees a literal key beside its
--     literal fallback at a resolver call, which is the only shape its scanner
--     reads — a table of {key, fallback} PAIRS would leave every one of these keys
--     orphaned and every fallback unchecked against the shipped value;
--   * a later section adds a row to its surface, not a string to a translator's
--     file.
--
-- Each entry is a one-line function rather than a value because rule 4 forbids
-- resolving any of them at load: the locale table does not exist yet.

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

-- The four reasons a presentation control is greyed. Every one of them is a CLIENT
-- or BUILD fact rather than a server verdict, which is why they live with the
-- widgets: a surface that greys a button without saying why is the silence
-- invariant 9 forbids, and the shipped panel already pins the shape
-- (test_auction_tab.lua:1606, sync_now_is_greyed_in_combat_and_says_why).
local REASON_TEXTS = {
    ADAPTER_OFF = function()
        return label("UI_REASON_ADAPTER_OFF", "this action is switched off in the addon.")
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
    -- A stepper's end press, which is not offered past the end it would step to.
    -- Standalone sentences (a hover, never spliced), so they open on a capital.
    STEPPER_AT_MIN = function()
        return label("UI_REASON_STEPPER_AT_MIN", "This is as low as it goes.")
    end,
    STEPPER_AT_MAX = function()
        return label("UI_REASON_STEPPER_AT_MAX", "This is as high as it goes.")
    end,
}

function UI.ReasonText(id)
    local entry = type(id) == "string" and REASON_TEXTS[id] or nil
    if not entry then return nil end
    return entry()
end

local FILTER_LABELS = {
    ALL = function() return label("UI_FILTER_ALL", "All") end,
    KIND = function() return label("UI_FILTER_KIND", "Kind") end,
    WHO = function() return label("UI_FILTER_WHO", "Who") end,
    RANGE_7D = function() return label("UI_FILTER_RANGE_7D", "7 days") end,
    RANGE_30D = function() return label("UI_FILTER_RANGE_30D", "30 days") end,
    RANGE_ALL = function() return label("UI_FILTER_RANGE_ALL", "All") end,
}

function UI.FilterLabel(id)
    local entry = type(id) == "string" and FILTER_LABELS[id] or nil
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

-- The shared prologue every factory runs. CreateFrame is callability-checked (a
-- truthy non-function passes an `if` and raises at the call) and the create itself
-- is pcall'd, because the real one RAISES on a frame type or template the client
-- does not know — which is exactly how "this client has no StatusBar" and "this
-- client has no secure template" reach us.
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
local function call(object, method, a, b, c, d, e)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, a, b, c, d, e)
    if not ok then return false end
    return true, result
end

local function paintTexture(texture, token, alpha)
    local r, g, b, a = themeColor(token)
    if r == nil then return false end
    return (call(texture, "SetColorTexture", r, g, b, alpha or a))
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
-- Every other number in this file is a theme step: a row is 16 units because the
-- theme says so, and a panel that stacks four of them is 64 units tall on every
-- client. That holds for single-line cells and breaks the moment a cell WRAPS —
-- the client folds a paragraph at the region's width using the shipped font file's
-- own advances, and no constant in this addon knows how many lines that is. A
-- layout that budgets one row for a wrapping sentence draws the row beneath it
-- through the sentence's second line, which is exactly what the owner's WoW Forever
-- screenshot caught on the Dashboard's panels (2026-09-18).
--
-- THREE PROPERTIES, and each is why a caller may use this instead of guessing:
--
--   * ZERO MEANS NOTHING IS RENDERED. A region carrying no text occupies no space,
--     so a cleared row collapses rather than reserving a gap. "empty" and "one blank
--     line" are different facts to anything stacking regions.
--   * AN UNMEASURABLE REGION FALLS BACK TO `minimum`. `GetStringHeight` is optional
--     on a region, it is pcall'd like every other client call in this file, and on a
--     live client it answers 0 for a string the layout engine has not folded yet —
--     Blizzard's own Camelot layout code guards that same call with
--     `math.max(1, ...)` (Blizzard_UIPanels_Game/Camelot/CharacterFrame.lua:906).
--     A caller passes the theme row it would otherwise have assumed, so the worst
--     case is the layout this file shipped before the measurement existed.
--   * IT NEVER RETURNS LESS THAN `minimum` FOR A REGION THAT HAS TEXT, so a caller
--     can state a floor once instead of wrapping every call in a max.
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
-- Every factory below has always accepted `opts.template` and handed it to
-- CreateFrame — and then painted this theme's flat fill and one-pixel border straight
-- over whatever the template drew. A frame that inherited Blizzard's own nine-slice
-- came out looking exactly like one that inherited nothing, which made the option
-- useless for its one real purpose: making a surface of ours read as part of the
-- Blizzard window it is docked to.
--
-- TWO OPTIONS, and they are separate on purpose.
--
--   opts.templates   an ORDERED ladder of candidates, because no template name is
--                    guaranteed: the five clients this addon ships to publish
--                    different sets, and a name is never chosen from the flavor
--                    (UI/AHDock.lua rule 1). Each is tried through the pcall'd
--                    `createFrame` — the real one RAISES "Couldn't find inherited
--                    node" on a template the client does not know — and the first
--                    that BOTH builds and carries the members the caller declared it
--                    needs wins. A candidate may be a bare name or
--                    `{ name =, needs = { "<method>" }, keys = { "<field>" } }`.
--
--   opts.native      the theme keeps its hands off whatever the template drew: no
--                    fill, no border, and on a button no font and no text colour.
--                    It applies ONLY when a template was actually inherited, so the
--                    last rung of every ladder — the template-less frame — still gets
--                    the theme it always had. "Native where Blizzard drew, ours where
--                    it did not" is one rule rather than two code paths.
--
-- WHAT A DISCARDED CANDIDATE COSTS. A client can know a template and still not carry
-- the mixin a caller needs off it, and there is no way to ask before building: the
-- frame is made, found wanting, hidden and dropped. WoW never frees a frame, so that
-- is one leaked frame per failed rung — bounded by the ladder's own length, paid once
-- per surface per session, and cheaper than branching on a flavor.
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

-- Returns the frame and the template name that built it, or nil for the name where
-- none did. The single `opts.template` path is left exactly as it was: a caller that
-- names ONE template is asking for that template, and a nil there has always meant a
-- nil frame.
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
    -- THE LAST RUNG, and it answers NO template name on purpose. `fallbackTemplate`
    -- is for a template that brings a CAPABILITY rather than art — BackdropTemplate is
    -- the whole of the case, since a client that moved SetBackdrop off the frame
    -- publishes it only through that name and the theme's border needs it. Nothing was
    -- drawn, so the theme still has to draw, and answering nil here is what says so.
    if type(opts.fallbackTemplate) == "string" then
        local frame = createFrame(kind, parent, opts.fallbackTemplate, opts.name)
        if frame ~= nil then return frame, nil end
    end
    return createFrame(kind, parent, opts.template, opts.name), nil
end

-- ── What a template brings that is NOT art ──────────────────────────────────
--
-- INHERITING A TEMPLATE INHERITS ITS `<Scripts>`, and `SetScript` replaces ONE
-- handler rather than the block. Blizzard's tab families declare OnLoad, OnEvent and
-- OnShow against their own mixins: `PanelTabButtonMixin`
-- (Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.lua:249-264) lifts itself four
-- frame levels and registers DISPLAY_SIZE_CHANGED at load, then runs
-- `PanelTemplates_TabResize` over the button on every show and on every resize — and
-- the Classic family's equivalent (Blizzard_FrameXML/Cata/CharacterFrameTemplates
-- .xml:52-70) additionally calls `CharacterFrame:UpdateTabBounds()`, a write into a
-- frame we do not own, from OUR frame, under OUR taint, with no such token anywhere
-- in this addon's source for a guard to find.
--
-- So a frame this file BUILT off a template gives those handlers back. Three facts
-- decide the shape:
--
--   * `OnLoad` has ALREADY RUN by the time `CreateFrame` returns. It cannot be
--     cleared; what is left of it is the registration, which `UnregisterAllEvents`
--     takes back. The frame level it lifted itself to is harmless — every caller
--     that cares sets its own.
--   * `OnShow` and `OnEvent` are the two that would run LATER, and they are the two
--     that resize a button the caller already sized.
--   * `OnEnter`/`OnLeave` stay: they read the frame and show a tooltip, and
--     `UI.AttachTooltip` replaces them where a caller asked for one.
--
-- Every call is guarded, so a client that publishes none of this loses nothing.
local TEMPLATE_SCRIPTS = { "OnShow", "OnEvent" }

local function clearTemplateScripts(frame)
    for i = 1, #TEMPLATE_SCRIPTS do
        call(frame, "SetScript", TEMPLATE_SCRIPTS[i], nil)
    end
    call(frame, "UnregisterAllEvents")
    return true
end

-- Blizzard's own selected-state art, toggled DIRECTLY — the same write the tab bar
-- below already makes, published so a surface outside this file (the dock's toggle,
-- which is a tab of Blizzard's standing in Blizzard's own row) can show the state it
-- is in without naming `PanelTemplates_SetTab`. Both texture sets belong to a button
-- WE created, so showing one and hiding the other writes into our own frame.
-- Answers false where the template published neither set, which is the caller's cue
-- that its own ground still has to draw the state.
local paintNativeTab

function UI.SetNativeTabSelected(button, active)
    if type(button) ~= "table" then return false end
    return paintNativeTab(button, active and true or false)
end

-- Which Blizzard template a frame of ours inherited, or nil for none. Published so a
-- surface can state in a test which rung of its own ladder this client took, and so
-- `/bbb verify`'s readout can say it out loud rather than leaving "it looked wrong"
-- as the only report.
function UI.NativeTemplate(frame)
    if type(frame) ~= "table" then return nil end
    local name = frame._nativeTemplate
    if type(name) ~= "string" then return nil end
    return name
end

-- ── UI.TextWidth — the horizontal twin of UI.TextHeight ─────────────────────
--
-- Same three properties, same declared caveat: the harness's advance is a PROXY that
-- over-estimates on purpose (mock_wow's FONT_ADVANCE block says so), so a width read
-- here is evidence about a CEILING — "this caption cannot need more room than that" —
-- and never about appearance.
--
-- It exists for one shape the theme cannot answer: a control sized to fit ITS OWN
-- WORD rather than to a grid step. Blizzard's tab row is exactly that — every tab is
-- as wide as its caption plus the art's own padding, which is why a row of them has
-- no two tabs the same width — and a tab of ours frozen at a constant is either
-- clipped or conspicuous beside them.
--
-- THE WHOLE STRING, whatever the region is bounded to now. A modern client answers
-- GetStringWidth with the CUT width of a region already given a width (or pinned on
-- both edges): a caption sized once to a short word measured that word's width ever
-- after, so a state view's title that changed from "Reading the list" to "No answer in
-- time" was sized to the old one and cut, and a search hint was never found too long
-- for its box. GetUnboundedStringWidth, where the client has it, answers the whole
-- string; a client without it answers GetStringWidth with the whole width.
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

-- A Blizzard panel template's own title, written through this file's ONE text sink.
--
-- Two shapes, because the two template families publish it differently:
-- TitledPanelMixin keeps the region behind `TitleContainer.TitleText` (PortraitFrame
-- .lua:3-4) and the older BasicFrame family hangs a bare `TitleText` on the frame.
-- Neither is reached through `SetTitle` here even where the mixin publishes one: that
-- method ends in a SetText this file does not own, and the one-sink rule is what makes
-- "which call site can draw a hyperlink into our frames" answerable.
--
-- The region is returned so a caller can keep the handle for a later refresh; nil
-- means this template has no title to write and the caller must draw its own.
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
-- Named only when the caller must publish a global (the window root, and nothing
-- else): every named frame is a _G key, and run.lua's leak net exists precisely
-- because an addon that publishes one by accident is invisible until another
-- suite's shuffled run trips over it.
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
-- Declared before UI.Panel because the panel's title is one of these. Three ways to
-- put a string in it, and they are three different trust claims:
--
--   :SetKey(key, fallback)    a locale-resolved string. TRUSTED, direct to the sink.
--   :SetResolver(fn)          the same claim for a string one of this file's own
--                             vocabularies owns: the literal key and its literal
--                             fallback live inside `fn`, which is the only shape
--                             test_locales' scanner can read, and a key handed
--                             through a variable would leave the fallback unchecked
--                             against the shipped value.
--   :Refresh()                re-resolves either one, for a locale installed or a
--                             /reload'd translation arriving after the build.
--   :SetUntrusted(s, bytes)   anything off disk. Sanitized, or nothing at all.
--
-- BOUNDED TEXT (A8-16, spec section 2.5). A FontString with no width bound neither
-- wraps nor truncates: it runs past its pane, past the window, over the game world.
-- So a label built with `wrap = true`, or fed through SetUntrusted, must carry a
-- `width` or two horizontal anchors — the census flags one that does not, and
-- test_ui_widgets' lint (T-W15) fails a call site that anchors one point with no
-- width — and a wrapping label carries a LINE CAP, `opts.maxLines` (default 2):
-- SetMaxLines where the client publishes it, else a fixed height of that many lines
-- with non-space wrapping off, so one long website-authored token cannot fold into a
-- column of letters.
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

    -- A refused untrusted value HIDES the cell, so every other setter has to be
    -- able to bring it back: a label that once carried an unsanitizable title and
    -- is later given a locale string would otherwise render it invisibly.
    function region:Revive()
        if not self._untrustedHidden then return false end
        self._untrustedHidden = nil
        return (call(self, "Show"))
    end

    function region:SetKey(key, fallback)
        self._key, self._fallback, self._resolver = key, fallback, nil
        self._content = "label"
        self:Revive()
        return self:Refresh()
    end

    function region:SetResolver(fn)
        self._resolver = type(fn) == "function" and fn or nil
        self._key, self._fallback = nil, nil
        self._content = "label"
        self:Revive()
        return self:Refresh()
    end

    function region:Refresh()
        if self._resolver ~= nil then
            local ok, text = pcall(self._resolver)
            if not ok then return false end
            return applyText(self, text)
        end
        if self._key == nil then return false end
        return applyText(self, label(self._key, self._fallback))
    end

    -- The cap is the ADMISSION bound, not a display bound (see
    -- UI.UNTRUSTED_DEFAULT_BYTES).
    --
    -- LATCHED ON WHAT IS ON SCREEN, not merely on what was last passed here, which
    -- is rule 3 with the recycled-row trap taken out of it: a cell that rendered a
    -- title, then a number, and is handed the same title again must re-render it.
    -- A latch watching its own argument alone would leave the number standing under
    -- the new task's name.
    function region:SetUntrusted(value, maxBytes)
        if self._content == "untrusted" and self._untrusted == value
            and self._untrustedBytes == maxBytes then
            return self._untrustedOk == true
        end
        self._untrusted, self._untrustedBytes = value, maxBytes
        self._key, self._resolver = nil, nil
        self._content = "untrusted"
        local ok = applyUntrusted(self, value, maxBytes, opts.hideOnRefusal)
        self._untrustedOk = ok
        self._untrustedHidden = (not ok) and opts.hideOnRefusal ~= false or nil
        return ok
    end

    -- EMPTIES the label AND forgets what put its text there. A clear written to the
    -- sink behind the setters' backs left SetUntrusted's latch holding the old value,
    -- so the same string handed over again after a clear matched it, returned early,
    -- and left the label blank.
    function region:Clear()
        self._key, self._fallback, self._resolver = nil, nil, nil
        self._untrusted, self._untrustedBytes, self._untrustedOk = nil, nil, nil
        self._content = nil
        return applyText(self, nil)
    end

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
-- It NEVER formats money: that is UI.MoneyText's single job, and two formatters for
-- one quantity is how two surfaces come to disagree about the same number — the
-- hazard BBB:FormatMoney's own header names.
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
            return false
        end
        self._valueOk = true
        -- FLOORED, not formatted as-is: this cell renders quantities, and "%d" on a
        -- fraction is a truncation on Lua 5.1 and a raise on later ones, so doing
        -- it here states which of the two we meant.
        return applyText(self, ("%d"):format(math.floor(number)))
    end

    -- The untrusted sibling: a stored filter string, a plan-authored token. Same
    -- route, same fail-closed answer.
    function region:SetRaw(value, maxBytes)
        return self:SetUntrusted(value, maxBytes)
    end

    return region
end

-- ── 5. UI.MoneyText — the one money formatter's one cell ────────────────────
--
-- TWO MODES, ONE FORMATTER (spec 2026-09-22 section 2.3, D2). "line" (the default)
-- renders BBB:FormatMoneyIcons' own string, as every money line always has. "table"
-- renders the SAME string through one textual transform, UI.CompactMoney: thousands
-- grouping on the gold digits, icons sized to the number face, no space between
-- denominations, and two digits for a silver or copper count after a higher coin, so
-- the coins of a column line up. Nothing re-splits copper — the denominations still come from the one
-- formatter — and nothing is dropped: full precision is kept in every cell, because
-- the reason the owner gave for it (an omitted denomination decides an undercut)
-- applies to a unit-price column exactly as it does to the tooltip.

-- The coin escape's size fields as Bridge's `coin` writes them, with the space that
-- follows every coin but the last: ONE pattern, so the size and the spacing change
-- in a single pass over the string. A money cell re-renders on every value change
-- while a list scrolls, so the transform is kept to one gsub and no per-call
-- closure; the grouping pass runs only for a gold figure of four digits or more.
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

-- Group the leading gold digits with the client's separator, the one rule
-- Constants.lua publishes for every surface that groups (#164): "1.234" on a German
-- client, "1234" on a French one, "1,234" where the client publishes none.
local function groupGold(text)
    if type(BBB.GroupDigits) ~= "function" then return text end
    return BBB.GroupDigits(text)
end

-- A one-digit silver or copper count that FOLLOWS a higher coin: the escape that
-- closed the coin before it, the digit, and the next coin's own escape.
local LONE_LOWER_DIGIT = "|t(%d)|TInterface\\MoneyFrame\\"
local PADDED_LOWER_DIGIT = "|t0%1|TInterface\\MoneyFrame\\"

-- The table form of a line-form money string, or nil for a nil/non-string input (a
-- refused amount stays refused). A string carrying no coin escape — the plain
-- FormatMoney arm on a client whose icon formatter was overwritten — is returned
-- unchanged: there is nothing to size and nothing to group safely.
--
-- PADDED, so the coins line up down a column (kit-7). A right-justified column of
-- "8g 88s 0c", "25g 0s 0c" and "117g 27s 75c" put every silver and copper icon at a
-- different x, so the eye could not run down one denomination. A silver or copper
-- count that follows a higher coin is written with two digits ("8g 05s 00c",
-- "44s 00c"), and on the number face's even digits each coin then sits at one x for
-- every row. The leading denomination is never padded ("5s 00c", not "05s"), and no
-- digit is dropped or rounded: "05" is five silver, exactly as before. `unpadded`
-- keeps the old spelling for a caller that shows one figure on its own.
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

-- The string a money region draws for `copper`, or nil for an amount the formatter
-- refuses. Two arms in falling order of fidelity: FormatMoneyIcons is the
-- icon-bearing form every money surface in the game uses; FormatMoney is the plain
-- one, and it is also the VALIDATOR — a nil first return means the value was refused,
-- which is what makes the muted glyph correct rather than a zero somebody will read
-- as a price. A table-mode region gets the table form.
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
            return false
        end
        self._copperOk = true
        return applyText(self, text)
    end

    -- A SIGNED amount, for the figures that can be negative (a craft's profit is a
    -- loss when it sells under cost): the magnitude through SetCopper's own formatter,
    -- after a minus. The formatter refuses a negative, so a loss fell to the muted
    -- glyph — the mark a row with NO price carries — and a losing recipe read exactly
    -- like an unpriced one. The minus carries the sign on every ground and in every
    -- colour vision; a caller on a panel ground may add a hue, a list row keeps its
    -- text colour (Theme's rule L2).
    --
    -- ONE WRITE. It used to write the magnitude through SetCopper and then read the
    -- region back to write it again behind a minus: two writes for every negative
    -- figure, which a table of losses pays per row per scroll (the Ledger composed
    -- its own string to stay under its budget). The figure is composed first.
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
            return false
        end
        self._copperOk = true
        return applyText(self, "-" .. text)
    end

    function region:MoneyMode() return self._moneyMode end

    return region
end

-- ── 21. UI.AttachTooltip — the shared hover ─────────────────────────────────
--
-- Declared here because UI.Button and UI.IconButton both take it at build time.
-- The shape is AuctionTab.lua:1851-1904's, including the two properties that shape
-- earned the hard way: `reasonFn` is a FUNCTION so a greyed control can explain the
-- state it is in rather than the action it cannot perform, and the dismissal is
-- OURS-ONLY (AuctionTab.lua:1883) because the shared GameTooltip may be carrying
-- another addon's content by the time our OnLeave runs.
--
-- THREE REGISTERS, one per slot, each a palette token (Theme.lua, tip.*): the head in
-- the client's gold, the body — what the control does — in white, and the reason in
-- the warn hue, which says "this is why you cannot" in the colour every "!" state
-- line already uses. A hint about what a click does is body, never reason. The
-- literal triples are the floor for a build whose theme did not load.
ctl.TIP_HEAD = { 1, 0.82, 0 }
ctl.TIP_BODY = { 1, 1, 1 }
ctl.TIP_REASON = { 0.878, 0.639, 0.243 }

function ctl.tipColor(token, floor)
    local r, g, b = themeColor(token)
    if r == nil then return floor[1], floor[2], floor[3] end
    return r, g, b
end

-- THE REASON STANDS ALONE IN A TOOLTIP, so it opens on a capital there. The shared
-- reason sentences are written as fragments ("not while you are in combat.") because
-- surfaces splice them after "because"; drawn as the tooltip's own line they read as
-- a lower-case sentence. Raised at the draw, never in the copy: an ASCII letter, a
-- Latin-1 accented one (U+00E0..U+00FE but U+00F7) and a Cyrillic one (U+0430..U+044F,
-- U+0451), which covers every language this addon ships. Anything else, an escape
-- sequence included, is left exactly as it was.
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

local function hideOurTooltip(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        if ok and current ~= nil and current ~= owner then return end
    end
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
-- The five kinds are FILLS AND EDGES, not behaviours: primary carries the accent,
-- danger the danger fill, secondary the raised ground, ghost an outline and no fill,
-- and flat neither — a press that is a row or a word (a nav row, a column head, a
-- tab, a dropdown's row), which shows only the hover ground under the pointer. Nothing
-- about a kind changes what a click does.
--
-- `danger.fill` rather than the `danger` STATE hue: that hue is tuned for a glyph and
-- a word on a dark ground, and text.hi on it was 3.48:1 — a caption under the floor
-- on the one button whose caption matters most (Theme.lua's palette, T-T5).
local BUTTON_FILL = {
    primary = "accent",
    secondary = "bg.active",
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

-- THE EDGE, per kind, at rest and greyed. EVERY CONTROL USED TO BE A 1-PX BOX — nav
-- rows, column heads, tabs, chips and ghost presses all wore the same line.hard
-- outline while the content beside them wore none, so the window read as a wireframe
-- of form fields. Now only a press that stands alone keeps a visible outline (ghost);
-- a filled kind is read by its fill (the primary's edge is its own pressed accent, a
-- secondary's line.hard sits 1.01:1 on its fill and shows only once it greys); flat
-- has none.
--
-- GREYED, every filled kind steps down to `fill.disabled` with `text.disabled` on it
-- (5.01:1, rule L1's resting floor), so a dead press recedes instead of staying the
-- brightest thing on the surface. The primary keeps a muted gold edge, so the slot
-- the next action lands in is still recognisable; a greyed ghost's edge fades to
-- line.soft beside its dimmer caption.
ctl.EDGE = {
    primary = "accent.dim",
    secondary = "line.hard",
    danger = "line.hard",
    ghost = "line.hard",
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

-- THE HOVER GROUND, per kind: a texture on the fill's own layer (BACKGROUND), so the
-- border strips (BORDER), an icon (ARTWORK) and the caption (OVERLAY) all stay above
-- it, shown by the button's own scripts while it is offered. The client's HIGHLIGHT
-- layer would draw OVER the caption.
--
--   ghost, flat   bg.hover, the ground a hovered nav row and list row already take.
--   primary    accent.dim, the palette's pressed accent; accent.text on it is 4.83:1.
--   secondary, danger   text.hi at 8 % over the fill, a lift that keeps the fill's
--              hue (text.hi on the lifted danger fill stays 4.8:1).
--
-- `sublevel` places it inside BACKGROUND. A filled kind's hover is a veil OVER its
-- fill (sublevel 1; the fill is at 0). A ghost has no fill, and its callers mark the
-- SELECTED state with textures of their own on BACKGROUND at the default 0 — the
-- nav rows' accent bar and fill, the tab bar's selection ground, the Dashboard's and
-- the Ledger's range chips, Shopping's list-picker rows — so a ghost's hover goes
-- UNDER them (-1): a selected row under the pointer keeps both marks, and an
-- unselected one, whose marks are hidden or clear, still shows the hover.
local BUTTON_HOVER = {
    primary = { token = "accent.dim", sublevel = 1 },
    secondary = { token = "text.hi", alpha = 0.08, sublevel = 1 },
    danger = { token = "text.hi", alpha = 0.08, sublevel = 1 },
    ghost = { token = "bg.hover", sublevel = -1 },
    flat = { token = "bg.hover", sublevel = -1 },
}

-- Shared by every button rather than built per button: both read the button they
-- run on.
--
-- A BUTTON THAT ANSWERS NO CLICK OFFERS NEITHER THE HOVER NOR THE PRESS. A list's
-- declared-unsortable header is an enabled button with its OnClick taken away, and a
-- ground that lights up under the pointer plus a caption that moves under the press
-- make it the inert-but-clickable-looking control UI/List.lua removes the click to
-- avoid. The offer is read HERE rather than fixed at the build: a click can be bound
-- after the build (the Logistics confirm is) and taken away again (a pooled header
-- re-dressed for a declared-unsortable column), and the pointer is always on a
-- button before it can press it. The press offset is written only when it changes.
local function buttonHoverEnter(self)
    local ok, click = call(self, "GetScript", "OnClick")
    local clickable = ok and click ~= nil
    if self._pressMoves ~= clickable then
        self._pressMoves = clickable
        call(self, "SetPushedTextOffset", clickable and 1 or 0, clickable and -1 or 0)
    end
    local ground = self.hoverTexture
    if ground ~= nil and clickable and self:IsUIEnabled() then call(ground, "Show") end
end

local function buttonHoverLeave(self)
    local ground = self.hoverTexture
    if ground ~= nil then call(ground, "Hide") end
end

local function hoverGround(frame, kind)
    local shape = BUTTON_HOVER[kind]
    if shape == nil then return nil end
    local texture = createTexture(frame, "BACKGROUND")
    if not texture then return nil end
    -- Where a client drew by creation order instead, the order agrees: the hover is
    -- made after the fill and before any mark a caller adds.
    call(texture, "SetDrawLayer", "BACKGROUND", shape.sublevel)
    call(texture, "SetAllPoints", frame)
    paintTexture(texture, shape.token, shape.alpha)
    call(texture, "Hide")
    local wire = type(frame.HookScript) == "function" and "HookScript" or "SetScript"
    call(frame, wire, "OnEnter", buttonHoverEnter)
    call(frame, wire, "OnLeave", buttonHoverLeave)
    return texture
end

local DEFAULT_BUTTON_HEIGHT = 22

-- A press sized to its own word (`opts.fit`): the caption's measured ink plus `lg`
-- on each side, never under the floor. Widths used to be hand-typed per call site,
-- so one caption was 140 wide in Settings and 85 in Auctioning, and "Collect next"
-- sat in 44 units of air each side.
UI.BUTTON_FIT_FLOOR = 64

-- A caption aligned off the centre (`opts.justify`), kept inside the press by the
-- `sm` inset on both sides, plus `opts.captionRight` on the right where something
-- else of the button's own sits there (a dropdown's disclosure mark).
function ctl.placeCaption(frame, region)
    local justify = frame._justify
    if justify ~= "LEFT" and justify ~= "RIGHT" then return false end
    local inset = themeSpace("sm", 4)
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
    -- BEFORE anything is measured or written: a template rung that built brings the
    -- mixin's own `OnShow`/`OnEvent` with it, and both of them re-size the button
    -- Blizzard's way the next time it is shown. See the native-template block above.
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

    -- NO TEMPLATE, NO CAPTION SURFACE — so the button MAKES one, the first time it
    -- has a word to put in it.
    --
    -- `CreateFrame("Button", nil, parent)` with no template has no font string at
    -- all: SimpleButton's `GetFontString` answers nil, `SetText` records the string
    -- and nothing renders it. No call site in this shell passes a template, so every
    -- captioned button in the window drew its fill, its border and no word — the
    -- state the owner's WoW Forever screenshot caught on the title bar's close
    -- control, an empty box where "Close" belongs (2026-09-18).
    --
    -- ON DEMAND rather than at build, because a button's caption may arrive later:
    -- the confirm surfaces swap theirs through `SetCaption` as the action moves
    -- through its stages, and a region made only for the callers that declared one at
    -- build would have left exactly those buttons wordless. Made at most once, and a
    -- button that never carries a word (the nav rows and the scale chips, which hang
    -- their own label) never makes one.
    --
    -- Registered through the client's own `SetFontString` rather than kept privately,
    -- so `SetText`, `GetText`, the tooltip's caption read and the greyed-state repaint
    -- all keep the single route they already had. `_ownCaption` is the degraded arm
    -- for a client that publishes no setter: there the word is written to the region
    -- directly, because the button's own `SetText` renders nothing on its own.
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

    -- Published because the confirm machinery below writes a caption through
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
        -- NO WORD DECLARED MEANS NO WORD DRAWN, and the clear goes through the same
        -- single sink the write does. A button that ALREADY carries a caption and is
        -- then told it has none — `SetCaption(nil)` on the close control, once the
        -- ladder turned out to have built Blizzard's own X glyph — used to return
        -- here with the old string still rendered, which is how "Close" came to be
        -- drawn across that glyph. A button that never had a caption region is
        -- untouched: nothing is created just to clear it.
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

    -- The reason as a STRING, resolved now. Handed to the tooltip as a function so
    -- the hover reads the state the player is in rather than the one they were in
    -- when the button was built.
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
            -- Greyed under the pointer: the hover ground goes with the offer.
            if self.hoverTexture ~= nil then call(self.hoverTexture, "Hide") end
        end
        -- A NATIVE button greys itself: every Blizzard button template ships a
        -- disabled font and disabled textures that `Disable` above already swapped in.
        -- Painting this theme's greys over that repaints a state the client has
        -- already drawn, in a colour its art was not made for.
        if self._native then return enabled end
        if self.caption then
            paintText(self.caption, enabled and self._textToken or ctl.OFF_TEXT)
        end
        -- Marks drawn from the palette (a stepper's minus and plus, a dropdown's
        -- disclosure) are the caption's ink and grey with it.
        local marks = self._marks
        if marks ~= nil then
            local token = enabled and (self._markToken or self._textToken) or ctl.OFF_TEXT
            for i = 1, #marks do paintTexture(marks[i], token) end
        end
        -- THE GROUND AND THE EDGE FOLLOW THE STATE (ctl.EDGE's note): a greyed
        -- filled press steps down to fill.disabled and its edge to the kind's off
        -- edge, and an offered one takes its kind's own back. Latched, because the
        -- confirm machinery calls this on every stage and a repaint per stage is a
        -- client call bought for nothing.
        if self._groundEnabled ~= enabled then
            self._groundEnabled = enabled
            local fill = BUTTON_FILL[self._kind]
            if self.bgTexture ~= nil and fill ~= nil then
                paintTexture(self.bgTexture, enabled and fill or ctl.OFF_FILL)
            end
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

    -- THE KIND, CHANGED IN PLACE: the fill, the hover ground, the edge and the
    -- caption's ink of another kind, on the same press and the same click. A surface
    -- whose leading action moves (a scan press that is the primary until a cancel
    -- press joins the bar) re-kinds the one button instead of keeping a hidden twin.
    -- Painted for the state the press is in: a greyed press takes the new kind's
    -- greyed look and its own colours back when it is offered again.
    --
    -- Between the FILLED kinds (primary, secondary, danger) only: a ghost or flat
    -- press was built with no ground to repaint and a hover on another sublevel, and
    -- a native press wears its template's art. Those answer false and change nothing.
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
            for i = 1, #marks do paintTexture(marks[i], token) end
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

    -- A GREYED BUTTON SAYS WHY ON HOVER, whoever built it. The client fires no
    -- OnEnter on a disabled button unless it is asked to (AuctionTab.lua's Scan and
    -- Sync buttons learned that first), so every button asks; and a button built
    -- without a tooltip of its own still carries a hover that states its reason while
    -- it is greyed and draws nothing while it is offered. The hover is read through
    -- the namespace and callability-checked: a build that lost it keeps the button.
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

-- A MARK DRAWN FROM THE PALETTE on a press: a flat texture in the caption's ink that
-- greys with it (SetUIEnabled paints `_marks`). The stepper's minus and plus and the
-- dropdown's disclosure are built from these, so none of them needs a font glyph (a
-- hyphen at body size is a short low dash beside its "+") or an art path that may not
-- resolve on a flavor. The caller sizes and anchors it.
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

-- THE DISCLOSURE MARK: a small down-pointing wedge of four flat bars (8, 6, 4, 2
-- units wide, one unit each), centred on one x, at a press's right edge. Answers the
-- bars, top first.
ctl.DISCLOSURE_WIDTHS = { 8, 6, 4, 2 }

function ctl.disclosureMark(button, inset)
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

-- ── 7. UI.IconButton — the same button, one glyph wide ──────────────────────
local DEFAULT_ICON_SIZE = 18

function UI.IconButton(parent, opts)
    opts = options(opts) or {}
    local size = type(opts.size) == "number" and opts.size or DEFAULT_ICON_SIZE
    local frame = UI.Button(parent, {
        kind = opts.kind or "ghost", width = size, height = size, border = opts.border,
        point = opts.point, onClick = opts.onClick,
        tooltipKey = opts.tooltipKey, tooltipFallback = opts.tooltipFallback,
    })
    if not frame then return nil end

    -- The icon is a client atlas path behind a theme token, and a client missing
    -- the entry loses the picture and keeps the button — which is why the label
    -- underneath is the state glyph rather than nothing.
    function frame:SetIcon(id)
        local theme = themeTable()
        local path = nil
        if theme and type(theme.icon) == "function" then
            local ok, resolved = pcall(theme.icon, id)
            if ok and type(resolved) == "string" then path = resolved end
        end
        if path == nil and type(id) == "string" and id:find("\\", 1, true) then
            path = id
        end
        self._icon = path
        if path == nil then return false end
        if not self.iconTexture then
            self.iconTexture = createTexture(self, "ARTWORK")
            if self.iconTexture then
                call(self.iconTexture, "SetAllPoints", self)
            end
        end
        return (call(self.iconTexture, "SetTexture", path))
    end

    if opts.icon ~= nil then frame:SetIcon(opts.icon) end
    return frame
end

-- ONE INK FOR A SET OF ICONS FROM DIFFERENT ART FAMILIES. The nav rows draw client
-- art from four families (an inventory coin, quest marks, gossip glyphs, tracking
-- icons), which at 16 units side by side do not read as one set. Desaturated, then
-- tinted with a palette token (text.mid at rest, text.hi on the selected row), mixed
-- source art reads as one family. Both calls are feature-detected and pcall'd; a
-- client with neither keeps the art's own colours. Latched on the token, so a row
-- repainted on every selection change makes no call when nothing moved. Answers
-- whether a tint landed.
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
-- NATIVE TABS AND THEIR SELECTED STATE. `opts.native` with `opts.tabTemplates` builds
-- each tab off a Blizzard tab template instead of a ghost button. Blizzard's own tab
-- family ships BOTH states as textures — `PanelTabButtonTemplate`
-- (Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.xml:936-966) carries
-- LeftActive/MiddleActive/RightActive over Left/Middle/Right — and toggles between
-- them from `PanelTemplates_SetTab`, which this toolkit does not name and does not
-- need: those textures are on a button WE created, so showing one set and hiding the
-- other is a write into our own frame. A template that published neither set falls
-- back to the bar's own selection ground, which is what every ghost tab has always
-- used.
--
-- TWO FAMILIES, ONE IDLE SET. The Classic family's `PanelTopTabButtonTemplate` is a
-- different template under the same name — Blizzard_SharedXML/Classic/SharedUIPanel
-- Templates.xml:1146-1147 has it inherit `TabButtonTemplate`, the HelpFrame tab — and
-- that one's selected art is `LeftDisabled/MiddleDisabled/RightDisabled`, which the
-- Classic `PanelTemplates_SelectTab` shows (Classic/SharedUIPanelTemplates.lua:
-- 503-523). A painter that knew only the modern names drew neither state there.
--
-- `caption` says whether the set's caption moves with it (see below). Only the modern
-- family's does: the HelpFrame art's body runs from 11 px under the tab's top edge
-- idle and 8 px selected down to its bottom, so its middle is 5.5 px under the tab's
-- centre in both states (Interface\HelpFrame\HelpFrameTab-Inactive/-Active, decoded),
-- and the template's own `BOTTOM, 0, 5` caption, 13 px tall, already sits 4.5 under
-- it. Classic's select arithmetic (+2 idle, -3 selected) would lift it off that.
--
-- `middles` names the pieces whose WIDTH is ours to set (see `fitNativeTabArt`). The
-- modern family pins each middle between its caps with two anchors, so its art follows
-- the button and it names none.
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

-- THE CAPTION MOVES WITH THE ART. Blizzard's select code makes two writes, not one:
-- it swaps the art AND re-anchors the tab's caption for the state it drew
-- (`PanelTemplates_SelectTab`/`_DeselectTab`, Blizzard_SharedXML/Mainline/
-- SharedUIPanelTemplates.lua:598-629). The template's own XML anchor is only where
-- that code starts from — `CENTER, 0, 2`, the idle BOTTOM tab's place — and a top
-- tab's mixin hangs its art from the tab's bottom edge at 75 % of its height, so a
-- caption nobody re-anchored sat 10 px above Blizzard's idle top tab and 6 above its
-- selected one: "the scan shopping auctioning and cancel scan text sits too high on
-- the buttons" (owner, WoW Forever, 2026-09-25).
--
-- So this is that arithmetic, transcribed, over fields the TEMPLATE published on our
-- own button — `isTopTab` (PanelTopTabButtonMixin:OnLoad) and the per-template
-- `selectedTextX/Y` and `deselectedTextX/Y` key values — never over the flavor: +2
-- idle and -3 selected for a bottom tab, and for a top tab the same two mirrored to
-- -8 and -4. Checked against the art itself (`uiframe-tab-*`/`uiframe-activetab-*`,
-- decoded): the body is the atlas above a soft drop shadow, and the top tab's body
-- middle lands at -6 idle and -4 selected — where the caption sat at +2 over both.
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

-- THE ART AS WIDE AS THE TAB. `TabButtonTemplate`, the Classic family's top tab, hangs
-- its pieces in a chain of single anchors at fixed widths — a 16-px cap in the corner,
-- the middle off its right edge, the other cap off the middle's (Classic/SharedUIPanel
-- Templates.xml:972-1036) — and the middle pair is as wide as `PanelTemplates_TabResize`
-- last made it (Classic/SharedUIPanelTemplates.lua:357-419). The template's OnLoad ran
-- that resizer over a button CreateFrame had just built with no caption, so our tab
-- arrived with 0-wide middles: 32 px of caps at the left edge of a tab this toolkit then
-- widens to its word, the caption running off both sides of the art.
--
-- So this is the resizer's own arithmetic over our own textures, never a call to it:
-- the middle pair takes the tab's width less both caps (`2 * Left:GetWidth()`, its
-- `sideWidths`), never under 1, and the hover highlight the tab's whole width. It runs
-- from the tab's OnSizeChanged, because a width arrives from more than one place (the
-- bar's build, then the dock's fit to each caption), and a tab the client sized before
-- that script existed is fitted once at the arming.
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

-- THE THEMED TAB (every tab not wearing Blizzard's art). A tab was a ghost press, a
-- 1-px box like every other control, its selected state the same bg.active block a
-- secondary press wears, so "Queue | Recipes | Materials" read as one more row of
-- buttons and nothing tied the bar to the pane it switches. Now: no box, a flat tab
-- whose caption is text.mid idle and text.hi selected, a 2-unit `select.mark`
-- underline under the selected one, and ONE line.hard rule under the whole bar that
-- the underline sits on.
--
-- THE HOVER IS A LIFT, NOT A BLOCK. With the flat kind's full bg.hover ground, the tab
-- under the pointer was a solid box beside a selected tab that had none, and read as
-- MORE selected than the one that was. A themed tab's hover lifts its word to text.hi
-- and draws a 1-unit text.low line where the underline goes (under it, so the
-- selected tab's gold covers it): the same place as the selection, visibly weaker.
-- A greyed tab offers neither; a greyed selected tab keeps its underline (which pane
-- is showing is still true) over its text.disabled word.
ctl.TAB_FIT_FLOOR = 48

function ctl.tabUnderline(button)
    local mark = createTexture(button, "ARTWORK")
    if not mark then return nil end
    call(mark, "SetHeight", ctl.mark(2))
    call(mark, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
    call(mark, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
    call(mark, "SetColorTexture", 0, 0, 0, 0)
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
            call(button.selection, "SetColorTexture", 0, 0, 0, 0)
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
    local line = createTexture(button, "ARTWORK")
    if line then
        call(line, "SetDrawLayer", "ARTWORK", -1)
        call(line, "SetHeight", 1)
        call(line, "SetPoint", "BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
        call(line, "SetPoint", "BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0)
        paintTexture(line, "text.low")
        call(line, "Hide")
    end
    if button.hoverTexture ~= nil then call(button.hoverTexture, "Hide") end
    button.hoverTexture = line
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
        frame.rule = createTexture(frame, "BORDER")
        if frame.rule then
            paintTexture(frame.rule, "line.hard")
            call(frame.rule, "SetHeight", 1)
            call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            call(frame.rule, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        end
    end

    -- TABS AS WIDE AS THEIR WORDS (`opts.fit`): each themed tab takes its caption's
    -- ink plus `md` each side (never under 48), laid left to right at the bar's gap,
    -- and the bar takes the sum. Re-run on Refresh, since a translation moves every
    -- width, and on SetTabShown. Answers the bar's width. Without `fit` the declared
    -- widths stand and only the places move. A HIDDEN TAB TAKES NO ROOM (Crafting
    -- builds its Gather tab hidden): the shown ones close up, and the bar and its rule
    -- end at the last of them rather than past an empty slot.
    function frame:Layout()
        local pad = themeSpace("md", 8)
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
                    call(button.selection, "SetColorTexture", 0, 0, 0, 0)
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
-- ONE CONTROL FOR EVERY ONE-OF CHOICE: a time range (Ledger, Dashboard, Vendor), a
-- row height, a colour-vision palette, a profession. Three surfaces built the same
-- range picker three ways (fixed 84-wide tab chips, ghost presses sized to their
-- words, ghost presses on a 44 floor), each a row of outlined boxes whose selected
-- one wore the bg.active block a plain secondary press also wears; and Settings
-- offered its exclusive choices as independent check boxes, which invite ticking two.
--
-- A SEGMENTED GROUP: one line.hard outline around the set and a line.soft divider
-- between members, every member as wide as its word plus `md` each side (never under
-- `minWidth`) or all of them `chipWidth` wide. The selected member takes the bg.active
-- ground, its word in text.hi and the `select.mark` underline a selected tab wears;
-- the others stay clear with their word in text.mid, and the hover ground shows under
-- the pointer (under the selected member's ground, so a fresh click keeps both).
--
-- opts: chips = { { id, text = fn | key + fallback | caption = id | untrusted = s,
-- maxBytes } }, selected, onSelect(id), point, height (Theme.control "md"), minWidth
-- (UI.CHIP_MIN_WIDTH), chipWidth. The selection the group is BUILT with is not
-- reported: the caller named it. Methods: Select(id[, quiet]), Selected(), Refresh(),
-- Layout() -> width, SetChipShown(id, shown), Chip(id).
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
            call(chip.selection, "SetColorTexture", 0, 0, 0, 0)
        end
    end
    if chip.mark then
        if chip._chipActive then
            paintTexture(chip.mark, "select.mark")
        else
            call(chip.mark, "SetColorTexture", 0, 0, 0, 0)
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
    local inner = height - 2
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
                    call(chip.selection, "SetColorTexture", 0, 0, 0, 0)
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
            line = createTexture(frame, "BORDER")
            if line == nil then return nil end
            paintTexture(line, "line.soft")
            call(line, "SetWidth", 1)
            call(line, "SetHeight", inner)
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
        local x = 1
        local shown = 0
        for i = 1, #self.order do
            local chip = self.buttons[self.order[i]]
            local ok, visible = call(chip, "IsShown")
            if not ok or visible ~= false then
                if shown > 0 then
                    local line = divider(shown)
                    if line then
                        call(line, "ClearAllPoints")
                        call(line, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -1)
                        call(line, "Show")
                    end
                    x = x + 1
                end
                local width = tonumber(opts.chipWidth)
                if width == nil then
                    local ink = chip.caption and UI.TextWidth(chip.caption, 0) or 0
                    width = math.max(floor, math.ceil(ink + 2 * pad))
                end
                call(chip, "SetWidth", width)
                call(chip, "ClearAllPoints")
                call(chip, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -1)
                x = x + width
                shown = shown + 1
            end
        end
        for i = math.max(shown, 1), #self.dividers do
            call(self.dividers[i], "Hide")
        end
        x = x + 1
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

    frame:Layout()
    -- The same fallback the tab bar keeps: a stored choice this build no longer
    -- offers leaves the first member selected, never a group with none.
    if not frame:Select(opts.selected, true) then frame:Select(frame.order[1], true) end
    return frame
end

-- ── 11. UI.CheckBox ─────────────────────────────────────────────────────────
--
-- OUR flag is the source of truth and the client's checked state is MIRRORED from
-- it, rather than the other way round: CheckButton's own setter is not on every
-- client shape this addon supports, and a widget whose reading depends on an
-- optional method answers nil on the clients that lack it.
-- The client's own check mark, the art every Blizzard check box draws. The ok
-- state's text glyph, "+", is the fallback for a frame that cannot make a texture:
-- as the only mark it read as the Scale stepper's "+" two rows up in Settings.
local CHECK_ART = "Interface\\Buttons\\UI-CheckBox-Check"

-- ── 11b. The check ROW — a box and its words as one press ───────────────────
--
-- `UI.CheckBox(parent, { row = true, ... })`. THE WORDS ARE PART OF THE CONTROL. The
-- plain box hangs its caption outside its own frame, so a click on the words did
-- nothing: Warehouse's "This character only" and Auctioning's "Never post below the
-- vendor price" each placed a separate, inert label beside an empty-captioned box,
-- while Settings wrapped every box in a row-high press of its own (UI/Window.lua's
-- checkControl). This is that press, moved into the kit: a row-high flat press that
-- carries the box (drawn at UI.CHECK_BOX_SIZE, mouse off) and the caption, so a click
-- anywhere on the row ticks it, the hover ground lights the whole row, and nothing
-- sits outside the frame that owns it.
--
-- opts: key + fallback | text (a resolver) | untrusted, checked, onToggle(checked),
-- point, width (or `fit`), height (Theme.control "md"), boxSize, font ("body"),
-- color ("text.hi"). The row is a UI.Button, so SetReason greys it and says why;
-- `row.box` is the box, `row.text` the caption region, and the row answers
-- SetChecked, GetChecked, SetKey, SetWords, Refresh and Measure.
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
    -- and the gap again.
    function row:Measure()
        local caption = self.caption and UI.TextWidth(self.caption, 0) or 0
        return math.ceil(boxSize + gap + caption + gap)
    end

    -- Greyed, the box fades with the words, so a box that cannot be changed does not
    -- look as live as one that can.
    local setEnabled = row.SetUIEnabled
    function row:SetUIEnabled(enabled)
        local result = setEnabled(self, enabled)
        if self.box then call(self.box, "SetAlpha", result and 1 or 0.5) end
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
    frame.borderArm = applyThemeBorder(frame, "line.hard")
    frame.check = createTexture(frame, "ARTWORK")
    if frame.check then
        call(frame.check, "SetAllPoints", frame)
        call(frame.check, "SetTexture", CHECK_ART)
        call(frame.check, "Hide")
    end
    frame.mark = UI.Label(frame, {
        font = "body", color = "accent",
        point = { "CENTER", frame, "CENTER", 0, 0 },
    })
    frame.text = UI.Label(frame, {
        key = opts.key, fallback = opts.fallback, font = "body", color = "text.hi",
        point = { "LEFT", frame, "RIGHT", themeSpace("sm", 4), 0 },
    })

    -- CAPTURED BEFORE THE OVERRIDE, and that is not a style choice: our SetChecked
    -- takes the client's name, so calling `self:SetChecked(...)` from inside it
    -- would recurse until the stack ran out. The client's setter is a MIRROR of our
    -- flag here, never the reading — CheckButton's own accessor is not on every
    -- client shape this addon loads on, and a widget whose state depends on an
    -- optional method answers nil wherever it is missing.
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
-- Escape clears FOCUS without closing the window: the focused box takes the key and
-- its OnEscapePressed drops the focus. SetPropagateKeyboardInput is deliberately NOT
-- called. False is already every frame's default, and since 10.1.5 insecure code may
-- not call it in combat — a section built mid-fight would earn ADDON_ACTION_BLOCKED,
-- which no pcall catches, for a call that changed nothing.
--
-- THE FOCUSED FIELD SAYS SO. A box kept its line.hard edge while the player typed in
-- it, so on a surface with two or three fields (Shopping's quantity and max price,
-- the Auctioning editor, the Warehouse rule) nothing said where the keys were going.
-- The focused box's edge is `line.focus` and goes back to line.hard when it lets go.
-- The gain and the loss are HOOKED, so a caller's own focus handler keeps running; a
-- caller that REPLACES the loss handler with SetScript has its replacement found and
-- the un-light hooked again the next time the box lights (ctl.keepUnlightHook); and
-- the box that lights also puts out whichever box was lit before it, and a box that
-- hides puts itself out — the edge can never stay lit on two boxes, nor on one that
-- let go.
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

-- A CALLER'S SetScript CANNOT LEAVE THE EDGE LIT. SetScript drops every hook on the
-- script it replaces, so a surface that sets its own OnEditFocusLost after the build
-- (Auctioning's price box and its rules' money boxes commit there) took the un-light
-- with it, and the box kept its gold edge after Enter committed the price. Each time
-- the box lights, the handler the client answers for the loss is compared with the
-- one recorded when the un-light was last hooked; a different one means the hook was
-- dropped, so it is hooked again and the new handler recorded. One comparison per
-- focus, and nothing is built while the handler is the one we left.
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
    local inset = themeSpace("sm", 4)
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
-- No field set OnTabPressed, so Tab did nothing on a surface with several fields:
-- Shopping's quantity and max price, the Auctioning editor, the Warehouse rule. This
-- chains a list of edit boxes in reading order: Tab moves the focus to the next box
-- that is shown and enabled, Shift-Tab (where the client publishes IsShiftKeyDown) to
-- the one before, wrapping at both ends. Hooked, like the focus edge, so a box's own
-- Tab handler keeps running. Answers how many boxes were chained.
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

-- ── 13. UI.SearchBox ────────────────────────────────────────────────────────
--
-- An edit box, a magnifier, and a debounce. THREE properties, and the third is the
-- product boundary:
--
--   * ONE timer in flight. A keystroke while a debounce is pending re-reads the
--     text when that timer fires rather than arming a second one, so holding a key
--     down cannot queue thirty callbacks.
--   * A SHIFT-CLICKED ITEM LINK reduces to the item's NAME. The client inserts the
--     whole hyperlink into the focused edit box, and a filter matching
--     "|cff...|Hitem:2589|h[Linen Cloth]|h|r" matches nothing at all.
--   * IT ISSUES NO QUERY. This filters rows already in the list. The arbitration
--     rules that govern a real auction-house search live with the surfaces that
--     own one.
UI.SEARCH_DEBOUNCE_SECONDS = 0.18

-- FrameXML's own search glyph. DOCUMENTED rather than verified per flavor, like
-- every path in Theme.icon: a client that does not resolve it draws nothing and the
-- box still takes text, which is the only degradation an icon can honestly have.
local SEARCH_ICON = "Interface\\Common\\UI-Searchbox-Icon"

-- The item NAME out of a client hyperlink, or the string unchanged. `%b[]` would
-- balance brackets in a name that contains one, but item names cannot, and the
-- lazy capture keeps a trailing "|h|r" out of the result.
local function reduceItemLink(text)
    if type(text) ~= "string" then return "" end
    local name = text:match("|Hitem:.-|h%[(.-)%]|h")
    if name then return name end
    return text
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

    -- The magnifier is the CLIENT's own file, and a client that does not ship it
    -- draws nothing: an ASCII stand-in would put a character in the corner of the
    -- box that reads as content the player typed.
    box.icon = createTexture(box, "OVERLAY")
    if box.icon then
        local inset = themeSpace("sm", 4)
        call(box.icon, "SetTexture", SEARCH_ICON)
        call(box.icon, "SetWidth", DEFAULT_ICON_SIZE)
        call(box.icon, "SetHeight", DEFAULT_ICON_SIZE)
        call(box.icon, "SetPoint", "RIGHT", box, "RIGHT", -inset, 0)
        -- Both the hint and the typed query stop short of the magnifier: the hint's
        -- right edge is the glyph's left, and the text insets keep what the player
        -- types from running under it.
        if box.placeholder then
            call(box.placeholder, "ClearAllPoints")
            call(box.placeholder, "SetPoint", "LEFT", box, "LEFT", inset, 0)
            call(box.placeholder, "SetPoint", "RIGHT", box.icon, "LEFT", -themeSpace("xs", 2), 0)
        end
        call(box, "SetTextInsets", inset, DEFAULT_ICON_SIZE + 2 * inset, 0, 0)
    end

    -- THE HINT FITS ITS BOX OR STEPS DOWN TO ONE WORD (the states lane's handoff). The
    -- shipped sentence needs 243 units at a 1.4x text scale and 262 in German, and the
    -- section header's box is 220 wide with 194 of them for the hint: the hint was cut
    -- mid-word. Where the sentence does not fit, the box shows "Search" and carries
    -- the sentence on its hover. Only the shipped hint is fitted: a surface that set
    -- its own words (a resolver of its own, or a placeholderKey) keeps them as they are.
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
        local inset = themeSpace("sm", 4)
        local room = width - 2 * inset
        if self.icon then room = room - DEFAULT_ICON_SIZE - themeSpace("xs", 2) end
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
    call(box, "SetScript", "OnEnterPressed", function(self)
        if type(opts.onEnter) == "function" then pcall(opts.onEnter, self:Query()) end
    end)

    return box
end

-- ── 14. UI.Dropdown ─────────────────────────────────────────────────────────
--
-- A field plus a pooled popup list, and deliberately NOT UIDropDownMenu: Blizzard's
-- implementation is a global-state singleton every addon in the session shares, so
-- opening one is a taint vector into whatever else touched it last.
--
-- AN INPUT, NOT A PRESS. It was a secondary press with a centred caption and nothing
-- else, so Auctioning's "Medium" and Warehouse's "Fill bags from bank" read exactly
-- like the action presses beside them, and its popup was a stack of outlined ghost
-- presses with nothing marking the current choice. Now the closed control wears an
-- edit box's ground and edge with its word left-aligned and a disclosure mark (a
-- wedge drawn from the palette, so no font glyph and no art path) at its right; the
-- popup's rows are borderless, a regular row high, with the hover ground under the
-- pointer and the current choice marked by the accent leading bar and the bg.active
-- ground a selected nav row wears.
--
-- ITEMS CAN CHANGE. A list fixed at the build is why Crafting and the Dashboard each
-- hand-rolled their own picker (a profession list and a character list both change at
-- run time). SetItems replaces the list: the row pool GROWS ONCE and is reused, never
-- rebuilt (WoW frees no frame), and an item's word can be a client or off-disk string
-- (`untrusted`), which goes the one sanitized route.
--
-- A LAYER ABOVE THE PAGE. The list is drawn on bg.row with a line.hard edge and a
-- 45 % black shadow under its lower-right edges, the look the Dashboard's own picker
-- took first: on bg.panel it was the same ground as the panels it covered, and read
-- as one more panel of the page rather than as something open over it.
--
-- A LONG LIST SCROLLS INSIDE ITS OWN BOX. Every item used to get a row, so fifty
-- characters made a list a thousand units tall that ran off the screen's foot. At
-- most UI.DROPDOWN_MAX_ROWS rows are shown (fewer where the screen under the field
-- has less room, never under UI.DROPDOWN_MIN_ROWS); the wheel moves the rest through
-- them UI.DROPDOWN_WHEEL_ROWS at a time and a scrollbar says there is more. The pool
-- holds only the rows shown, so a list of any length builds a dozen frames. The list
-- opens with the current choice in view.
--
-- A CLICK ANYWHERE ELSE CLOSES IT. One transparent catcher (shared by every dropdown,
-- built on first use) covers the screen under the open list, and a press on it closes
-- the list: it used to stand open over the page until its own field was clicked
-- again. Opening a second dropdown closes the first.
--
-- opts: items = { { id, key + fallback | caption = id | text = fn | untrusted = s,
-- maxBytes } }, selected, onSelect(id), width (140), popupWidth, popupMaxWidth, height
-- (Theme.control "md"), point, dynamic (may be built, or emptied, with no items),
-- emptyText (a resolver for the word shown while no item is offered), maxRows.
-- Methods: Selected(), Select(id[, quiet]), SetItems(items[, selectedId]) -> count,
-- ItemCount(), IsOpen(), Open(), Close(), Toggle(), Refresh(), PopupSide() ("right" or
-- "left": which way the list opened, toward the room the window leaves it),
-- VisibleRows(), ScrollOffset(), ScrollTo(firstItem - 1).
UI.DROPDOWN_MAX_ROWS = 12
UI.DROPDOWN_MIN_ROWS = 4
UI.DROPDOWN_WHEEL_ROWS = 3

-- The catcher under an open list (see above). Parented to UIParent and as large,
-- shown only while a list is open, and it names no global.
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
    local rowHeight = themeRow("regular", 20)
    local inset = themeSpace("md", 8)
    local wedge = ctl.DISCLOSURE_WIDTHS[1]

    local frame = UI.Button(parent, {
        kind = "flat", justify = "LEFT", captionLeft = inset,
        captionRight = wedge + inset, textColor = "text.hi",
        width = width, height = opts.height or ctl.control("md", 22),
        point = opts.point,
        onClick = function(self) self:Toggle() end,
    })
    if not frame then return nil end
    frame.items = items
    -- The field: an edit box's ground under the hover (sublevel -2, the hover is -1)
    -- and its edge, which fades to line.soft while the field is greyed.
    frame.field = createTexture(frame, "BACKGROUND")
    if frame.field then
        call(frame.field, "SetDrawLayer", "BACKGROUND", -2)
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
        width = popupWidth, height = rowHeight * math.max(frame._visible, 1) + 2,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -1 },
        bg = "bg.row", border = "line.hard", strata = "DIALOG",
    })
    frame.popup = popup
    if popup then
        call(popup, "Hide")
        popup.rows = {}
        -- A level the shadow and the catcher can both sit under.
        local okLevel, level = call(popup, "GetFrameLevel")
        if not okLevel or type(level) ~= "number" or level < 3 then
            call(popup, "SetFrameLevel", 3)
            level = 3
        end
        -- The shadow: a sibling one level down, 3 units right and down of the list,
        -- shown and hidden with it.
        local shadow = UI.Frame(frame, { strata = "DIALOG", level = level - 1 })
        if shadow then
            shadow.ground = createTexture(shadow, "BACKGROUND")
            if shadow.ground then
                call(shadow.ground, "SetAllPoints", shadow)
                paintTexture(shadow.ground, "shadow")
            end
            call(shadow, "SetPoint", "TOPLEFT", popup, "TOPLEFT", 3, -3)
            call(shadow, "SetPoint", "BOTTOMRIGHT", popup, "BOTTOMRIGHT", 3, -3)
            call(shadow, "Hide")
            popup.shadow = shadow
        end
    end

    local placePopup
    frame._popupSide = "right"

    -- The rows' width: the list's, less its two edges and the scrollbar's band while
    -- there is more than it shows.
    local function rowWidth(self, wide)
        local band = (#self.items > self._visible) and (UI.SCROLLBAR_WIDTH or 12) or 0
        return (wide or self._popupWidth or popupWidth) - 2 - band
    end

    local function ensureRow(index)
        local row = popup.rows[index]
        if row ~= nil then return row end
        row = UI.Button(popup, {
            kind = "flat", justify = "LEFT", captionLeft = inset, textColor = "text.hi",
            width = rowWidth(frame), height = rowHeight,
            point = { "TOPLEFT", popup, "TOPLEFT", 1, -1 - (index - 1) * rowHeight },
            onClick = function(self)
                frame:Select(self._itemId)
                frame:Close()
            end,
        })
        if row == nil then return nil end
        -- The current choice's marks: the selected nav row's own pair, the bg.active
        -- ground over the hover and the accent bar at the leading edge.
        row.selection = createTexture(row, "BACKGROUND")
        if row.selection then
            call(row.selection, "SetAllPoints", row)
            paintTexture(row.selection, "bg.active")
            call(row.selection, "Hide")
        end
        row.mark = createTexture(row, "ARTWORK")
        if row.mark then
            call(row.mark, "SetWidth", ctl.mark(2))
            call(row.mark, "SetPoint", "TOPLEFT", row, "TOPLEFT", 0, 0)
            call(row.mark, "SetPoint", "BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
            paintTexture(row.mark, "select.mark")
            call(row.mark, "Hide")
        end
        popup.rows[index] = row
        -- A HANDLE as well as the pool entry, so the derived frame walk reaches it.
        popup["row" .. index] = row
        return row
    end

    local function markRows(self)
        if not popup then return end
        for i = 1, #popup.rows do
            local row = popup.rows[i]
            local current = i <= self._visible and row._itemId == self._selectedId
            if row.selection then call(row.selection, current and "Show" or "Hide") end
            if row.mark then call(row.mark, current and "Show" or "Hide") end
        end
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
        for i = 1, visible do
            local row = ensureRow(i)
            local spec = self.items[self._first + i]
            if row and spec then
                row._itemId = spec.id
                ctl.itemWords(row, spec)
                call(row, "Show")
            end
        end
        for i = visible + 1, #popup.rows do
            popup.rows[i]._itemId = nil
            call(popup.rows[i], "Hide")
        end
        call(popup, "SetHeight", rowHeight * math.max(visible, 1) + 2)
        local bar = popup.scrollBar
        if bar == nil and count > visible and type(UI.ScrollBar) == "function" then
            bar = UI.ScrollBar(popup, {
                point = { { "TOPRIGHT", popup, "TOPRIGHT", -1, -1 },
                    { "BOTTOMRIGHT", popup, "BOTTOMRIGHT", -1, 1 } },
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

    -- THE LIST OPENS TOWARD THE ROOM. It hung from the field's left edge and grew
    -- right, so a widened list under a field at a window's right edge (the Dashboard's
    -- scope picker, Auctioning's Duration in the dock) ran past the window and, wide
    -- enough, off the screen. Measured as it opens, where the client answers: it grows
    -- right when its width fits right of the field's left edge, else left from the
    -- field's right edge when that fits; where neither does it takes the side with
    -- more room, cut to that room (never under the field's own width; the rows' words
    -- are cut short inside them). A client that cannot be measured keeps the right.
    function placePopup(self)
        local want = self._wantWidth or popupWidth
        local side, wide = ctl.dropdownSide(self, want, popupWidth)
        applyWidth(self, wide)
        if side == self._popupSide then return end
        self._popupSide = side
        call(popup, "ClearAllPoints")
        if side == "left" then
            call(popup, "SetPoint", "TOPRIGHT", self, "BOTTOMRIGHT", 0, -1)
        else
            call(popup, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -1)
        end
    end

    local function bindRows(self)
        if not popup then return end
        local count = #self.items
        self._visible = math.min(count, self._rowCap or maxRows)
        -- THE LIST IS AS WIDE AS ITS LONGEST WORD, up to `popupMaxWidth` (twice the
        -- field, never under 320): the field truncates a long name, and the list is
        -- where the player reads the whole of each choice before taking one (a
        -- character's two-part WoW Forever name, a long profession, a translation).
        -- Every item is measured, the ones scrolled out of view too, through the
        -- first row before the shown rows are bound: a list that widened as a longer
        -- name scrolled into it would move under the pointer.
        local widest = popupWidth
        local function measure(row)
            local ink = row and row.caption and UI.TextWidth(row.caption, 0) or 0
            local need = math.ceil(ink + 2 * inset + 2)
            if need > widest then widest = need end
        end
        if count > self._visible then
            local probe = ensureRow(1)
            if probe then
                for i = 1, count do
                    ctl.itemWords(probe, self.items[i])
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
    -- with none shows `emptyText`. The caller is driving, so nothing is reported.
    function frame:SetItems(list, selectedId)
        self.items = ctl.dropdownItems(list)
        bindRows(self)
        local want = selectedId
        if want == nil then want = self._selectedId end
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
        return #self.items
    end

    function frame:IsOpen()
        if not self.popup then return false end
        local ok, shown = call(self.popup, "IsShown")
        return ok and shown == true
    end

    -- The list, its shadow and the catcher go together, whichever way the list went
    -- (a press on a row, the field, the catcher, or the field's own window hiding).
    local function standDown(self)
        if popup and popup.shadow then call(popup.shadow, "Hide") end
        if ctl.openDropdown == self then
            ctl.openDropdown = nil
            if ctl.catcher ~= nil then call(ctl.catcher, "Hide") end
        end
    end

    function frame:Close()
        if not self.popup then return false end
        standDown(self)
        return (call(self.popup, "Hide"))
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
        local first = self._first
        for i = 1, #self.items do
            if self.items[i].id == self._selectedId then
                if i <= first or i > first + visible then
                    first = i - math.ceil(visible / 2)
                end
                break
            end
        end
        if cap ~= self._rowCap or visible ~= self._visible then
            self._rowCap, self._first = cap, first
            bindRows(self)
        elseif not self:ScrollTo(first) then
            markRows(self)
        end
        placePopup(self)
        local shown = call(self.popup, "Show")
        if shown then
            if popup.shadow then call(popup.shadow, "Show") end
            ctl.openDropdown = self
            local catcher = ctl.dropCatcher()
            if catcher then
                -- Under the shadow, which is under the list.
                local okLevel, level = call(self.popup, "GetFrameLevel")
                if okLevel and type(level) == "number" and level >= 3 then
                    call(catcher, "SetFrameLevel", level - 2)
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
    -- its shadow and the catcher along: the catcher is the screen's child, and left
    -- up it would swallow the next click anywhere.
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

-- ── 15. UI.ProgressBar ──────────────────────────────────────────────────────
--
-- StatusBar where the client knows the type, a plain frame with a fill texture
-- where it does not — CreateFrame RAISES on an unknown type, which is the only
-- shape "this client has no status bar" can take.
--
-- A NON-FINITE OR OUT-OF-RANGE PAIR RENDERS AN INDETERMINATE TRACK rather than a
-- clamped number: a bar that shows 100% because it was handed a nan is a bar that
-- lies, and the one thing a progress bar owes the player is that the fill means
-- something.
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
    -- The track is the theme's bar.track, a graphic at 3:1 on the grounds a bar stands
    -- on, so the share still to read shows where the bar ends (cleanup core-5: bg.row
    -- sat at 1.10:1 on the panel and the dock's scan bar read as a stub).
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

    -- The first pair is always READ, a missing one included. The latch compares with
    -- the last pair, and a fresh bar's nil/nil matched a bar handed no pair at all:
    -- it called itself determinate and drew whatever track it was built with, which
    -- once the track became a visible graphic (bar.track) read as a scan at 0% on a
    -- working view that has no count (cleanup core-5). It draws the quiet track now.
    frame._done = frame
    frame:SetProgress(opts.done, opts.total)
    return frame
end

-- ── 16. UI.Divider ──────────────────────────────────────────────────────────
function UI.Divider(parent, opts)
    opts = options(opts) or {}
    local texture = createTexture(parent, "OVERLAY")
    if not texture then return nil end
    paintTexture(texture, opts.color or "line.soft")
    local inset = type(opts.inset) == "number" and opts.inset or 0
    local thickness = type(opts.thickness) == "number" and opts.thickness or 1
    if opts.orientation == "V" then
        call(texture, "SetWidth", thickness)
        call(texture, "SetPoint", "TOP", parent, "TOP", 0, -inset)
        call(texture, "SetPoint", "BOTTOM", parent, "BOTTOM", 0, inset)
    else
        call(texture, "SetHeight", thickness)
        call(texture, "SetPoint", "LEFT", parent, "LEFT", inset, 0)
        call(texture, "SetPoint", "RIGHT", parent, "RIGHT", -inset, 0)
    end
    anchor(texture, opts.point)
    return texture
end

-- Its own scope: Lua 5.1 allows 200 active locals in one chunk and this file's main
-- chunk sits near that limit, so a section whose locals nothing after it reads keeps
-- them inside a do-block. Its UI.* functions stay public.
do
-- ── 17. UI.Badge — the state pill ───────────────────────────────────────────
--
-- Glyph, then colour, then a short word: state is never carried by hue alone, and
-- the glyph is the half that survives greyscale, every dichromacy, and a client
-- whose font lost the texture escape.
--
-- WHERE THE WORD TAKES THE HUE (rule L2, Theme.lua's palette). `opts.wordColor`:
-- "state" (the default) paints the word in the state's colour, which every state
-- clears 4.5:1 for on a panel or window ground; "text" paints it text.hi and leaves
-- the hue to the glyph alone — the shape a list row needs, because `danger` on a row
-- ground is 4.33:1, legible as a glyph and not as small text.
--
-- THE GLYPH SITS IN A FIXED SLOT (UI.BADGE_GLYPH_SLOT), centred, one type step above
-- the word. The marks are ASCII and their advances differ ('!' is half as wide as
-- '+'), so a word anchored to the glyph's own edge started at a different x on every
-- row of a status column, and at the small step the marks read as punctuation ("+
-- sold" as a plus sign). In the slot every word in a column starts at one x and the
-- mark reads as a mark. The slot starts at the badge's own edge (the cell around it
-- already carries the column gap), so a 14-wide glyph-only badge (a nav row's, a
-- list's blank mark) holds it whole.
--
-- ONE STATUS VOCABULARY (UI.STATUS_IDS): the row states every list shares — ready,
-- queued, waiting, blocked, attention, done, skipped — each ONE tone and ONE word, so
-- "blocked" is the same amber '!' on every surface, and a row that is only waiting
-- for a closed bank or mailbox reads "waiting" in the info register rather than as a
-- fault. `SetStatus(id, reason)` takes the id and an optional reason, drawn after the
-- word in text.mid ("! Blocked · bank closed"); `SetState(state, key, fallback)`
-- remains the free form for anything the vocabulary does not name. `SetCount(n)`
-- draws a count after the mark, glyph first (a nav row's "! 2").
UI.BADGE_GLYPH_SLOT = 12

-- One function per word, the literal key beside its fallback where the locale
-- scanner reads the pair; resolved at call time (rule 4). A status word is a label:
-- capitalised, no full stop.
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
    done = { state = "ok", word = function() return label("UI_STATUS_DONE", "Done") end },
    skipped = { state = "muted",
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
    -- THE WORD STOPS AT THE BADGE'S EDGE where the badge has one (`_bounded`). It was
    -- one anchor and its own width, so a word longer than its cell ran on over the
    -- next column: German's "als Nächstes · bereit 2/5" was 8.6 units into the cell
    -- beside it. A word with nothing after it is pinned on both edges and the client
    -- cuts it with its ellipsis, whoever wrote it (a caller that writes `badge.text`
    -- itself is bounded too). A word with a count or a reason after it keeps its own
    -- width, because they anchor to its end, unless it alone is wider than the badge:
    -- then it is cut the same way and they stand down, having no room left.
    local function wordCut(self, word, tailed)
        if not self._bounded or self.text == nil then return false end
        local ok, width = call(self, "GetWidth")
        if not ok or type(width) ~= "number" or width ~= width or width <= 0 then
            width = self._baseWidth
        end
        -- The room the word has: the badge less the glyph's slot and the gap after
        -- it, to the badge's own edge (a list cell's edge is its column's, and the
        -- column gap follows it: an inset there cut a word the gap had room for). A
        -- badge that is only its mark (a nav row's 14, a list's blank mark) has none,
        -- and its word region keeps its one anchor.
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

    function frame:SetState(state, key, fallback)
        if self._status == nil and self._state == state and self._key == key then
            if key == nil then
                -- NO WORD MEANS NO WORD, whoever wrote the one standing there. A
                -- caller may write `badge.text` itself after a keyless SetState (a
                -- list cell's word from its provider), and this latch watches only
                -- its own arguments: a muted row recycled to a blank muted row
                -- returned here and kept the last row's word. Read off the region,
                -- so a badge that is already blank still costs no write.
                if hasText(self.text) then
                    self.text:Clear()
                    if self._bounded or self.count or self.reason then placeTail(self) end
                end
                return true
            end
            -- A locale may have arrived since; the word re-resolves, the colour
            -- does not need to.
            if self.text then self.text:SetKey(key, fallback) end
            return true
        end
        local hadStatus = self._status ~= nil
        self._status, self._statusReason = nil, nil
        self._state, self._key = state, key
        if self.glyph then applyText(self.glyph, stateGlyph(state)) end
        if self.text then
            -- A badge given no word CLEARS its word region and leaves it shown. An
            -- empty FontString draws nothing, and a caller that writes its own word
            -- afterwards (the Tasks State column: SetState, then text:SetResolver)
            -- must find it visible: Label:SetResolver re-shows only a region an
            -- untrusted refusal hid, so a Hide here hid that word for good.
            if key == nil then
                self.text:Clear()
                call(self.text, "Show")
            else
                call(self.text, "Show")
                self.text:SetKey(key, fallback)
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
        self._state, self._key = entry.state, nil
        if self.glyph then applyText(self.glyph, stateGlyph(entry.state)) end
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

    -- A count after the word (or after the mark when there is none), text.mid: a
    -- nav row's "! 2". nil clears it.
    --
    -- text.mid AND NOT THE STATE'S HUE (rule L2): the count is small text on a row
    -- that is selected or hovered half the time, and `danger` on bg.active is 3.29:1
    -- and `info` 3.89:1, under the 4.5:1 a figure needs. The mark beside it carries
    -- the hue; text.mid is 5.57:1 on that ground.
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
-- The cell appears in eight of the twelve wireframes, so a convention it omits is
-- omitted from every list in the product. TSM offers all three; so do we, each
-- feature-detected and pcall'd, and each degrading to "the row still selects":
--
--   click  — HandleModifiedItemClick(link): shift inserts the link, ctrl dresses.
--            Absent or refusing, the click is plain row selection.
--   hover  — GameTooltip:SetHyperlink(link), or SetItemByID(id) where the link is
--            not known yet, behind the ours-only dismissal.
--   search — UI.SearchBox takes the link the client inserts and reduces it.
--
-- opts.interactive = false turns all three off, for cells inside a dropdown popup
-- where a click must SELECT rather than link.
--
-- THE ASYNC HALF. GetItemInfo answers nil for an item the client has not cached,
-- and the cell then renders the name the caller holds for it (else the caller's
-- placeholder, else the id) and waits for the client to say the data arrived. BOTH event spellings are registered, each in its own pcall, because
-- RegisterEvent RAISES on an event the client does not publish and the two clients
-- disagree about which name they have. Neither registering means no retry: the
-- placeholder stands until the next Invalidate. There is no poll and no spinner.
local ITEM_DATA_EVENTS = { "ITEM_DATA_LOAD_RESULT", "GET_ITEM_INFO_RECEIVED" }

local itemWatcher = nil
local itemWaiters = nil

-- THE NAMESPACE'S TYPE before its first index, at all three readers below. `_G.C_Item
-- and _G.C_Item.Member` short-circuits on nil and false alone, so a co-resident addon
-- that left a function, a number or a boolean there raised on the index — one
-- expression before the pcall meant to contain it.
--
-- NAMESPACED FIRST, bare global as the fallback, which the icon reader had backwards.
-- The bare `GetItemIcon`, `GetItemInfo` and `GetItemQualityColor` globals are aliases
-- created by Blizzard_DeprecatedItemScript behind the loadDeprecationFallbacks CVar,
-- and that addon's own TOC says the shims retire at the next expansion; Names.lua
-- states the whole hazard at length. Both arms answer while the shim exists, so the
-- reversed order rendered nothing wrong — it was simply the one accessor in the tree
-- pointing at the half that goes away.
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

-- The waiting set is bounded, because it is the one structure here that a caller
-- can grow without bound: a list bound to ten thousand uncached items would hold a
-- reference to every cell that ever showed one. At the cap the whole set is
-- dropped, which is the documented no-retry state — the placeholder stands until
-- the next Invalidate — rather than a slow leak nobody can see. The watcher's memory
-- of the ids the client refused to load is bounded by the same cap.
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
        -- A FAILED load (both events carry success = false for an id the client
        -- cannot load) wakes no waiter, and the id is not asked for again. A waiter
        -- woken by the refusal repainted, asked again, was refused again, and an open
        -- Ledger refreshed every second for as long as it stayed open. A client that
        -- sends no second argument is read as a load, as before.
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

-- opts.mouse = false keeps the cell off the mouse altogether: a list row owns the
-- mouse (A8-4), and a client Button takes it by default, so a cell sitting over the
-- row ate the row's selection click, its double-click and its tooltip. The row
-- shows the tooltip and routes the modified click itself.
--
-- THE ICON'S SLOT (cleanup core-4). opts.iconSlot = "keep", the default, holds the
-- icon's room whether or not an icon shows: a list column or a card's rows may mix
-- rows with an icon and rows without (a task list's titles beside the player's own
-- items, an invoice sale beside a purchase), and every name in one column starts at
-- one x. "fit" gives the room back while no icon shows, for a cell that stands alone
-- (an action bar's context) or a column whose owner knows none of its rows shows one:
-- the name starts at the cell's own edge, under its column's head, rather than 20
-- units in beside an empty slot. `cell:SetIconSlot(mode)` moves it later, and
-- `cell:NameInset()` / `cell:ShowsIcon()` answer where the name starts and why.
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
                paintText(self.text, "text.hi")
                return false
            end
            local text = nil
            if self._placeholder ~= nil then
                local ok, words = pcall(self._placeholder, id)
                if ok and type(words) == "string" then text = words end
            end
            applyText(self.text, text or ("%d"):format(id))
            paintText(self.text, "text.low")
            return false
        end
        applyText(self.text, name)
        local qualityColour = itemApi("GetItemQualityColor") or _G.GetItemQualityColor
        if self._quality and self._itemQuality ~= nil
            and type(qualityColour) == "function" then
            local ok, r, g, b = pcall(qualityColour, self._itemQuality)
            if ok and type(r) == "number" then
                call(self.text, "SetTextColor", r, g, b, 1)
            end
        else
            paintText(self.text, "text.hi")
        end
        return true
    end

    -- Latched on the id: rebinding a recycled row to the same item costs one
    -- comparison, which is what a ten-thousand-row scroll needs it to cost.
    --
    -- `name` is what the caller already knows the item as, OFF DISK (a ledger row's
    -- stored name), so it takes the sanitized path. It is what the cell shows for an
    -- item it has no id for at all — a sale booked from a mailbox invoice names its
    -- item and carries no id (Mail.lua), and a cell that took the id alone drew
    -- those rows blank — and, until the client's data arrives, for one it has not
    -- cached. A link carries its name between its brackets, which serves the same way.
    -- `label` says the name is the caller's own words for the row (a plan's title),
    -- not an item's name: it is drawn as a name is, and never looked up, so a title
    -- that reads like some item's name does not take that item's link and tooltip.
    function frame:SetItem(itemKeyOrId, quality, name, label)
        local id = tonumber(itemKeyOrId)
        if id == nil and type(itemKeyOrId) == "string" then
            id = tonumber(itemKeyOrId:match("item:(%d+)"))
            if name == nil then name = itemKeyOrId:match("|h%[(.-)%]|h") end
        end
        if type(name) ~= "string" or name == "" then name = nil end
        if id == nil and name ~= nil and label ~= true then
            -- The client answers a name it has cached with the item's link, so a
            -- sold item it knows still gets its icon, colour, tooltip and link.
            -- THE LIMIT: a name answers ONE id. Retail's quality-tier reagents are
            -- distinct ids under one name, and the client picks one of them: the
            -- name is right, and the tooltip and shift-click link may be another
            -- tier's. A caller that knows the id passes it.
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
        self._itemId, self._itemQuality, self._fallbackName = id, quality, name
        self._resolved = false
        if id == nil then
            -- Nothing links or tooltips an item the cell cannot name by id, and the
            -- last item's link must not stay behind for the hover and shift-click.
            self._link = nil
            showIcon(self, false)
            if self.text then
                if name ~= nil and applyUntrusted(self.text, name, nil, false) then
                    paintText(self.text, "text.hi")
                else
                    applyText(self.text, stateGlyph("muted"))
                    paintText(self.text, "text.low")
                end
            end
            return false
        end
        self._resolved = self:Invalidate()
        if not self._resolved then awaitItem(self, id) end
        return self._resolved
    end

    function frame:ItemLink() return self._link end

    -- A cell built off the mouse (a list row's, which owns the click, the hover and
    -- the tooltip itself) carries no mouse script at all: none of the three could
    -- ever fire, and a script left on a mouse-less Button still reads as a control
    -- to anything that asks what the player can click.
    if opts.mouse == false then
        if opts.item ~= nil then frame:SetItem(opts.item, opts.itemQuality) end
        return frame
    end

    call(frame, "SetScript", "OnClick", function(self, ...)
        if self._interactive and self._link ~= nil
            and type(_G.HandleModifiedItemClick) == "function" then
            local ok, handled = pcall(_G.HandleModifiedItemClick, self._link)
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
        if self._link ~= nil and type(tip.SetHyperlink) == "function" then
            shown = pcall(tip.SetHyperlink, tip, self._link)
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
-- WHY `refused` IS ITS OWN VARIANT, rather than a flavour of `unsupported`:
-- `unsupported` is MUTED on purpose — a Classic client should not carry a permanent
-- warband-bank warning — and routing an action the player just attempted and the
-- client refused into that register is silence with extra steps. Invariant 9 says
-- an unsupported action fails VISIBLY.
--
-- There is no indefinite spinner in this product: a `loading` view carries a
-- deadline and converts itself to `error` when the wait outlives it, through ONE
-- timer per loading state, latched by a generation counter so a view that moved on
-- cannot be converted by the timer of a state it has left. `working` is the other
-- wait: a long job the addon is doing on the player's own press (a scan), with a
-- progress bar where it can count and no deadline, because the job reports its own
-- end.
--
-- A DESIGNED STATE, NOT A VOID (the 2026-10-12 overhaul, kit-3 / design-8). Three
-- lines in falling strength — the title in text.hi, the reason in text.mid, the next
-- step in text.low — then the next-step press where an in-game action exists
-- (`model.action`). The register is carried by the MARK, never by dimming the title:
-- the danger variants (error, refused) lead with the danger glyph in a fixed slot;
-- the muted ones (empty, unsupported, loading) draw NO glyph, because the muted mark
-- is a '-', and a dash in front of "Nothing here yet" read as a blank first row of
-- the table above it. The muted glyph is still WRITTEN to the hidden region, so a
-- reader asking which register the view is in gets the muted answer.
--
-- TWO PLACEMENTS. "top" (the default) sets the block at the view's top-left, inset by
-- `opts.inset` (md): the shape a short pane wants (the Shopping detail's 72-unit
-- state). "center" sets it centred across the view and about two fifths of the way
-- down, at most UI.STATE_CENTER_MAX_WIDTH wide: the shape for an empty list or a whole
-- section, where the view stands in for the rows. Rows below the title advance by
-- what each one MEASURED, so a reason that wraps to two lines pushes the next step
-- down rather than under it.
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

-- The variant names, in the order a gallery shows them. Window.lua publishes the five
-- a SECTION may enter (UI.SECTION_STATE_VARIANTS); `working` is a surface's own.
UI.STATE_VIEW_VARIANTS = { "empty", "loading", "working", "error", "unsupported", "refused" }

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
    frame.title = UI.Label(frame, { font = "head", color = "text.hi" })
    -- BOUNDED on both edges (A8-16): a state sentence runs to eighty-odd characters
    -- in English and further in translation, and it is shown in the 356-px dock as
    -- well as the window. Pinned to the block's width, two lines at most for the
    -- reason; three for the next step, which carries the longest sentence a view says
    -- (a first-run instruction, in German).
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

    -- How far a row pushes the one under it: a whole nav row at least, more when its
    -- text folded to more lines than one row holds. A folded row keeps a paragraph's
    -- gap (`pad`) under it, not the 4-unit `gap`: a two-line reason left 4 units
    -- before the next step where a one-line reason leaves 12, and the two sentences
    -- read as one.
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
        local rest = 0
        if progressShown then rest = rest + rowStep end
        if nextShown then rest = rest + advance(self.nextStep) end
        if actionShown then rest = rest + rowStep + gap end
        -- A TOP-PLACED VIEW WITH THE ROOM TAKES MORE LINES (ahhost follow-up). Two was
        -- the cap for every pane's state, so the Cancel scan pane's view in the dock cut
        -- a German sentence at 1.4x after its second line over 150 units of empty
        -- ground. Where the view's own height holds the whole block with the reason at
        -- UI.STATE_TOP_REASON_LINES, the reason takes them; a short pane (the Shopping
        -- detail's 72-unit state) keeps two.
        if not center and becauseShown and self.because then
            local height = measured(self, "GetHeight") or tonumber(opts.height)
            local wide = UI.STATE_TOP_REASON_LINES
            if height ~= nil and wide > becauseLines then
                capLines(self.because, wide, "body")
                if blockH + advance(self.because) + rest + 2 * inset <= height then
                    becauseLines = wide
                else
                    capLines(self.because, becauseLines, "body")
                end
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
                    -- WHOLE UNITS AND ONE TO SPARE, as the kit's other measured widths
                    -- take (surfaces review R1): set to exactly what it measured, a
                    -- title ended on a fraction of a unit, and a face that draws the
                    -- string a hair wider than its advances sum to cut it ("Nothing
                    -- select…" over the Shopping window's detail pane). The slack stays
                    -- inside the block: a title too long for it is cut at its edge.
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
        self._blockHeight = blockH
        return blockH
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
        self._variant = variant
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
        -- AN INDEFINITE WAIT ARMS NO DEADLINE. The one wait this product does not
        -- bound is the player reading Blizzard's own confirmation window: a deadline
        -- there converted "answer the game's window" into "given up on" while the
        -- window still stood (A8-6). Every other loading view keeps its deadline.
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
    -- = fn | key = <locale key>, fallback = <its English>, onClick = fn }`. One press,
    -- secondary, placed under the last line and sized to its caption. It does in game
    -- what the next-step sentence says; it never opens anything outside the game.
    --
    -- `reason = <a UI.ReasonText id | a locale key>` (with `reasonFallback` for a
    -- key) offers the press GREYED, saying why on its hover: a Reload press in a
    -- fight, a Read again with the bank shut. The model says so in the same breath as
    -- the press, where a surface used to reach for `view.action:SetReason` after every
    -- Set. A model without one takes back only a reason a model gave; a reason the
    -- surface wrote on the press itself is the surface's to lift.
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

    -- THE TIMED-OUT VIEW SAYS WHAT HAPPENED, under its own title. It used to keep the
    -- loading title, so "Reading" stood over "This took too long to answer, so the
    -- addon stopped waiting." with no next step. Now it is titled UI.TimedOutTitle and
    -- ends with UI.TimedOutNext, unless the caller's loading model names its own:
    -- `timeoutTitleResolver` (or `timeoutTitleKey` + `timeoutTitleFallback`),
    -- `timeoutNextResolver` (or `timeoutNextKey` + `timeoutNextFallback`), and
    -- `timeoutAction` (the next-step press, { caption | key, onClick }) for a caller
    -- that can read again on the player's press. A caller that wants its loading
    -- title kept passes it again as `timeoutTitleResolver`.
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
-- ── 20. UI.Chart — the sparkline primitive ──────────────────────────────────
--
-- One-pixel-wide textures, pooled: the pool is sized from the series at SetSeries,
-- GROWS ONCE and never shrinks, and a refresh moves heights rather than building
-- anything. There is no OnUpdate, because a chart of the player's own gold changes
-- when the gold does, not sixty times a second.
--
-- A series longer than the widget's pixel width is min/max downsampled to that
-- width and the compression is NAMED in the axis label: a graph silently showing
-- every second day is a graph that lies about its own resolution.
local DEFAULT_CHART_WIDTH = 180
local DEFAULT_CHART_HEIGHT = 48

function UI.Chart(parent, opts)
    opts = options(opts) or {}
    local width = type(opts.width) == "number" and opts.width or DEFAULT_CHART_WIDTH
    local height = type(opts.height) == "number" and opts.height or DEFAULT_CHART_HEIGHT
    local frame = UI.Frame(parent, {
        width = width, height = height, point = opts.point, bg = opts.bg,
    })
    if not frame then return nil end
    -- NOT `_width`/`_height`, for the reason the progress bar states: those
    -- names are the client's own bookkeeping and a widget that parks its
    -- arithmetic on one follows somebody else's resize in silence.
    frame._chartWidth, frame._chartHeight = width, height
    frame._kind = opts.kind == "line" and "line" or "area"
    frame._color = opts.color or "accent"
    frame.columns = {}
    frame.axis = UI.Label(frame, {
        font = "small", color = "text.low",
        point = { "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, -themeRow("compact", 16) },
    })

    local function column(self, index)
        local existing = self.columns[index]
        if existing then return existing end
        local texture = createTexture(self, "ARTWORK")
        if not texture then return nil end
        paintTexture(texture, self._color)
        call(texture, "SetWidth", 1)
        call(texture, "SetPoint", "BOTTOMLEFT", self, "BOTTOMLEFT", index - 1, 0)
        self.columns[index] = texture
        return texture
    end

    -- The provider is a plain array of numbers, which is what the gold series is.
    -- It is READ, never copied: a chart that duplicated ninety points on every
    -- refresh would be the allocation this widget exists to avoid.
    function frame:SetSeries(series)
        if type(series) ~= "table" then
            self._series = nil
            self._columns = 0
            return false
        end
        self._series = series
        local count = #series
        local columns = count
        if columns > self._chartWidth then columns = self._chartWidth end
        if columns < 0 then columns = 0 end
        self._columns = columns
        self._perColumn = columns > 0 and math.ceil(count / columns) or 0
        for i = 1, columns do column(self, i) end
        self:Refresh()
        return columns > 0
    end

    function frame:Refresh()
        local series = self._series
        local columns = self._columns or 0
        if type(series) ~= "table" or columns == 0 then return false end
        local count = #series
        local low, high
        for i = 1, count do
            local v = tonumber(series[i])
            if v ~= nil and v == v then
                if low == nil or v < low then low = v end
                if high == nil or v > high then high = v end
            end
        end
        if low == nil then return false end
        local span = high - low
        if span <= 0 then span = 1 end
        local perColumn = self._perColumn
        for i = 1, columns do
            local texture = self.columns[i]
            if texture then
                local first = (i - 1) * perColumn + 1
                local last = first + perColumn - 1
                if last > count then last = count end
                -- MIN/MAX rather than an average: a spike averaged away is a spike
                -- the player's own ledger says happened and the graph says did not.
                local top
                for j = first, last do
                    local v = tonumber(series[j])
                    if v ~= nil and v == v and (top == nil or v > top) then top = v end
                end
                local fraction = top ~= nil and ((top - low) / span) or 0
                call(texture, "SetHeight", 1 + fraction * (self._chartHeight - 1))
                call(texture, "Show")
            end
        end
        -- The pool GROWS ONCE and never shrinks, so a shorter series has to hide
        -- what it no longer covers: a column left standing at its previous height
        -- is last week's data drawn beside this week's, with nothing saying so.
        for i = columns + 1, #self.columns do
            call(self.columns[i], "Hide")
        end
        self:RefreshAxis()
        return true
    end

    -- The compression is NAMED, always, when there is one. A caption is optional;
    -- the ratio is not, because a graph silently showing every second day is a
    -- graph lying about its own resolution.
    function frame:RefreshAxis()
        if not self.axis then return false end
        local caption = nil
        if self._captionKey ~= nil then
            caption = label(self._captionKey, self._captionFallback)
        end
        local perColumn = self._perColumn or 0
        if perColumn <= 1 then return applyText(self.axis, caption) end
        return applyText(self.axis, BBB.FormatLabel("UI_CHART_COMPRESSION",
            "%s (%d points per pixel)", caption or "", perColumn))
    end

    function frame:SetCaption(key, fallback)
        self._captionKey, self._captionFallback = key, fallback
        return self:RefreshAxis()
    end

    function frame:Points() return self._columns or 0 end
    function frame:Compression() return self._perColumn or 0 end

    if opts.series ~= nil then frame:SetSeries(opts.series) end
    return frame
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE LAYOUT PRIMITIVES — UI.ScrollBar, UI.Stack, UI.TextBlock
-- ════════════════════════════════════════════════════════════════════════════
--
-- Three widgets the in-game UI overhaul (spec 2026-09-22 sections 2.1, 2.5, 2.6)
-- builds every section on, because every section had the same three defects: a
-- scrollbar with no thumb (A8-13), panes hand-placed on fixed y offsets that neither
-- filled nor followed the window (A8-9, D5), and sentences with no width bound that
-- ran over the game world (A8-16). None of them installs an OnUpdate: a drag is the
-- client's own Slider, a reflow is one C_Timer.After(0) per frame.

local WHITE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

UI.SCROLLBAR_WIDTH = 12
UI.SCROLLBAR_MIN_THUMB = 20
-- The thumb's width inside the 12-unit band: a slim bar centred in a gutter, the
-- way the rows beside it read, rather than a box filling the band edge to edge.
UI.SCROLLBAR_THUMB_WIDTH = 6
-- The thumb is a GRAPHIC a player has to find and grab, so it clears the 3:1
-- non-text floor on the gutter's ground: text.low at 0.7 over bg.panel is 3.24:1.
-- The old line.hard edge around a bg.active fill was 1.45:1, a thumb that was there
-- and could not be seen (window-list-wheel-hover).
UI.SCROLLBAR_THUMB_ALPHA = 0.7

-- ── UI.ScrollBar ────────────────────────────────────────────────────────────
--
-- A themed Slider with a real thumb: a bare Slider has none, so the list's scrollbar
-- used to be invisible and undraggable, and only the wheel scrolled (A8-13). The
-- client's own thumb drag drives OnValueChanged, so there is no OnUpdate here.
--
-- UNITS ARE THE CALLER'S. A list ranges it in rows, a scrolling stack in pixels:
-- SetRange(count, visible) and SetOffset(n) speak whichever unit the caller does.
-- Every setter LATCHES, because a list calls SetRange on every refresh and the
-- scroll path must cost nothing.
function UI.ScrollBar(parent, opts)
    opts = options(opts) or {}
    local width = tonumber(opts.width) or UI.SCROLLBAR_WIDTH
    local frame = createFrame("Slider", parent)
    if not frame then return nil end
    frame._count, frame._visible, frame._offset, frame._limit = 0, 0, 0, 0
    frame._onChange = type(opts.onChange) == "function" and opts.onChange or nil
    call(frame, "SetOrientation", "VERTICAL")
    call(frame, "SetWidth", width)
    -- THE GUTTER: the panel ground over the band and one soft rule down its left
    -- edge, where it meets the rows. No box around it: a table's scrollbar is a lane
    -- beside the rows, and four edges drew it as one more field on a form.
    frame.track = fillBackground(frame, "bg.panel")
    frame.rule = createTexture(frame, "BORDER")
    if frame.rule then
        paintTexture(frame.rule, "line.soft")
        call(frame.rule, "SetWidth", 1)
        call(frame.rule, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
        call(frame.rule, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
    end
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
            paintTexture(thumb, "text.low", UI.SCROLLBAR_THUMB_ALPHA)
            local thumbWidth = UI.SCROLLBAR_THUMB_WIDTH
            if thumbWidth > width - 2 then thumbWidth = width - 2 end
            call(thumb, "SetWidth", thumbWidth)
            call(thumb, "SetHeight", UI.SCROLLBAR_MIN_THUMB)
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
-- Replaces every hand-placed y offset: children are stacked top-down, each anchored
-- on BOTH horizontal edges so it follows the stack's width, spaced by a spacing
-- token, and exactly one child may FILL the remainder — which is how a section's
-- list comes to fill its pane instead of stopping at a build-time height (A8-9).
--
--   stack:Add(child, { height = n })            a fixed-height child
--   stack:Add(child, { measure = true, min })   height = child:ContentHeight(), else
--                                               UI.TextHeight(child, min)
--   stack:Add(child, { fill = true, min = 60 }) takes the remainder; SetListSize
--                                               where the child publishes it
--   stack:Add(child, { gap = "md" })            overrides the gap BEFORE this child
--   stack:Reflow() -> contentHeight
--
-- A hidden child costs nothing, and a child that measures ZERO (cleared text, an
-- action bar holding nothing) takes no space and no gap; one that sets
-- `_stackAnchorEmpty` (the action bar) is still anchored where it would start, at no
-- height, the first time, so nothing hanging on it is left unplaced. The reflow runs
-- on OnSizeChanged, debounced to one
-- C_Timer.After(0) per frame (the list's Invalidate pattern), and on demand after a
-- paint. `scroll = true` puts the children on a canvas inside a ScrollFrame with a
-- UI.ScrollBar that shows only when the content outgrows the frame; the wheel moves
-- three nav rows a notch.
--
-- THE SCROLLBAR'S BAND. A scrolling stack keeps UI.SCROLLBAR_WIDTH beside its canvas
-- whether or not the bar shows (`scrollBand = "always"`, the default: a section that
-- lays its own header out against the canvas's edge counts on it). `scrollBand =
-- "auto"` keeps the band only while the bar is needed, so a page that never scrolls
-- (Settings) ends at the well's edge instead of 12 units short of it:
--
--   * the children are laid out at the full width first; if they overflow the
--     frame the band is taken and they are laid out again inside it;
--   * a band once taken is given back only when the content fits BESIDE it, so a
--     page whose last line folds at the narrower width cannot flip between the two
--     on every reflow;
--   * `stack:ScrollBand()` answers the band reserved for the pass in hand (0 or the
--     scrollbar's width), for a child that measures itself from the stack's width;
--   * `onBandChanged(stack, band)` is called once at the end of a reflow that took
--     or gave back the band, for a section that lays something out against the
--     canvas's edge outside the stack (the Ledger's header): a reflow the stack runs
--     on its own size notice moves the band too, and nothing else would tell it.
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
        -- diff) re-flows its stack through this, in the same call: waiting a frame
        -- would draw the grown child over its neighbour for that frame.
        child._stackOwner = self
        return true
    end

    function frame:Remove(child)
        for i = #self._entries, 1, -1 do
            if self._entries[i].child == child then
                table.remove(self._entries, i)
                child._stackTop, child._stackHeight = nil, nil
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
        -- THE CANVAS FIRST. A scrolling stack's children sit on a canvas the
        -- scrollbar's band is taken from, and the canvas used to be sized at the END
        -- of this pass — after every measured child had been measured, so a sentence
        -- that folds to a second line at the new width was stacked as the one line it
        -- took at the old one and drawn through the band under it. `inner` is the
        -- width the children are laid out in: the canvas's, less the padding.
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
                    -- A sentence block is TOLD the width it will be drawn at before
                    -- it is measured: its own size script hears the new width only on
                    -- the client's next layout pass, which is after this one.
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
                -- A child that asks to be anchored while it measures zero
                -- (`_stackAnchorEmpty`: an action bar built holding nothing, which
                -- folds to no height) is ANCHORED where it would start, at no height
                -- and no gap, the first time: nothing that hangs on it is left with no
                -- place at all. Every other zero child stays unplaced, as before.
                entry.anchorOnly = h == 0 and child._stackAnchorEmpty == true
                    and child._stackTop == nil or nil
            end
        end
        if fillEntry ~= nil and fillEntry.h ~= nil then
            local floor = tonumber(fillEntry.spec.min) or 0
            local remainder = height - 2 * pad - used - gaps
            if remainder < floor then remainder = floor end
            fillEntry.h = remainder
        end
        -- Pass 2: place them.
        local y, first = pad, true
        for i = 1, #entries do
            local entry = entries[i]
            local h = entry.h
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

    -- HOW FAR THE CONTENT RUNS PAST THE FRAME, in whole units, BOTH ENDS ROUNDED THE
    -- SAME WAY. The bar was handed the content rounded to the nearest unit and the
    -- frame rounded down, so a stack whose fill child makes its content exactly a
    -- fractional frame height (the Ledger's 569.6) drew a scrollbar with a one-unit
    -- range over content that fits. The bar's range, the band's take and the scroll's
    -- reach all read this one figure, so none of them can disagree with the others.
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
    -- reaches it, and every resize after that re-flows the children. The CANVAS
    -- follows at once rather than on the debounced reflow: a section that measures
    -- its own sentence blocks before it asks the stack to reflow (the Ledger's lines)
    -- would otherwise measure them inside a canvas still at the old width, and each
    -- block's own size script would put that old width back under it.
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
-- A bounded label: its width is the block's (two horizontal anchors), it wraps to at
-- most `maxLines` (default 2; 1 is a truncating single line), and when the client
-- cuts it short the block takes the HOVER — motion only, so a click still reaches
-- whatever is beneath — and shows the full string in the tooltip. `ContentHeight()`
-- is what a UI.Stack measures, and a cleared block measures zero.
--
-- The same three trust claims as UI.Label: SetKey / SetResolver for strings a locale
-- owns, SetUntrusted for anything off disk (sanitized, or nothing).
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
        pcall(tip.AddLine, tip, text, 1, 1, 1, true)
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
--
-- What every menu of the in-game local-first overhaul needs and none should build
-- for itself (docs/superpowers/specs/2026-09-25-ingame-local-first-overhaul.md, F4
-- and F7): the player now types money, steps quantities and hands the menus items,
-- and the menus now show prices — so a price on screen needs the bag line's
-- retraction and the tooltip's source-and-age words, spelled once.

-- ── UI.ArmPriceRetraction — a price surface's one scheduled repaint ─────────
--
-- A priced figure that stays on screen outlives the read that authorized it: the
-- thing that ends a delivery window or a sweep's window is the clock, and the client
-- sends no event when it passes. Bags.lua's `armRetraction` is the pattern, hoisted:
-- a surface that just drew figures calls this with its frame and its own repaint, and
-- ONE callback is scheduled at `BBB:PriceSurfaceExpiresAt()` — the earliest open
-- window's end — which RECOMPUTES rather than blanks: the repaint draws whatever the
-- sources answer then, and itself arms the next deadline.
--
--   * ONE pending callback per owner, never a repeating ticker. C_Timer cannot cancel,
--     so a pending callback is REUSED by any later arm whose deadline is the same or
--     later, and a new one is scheduled only for an EARLIER deadline, standing the
--     old one down.
--   * ONLY WHILE SHOWN: the owner's hide stands the pending callback down, and a
--     callback that wakes over a hidden owner does nothing. THE SHOW SETTLES WHAT THE
--     HIDE LEFT OWED: a deadline that passed while the owner was hidden (or one the
--     hide could not state) repaints on the show, and one still ahead is armed again.
--     Without this a surface that does not re-read on every show of its own — the
--     Dashboard, Crafting — brought a closed window's figures back on reopen, and a
--     window reopened before its deadline lost the callback the hide stood down.
--   * AN OPEN-ENDED SOURCE (WoW Forever's continuous delivery or sweep) has no
--     retraction event, but its figures carry an age that keeps counting: it takes
--     the coarse tick, never a C_Timer, so an open surface's ages move on every
--     RETRACTION_TICK_SECONDS rather than freezing at the age of the paint.
--   * EVERY OTHER STATE WITHOUT A TIMER FALLS TO THE COARSE TICK, as Bags.lua's line
--     does: no C_Timer; a deadline the accessor could not state (`nil, false` is a
--     transiently unreadable finite source, which Bridge.lua keeps on "that surface's
--     conservative fallback poll"); no clock to measure the deadline against; and a
--     deadline already past (the window closed between the draw and the arm). The
--     tick is a private child frame whose OnUpdate the client runs only while the
--     owner is shown; every RETRACTION_TICK_SECONDS it repaints unless the clock
--     proves a known deadline is still ahead, and the repaint re-arms. It is never
--     the repaint in the arming call itself: a surface that re-arms from its own
--     repaint would recurse.
--
-- Answers true when a repaint is scheduled (or one already is), false when there is
-- nothing to schedule.
UI.RETRACTION_TICK_SECONDS = 30

local retractions = setmetatable({}, { __mode = "k" })

local function ownerShown(owner)
    local ok, shown = call(owner, "IsShown")
    return ok and shown == true
end

local function standDownRetraction(state)
    if state.pending then state.pending.live = false end
    state.pending = nil
    state.ticking = nil
    if state.ticker then call(state.ticker, "SetScript", "OnUpdate", nil) end
end

--- Stand down whatever retraction `owner` has pending. The hide does this on its own;
--- a surface that stops drawing prices while shown calls it.
function UI.StandDownPriceRetraction(owner)
    local state = retractions[owner]
    if state then
        standDownRetraction(state)
        state.owed = nil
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
-- (whose deadline is unknown, or measured on every tick). nil when nothing was armed.
local function owedAtHide(state)
    if state.pending and state.pending.live then return state.pending.deadline end
    if state.ticking then return state.ticking.deadline or false end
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

-- The coarse tick. `deadline` is the window's end where one is known, nil where the
-- accessor could not state one; with no deadline, or no clock to prove it still
-- ahead, every tick repaints — the conservative poll — and the repaint re-arms.
local function fallbackTick(owner, state, deadline)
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

function UI.ArmPriceRetraction(owner, repaint)
    if type(owner) ~= "table" or type(repaint) ~= "function" then return false end
    local state = retractionState(owner)
    state.repaint = repaint
    -- A fresh arm supersedes whatever an earlier hide left owed.
    state.owed = nil
    local deadline, openEnded
    if type(BBB.PriceSurfaceExpiresAt) == "function" then
        local ok, d, o = pcall(BBB.PriceSurfaceExpiresAt, BBB)
        if ok then deadline, openEnded = d, o end
    end
    if openEnded then
        -- No deadline, but an age that keeps counting: the tick repaints it.
        standDownRetraction(state)
        return fallbackTick(owner, state, nil)
    end
    if type(deadline) ~= "number" or deadline ~= deadline then
        -- No deadline the accessor could state, for a surface that just drew: the
        -- conservative poll, never silence.
        standDownRetraction(state)
        return fallbackTick(owner, state, nil)
    end
    local now = retractionNow()
    if now == nil then
        standDownRetraction(state)
        return fallbackTick(owner, state, deadline)
    end
    local delay = deadline - now
    if not (delay > 0) then
        -- Closed between the draw and this line: the repaint is owed, and the tick
        -- owes it rather than this call, whose caller is mid-paint.
        standDownRetraction(state)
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
-- One edit box and one echo. The box takes what a player types — "12g 40s 5c", the
-- client's own coin marks, bare copper — and `BBB:ParseMoneyText` (Bridge.lua) reads
-- it; the echo beside it states the amount in coin icons (`BBB:FormatMoneyIcons`),
-- or the one sentence that says the box cannot read it. So a player sees what the
-- box understood before anything is saved, and an amount the parser refused is never
-- mistaken for zero: an EMPTY box is "no amount" (`GetCopper` answers nil), a box
-- holding something unreadable is INVALID (`IsValid` answers false).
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

    -- The box's own spelling of an amount: FormatMoney's chat form with its leading
    -- zero denominations dropped, the rule every money figure in the addon keeps
    -- (BBB:FormatMoneyIcons) — "12s 0c", never "0g 12s 0c" beside an echo reading
    -- "12s 0c". Copper stays and an interior zero is never skipped, and the parser
    -- reads every form back to the same copper. Nil or false empties the box.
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
-- A numeric box between two presses. The value is ALWAYS inside [min, max]: a typed
-- value is clamped when the player commits it (Enter, or leaving the box), and a
-- press past either end is NOT OFFERED: the minus greys at the minimum and the plus at
-- the maximum, each saying why on hover. A press that clamped silently was a press
-- the player made and saw nothing happen.
--
-- ONE STEPPER, AND ITS MARKS ARE DRAWN. Three were built (this one, Crafting's two
-- and the Settings scale), with an ASCII hyphen beside a "+" — at body size the hyphen
-- is a short low dash, visibly smaller than the plus — and a U+2212 minus that is a
-- glyph no client font is promised to carry. The minus is one flat bar and the plus
-- the same bar crossed, drawn from the palette in the press's ink (ctl.pressMark), so they
-- match on every locale and grey with the press.
--
-- opts: min (1), max, step (1), value, width (96), height (Theme.control "md"), point,
-- onChange(value), format(value) -> string (the read-out's words, for a value that is
-- not a bare count, such as "100%"; an editable box always shows the bare number it
-- parses back), editable (true; false shows the read-out as a label between the
-- presses, for a value the player only steps).
ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK = 8, 2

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
    if frame.minus then
        frame.minus.markH = bar(frame.minus, ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK)
    end
    if frame.plus then
        frame.plus.markH = bar(frame.plus, ctl.STEPPER_MARK_LONG, ctl.STEPPER_MARK_THICK)
        frame.plus.markV = bar(frame.plus, ctl.STEPPER_MARK_THICK, ctl.STEPPER_MARK_LONG)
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
-- The two ways a player hands an item over in this game, both feature-detected:
--
--   * DRAG: an item picked up from the bags and released over the box. The client
--     reports it through `GetCursorInfo()` ("item", itemId, link); the box takes it
--     and `ClearCursor()` puts the item back in its slot, so nothing is ever dropped
--     anywhere. A surface whose LIST should take drops too calls `TakeCursorItem()`
--     from its own OnReceiveDrag.
--   * SHIFT-CLICK: a link the player shift-clicks while the box has focus — from the
--     bags, the auction house's rows, chat or a profession window. The client routes
--     it through its link inserter, which is `ChatFrameUtil.InsertLink` on the modern
--     engine (Retail and WoW Forever ship `Blizzard_ChatFrameUtil`) and the
--     `ChatEdit_InsertLink` global on the Classic clients; the box post-hooks
--     whichever this client has (never both, so one click is one delivery) and takes
--     the link only while it holds focus. A link typed or pasted into the box is read
--     the same way.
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

local function onInsertedLink(link)
    local target = dropTargetFocus
    if not target then return end
    local ok, focused = call(target, "HasFocus")
    if ok and focused == false then return end
    local id = linkItemId(link)
    if id then
        deliverItem(target, id, link)
        target:SetContents("")
    end
end

-- Post-hook the client's link inserter, once per session. The modern namespace
-- first; the Classic global only where there is no modern one, so a Retail client
-- whose global is a wrapper over the namespace cannot deliver twice.
local function hookLinkInsert()
    local hook = _G.hooksecurefunc
    if type(hook) ~= "function" then return false end
    local util = _G.ChatFrameUtil
    if type(util) == "table" and type(util.InsertLink) == "function" then
        if not linkHooked.util then
            linkHooked.util = pcall(hook, util, "InsertLink", onInsertedLink)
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
    ctl.hookScript(box, "OnEditFocusGained", function(self)
        hookLinkInsert()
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
-- The rule every price on a menu is held to: it names its source and its age. The
-- words are the tooltip's own, from `BBB:PriceAgeText` (Bridge.lua), so a menu and
-- the tooltip under the same item say one thing — and they keep saying it while the
-- menu stays open. A continuous (WoW Forever) age counts seconds, so while such a
-- chip is VISIBLE it refreshes once a second, the tooltip's own updater; a finite
-- age moves in minutes, so it is re-read every SOURCE_AGE_COARSE_SECONDS. Either
-- chain ends when the chip is off screen or given its next quote, and the parent's
-- show re-reads at once and starts the next. A chip handed no quote, or a quote with
-- no sentence to say, is empty.
--
-- THE ONE RENDERER OF A FIGURE'S ATTRIBUTION (the 2026-10-12 overhaul, copy-3 and
-- copy-9). Two inputs, one form: `SetQuote` for a price the surface read through the
-- quote, and `SetLegend(name, asOf)` for a figure a task list carries, whose legend
-- entry names its source by a token ("literal", "market") or by the player's own
-- custom source. The chip says the token in the player's words through
-- `BBB.SourceDisplayName` and the age in the shared form (Constants.lua), "your price
-- · 10 m ago", so no raw token ever reaches the screen. A custom name came off disk
-- and is drawn through the sanitized route. Neither input reads a price: the quote
-- was read by its surface, and a legend entry is the task list's own words.
--
-- opts: point, width, font, color, figure ("market" for the market value's own age).
UI.SOURCE_AGE_COARSE_SECONDS = 60

function UI.SourceAgeChip(parent, opts)
    opts = options(opts) or {}
    local chip = UI.Label(parent, {
        font = opts.font or "small", color = opts.color or "text.low",
        width = opts.width, point = opts.point,
    })
    if not chip then return nil end
    chip._figure = opts.figure

    local function render(self)
        local text, ticking, trusted = nil, false, true
        if self._quote ~= nil then
            local ok, t, tick = pcall(BBB.PriceAgeText, BBB, self._quote, self._figure)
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
        if text ~= nil then armTick(self, self._generation, ticking) end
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
-- Eleven sections built their own headers five ways: three title sizes, a search box
-- on the title row in one section and on the tab row in the next, meta lines at
-- different heights, and on the Dashboard a header that scrolled away with the page
-- (design-4). This is spec 2026-09-22 section 1.3's section chrome, once:
--
--   row 1 (UI.SECTION_TITLE_ROW, 24)  the title in font.title text.hi on the left (the
--                                     section's nav name); the meta line in font.small
--                                     text.mid right-aligned; the search box, when the
--                                     section has one, at the far right.
--   row 2 (UI.SECTION_SUB_ROW, 22)    tabs or range chips on the left (slots.tabs),
--                                     the section's own presses on the right
--                                     (slots.actions).
--   hint                              one or two lines of text.mid under the rows.
--
-- `sm` between the rows; the caller leaves `md` between the band and its list. A row
-- with nothing in it takes no room, so a section with no tabs is one row tall and the
-- compact dock (`compact = true`, no title: the dock's own tab names the surface)
-- keeps only what it mounts.
--
-- BUILT TO SIT OUTSIDE A SCROLL FRAME. The band is a plain frame the section places
-- as the first fixed child of its stack, or above its scrolled area, so the title,
-- the meta and the controls stay put while the content scrolls under them. It
-- publishes `ContentHeight()` and `SetTextWidth(w)` for a UI.Stack `measure` slot,
-- and re-flows the stack it sits in when its own height moves.
--
-- THE TITLE IS ONE STEP ABOVE EVERY HEADING UNDER IT (font.title, 16; a panel's
-- heading is font.head, 14). At the head step "Settings" over "Window" and "Mail" over
-- "Your mailbox" were the same size and weight, so the page had two first lines and
-- no name. `titleFont` names another step for a band that is itself nested under a
-- title.
--
-- `keepRow = true` (or header:SetKeepRow) holds row 1's height while its title and
-- meta are both empty, for a band whose words come and go with a state (a sweep's
-- result): the list under it stays where it is instead of moving a row up and back.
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
        frame.rule = createTexture(frame, "BORDER")
        if frame.rule then
            paintTexture(frame.rule, "line.soft")
            call(frame.rule, "SetHeight", 1)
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
-- A detail pane says a handful of things about the one item it is about: its max
-- price, its lowest listing, its deposit, each with where the figure came from. Four
-- surfaces built their own rows for it (design-10), and each placed the value where
-- its own caption happened to end, so "Value in", "1g 0s 1c" and "your price · 15 m
-- ago" sprawled across 670 units with two different right edges. Here they share one
-- grid:
--
--   label   font.body text.mid, left-aligned in a column as wide as the widest label
--           in the grid, clamped to UI.FIELD_LABEL_MIN .. UI.FIELD_LABEL_MAX (a longer
--           label truncates and carries its whole text on the client's own cut);
--   value   md after it: a money figure right-aligned in UI.MoneyColumnWidth() (full
--           precision, the table form), a text value left-aligned, or a control the
--           section built (an edit box, a stepper, a dropdown);
--   source  sm after a money value: the figure's UI.SourceAgeChip, left-aligned.
--
-- Rows are UI.Theme.row() tall (the player's density) with `xs` between them, and a
-- hidden row takes no room. The grid READS NO PRICE: a surface hands it copper it
-- already read through its own quote and the quote (or legend entry) to name, so the
-- price fence's per-file allowlist is untouched.
--
-- TWO GRIDS, ONE LABEL COLUMN. A surface with two grids one over the other (an
-- editor's fields, then its market figures) gives both the same column through
-- `SetLabelMin` (a floor: the column is still as wide as its own widest label) or
-- `SetLabelWidth` (the exact width, whatever the labels measure; nil releases it).
-- Both used to be done by writing the grid's private floor before a Layout.
--
-- A SOURCE THAT DOES NOT FIT FOLDS UNDER ITS FIGURE (`foldSource = true`). In the
-- 356-unit dock, at 1.4 text scale or in German, label + money column + "updated
-- 30 m ago" is wider than the grid, and the chip was cut at the grid's edge: the
-- one attribution a figure owes its reader, ending in an ellipsis. A folding grid
-- measures the chip against what the row has left and, where it is short, draws it
-- on a line of its own under the figure (from the value column; from the grid's
-- left edge where even that is too narrow), a compact row tall. The row, and the
-- grid, grow by that line, so the host places what follows from `Height()` after a
-- paint, or keeps the grid in a UI.Stack, which is told. Opt-in, because a host that
-- reserved a fixed height under the grid has to give that up first.
--
-- opts: point, labelMin, labelMax, valueWidth, gap (a spacing token), density,
-- foldSource.
-- grid:AddRow(id, { labelKey + labelFallback | labelResolver, kind = "money" | "text"
--   | "control", control = <widget>, controlWidth, chip = true, figure }) -> row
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
            row.chip = UI.SourceAgeChip(self, { figure = spec.figure })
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

-- Its own scope (the 200-local ceiling): the month table and the tile's helpers are
-- read by nothing after it.
do
-- ── UI.ShortDate / UI.ClockText / UI.WhenText — one short stamp ─────────────
--
-- The Ledger and Tasks each kept the same twelve-month table and the same three rules
-- for a stamp. Here once (the Dashboard keeps its own table: its day buckets read their
-- date in UTC, which this local-time stamp does not):
--
--   UI.ClockText(at)       "15:33"
--   UI.ShortDate(at)       "Oct 12", in the player's own language: each month is a
--                          locale key holding the whole short date, day included,
--                          since every translation puts the day first (#164)
--   UI.WhenText(at, now)   the clock for a stamp from today; the short date and the
--                          clock for another day; the short date and the year for
--                          another year
--
-- `date()` is feature-detected and pcall'd like every other client call: it is
-- absent on a client running with a stripped environment. Each answers nil where the
-- stamp cannot be read, and the caller says what it says without one (the Ledger
-- falls back to the shared age ladder). No clock is read here: `now` is the caller's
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

function UI.ClockText(at) return formatDate("%H:%M", at) end

function UI.ShortDate(at)
    local month = tonumber(formatDate("%m", at))
    local day = formatDate("%d", at)
    local render = month and MONTH_DAY[month]
    if render == nil or day == nil then return nil end
    local ok, text = pcall(render, day)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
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

-- ── UI.KpiTile — a caption, one figure, a line under it ─────────────────────
--
-- The Dashboard's four tiles and the Ledger's four are the same thing built twice: a
-- panel with a small caption, ONE figure in the large number face, and a quiet line
-- under it saying what the figure counts. One tile here, and the rule both strips
-- need:
--
-- THE FIGURE IS NEVER SHORTENED. Money keeps full precision (owner decision), so a
-- figure that does not fit its tile is not abbreviated, rounded or cut with an
-- ellipsis. It steps down a FACE instead: the large number face where it fits, the
-- table's own face where only that does (`tile:Fit`, `UI.ArrangeKpiTiles`), and where
-- neither does the strip gives each tile more room by going two across.
--
-- opts: point, width (160), captionResolver | captionKey + captionFallback, subLines
-- (2), pad (UI.KPI_TILE_PAD), bg, border.
-- tile.caption, tile.figure, tile.sub (the regions, for a frame walk)
-- tile:SetCopper(copper[, signed]) -> ok   full precision; `signed` leads with "+" or
--                                         "-" in the ok or danger hue (a panel ground,
--                                         rule L2; the sign carries the direction)
-- tile:SetFigure(resolver | nil)          words in place of a figure ("Not recorded")
-- tile:SetCaption(resolver) · tile:SetSub(resolver | nil) · tile:SetSubUntrusted(text)
-- tile:Face() · tile:SetFace("numLarge" | "num") -> changed
-- tile:FigureNeed([face]) -> width        what the figure needs at a face
-- tile:Fit(width) -> face, fits           sets the width and the face the figure fits
-- tile:Layout([width[, captionHeight]]) -> height   places the three regions and
--                                         answers the height they need; the caller
--                                         (or UI.ArrangeKpiTiles) sets the tile's
--                                         own height, so a row of tiles is one height
-- UI.ArrangeKpiTiles(host, tiles, width[, { gap, top }]) -> height, across, face
UI.KPI_TILE_PAD = 8
UI.KPI_TILE_WIDTH = 160
UI.KPI_FACES = { "numLarge", "num" }

local function faceSize(token)
    local theme = themeTable()
    if theme and type(theme.font) == "function" then
        local ok, d = pcall(theme.font, token)
        if ok and type(d) == "table" and type(d.size) == "number" then return d.size end
    end
    return nil
end

-- The state hue as a colour escape, for the sign of a signed figure.
local function stateEscape(id)
    local d = themeState(id)
    if not d or type(d.r) ~= "number" then return nil end
    return ("|cff%02x%02x%02x"):format(math.floor(d.r * 255 + 0.5),
        math.floor(d.g * 255 + 0.5), math.floor(d.b * 255 + 0.5))
end

function UI.KpiTile(parent, opts)
    opts = options(opts) or {}
    local pad = tonumber(opts.pad) or UI.KPI_TILE_PAD
    local width = tonumber(opts.width) or UI.KPI_TILE_WIDTH
    local tile = UI.Panel(parent, { width = width, height = 64, point = opts.point,
        bg = opts.bg, border = opts.border })
    if not tile then return nil end
    tile._pad, tile._tileWidth, tile._face = pad, width, "numLarge"
    local inner = math.max(width - 2 * pad, 1)
    tile.caption = UI.Label(tile, { font = "small", color = "text.mid", wrap = true,
        maxLines = 2, width = inner })
    tile.figure = UI.Label(tile, { font = "numLarge", color = "text.hi", width = inner })
    tile.sub = UI.Label(tile, { font = "small", color = "text.low", wrap = true,
        maxLines = math.floor(tonumber(opts.subLines) or 2), width = inner })
    if not tile.caption or not tile.figure or not tile.sub then return nil end
    -- ONE resolver for the figure, reading the string off the tile, so a repaint
    -- allocates no closure.
    tile._figureFn = function() return tile._figureText end

    local function writeFigure(self)
        local copper = self._copper
        if copper == nil then return false end
        local magnitude = copper < 0 and -copper or copper
        local text
        if type(BBB.FormatMoneyIcons) == "function" then
            local ok, line = pcall(BBB.FormatMoneyIcons, BBB, magnitude)
            -- The coin icons sized to the face's digits, in the short spelling: a
            -- lone figure lines up with nothing.
            if ok and type(line) == "string" then
                text = UI.CompactMoney(line, faceSize(self._face), true)
            end
        end
        if text == nil and type(BBB.FormatMoney) == "function" then
            local ok, line = pcall(BBB.FormatMoney, BBB, magnitude)
            if ok and type(line) == "string" then text = line end
        end
        if text == nil then
            self._figureText = stateGlyph("muted")
            self.figure:SetResolver(self._figureFn)
            return false
        end
        if self._signed and copper ~= 0 then
            local sign = copper > 0 and "+" or "-"
            local escape = stateEscape(copper > 0 and "ok" or "danger")
            if escape ~= nil then sign = escape .. sign .. "|r" end
            text = sign .. text
        elseif copper < 0 then
            text = "-" .. text
        end
        self._figureText = text
        return self.figure:SetResolver(self._figureFn)
    end

    function tile:SetCopper(copper, signed)
        local n = tonumber(copper)
        if n == nil or n ~= n then
            self._copper, self._figureWords = nil, nil
            self.figure:Clear()
            return false
        end
        signed = signed and true or false
        if self._copper == n and self._signed == signed and self._figureWords == nil then
            return true
        end
        self._copper, self._signed, self._figureWords = n, signed, nil
        return writeFigure(self)
    end

    function tile:SetFigure(resolver)
        self._copper = nil
        if type(resolver) ~= "function" then
            self._figureWords = nil
            return self.figure:Clear()
        end
        self._figureWords = resolver
        return self.figure:SetResolver(resolver)
    end

    function tile:SetCaption(resolver)
        if type(resolver) == "function" then return self.caption:SetResolver(resolver) end
        return self.caption:Clear()
    end

    function tile:SetSub(resolver)
        if type(resolver) == "function" then return self.sub:SetResolver(resolver) end
        return self.sub:Clear()
    end

    function tile:SetSubUntrusted(text, maxBytes)
        if text == nil then return self.sub:Clear() end
        return self.sub:SetUntrusted(text, maxBytes)
    end

    function tile:Face() return self._face end

    function tile:SetFace(face)
        if face ~= "numLarge" and face ~= "num" then return false end
        if self._face == face then return false end
        self._face = face
        applyThemeFont(self.figure, face)
        -- A money figure's icons are sized to its digits: written again at the face.
        if self._copper ~= nil then writeFigure(self) end
        return true
    end

    -- What the figure needs at `face` (the face it wears when nil): measured whole at
    -- the face it wears, and scaled by the two faces' sizes for the other one (digits
    -- and their coin icons scale together).
    function tile:FigureNeed(face)
        -- Measured at its own width, not at the cut one a bound region answers.
        local need = math.ceil(UI.TextWidth(self.figure, 0))
        face = face or self._face
        if face == self._face then return need end
        local from, to = faceSize(self._face), faceSize(face)
        if from == nil or to == nil or from <= 0 then return need end
        return math.ceil(need * to / from)
    end

    -- Take `width` and the largest face the figure fits it in. Answers the face and
    -- whether the figure fits at all: false means the caller owes the tile more room
    -- (the figure is drawn whole at the large face either way, never cut).
    function tile:Fit(tileWidth)
        local w = tonumber(tileWidth)
        if w == nil or w ~= w or w <= 0 then w = self._tileWidth end
        local room = w - 2 * self._pad
        local face, fits = "numLarge", true
        if self:FigureNeed("numLarge") > room then
            if self:FigureNeed("num") <= room then face = "num" else fits = false end
        end
        self:SetFace(face)
        self:Layout(w)
        return face, fits
    end

    function tile:Layout(tileWidth, captionHeight)
        local w = tonumber(tileWidth)
        if w ~= nil and w == w and w > 0 and w ~= self._tileWidth then
            self._tileWidth = w
            call(self, "SetWidth", w)
        end
        local p = self._pad
        local room = math.max(self._tileWidth - 2 * p, 1)
        local xs = themeSpace("xs", 2)
        call(self.caption, "SetWidth", room)
        call(self.caption, "ClearAllPoints")
        call(self.caption, "SetPoint", "TOPLEFT", self, "TOPLEFT", p, -p)
        local y = p + (tonumber(captionHeight) or UI.TextHeight(self.caption, 14)) + xs
        -- The figure keeps its own width (never the tile's: a bound region is cut).
        call(self.figure, "SetWidth", math.max(room, self:FigureNeed()))
        call(self.figure, "ClearAllPoints")
        call(self.figure, "SetPoint", "TOPLEFT", self, "TOPLEFT", p, -y)
        y = y + UI.TextHeight(self.figure, (faceSize(self._face) or 18) + 2) + xs
        call(self.sub, "SetWidth", room)
        call(self.sub, "ClearAllPoints")
        call(self.sub, "SetPoint", "TOPLEFT", self, "TOPLEFT", p, -y)
        local height = math.ceil(y + UI.TextHeight(self.sub, 0) + p)
        self._contentHeight = height
        return height
    end

    function tile:ContentHeight() return self._contentHeight or self:Layout() end

    -- A scale broadcast moves every face: the figure's icons are re-sized to it. A
    -- colour broadcast moves the sign's hue, which is baked into the figure's string:
    -- the host's repaint of the same figure is one comparison against SetCopper's
    -- latch and paints nothing, so the tile writes its own sign again (cleanup core-3:
    -- a signed figure kept the old palette's plus after a colour-vision change).
    function tile:OnThemeChanged(kind)
        if self._copper == nil then return end
        if kind == nil or kind == "scale" or (kind == "colour" and self._signed) then
            writeFigure(self)
        end
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(tile) end

    if type(opts.captionResolver) == "function" then
        tile.caption:SetResolver(opts.captionResolver)
    elseif opts.captionKey ~= nil then
        tile.caption:SetKey(opts.captionKey, opts.captionFallback)
    end
    tile:Layout()
    return tile
end

-- A strip of tiles across `width`, on `host` from (0, -top): every tile across at the
-- large face where every figure fits a share of the row; every tile across at the
-- table face where only that fits; otherwise two across at the large face. Tiles in a
-- row share the tallest one's height and the tallest caption's. Answers the strip's
-- height, how many went across, and the face they wear.
function UI.ArrangeKpiTiles(host, tiles, width, opts)
    opts = type(opts) == "table" and opts or {}
    local count = type(tiles) == "table" and #tiles or 0
    local w = tonumber(width)
    if count == 0 or w == nil or w ~= w or w <= 0 then return 0, 0, nil end
    local gap = spaceValue(opts.gap or "md", 8)
    local top = tonumber(opts.top) or 0
    local function shareOf(across)
        return math.floor((w - (across - 1) * gap) / across)
    end
    local needLarge, needSmall = 0, 0
    for i = 1, count do
        local large = tiles[i]:FigureNeed("numLarge") + 2 * tiles[i]._pad
        local small = tiles[i]:FigureNeed("num") + 2 * tiles[i]._pad
        if large > needLarge then needLarge = large end
        if small > needSmall then needSmall = small end
    end
    -- Every tile across, then two, then one; at each, the large face before the
    -- table face. The first that holds every figure whole wins; where none does, one
    -- across at the table face is the most room a figure can have.
    local across, face = 1, "num"
    local steps = { count, 2, 1 }
    for s = 1, #steps do
        local n = steps[s]
        if n <= count and (s == 1 or n < steps[s - 1]) then
            if needLarge <= shareOf(n) then
                across, face = n, "numLarge"
                break
            elseif needSmall <= shareOf(n) then
                across, face = n, "num"
                break
            end
        end
    end
    local tileW = shareOf(across)
    local captionH = 14
    for i = 1, count do
        local tile = tiles[i]
        tile:SetFace(face)
        call(tile.caption, "SetWidth", math.max(tileW - 2 * tile._pad, 1))
        local h = UI.TextHeight(tile.caption, 14)
        if h > captionH then captionH = h end
    end
    local tileH = 0
    for i = 1, count do
        local h = tiles[i]:Layout(tileW, captionH)
        if h > tileH then tileH = h end
    end
    for i = 1, count do
        local tile = tiles[i]
        local col, row = (i - 1) % across, math.floor((i - 1) / across)
        call(tile, "ClearAllPoints")
        call(tile, "SetPoint", "TOPLEFT", host, "TOPLEFT", col * (tileW + gap),
            -(top + row * (tileH + gap)))
        call(tile, "SetHeight", tileH)
    end
    local rows = math.ceil(count / across)
    return rows * tileH + (rows - 1) * gap, across, face
end
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE CONFIRMATION HALF — UI.DiffPanel, UI.ConfirmButton, UI.SecureCommitButton
-- ════════════════════════════════════════════════════════════════════════════
--
-- These three are the mechanical form of invariant 1: search, ranking, arithmetic,
-- selection and queueing are automatic; every purchase, post, cancel, craft, mail,
-- move, vendor and destroy is PLAYER-CONFIRMED, after a final revalidation that
-- STOPS and shows the difference when any input changed.
--
-- FIVE RULES DECIDE EVERY SHAPE BELOW, and they are not the presentation half's.
--
-- 1. ONE DEREFERENCE OF `perform`, IN ONE OnClick HANDLER. The function a family
--    hands us is stored in a file-local side table the widget never puts on the
--    frame, and it is named at exactly ONE place in this file: inside
--    onConfirmClick, which is installed by the single OnClick registration in
--    UI.ConfirmButton. That is the difference between "we intend to require a
--    click" and "no other code path can reach the call" — no timer, no event, no
--    coroutine and no second accessor can reach it, and a source guard holds it.
--
-- 2. `revalidate` IS A CACHE-ONLY RE-READ AND NEVER ISSUES A QUERY. No auction
--    house can answer synchronously: legacy answers on AUCTION_ITEM_LIST_UPDATE,
--    which carries no correlation token and re-fires uncorrelated, and modern
--    answers on ITEM_SEARCH_RESULTS_UPDATED under a 100-calls-per-minute cap. So
--    the asynchronous `refresh` phase belongs to the SURFACE, before the click,
--    and `revalidate` re-reads only what the client already holds: GetMoney, the
--    item count, the plan's expiry, the resolved cap, the already-delivered row and
--    its fingerprint. The source guard bans every query symbol from a revalidate
--    body anywhere under addon/UI/.
--
-- 3. THREE MECHANISMS, BECAUSE A HARDWARE EVENT IS NECESSARY AND NOT SUFFICIENT.
--    The capability matrix classifies most of the money calls #protected —
--    callable only from secure code — so a design that dereferenced `perform`
--    inside an ordinary OnClick would fire ADDON_ACTION_FORBIDDEN on first use for
--    five of the eight families. `insecure-call` is for the calls the matrix tags
--    #hwevent and NOT #protected; `secure-forward` hands the click to a
--    SecureActionButtonTemplate sibling whose attributes declare the action; and
--    `player-executes` is the guided-manual arm, where there is no button at all
--    and the outcome is OBSERVED rather than called. An uncleared family defaults
--    to player-executes, never to insecure-call.
--
-- 4. AN OUTCOME NEVER ARMS THE NEXT ACTION, AND AN UNKNOWN LATCHES. After any
--    outcome the widget clears its context and disables itself; the surface may arm
--    the next row immediately, but the player must click again. An `unknown`
--    outcome — the client neither confirmed nor refused — LATCHES its taskUid, so a
--    later arm of that task is review-only until a fresh observation clears it. An
--    unknown that silently re-arms is how a double purchase happens.
--
-- 5. BLIZZARD'S OWN CONFIRMATION IS NEVER SUPPRESSED AND NEVER CLICKED. A visible
--    StaticPopup is a THIRD state between pending and the outcome: while it stands,
--    the pending deadline is suspended, because a player who takes fifteen seconds
--    to read a disenchant warning must not be recorded as `unknown` on an action
--    that then succeeded. Detection is read-only and feature-detected. Nothing in
--    this file hides a popup or clicks one of its buttons.

-- How old a context may be when the player clicks it. Beyond this the button is in
-- the `stale` presentation and the click routes to the surface's own refresh phase
-- instead of to the action: freshness is VISIBLE, never assumed.
UI.CONFIRM_FRESHNESS_MAX = 30

-- How long a press handed on to an action the player has not been shown must stand
-- armed on screen before a click acts on it. A context opts in by saying when it was
-- first shown (`ctx.shownAt`, on this file's GetTime clock), and a click before the
-- bound does nothing at all: no call, no stop, no outcome. The cancel scan arms its
-- press on the queue's next listing one frame after the click that took a stop down, so
-- the second click of the player's double-click landed on a listing nobody had seen
-- armed and cancelled it (round-5 verifier, 2026-09-29). The addon's own bound for "a
-- double-click is one intent" — VendorHistory.lua's CLEAR_CONFIRM_MIN_SECONDS and
-- Crafting.lua's clear press — and far under any reading pace: no timer ever acts in its
-- place, so the player's next click after it is the action.
UI.CONFIRM_SETTLE_SECONDS = 0.4

-- How long we wait for the client to say what happened before recording `unknown`.
-- Used only where the client offers no deadline of its own — the modern commodity
-- quote offers one and it wins.
UI.CONFIRM_PENDING_TIMEOUT = 10

-- The SECONDARY filter on refusal attribution. The primary filter is the payload:
-- the client names the offending addon and the refused function, so a refusal is
-- ours only when it is blamed on us AND names a call our family makes. The window
-- is what stops a refusal from ten minutes ago being read as this click's.
UI.CONFIRM_REFUSAL_WINDOW = 1.0

-- How long a secure commit button may stand armed. A SecureActionButtonTemplate
-- acts on attributes written BEFORE the click, by insecure code, so the interval
-- between our write and the player's click is the window in which the world can
-- move underneath a declared action. Deliberately well inside CONFIRM_FRESHNESS_MAX:
-- an armed button must never outlive the revalidation that authorised it.
UI.SECURE_ARM_WINDOW = 10

-- ── The confirmation vocabularies ───────────────────────────────────────────
--
-- Same shape and the same reason as the presentation half's: each entry is a
-- one-line function so the literal key sits beside its literal fallback at a
-- resolver call, which is the only shape test_locales' scanner reads — and so
-- nothing is resolved at load, where the locale table does not exist yet.

local CONFIRM_CAPTIONS = {
    BUY_NEXT = function() return label("UI_CONFIRM_BUY_NEXT", "Buy next") end,
    POST_NEXT = function() return label("UI_CONFIRM_POST_NEXT", "Post next") end,
    CANCEL_NEXT = function() return label("UI_CONFIRM_CANCEL_NEXT", "Cancel next") end,
    CRAFT_NEXT = function() return label("UI_CONFIRM_CRAFT_NEXT", "Craft next") end,
    SEND_NEXT = function() return label("UI_CONFIRM_SEND_NEXT", "Send next") end,
    TAKE_NEXT = function() return label("UI_CONFIRM_TAKE_NEXT", "Take next") end,
    MOVE_NEXT = function() return label("UI_CONFIRM_MOVE_NEXT", "Move next") end,
    DESTROY_NEXT = function() return label("UI_CONFIRM_DESTROY_NEXT", "Destroy next") end,
    COMPLETE_PURCHASE = function()
        return label("UI_CONFIRM_COMPLETE_PURCHASE", "Complete purchase")
    end,
    -- What a press stopped on a moved price does on its NEXT click (actionbar-2): it
    -- buys or posts at the figure the difference shows, after its own fresh re-check.
    -- "Review this action" hid that a committing click was one press away.
    BUY_NEW_PRICE = function() return label("UI_CONFIRM_BUY_NEW_PRICE", "Buy at new price") end,
    POST_NEW_PRICE = function()
        return label("UI_CONFIRM_POST_NEW_PRICE", "Post at new price")
    end,
    IN_COMBAT = function()
        return label("UI_CONFIRM_IN_COMBAT", "not while you are in combat.")
    end,
    -- The stale press's word: its click re-reads the list (the surface's refresh
    -- phase). The sentence below is the state line's, never the caption.
    REFRESH = function() return label("UI_CONFIRM_REFRESH", "Refresh") end,
    STALE = function()
        return label("UI_CONFIRM_STALE", "refresh the list, then press again.")
    end,
    -- The vendor-sell mark: a plain press that records the player's own sale, not an
    -- action the addon takes, so it is a non-action verb.
    MARK_SOLD = function() return label("UI_CONFIRM_MARK_SOLD", "Mark as sold") end,
}

-- The caption or sentence for a confirmation id, or nil for an id this build does
-- not ship. nil rather than the id, for the reason UI.ColumnLabel gives: a caption
-- that renders "BUY_NEXTT" is a typo shipped to a player.
function UI.ConfirmCaption(id)
    local entry = type(id) == "string" and CONFIRM_CAPTIONS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The thirteen reasons a revalidation stops an action. CLOSED: a surface that needs
-- a fourteenth adds it here, beside its locale key, rather than passing a sentence.
local DIFF_REASONS = {
    price_changed = function()
        return label("UI_DIFF_REASON_PRICE_CHANGED",
            "the price changed before this could be confirmed.")
    end,
    qty_changed = function()
        return label("UI_DIFF_REASON_QTY_CHANGED",
            "the quantity changed before this could be confirmed.")
    end,
    listing_gone = function()
        return label("UI_DIFF_REASON_LISTING_GONE", "that listing is no longer there.")
    end,
    identity_unprovable = function()
        return label("UI_DIFF_REASON_IDENTITY_UNPROVABLE",
            "the game cannot say which listing that row is.")
    end,
    funds_short = function()
        return label("UI_DIFF_REASON_FUNDS_SHORT",
            "you no longer have the money for this.")
    end,
    cap_exceeded = function()
        return label("UI_DIFF_REASON_CAP_EXCEEDED",
            "this would go over the max price you set.")
    end,
    realm_changed = function()
        return label("UI_DIFF_REASON_REALM_CHANGED",
            "this task list was built for another realm.")
    end,
    item_changed = function()
        return label("UI_DIFF_REASON_ITEM_CHANGED", "that is not the item this task named.")
    end,
    plan_stale = function()
        return label("UI_DIFF_REASON_PLAN_STALE", "your task list is out of date; reload once the desktop app has fetched a new one.")
    end,
    quote_changed = function()
        return label("UI_DIFF_REASON_QUOTE_CHANGED",
            "the auction house quoted a different price.")
    end,
    revalidation_raised = function()
        return label("UI_DIFF_REASON_REVALIDATION_RAISED",
            "the addon hit an error while re-checking; nothing was pressed.")
    end,
    -- The cancel scan's two (AHCancel.lua IDENTITY_REASONS): a bid on the player's own
    -- listing, which is what a modern cancel costs, and its time left ticking into a
    -- shorter band — the listing's own clock, not a listing the game cannot name.
    bid_changed = function()
        return label("UI_DIFF_REASON_BID_CHANGED",
            "a bid landed on that listing before this could be confirmed.")
    end,
    time_left_changed = function()
        return label("UI_DIFF_REASON_TIME_LEFT_CHANGED",
            "the time left on that listing changed before this could be confirmed.")
    end,
}

function UI.DiffReasonText(reason)
    local entry = type(reason) == "string" and DIFF_REASONS[reason] or nil
    if not entry then return nil end
    return entry()
end

-- WHAT CHANGED, as the stop's title (actionbar-5). Every stop was titled "Something
-- changed" whatever moved; the title now names the thing, and the sentence beside it
-- (the lane's own, or the reason above) says what it means. A reason with no title of
-- its own keeps the general one (UI.DiffTitle).
do
    local DIFF_REASON_TITLES = {
        price_changed = function() return label("UI_DIFF_TITLE_PRICE", "Price changed") end,
        quote_changed = function() return label("UI_DIFF_TITLE_PRICE", "Price changed") end,
        qty_changed = function() return label("UI_DIFF_TITLE_QTY", "Quantity changed") end,
        listing_gone = function() return label("UI_DIFF_TITLE_LISTING_GONE", "Listing gone") end,
        identity_unprovable = function()
            return label("UI_DIFF_TITLE_LISTING_UNCLEAR", "Listing unclear")
        end,
        funds_short = function() return label("UI_DIFF_TITLE_FUNDS", "Not enough gold") end,
        cap_exceeded = function() return label("UI_DIFF_TITLE_CAP", "Over your max price") end,
        realm_changed = function() return label("UI_DIFF_TITLE_REALM", "Another realm") end,
        item_changed = function() return label("UI_DIFF_TITLE_ITEM", "Different item") end,
        plan_stale = function()
            return label("UI_DIFF_TITLE_TASK_LIST", "Task list out of date")
        end,
        revalidation_raised = function()
            return label("UI_DIFF_TITLE_CHECK_FAILED", "The re-check failed")
        end,
        bid_changed = function() return label("UI_DIFF_TITLE_BID", "Bid placed") end,
        time_left_changed = function()
            return label("UI_DIFF_TITLE_TIME_LEFT", "Time left changed")
        end,
    }

    -- The title for a stop's reason, or the general one for a reason with none.
    function UI.DiffReasonTitle(reason)
        local entry = type(reason) == "string" and DIFF_REASON_TITLES[reason] or nil
        if entry == nil then return UI.DiffTitle() end
        return entry()
    end
end

-- The eleven field labels the diff renders, and the ONLY keys a diff row may carry.
-- A field a surface cannot name is a field the player cannot read.
local DIFF_FIELD_LABELS = {
    unitPrice = function() return label("DIFF_FIELD_UNIT_PRICE", "Unit price") end,
    totalPrice = function() return label("DIFF_FIELD_TOTAL_PRICE", "Total price") end,
    qty = function() return label("DIFF_FIELD_QTY", "Quantity") end,
    item = function() return label("DIFF_FIELD_ITEM", "Item") end,
    variant = function() return label("DIFF_FIELD_VARIANT", "Variant") end,
    realm = function() return label("DIFF_FIELD_REALM", "Realm") end,
    slot = function() return label("DIFF_FIELD_SLOT", "Listing") end,
    funds = function() return label("DIFF_FIELD_FUNDS", "Your money") end,
    -- The player's names for these two (house style): "Max price", the figure every
    -- pane labels the same way, and "your task list", never "plan".
    cap = function() return label("DIFF_FIELD_CAP", "Max price") end,
    planFreshness = function() return label("DIFF_FIELD_PLAN_FRESHNESS", "Task list age") end,
    -- The current bid on one of the player's own listings (the cancel scan's stop).
    bid = function() return label("DIFF_FIELD_BID", "Bid") end,
}

function UI.DiffFieldLabel(key)
    local entry = type(key) == "string" and DIFF_FIELD_LABELS[key] or nil
    if not entry then return nil end
    return entry()
end

-- How each field renders when a caller does not say. Money is the default for every
-- copper-valued field because a raw integer of copper on a diff panel is the one
-- number a player cannot read at a glance.
UI.DIFF_FIELD_KINDS = {
    unitPrice = "money", totalPrice = "money", funds = "money", cap = "money",
    bid = "money", qty = "count", planFreshness = "count",
    item = "text", variant = "text", realm = "text", slot = "text",
}

-- Which reason a moved fingerprint field states. The FIRST changed field decides,
-- in the caller's own field order, so the sentence a player reads names the thing
-- that actually moved rather than whichever key `pairs` happened to answer first.
local FIELD_REASONS = {
    unitPrice = "price_changed", totalPrice = "price_changed", qty = "qty_changed",
    item = "item_changed", variant = "item_changed", realm = "realm_changed",
    slot = "listing_gone", funds = "funds_short", cap = "cap_exceeded",
    planFreshness = "plan_stale",
}

-- The guided-manual instructions. The matrix recommends the checklist shape for
-- vendoring, destroying and sending mail; the auction families have one per house;
-- and the generic sentence a family with no instruction of its own gets is what keeps
-- "this client will not let us do it for you" from rendering as silence.
local GUIDED_TEXTS = {
    VENDOR = function()
        return label("UI_GUIDED_VENDOR",
            "open the merchant and shift-click this stack to sell it.")
    end,
    DESTROY = function()
        return label("UI_GUIDED_DESTROY",
            "drag this item out of your bags and answer the game's warning.")
    end,
    MAIL_SEND = function()
        return label("UI_GUIDED_MAIL_SEND",
            "open the mailbox, attach this stack and send it yourself.")
    end,
    GENERIC = function()
        return label("UI_GUIDED_GENERIC",
            "the game will not let an addon do this for you; do it yourself and"
            .. " this list follows along.")
    end,
    -- The auction families' own (item 13): what to do and in which tab, in the words
    -- each house's own frame uses — the legacy AuctionFrame's Browse / Bids / Auctions,
    -- the modern house's Buy / Sell / Auctions. Short enough for the 356-px dock.
    -- UI.GuidedTextFor picks the one for the house the player is at.
    BUY_LEGACY = function()
        return label("UI_GUIDED_BUY_LEGACY",
            "buy it in the Browse tab; this list follows along.")
    end,
    BUY_MODERN = function()
        return label("UI_GUIDED_BUY_MODERN", "buy it in the Buy tab; this list follows along.")
    end,
    POST_LEGACY = function()
        return label("UI_GUIDED_POST_LEGACY",
            "post it in the Auctions tab; this list follows along.")
    end,
    POST_MODERN = function()
        return label("UI_GUIDED_POST_MODERN",
            "post it in the Sell tab; this list follows along.")
    end,
    CANCEL = function()
        return label("UI_GUIDED_CANCEL",
            "cancel it in the Auctions tab; this list follows along.")
    end,
}

function UI.GuidedText(id)
    local entry = type(id) == "string" and GUIDED_TEXTS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The five shapes a confirmation button REFUSES TO BUILD in, each with the sentence
-- the surface's own state view shows. A button that cannot revalidate is a button
-- that can only violate invariant 1, so it does not build — and it says so where
-- the player is looking rather than in the chat frame.
local BUILD_REASONS = {
    NO_REVALIDATE = function()
        return label("UI_CONFIRM_NO_REVALIDATE",
            "this action has no way to re-check itself, so it is not offered.")
    end,
    NO_MECHANISM = function()
        return label("UI_CONFIRM_NO_MECHANISM",
            "this action does not say how it would be confirmed, so it is not offered.")
    end,
    NO_PERFORM = function()
        return label("UI_CONFIRM_NO_PERFORM",
            "this action names no call to make, so it is not offered.")
    end,
    NO_SECURE = function()
        return label("UI_CONFIRM_NO_SECURE",
            "this action names no secure button to hand your click to, so it is not offered.")
    end,
    NO_GUIDED = function()
        return label("UI_CONFIRM_NO_GUIDED",
            "this action has no instructions to give you, so it is not offered.")
    end,
}

function UI.ConfirmBuildReason(id)
    local entry = type(id) == "string" and BUILD_REASONS[id] or nil
    if not entry then return nil end
    return entry()
end

-- The diff panel's own three strings. Functions rather than key/fallback PAIRS
-- passed as data, for the reason the presentation half's vocabularies give: the
-- literal key has to sit beside its literal fallback at a resolver call, or
-- test_locales sees neither — the key reads as an orphan a translator will be asked
-- to translate for a surface that never shows it, and the fallback goes unchecked
-- against the shipped value.
function UI.DiffTitle()
    return label("UI_DIFF_TITLE", "Something changed")
end

function UI.DiffReviewCaption()
    return label("UI_DIFF_REVIEW", "Check the new numbers")
end

-- The review press's words on a stop about a listing that has LEFT ("that listing is
-- no longer there"): there are no numbers to check, and its click only moves the list
-- on to the next listing, which it arms to be read, never to be acted on by that click.
function UI.DiffNextListingCaption()
    return label("UI_DIFF_NEXT_LISTING", "Show the next listing")
end

function UI.DiffSkipCaption()
    return label("UI_DIFF_SKIP", "Skip this task")
end

function UI.RefusedTitle()
    return label("UI_REFUSED_TITLE", "The game refused that")
end

function UI.RefusedNext()
    return label("UI_REFUSED_NEXT",
        "you can still do it yourself; this list follows along.")
end

-- The same next step said ON ITS OWN, where it is not spliced after the action bar's
-- title and colon: a section's refused state (Window.lua) gives it its own row, and
-- a standalone sentence starts with a capital (house style). UI.RefusedNext stays the
-- bar's fragment.
function UI.RefusedNextStep()
    return label("UI_REFUSED_NEXT_STEP",
        "You can still do it yourself; this list follows along.")
end

-- What a refusal the client blamed on us says (actionbar-9): the press it blocked, by
-- the words the player read on it, never the family token or the client's event
-- constant ("the game blocked buy (ADDON_ACTION_FORBIDDEN).").
function UI.RefusedBecauseText(caption)
    if type(caption) == "string" and caption ~= "" then
        return BBB.FormatLabel("UI_REFUSED_BECAUSE", "the game blocked the addon's %s press.",
            caption)
    end
    return label("UI_REFUSED_BECAUSE_PRESS", "the game blocked the addon's press.")
end

-- The title already says to answer the game's window; the sentence says what that
-- wait means, short enough to sit beside the title in the 356-px dock.
function UI.BlizzardConfirmText()
    return label("UI_STATE_BLIZZARD_CONFIRM", "nothing goes ahead until you answer it.")
end

-- THE TRY PRESS NAMES WHAT IT UNLOCKS (actionbar-1, cancel-1, copy-10). It was "let
-- the addon try the button", lower case and about the addon's internals, in the
-- primary slot. Given the press it would bring back ("Buy next", "Cancel next") it
-- says "Enable Buy next": the click only moves the family up one rung, and the
-- purchase is still that separate press after its own re-check (decision 3). Without
-- one, the plain sentence-case words.
function UI.TryButtonText(caption)
    if type(caption) == "string" and caption ~= "" then
        return BBB.FormatLabel("UI_CONFIRM_TRY_ENABLE", "Enable %s", caption)
    end
    return label("UI_CONFIRM_TRY_BUTTON", "Use the addon's button")
end

function UI.TryWarningText()
    return label("UI_CONFIRM_TRY_WARNING",
        "The game may answer with a blocked-action message; nothing else happens if it does.")
end

function UI.TaskHeldText()
    return label("UI_CONFIRM_TASK_HELD",
        "another copy of this list already has that task armed.")
end

function UI.UnknownLatchText()
    return label("UI_CONFIRM_UNKNOWN_LATCH",
        "The game never said whether that went through. Check"
        .. " your bags and mail before trying again.")
end

function UI.DisarmedText()
    return label("UI_CONFIRM_DISARMED", "something moved, so this stood down.")
end

function UI.ArmExpiredText()
    return label("UI_CONFIRM_ARM_EXPIRED", "this action waited too long and stood down.")
end

function UI.ArmCombatText()
    return label("UI_CONFIRM_ARM_COMBAT",
        "the game will not let this be set up while you are in combat.")
end

-- ONE TITLE PER STATE (A8-6, spec 2026-09-22 section 2.4). A single title ("this
-- client refused that action") used to head the stale sentence, the unknown latch,
-- the Blizzard wait and a stood-down row: an UNKNOWN purchase titled "refused"
-- invites the player to buy it again by hand. `idle` and `ready` carry none — the
-- action bar hides its state line for both — and the danger register belongs to
-- `refused` and `unknown` alone.
local ACTION_TITLES = {
    pending = function() return label("UI_ACTION_TITLE_PENDING", "Waiting for the game") end,
    blizzard_confirm = function()
        return label("UI_ACTION_TITLE_ASK", "Answer the game's window")
    end,
    review = UI.DiffTitle,
    stale = function()
        -- Short enough to sit beside the dock's row-2 presses: the longer "These
        -- numbers are out of date" took a row of its own and ran off the dock's foot.
        return label("UI_ACTION_TITLE_STALE", "Numbers out of date")
    end,
    unknown = function() return label("UI_ACTION_TITLE_UNKNOWN", "Not confirmed") end,
    refused = UI.RefusedTitle,
    -- A word that promises nothing (actionbar-9): "Stood down" titled a permanent
    -- limit, a by-hand instruction and a refusal alike, and "Paused" would promise a
    -- resume no timer ever makes. Nor "Not available" (the actionbar review, R4): it
    -- also heads the transient stops whose sentence offers the press again at once
    -- ("…press Move all to go on" over an enabled Move all). "Not done" says what
    -- happened and fits both.
    disarmed = function() return label("UI_ACTION_TITLE_DISARMED", "Not done") end,
    -- A row the surface cannot act on yet, in the row badge's own word and register
    -- (UI.STATUS_IDS "blocked": the amber "!" and "Blocked"). A stand-down titled
    -- "Blocked" used to wear `disarmed`'s muted "-" over a row whose badge was the
    -- amber "!", one state in two glyphs and two hues.
    blocked = function() return UI.StatusWord("blocked") end,
    guided = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end,
    done = function() return label("UI_ACTION_TITLE_DONE", "Done") end,
    -- The fight: every press greys, and the line says so and when it returns.
    combat = function() return label("UI_ACTION_TITLE_COMBAT", "In combat") end,
}

function UI.ActionTitle(kind)
    local entry = type(kind) == "string" and ACTION_TITLES[kind] or nil
    if entry == nil then return nil end
    return entry()
end

-- The pending state's sentence: what the player is looking at while the game has
-- the action and nothing has answered yet.
function UI.PendingText()
    return label("UI_ACTION_PENDING_BECAUSE",
        "the game has not answered yet; nothing else will be pressed.")
end

-- The combat state's sentence. True on every path that greys a press for a fight: the
-- press's own PLAYER_REGEN_ENABLED re-enables it, and the window re-arms what it
-- disarmed (Window.lua OnUIWindowCombatEnd). Nothing acts on its own when it does.
function UI.CombatText()
    return label("UI_ACTION_COMBAT_BECAUSE", "this comes back when the fight ends.")
end

-- ── The mechanism registry (per family, per flavor, per generation) ─────────
--
-- Three mechanisms, and which one a family gets is a CLIENT fact, not a preference:
-- the defaults below are read straight off the capability matrix's own restriction
-- table, a "try the button" affordance lets the player attempt the stronger one
-- once, a clean click upgrades it and a refusal degrades it — and the answer is
-- remembered per (family, flavor, generation), because the same family is a
-- different call on a legacy auction house than on a modern one.
--
-- DERIVED FROM THE MATRIX, NOT CHOSEN. Every cell below is the matrix's section
-- 11.3 row for the call that family makes on that generation:
--
--   buy      legacy PlaceAuctionBid              #hwevent, no protected column
--            modern PlaceBid / StartCommodities  protected since 9.1.5
--   post     legacy PostAuction                  "restricted"
--            modern PostItem / PostCommodity     #hwevent, no protected column
--   cancel   legacy CancelAuction                no restriction row at all
--            modern C_AuctionHouse.CancelAuction macro-protected since 9.1.5
--   craft    legacy DoTradeSkill                 no restriction row at all
--            modern C_TradeSkillUI.CraftRecipe   "requires untainted execution"
--   mail     SendMail                            #protected
--   vendor   C_Container.UseContainerItem        #protected
--   move     C_Container.PickupContainerItem     "AllowedWhenUntainted"
--   destroy  the cast / UseContainerItem         #protected
--
-- A FAMILY THIS TABLE DOES NOT NAME GETS player-executes. That asymmetry is the
-- whole safety property: guessing insecure-call for an unclassified family is how a
-- surface ships a button that fires ADDON_ACTION_FORBIDDEN on a player's first
-- click, while guessing player-executes costs them one manual click they can undo
-- by pressing "try the button".
--
-- TWO ROWS ARE THE OWNER'S, NOT THE MATRIX'S (2026-09-25, the in-game local-first
-- overhaul, F8): `craft` on the modern house and `move` on both start on the plain
-- call. The matrix reads CraftRecipe as "requires untainted execution" and the
-- container pickup as "AllowedWhenUntainted", and a call from our own OnClick is
-- untainted until something taints it — so the menus that now work on their own try
-- the button first rather than making every craft and every move a manual click.
-- What keeps that safe is the ladder, unchanged: a client refusal on our press
-- (ADDON_ACTION_BLOCKED or ADDON_ACTION_FORBIDDEN) degrades the family to
-- player-executes through the registry, the latch holds it there, and the surface
-- builds the guided row from then on. The evidence cells stay unverified
-- (Actions.lua): the owner's in-game checks — IC24 for a crafting batch, IC26 and
-- LOG-25 W2 for moves — record the answer, and a cell flips only with that evidence.
local MECHANISM_INSECURE = "insecure-call"
local MECHANISM_SECURE = "secure-forward"
local MECHANISM_GUIDED = "player-executes"

local MECHANISMS = {
    [MECHANISM_INSECURE] = true,
    [MECHANISM_SECURE] = true,
    [MECHANISM_GUIDED] = true,
}

local MECHANISM_DEFAULTS = {
    buy = { legacy = MECHANISM_INSECURE, modern = MECHANISM_GUIDED },
    post = { legacy = MECHANISM_GUIDED, modern = MECHANISM_INSECURE },
    cancel = { legacy = MECHANISM_INSECURE, modern = MECHANISM_GUIDED },
    craft = { legacy = MECHANISM_INSECURE, modern = MECHANISM_INSECURE },
    mail = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    vendor = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    vendor_sell = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    vendor_buy = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
    move = { legacy = MECHANISM_INSECURE, modern = MECHANISM_INSECURE },
    destroy = { legacy = MECHANISM_GUIDED, modern = MECHANISM_GUIDED },
}

-- ONE STORE, AND IT IS THE REGISTRY'S. `Actions.lua` already remembered a refusal
-- per (flavor, generation, family) because its adapters are where a client refusal
-- arrives, and this file used to keep a SECOND record under its own key shape. Two
-- records is two answers: an adapter's degrade left the registry on guided manual
-- while this half kept building the call the client had just refused, and every
-- click then dead-ended in `ArmAction`'s `player_executes` with nothing on screen.
-- So the record lives once, in `Actions.lua`, and this half reads and writes it
-- through `BBB:StoredActionMechanism` / `BBB:RememberActionMechanism` /
-- `BBB:DegradeActionMechanism`.
--
-- What stays HERE is the DEFAULT for a family nothing has been observed about, and
-- it stays because it is the finer reading: the registry declares one default per
-- family from its call's protection class, while the table above splits that by
-- auction generation, which is a real distinction (PostAuction is "restricted" on
-- the legacy house; PostItem is a plain hardware-event call on the modern one).
-- The two are ordered rather than merely different, and the ordering is the safety
-- property test_ui_confirm.lua pins: WHERE THIS TABLE SAYS insecure-call, THE
-- REGISTRY SAYS insecure-call TOO. A surface therefore never builds a button over a
-- family the arm gate would refuse; the reverse — a guided row where the registry
-- would have allowed the call — costs the player one press of "try the button".
local function currentGeneration()
    if type(BBB.AuctionGeneration) ~= "function" then return "unknown" end
    local ok, value = pcall(BBB.AuctionGeneration, BBB)
    if ok and type(value) == "string" then return value end
    return "unknown"
end

-- A registry read that answers rather than raises, and answers nil on a build whose
-- Actions.lua never loaded. Nil there is the fail-safe direction: the surface falls
-- back to this file's own default table, which is the stricter of the two.
local function registryAnswer(method, ...)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end

-- WHICH INSTRUCTION AN AUCTION FAMILY GIVES, per house (item 13). The two houses name
-- their tabs differently, so buying and posting say the tab the player is looking at;
-- cancelling is in the Auctions tab on both. A house this addon cannot identify gets
-- no tab name it might get wrong: the family answers nil there and the generic
-- sentence stands.
local FAMILY_GUIDED = {
    buy = { legacy = "BUY_LEGACY", modern = "BUY_MODERN" },
    post = { legacy = "POST_LEGACY", modern = "POST_MODERN" },
    cancel = { legacy = "CANCEL", modern = "CANCEL", unknown = "CANCEL" },
}

-- The family's own guided instruction on THIS client's auction house, or nil where it
-- has none. Resolved at call time, so a house identified after the build is read.
function UI.GuidedTextFor(family)
    local row = type(family) == "string" and FAMILY_GUIDED[family] or nil
    if row == nil then return nil end
    local id = row[currentGeneration()]
    if id == nil then return nil end
    return UI.GuidedText(id)
end

-- The shipped default for a family on THIS client, with no stored record consulted.
function UI.MechanismDefault(family, generation)
    if generation == nil then generation = currentGeneration() end
    local row = type(family) == "string" and MECHANISM_DEFAULTS[family] or nil
    if not row then return MECHANISM_GUIDED end
    return row[generation] or MECHANISM_GUIDED
end

-- The forward rung the REGISTRY declares for a family, or nil where it declares
-- none. One reader for both halves below, so "does this family have a secure
-- forward" is answered in exactly one place and by the registry's own table rather
-- than by a second list kept here (BBB-430-95 removed that list; it had `cancel` in
-- it while the registry did not).
local function declaredTry(family)
    local families = type(BBB.ACTION_FAMILIES) == "table" and BBB.ACTION_FAMILIES or nil
    local declared = families and families[family] or nil
    return declared and declared.tryMechanism or nil
end

-- What this family's surfaces should build TODAY: the record the registry holds
-- where the player's own client has already answered, the matrix default where it
-- has not.
function UI.ConfirmMechanism(family)
    local stored = registryAnswer("StoredActionMechanism", family)
    -- A stored forward for a family the registry declares no forward FOR is not a
    -- mechanism this build can perform, so it reads as no record at all rather than
    -- being honoured. The store outlives the code that wrote it and travels between
    -- installs of one account, and a surface handed `secure-forward` for a family
    -- whose opts carry no `secure` block builds NOTHING (`NO_SECURE`) — the cancel
    -- lane with no affordance at all. Fail towards the matrix default, which is the
    -- stricter of the two answers (BBB-430-95).
    if stored == MECHANISM_SECURE and declaredTry(family) ~= MECHANISM_SECURE then
        stored = nil
    end
    if MECHANISMS[stored] then return stored end
    return UI.MechanismDefault(family)
end

-- What "try the button" would attempt, or nil when the family is already on the
-- strongest mechanism it has. Never answers player-executes: trying the arm you are
-- already on is not an affordance, it is a button that does nothing.
--
-- The RUNG IS THE REGISTRY'S `tryMechanism`, not a second table here, so a forward is
-- offered only where Actions.lua's family table declares one, and a rung is a promise
-- that some surface builds it. Every #protected family's honest attempt is otherwise
-- the plain call, `destroy`'s included: the capability matrix documents a
-- SecureActionButtonTemplate route for its container use, but nothing ships that
-- builds that forward. `cancel` is in the plain-call group for a reason of its own:
-- the only forward it could name is a click on Blizzard's own cancel button, and that
-- button acts on the owner-list SELECTION this addon never writes, so a forwarded
-- press would land on a listing no revalidation of ours ever saw (BBB-430-95). A
-- family the registry does not declare — nothing this addon commits — gets the plain
-- call as its candidate.
function UI.MechanismCandidate(family)
    local current = UI.ConfirmMechanism(family)
    if current ~= MECHANISM_GUIDED then return nil end
    local candidate = declaredTry(family) or MECHANISM_INSECURE
    if not MECHANISMS[candidate] or candidate == MECHANISM_GUIDED then return nil end
    return candidate
end

-- The upgrade half of the affordance: a mechanism that produced a clean outcome on
-- this client is remembered, so the player is asked once and not once per session.
-- THE REFUSAL THE PLAYER JUST MET, per family, for this session only (the gap the
-- 2026-10-12 audit named). A refusal degrades the family and the surface rebuilds its
-- press as the guided row at once, so the bar went straight to "Your move" and the
-- player never read that the game had blocked the press they made. The guided row
-- reads this and says so over the instruction until the player tries the press
-- again or does the action by hand. A degrade remembered from an earlier session is
-- not this: by then "Your move" is simply how the family works here.
-- One table for the confirm machinery's newer helpers, filled further down: this
-- file's main chunk is at Lua's cap of 200 locals.
--
-- THE REFUSAL BELONGS TO THE TASK IT HAPPENED ON (the actionbar review, R7). It was
-- one flag per family, so after one refused Buy next every later buy task in the
-- session opened under "The game refused that" over a press nobody had made. Each
-- record now names its task (`task`: the task uid, or a local row's key), and the
-- guided row says it only over that task, whichever other rows draw in between.
local confirmKit = { refusals = {} }

-- True while a refusal of this family in this session is held. With `taskUid`, true
-- only where the refusal was met on that task (or names none, a refusal no task
-- could be read for).
function UI.MechanismRefusedThisSession(family, taskUid)
    local held = type(family) == "string" and confirmKit.refusals[family] or nil
    if held == nil then return false end
    if taskUid == nil or held.task == nil then return true end
    return held.task == taskUid
end

-- The identity a refusal is recorded under and a guided row is matched by: the
-- task's uid, else the local key a surface's own row carries (a Logistics rule row,
-- a local list line), else none.
function confirmKit.refusalKey(ctx)
    if type(ctx) ~= "table" then return nil end
    if ctx.taskUid ~= nil then return ctx.taskUid end
    return ctx.localKey
end

-- What the guided row's title says over `key`: the refusal, only over the task it was
-- met on (or over anything, for a refusal recorded with no identity at all). PURE: a
-- render retires nothing, so two rows of one family over two tasks each say what is
-- theirs whichever draws first. The record goes where the refusal is answered: a
-- confirmed outcome, the press asked back (UpgradeMechanism), or a newer refusal.
function confirmKit.refusalSays(family, key)
    local held = type(family) == "string" and confirmKit.refusals[family] or nil
    return held ~= nil and (held.task == nil or held.task == key)
end

function UI.UpgradeMechanism(family, mechanism)
    if mechanism == MECHANISM_GUIDED or not MECHANISMS[mechanism] then return false end
    local remembered = registryAnswer("RememberActionMechanism", family, mechanism) and true
        or false
    if remembered and type(family) == "string" then confirmKit.refusals[family] = nil end
    return remembered
end

-- The degrade half, and it is the one that must never be skipped: a family the
-- client refused goes to guided-manual and STAYS there until the player asks again.
-- The registry's own degrade is what runs, so the same refusal that stops this
-- surface building a button also drops the family's standing arm and states why.
--
-- `taskUid` (optional) is the task the refused press was armed for, which the
-- guided row's "The game refused that" is about and no later task is.
function UI.DegradeMechanism(family, reason, taskUid)
    if type(reason) ~= "string" then reason = "refused_by_client" end
    local degraded = registryAnswer("DegradeActionMechanism", family, reason) and true or false
    if degraded and reason == "refused_by_client" and type(family) == "string" then
        confirmKit.refusals[family] = { task = taskUid }
    end
    return degraded
end

-- ── Presses sized to their captions (item 9e of the in-game UI overhaul) ────
--
-- A press on an action bar, on the diff panel's head row or on the try row was a
-- hand-typed width: a 200-px primary slot under "let the addon try the button"
-- (203.7 px in the render harness at a 40%-wider translation, before any padding), a
-- 160-px Review press under "Check the new numbers" (177.7). A press is now its
-- caption plus ACTION_BAR_PRESS_PAD each side, never under the width it declared and
-- never over its ceiling.
--
-- THE MOST ONE PRESS MAY TAKE. 280, because the widest caption the confirm machinery
-- writes on a primary — the stale one, "refresh the list, then press again." — is
-- 241.4 px in the render harness at a 40%-wider translation, 265.4 padded, and a
-- 688-px well carrying a 280-px primary beside a 200-px secondary still leaves the
-- context line more than its minimum. In a narrow bar the context line's minimum
-- bounds the primary first (UI.ActionBar's Layout).
UI.ACTION_BAR_PRESS_MAX = 280
local ACTION_BAR_PRESS_PAD = 12

-- A press's OWN width: the size SetWidth gave it, never the rectangle anchors
-- resolve it to. `ignoreRect` asks a modern client for exactly that; an older one
-- ignores the argument, and a press with no anchor left answers its own size there
-- too, which is why the bar clears a press's anchors before it asks. nil for a press
-- that declared none.
local function ownWidth(button)
    local ok, w = call(button, "GetWidth", true)
    if ok and type(w) == "number" and w > 0 then return w end
    return nil
end

-- The region a press draws its word in, or nil for a press with no word of its own
-- (Shopping's "Load page N" hangs its word on a child label, and keeps its declared
-- width).
local function captionRegion(button)
    if type(button) ~= "table" then return nil end
    if type(button.caption) == "table" then return button.caption end
    local ok, region = call(button, "GetFontString")
    if ok and type(region) == "table" then return region end
    return nil
end

-- What a press needs to show its whole caption: the word's own width and
-- ACTION_BAR_PRESS_PAD either side, or 0 for a press with no word.
local function captionNeed(button)
    local region = captionRegion(button)
    if region == nil then return 0 end
    local w = UI.TextWidth(region, 0)
    if w <= 0 then return 0 end
    return math.ceil(w + 2 * ACTION_BAR_PRESS_PAD)
end

-- A press as wide as its caption asks, never under `floor` (its declared width) and
-- never over `ceiling`.
local function fitWidth(button, floor, ceiling)
    local width = captionNeed(button)
    if floor ~= nil and width < floor then width = floor end
    if ceiling ~= nil and width > ceiling then width = ceiling end
    return width
end

-- The caption held INSIDE its press. A button's word region has no width of its own,
-- so a press laid out narrower than its word — at a ceiling, or squeezed so a row
-- fits its bar — drew the word across its neighbours. Bounded to the press (2 px each
-- side), the client cuts it with an ellipsis instead; a word that fits is centred in
-- the bound exactly as before.
local function boundCaption(button, width)
    local region = captionRegion(button)
    if region == nil or type(width) ~= "number" then return false end
    local inner = width - 2 * themeSpace("xs", 2)
    if inner < 1 then inner = 1 end
    return (call(region, "SetWidth", inner))
end

-- Size a free-standing press to its caption and hold the word inside it.
local function fitPress(button, floor, ceiling)
    if type(button) ~= "table" then return nil end
    local width = fitWidth(button, floor, ceiling)
    call(button, "SetWidth", width)
    boundCaption(button, width)
    return width
end

-- ── UI.TryMechanismRow ──────────────────────────────────────────────────────
--
-- THE OTHER HALF OF THE LADDER, and without it the ladder only went down. A degrade
-- is persisted per (flavor, generation, family), so one `ADDON_ACTION_FORBIDDEN` —
-- which another addon's taint can cause, and which a client patch can fix — left the
-- family on guided manual across every later reload with no shipped press that could
-- undo it. Ruling B.3 asks for exactly this: "persisted per (flavor, generation)
-- with a 'try again' affordance".
--
-- ONE ROW, MOUNTED ONCE, BY THE GUIDED ROW ITSELF. The guided row IS the state the
-- ladder degrades to, so `UI.ConfirmButton` hangs this off every one it builds —
-- Shopping's Buy-next, Auctioning's Post-next and its difference press, the cancel
-- lane's Cancel-next, and every other family that lands there. Three surfaces
-- spelling one press three times is how two of them come to disagree about when it
-- is offered; what each surface owns instead is `onMechanismChanged`, its own
-- remount of the control that read the mechanism at build.
--
-- IT IS NOT A CONFIRMATION and deliberately not a `UI.ConfirmButton`: nothing
-- economic happens here. It records which call the NEXT attempt is allowed to make,
-- and that attempt is still a separate player press, after its own live
-- revalidation. The warning beside it says what a client that still refuses will
-- look like, so the press is informed rather than hopeful.
function UI.TryMechanismRow(parent, opts)
    opts = options(opts) or {}
    local family = opts.family
    if type(family) ~= "string" then return nil end

    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("nav", 24),
        point = opts.point,
    })
    if not frame then return nil end
    frame._family = family

    local pressFloor = opts.pressWidth or 120
    -- The press the upgrade would bring back, in the words the player would read on
    -- it ("Buy next"), resolved at call time; nil where the caller names none.
    local captionFn = type(opts.captionFn) == "function" and opts.captionFn or nil
    local function words()
        local caption = nil
        if captionFn ~= nil then
            local ok, text = pcall(captionFn)
            if ok and type(text) == "string" then caption = text end
        end
        return UI.TryButtonText(caption)
    end
    frame._words = words
    -- A GHOST press, never the accent: the try press is a choice beside the player's
    -- own move, not the action, and on a bar it sits with the other quiet presses
    -- rather than in the primary slot (actionbar-1). Not "primary" either: that would
    -- make an attempt the game may refuse the call to action (cancel-1's verifier).
    frame.press = UI.Button(frame, {
        kind = "ghost", width = pressFloor,
        point = { "LEFT", frame, "LEFT", 0, 0 },
        onClick = function() frame:Try() end,
    })
    if frame.press ~= nil then frame.press:SetWords(words) end
    frame.warning = UI.Label(frame, {
        font = "small", color = "text.low", wrap = true,
        width = opts.warningWidth or 240,
        point = { "LEFT", frame.press or frame, frame.press and "RIGHT" or "LEFT",
            themeSpace("sm", 4), 0 },
    })

    function frame:Family() return family end

    --- What this press would attempt, or nil when there is nothing to offer.
    function frame:Candidate() return UI.MechanismCandidate(family) end

    --- Offered only while the family is on guided manual. A row that stayed on
    --- screen after the upgrade would be a press that does nothing, which is the
    --- affordance this one exists to replace.
    function frame:Refresh()
        if self:Candidate() == nil then
            call(self, "Hide")
            self:RelayoutBar()
            return false
        end
        call(self.press, "Refresh")
        -- As wide as its own word (item 9e): a caption longer than the press's
        -- declared width used to run past its edge. On a bar too: the bar places the
        -- press among its quiet presses at the width it answers here.
        fitPress(self.press, pressFloor, UI.ACTION_BAR_TERTIARY_MAX)
        if self.warning ~= nil then applyText(self.warning, UI.TryWarningText()) end
        call(self, "Show")
        self:RelayoutBar()
        return true
    end

    --- The press's words, as the bar's hover reads them.
    function frame:Words() return words() end

    --- A bar this row's press sits on lays itself out again when the press comes or
    --- goes, so the presses beside it close the gap rather than leave one.
    function frame:RelayoutBar()
        local bar = self._bar
        if type(bar) == "table" and type(bar.Layout) == "function" then
            pcall(bar.Layout, bar)
        end
    end

    --- The press. Moves the family up one rung through the single store and hands
    --- the surface its own repaint, because the confirm control beside this row read
    --- its mechanism when it was built.
    ---
    --- BOTH halves of the ladder are named even though one table now backs them: the
    --- registry's `UpgradeActionMechanism` is what also clears the degraded level and
    --- re-probes, and `UI.UpgradeMechanism` is what a family the registry does not
    --- declare would go through. The second write is the same value as the first.
    function frame:Try()
        local candidate = self:Candidate()
        if candidate == nil then return false end
        local upgraded = registryAnswer("UpgradeActionMechanism", family) and true or false
        local remembered = UI.UpgradeMechanism(family, candidate)
        if not (upgraded or remembered) then return false end
        self:Refresh()
        if type(opts.onUpgrade) == "function" then pcall(opts.onUpgrade, candidate) end
        return true
    end

    frame:Refresh()
    return frame
end

-- ── UI.DiffPanel ────────────────────────────────────────────────────────────
--
-- The panel a stopped action renders into. It shows the TASK'S OWN numbers and
-- nothing else — the workflow-plans section 4.2 contract — and only the fields the
-- diff actually carries: a row for a field that did not move is a row that invites
-- the player to check something nothing changed.
--
-- The row pool GROWS ONCE and never shrinks, like the chart's column pool, and for
-- the same reason: a diff is rendered on the click path, where building four frames
-- is four frames the player waits for.
local DIFF_ROW_HEIGHT = 16

-- A resolved word onto a UI.Button that did not declare it at build, through the
-- same three steps the button's own Refresh takes: the caption region made on demand
-- (a template-less button has none, and its SetText renders nothing), the one text
-- sink, and the degraded arm for a client with no SetFontString. Skipping the first
-- step is how the diff panel's Review and Skip presses drew as a wordless fill and an
-- empty box (the render harness, 2026-09-22).
local function writeCaption(button, text)
    if type(button) ~= "table" then return false end
    call(button, "EnsureCaption")
    local placed = applyText(button, text)
    if button._ownCaption ~= nil then return applyText(button._ownCaption, text) end
    return placed
end

-- The bar layout's own figures (spec section 2.4): a head row carrying the panel's
-- presses, then one 16-px row per moved field, the whole panel capped at 96. THE HEAD
-- ROW EXISTS ONLY WHILE IT CARRIES A PRESS: a panel with no review of its own to offer
-- and no Skip starts its field rows at its top edge (item 9f). 28 rather than 24 since
-- its presses are the bar's own 24-px height (actionbar-3), with 2 px above and below;
-- the cap still holds four field rows under it.
local DIFF_BAR_HEAD = 28
local DIFF_BAR_MAX = 96
-- The panel's two presses' declared widths, the floors their captions size them from.
local DIFF_REVIEW_WIDTH = 160
local DIFF_SKIP_WIDTH = 120

-- A bar-layout row, READ LEFT TO RIGHT AS A SMALL TABLE (actionbar-5): the field's
-- name in a column measured to the widest name the diff carries, then what it was
-- (text.mid), the arrow, and what it is now (text.hi), straight after the name. The
-- values used to be pinned to the far right edge with the name at the far left, about
-- 680 px apart on the 688-px tab, and both sides wore the same colour, so nothing
-- said which number was the new one. Money renders in table form, so the difference
-- a player reads carries every denomination (D2). The arrow stays ASCII: the client
-- font check in test_locale_translations is why.
local function barDiffRow(panel, index)
    local pad = themeSpace("md", 8)
    local top = -(panel._barHead + (index - 1) * DIFF_ROW_HEIGHT)
    local row = UI.Frame(panel, {
        height = DIFF_ROW_HEIGHT,
        point = {
            { "TOPLEFT", panel, "TOPLEFT", pad, top },
            { "TOPRIGHT", panel, "TOPRIGHT", -pad, top },
        },
    })
    if not row then return nil end
    -- Every cell starts at the row's left; layoutDiffColumns places them.
    local at = { "LEFT", row, "LEFT", 0, 0 }
    row.name = UI.Label(row, { font = "body", color = "text.mid", point = at })
    row.wasMoney = UI.MoneyText(row, { mode = "table", color = "text.mid", point = at })
    row.wasValue = UI.Value(row, { color = "text.mid", point = at })
    row.arrow = UI.Label(row, { font = "body", color = "text.mid", justify = "CENTER",
        point = at })
    row.nowMoney = UI.MoneyText(row, { mode = "table", color = "text.hi", point = at })
    row.nowValue = UI.Value(row, { color = "text.hi", point = at })
    panel.rows[index] = row
    return row
end

-- THE BAR ROWS' COLUMNS ARE MEASURED (item 9g, actionbar-5). The name column is as
-- wide as the widest name the diff shows (never under DIFF_NAME_MIN, never over two
-- fifths of the row); both value columns are as wide as the widest value, one width
-- for both sides and every row, so the arrows line up and a column's figures end on
-- one edge; the arrow is as wide as its glyphs. A long text value (an item's name) is
-- held to what the row leaves after the name, and is cut at its column past that.
local DIFF_NAME_MIN = 60

local function shownDiffCell(row, side)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local ok, shown = call(money, "IsShown")
    if ok and shown then return money end
    return side == "was" and row.wasValue or row.nowValue
end

local function placeDiffCell(region, width, offset, row)
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "LEFT", row, "LEFT", offset, 0)
    call(region, "SetWidth", width)
end

local function layoutDiffColumns(panel)
    local count = panel._rowCount or 0
    if panel._layout ~= "bar" or count == 0 then return false end
    local gap = themeSpace("sm", 4)
    -- Between the name column and the first value: wider than the gaps inside the
    -- comparison, so the name reads as the row's label rather than a third value.
    local nameGap = themeSpace("lg", 12)
    local nameW, valueW, arrowW = 0, 0, 0
    for i = 1, count do
        local row = panel.rows[i]
        local name = UI.TextWidth(row.name, 0)
        if name > nameW then nameW = name end
        local was = UI.TextWidth(shownDiffCell(row, "was"), 0)
        local now = UI.TextWidth(shownDiffCell(row, "now"), 0)
        if was > valueW then valueW = was end
        if now > valueW then valueW = now end
        local arrow = UI.TextWidth(row.arrow, 0)
        if arrow > arrowW then arrowW = arrow end
    end
    nameW, valueW, arrowW = math.ceil(nameW), math.ceil(valueW), math.ceil(arrowW)
    if nameW < DIFF_NAME_MIN then nameW = DIFF_NAME_MIN end
    if valueW < 1 then valueW = 1 end
    local rowWidth = panel._rowWidth
    if rowWidth ~= nil then
        local nameCap = math.floor(rowWidth * 2 / 5)
        if nameCap < DIFF_NAME_MIN then nameCap = DIFF_NAME_MIN end
        if nameW > nameCap then nameW = nameCap end
        local cap = math.floor((rowWidth - nameW - nameGap - arrowW - 2 * gap) / 2)
        if cap < 1 then cap = 1 end
        if valueW > cap then valueW = cap end
    end
    local wasLeft = nameW + nameGap
    local arrowLeft = wasLeft + valueW + gap
    local nowLeft = arrowLeft + arrowW + gap
    for i = 1, count do
        local row = panel.rows[i]
        placeDiffCell(row.name, nameW, 0, row)
        placeDiffCell(row.wasMoney, valueW, wasLeft, row)
        placeDiffCell(row.wasValue, valueW, wasLeft, row)
        placeDiffCell(row.arrow, arrowW, arrowLeft, row)
        placeDiffCell(row.nowMoney, valueW, nowLeft, row)
        placeDiffCell(row.nowValue, valueW, nowLeft, row)
    end
    return true
end

local function diffRow(panel, index)
    local existing = panel.rows[index]
    if existing then return existing end
    if panel._layout == "bar" then return barDiffRow(panel, index) end
    local pad = themeSpace("md", 8)
    local top = -(pad + themeRow("nav", 24) + (index - 1) * DIFF_ROW_HEIGHT)
    local row = UI.Frame(panel, {
        height = DIFF_ROW_HEIGHT,
        point = {
            { "TOPLEFT", panel, "TOPLEFT", pad, top },
            { "TOPRIGHT", panel, "TOPRIGHT", -pad, top },
        },
    })
    if not row then return nil end
    row.name = UI.Label(row, {
        font = "body", color = "text.mid", width = 120,
        point = { "LEFT", row, "LEFT", 0, 0 },
    })
    -- Two cells per side, one money and one plain, because a diff carries both kinds
    -- and UI.MoneyText is the ONLY money formatter in this toolkit: a Value that
    -- learned to format copper would be the second formatter this file exists to
    -- prevent.
    row.wasMoney = UI.MoneyText(row, {
        width = 110, point = { "LEFT", row.name or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.wasValue = UI.Value(row, {
        width = 110, point = { "LEFT", row.name or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.arrow = UI.Label(row, {
        font = "body", color = "text.low",
        point = { "LEFT", row.wasMoney or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.nowMoney = UI.MoneyText(row, {
        width = 110, point = { "LEFT", row.arrow or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    row.nowValue = UI.Value(row, {
        width = 110, point = { "LEFT", row.arrow or row, "RIGHT", themeSpace("sm", 4), 0 },
    })
    panel.rows[index] = row
    return row
end

-- One side of one row. `kind` decides which cell shows; the other is hidden, so a
-- money value can never be left standing beside the count that replaced it.
local function fillDiffCell(row, side, value, kind)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local plain = side == "was" and row.wasValue or row.nowValue
    if kind == "money" then
        if plain then call(plain, "Hide") end
        if not money then return false end
        call(money, "Show")
        return money:SetCopper(value)
    end
    if money then call(money, "Hide") end
    if not plain then return false end
    call(plain, "Show")
    -- A figure ends on its column's right edge, so a column of figures lines up; a
    -- word (an item's name) starts on its left, where a reader starts it.
    call(plain, "SetJustifyH", kind == "count" and "RIGHT" or "LEFT")
    if kind == "count" then return plain:SetNumber(value) end
    -- Everything else is a STRING the plan or the client answered, so it takes the
    -- sanitized route: an item name off a website-authored task is off-disk text.
    return plain:SetRaw(value)
end

-- NAMED ShowDiff RATHER THAN Show, and the divergence from the spec's `Show(diff)`
-- is deliberate: `Show` is the client's own frame method, and this file's rule
-- against shadowing one (UI.Button:SetUIEnabled says the same) is what keeps
-- Blizzard's code from calling ours. `panel:Show()` still means what it always did.
--
-- TWO LAYOUTS. The standalone panel (the default) titles itself and states the
-- reason above its rows, with Review and Skip at its foot. `layout = "bar"` is the
-- one UI.ActionBar mounts above its rows: the bar's own state line already titles
-- the stop and states the reason, so the panel's first 24 px carry only its presses,
-- then one 16-px row per moved field, capped at 96 in all (BarHeight).
--
-- A REVIEW PRESS ONLY WHERE THE CALLER HANDS A REVIEW (item 10 of the in-game UI
-- overhaul). The press runs `opts.onReview` and nothing else, so without one it was a
-- press that did nothing — or, on a bar, a second press for the primary's own click
-- path, captioned "Check the new numbers" beside the primary's "Review this action":
-- two words for one action. The primary is the one review press; a surface whose
-- review is a different, non-committing action (Auctioning prices the row again,
-- Cancel scan reads the owned list again) hands its own and keeps the press.
function UI.DiffPanel(parent, opts)
    opts = options(opts) or {}
    local bar = opts.layout == "bar"
    local frame = UI.Panel(parent, {
        width = opts.width, height = opts.height, point = opts.point,
        border = "line.hard",
    })
    if not frame then return nil end
    frame.rows = {}
    frame._layout = bar and "bar" or "panel"
    local pad = frame.padding or themeSpace("md", 8)
    local hasReview = type(opts.onReview) == "function"
    local hasSkip = type(opts.onSkip) == "function"
    frame._barHead = (bar and (hasReview or hasSkip)) and DIFF_BAR_HEAD or 0

    if not bar then
        frame.heading = UI.Label(frame, {
            font = "head", color = "text.mid",
            point = { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
        })
        if frame.heading then frame.heading:SetResolver(UI.DiffTitle) end
        local reasonTop = pad + themeRow("compact", 16)
        frame.reason = UI.Label(frame, {
            font = "body", color = "text.hi", wrap = true, maxLines = 2,
            point = { { "TOPLEFT", frame, "TOPLEFT", pad, -reasonTop },
                { "TOPRIGHT", frame, "TOPRIGHT", -pad, -reasonTop } },
        })
    end
    -- ON A BAR the panel's presses are the bar's own height and kind (actionbar-3,
    -- auctioning-1): the review a surface hands is SECONDARY, because the bar's primary
    -- is the one accent press and the one that commits, and two gold presses 18 px
    -- apart, one that posts and one that only checks, read as equals. Their right edge
    -- sits 1 px inside the panel's border, in line with the primary under it; the
    -- panel's 8-px pad put it 8 px out of line.
    local pressHeight = bar and themeRow("bar", 24) or nil
    local edge = bar and 1 or pad
    frame.skip = UI.Button(frame, {
        kind = "ghost", width = DIFF_SKIP_WIDTH, height = pressHeight,
        point = bar and { "TOPRIGHT", frame, "TOPRIGHT", -edge, -2 }
            or { "BOTTOMRIGHT", frame, "BOTTOMRIGHT", -pad, pad },
        onClick = function()
            if type(opts.onSkip) == "function" then pcall(opts.onSkip, frame._diff) end
        end,
    })
    -- No Skip where nobody handles one: a press that does nothing is the silence
    -- invariant 9 forbids, dressed as a control.
    if frame.skip and not hasSkip then call(frame.skip, "Hide") end
    if hasReview then
        local reviewPoint
        if bar then
            if frame.skip and hasSkip then
                reviewPoint = { "TOPRIGHT", frame.skip, "TOPLEFT", -themeSpace("sm", 4), 0 }
            else
                reviewPoint = { "TOPRIGHT", frame, "TOPRIGHT", -edge, -2 }
            end
        else
            reviewPoint = { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad }
        end
        frame.review = UI.Button(frame, {
            kind = bar and "secondary" or "primary", width = DIFF_REVIEW_WIDTH,
            height = pressHeight, point = reviewPoint,
            onClick = function() pcall(opts.onReview, frame._diff) end,
        })
    end
    call(frame, "Hide")

    -- How tall the bar layout is for the diff it shows: the head row while it carries
    -- a press, then 16 per field, never over 96. Zero for no diff, and zero for a diff
    -- that moved no field on a panel with no press to offer: that panel stays down
    -- rather than drawing an empty strip (item 9f).
    function frame:BarHeight()
        if self._diff == nil then return 0 end
        local h = self._barHead + DIFF_ROW_HEIGHT * (self._fieldCount or 0)
        if h > DIFF_BAR_MAX then h = DIFF_BAR_MAX end
        return h
    end

    -- Re-resolved on demand, like every other captioned widget here: this file loads
    -- before the locale table exists, and a translation installed later has to be
    -- seen without a /reload.
    function frame:Refresh()
        if self.heading then self.heading:Refresh() end
        -- Each press as wide as its word (item 9e), re-measured here because a
        -- translation installed later is a new word.
        if self.review then
            writeCaption(self.review, UI.DiffReviewCaption())
            fitPress(self.review, DIFF_REVIEW_WIDTH, UI.ACTION_BAR_PRESS_MAX)
        end
        if self.skip then
            writeCaption(self.skip, UI.DiffSkipCaption())
            fitPress(self.skip, DIFF_SKIP_WIDTH, UI.ACTION_BAR_PRESS_MAX)
        end
        return true
    end

    frame:Refresh()

    -- Render a diff. Answers how many FIELD rows were drawn, so a caller can tell a
    -- reason-only stop (a listing that vanished carries no field pair) from a
    -- rendering that silently drew nothing.
    function frame:ShowDiff(diff)
        if type(diff) ~= "table" then return false end
        self._diff = diff
        local reason = UI.DiffReasonText(diff.reason)
        if self.reason then
            -- An unnamed reason renders the muted glyph rather than the raw token: a
            -- player reading "qty_chagned" learns nothing, and a test reading a
            -- glyph learns the vocabulary is short a row.
            applyText(self.reason, reason or stateGlyph("muted"))
        end
        local fields = type(diff.fields) == "table" and diff.fields or {}
        local drawn, named = 0, 0
        -- The bar layout draws the rows that fit under its 96-px cap; the rest of a
        -- long diff is still counted, so the panel's height says it was capped.
        local fits = self._layout == "bar"
            and math.floor((DIFF_BAR_MAX - self._barHead) / DIFF_ROW_HEIGHT) or math.huge
        for i = 1, #fields do
            local field = fields[i]
            if type(field) == "table" and DIFF_FIELD_LABELS[field.key] ~= nil then
                named = named + 1
                local row = drawn < fits and diffRow(self, drawn + 1) or nil
                if row then
                    drawn = drawn + 1
                    local kind = field.kind or UI.DIFF_FIELD_KINDS[field.key] or "text"
                    if row.name then row.name:SetResolver(DIFF_FIELD_LABELS[field.key]) end
                    fillDiffCell(row, "was", field.was, kind)
                    if row.arrow then applyText(row.arrow, "->") end
                    fillDiffCell(row, "now", field.now, kind)
                    call(row, "Show")
                end
            end
        end
        self._fieldCount = named
        -- The pool grew once and never shrinks, so what this diff does not cover has
        -- to be hidden: a row left standing is the PREVIOUS stop's numbers drawn
        -- beside this one's, with nothing saying so.
        for i = drawn + 1, #self.rows do call(self.rows[i], "Hide") end
        self._rowCount = drawn
        layoutDiffColumns(self)
        -- Nothing to draw on a bar: no field moved and no press to offer. The diff is
        -- still recorded (the stop stands), but no empty strip goes up for it.
        if self._layout == "bar" and self:BarHeight() <= 0 then
            call(self, "Hide")
            return true
        end
        call(self, "Show")
        return true
    end

    function frame:Clear()
        self._diff, self._rowCount, self._fieldCount = nil, 0, 0
        for i = 1, #self.rows do call(self.rows[i], "Hide") end
        return (call(self, "Hide"))
    end

    function frame:Diff() return self._diff end
    function frame:RowCount() return self._rowCount or 0 end
    function frame:Reason() return self._diff and self._diff.reason or nil end

    -- The width the owning bar lays its rows out in (item 9g), so a long value can be
    -- held to what leaves the field's name its floor.
    function frame:LayoutColumns(width)
        local w = tonumber(width)
        self._rowWidth = w and (w - 2 * pad) or nil
        return layoutDiffColumns(self)
    end

    return frame
end

-- ── UI.ActionBar (spec 2026-09-22 section 2.4, D3) ──────────────────────────
--
-- ONE BAR PER EXECUTION SURFACE, at its foot: one primary press (the surface's
-- UI.ConfirmButton, or its guided row), an optional secondary, ghost tertiaries, a
-- context line of the CURRENT TASK'S OWN numbers (item, quantity, unit, total — the
-- workflow-plans section 4.2 fence), a titled state line, and the mounted diff panel
-- that "stop and show the difference" renders into.
--
--   row 1 (24)  context on the left · tertiaries · try press · secondary · primary
--   row 2 (24)  state glyph · title (body, text.hi) · ":" · sentence (small, text.mid,
--               up to two lines, its whole self in a tooltip past that)
--   diff panel  mounted ABOVE row 1, full width, its head row + 16 per field (<= 96)
--
-- When row 1 cannot also carry the context (the 356-px dock), the tertiaries move to
-- the far left of row 2 and the state line starts after them — or, where they leave
-- the glyph and title less than they need, on a row of its own under them. The bar's
-- height is 48 plus the diff panel while one is shown (plus that row, and the
-- sentence's lines), and a UI.Stack holding it is re-flowed the moment that changes:
-- the list above shrinks rather than the bar overlapping it.
--
-- THE ACCENT SLOT AT THE RIGHT EDGE HOLDS ONLY A PRESS THAT ACTS (actionbar-1). A
-- guided row is the player's own move in the game's window, so it takes no primary
-- width there: the bar's state line carries its instruction under "Your move", and
-- the row, holding only its try press ("Enable Buy next"), is laid out left of the
-- secondary as a quiet, ghost press. A choice beside the player's move, never the
-- call to action.
--
-- A bar whose context YIELDS (`opts.contextYields`) gives the primary its whole
-- caption and the item its whole name before any number: the numbers take what
-- those two leave, each dropped whole rather than cut. For a surface that already
-- shows every figure the bar would repeat, and whose primary is the only route to
-- the action (Shopping, whose band draws the armed listing's count, each and total).
--
-- The bar RENDERS; it decides nothing. Which press is armed, when a review stands,
-- when an outcome settles — all of that is the confirm machinery's, which writes
-- through SetState and ShowDiff. The bar calls no price accessor in any state.
UI.ACTION_BAR_PRIMARY_WIDTH = 150
UI.ACTION_BAR_SECONDARY_MAX = 200
UI.ACTION_BAR_TERTIARY_MAX = 200
-- THE NARROWEST A GUIDED ROW'S TRY PRESS IS CUT TO beside the tertiaries on row 2 (the
-- actionbar review, R1): "Enable Buy next" is 15 characters, and under 100 px a cut
-- translation keeps too little of its word to be read, so the press stays on row 1.
UI.ACTION_BAR_TRY_MIN = 100
-- THE MOST THE STATE SENTENCE ADDS TO A BAR (item 9c): two lines under the title and
-- row 2's own padding under a line, at the small face's nominal 13.2-px line —
-- 2 * 13.2 + (24 - 13.2) / 2 = 31.8, so 32. The bar never grows by more, so a surface
-- that budgets its compact height statically, because its dock does not refit when a
-- stop stands, adds this beside its diff reserve and holds. Where the legibility
-- floor raised the face a step the two lines still fit (2 * 15.6) and only the
-- padding under them narrows. A state line moved to a row of its own (Layout) adds
-- that row besides, so a surface budgeting statically takes the bar's own Height()
-- where it is the larger.
UI.ACTION_BAR_SENTENCE_RESERVE = 32
-- THE NARROWEST COLUMN A SENTENCE MAY TAKE BESIDE ITS TITLE (actionbar-6): two cramped
-- lines in a 75-px column beside "Something changed" read worse than the same words
-- across the full row under it. Beside only where the column is at least this, or two
-- fifths of the bar where that is more.
UI.ACTION_BAR_BESIDE_MIN = 200
local ACTION_BAR_ITEM_WIDTH = 180
local ACTION_BAR_ITEM_MIN = 60
local ACTION_BAR_QTY_WIDTH = 60
local ACTION_BAR_NOTE_MIN = 40
-- The frame height a bar folded away whole keeps (it answers 0 to its host): enough
-- for the client to give the frame a rectangle, too little to show or to catch a click.
local ACTION_BAR_FOLDED_FRAME = 0.001

-- The register a state's glyph wears on the state line. The danger register is
-- `refused` and `unknown` only (spec section 1.4); a wait is info, a stop is warn.
local ACTION_KIND_STATE = {
    pending = "info", blizzard_confirm = "warn", review = "warn", stale = "warn",
    unknown = "danger", refused = "danger", disarmed = "muted", guided = "warn",
    done = "ok", combat = "warn", blocked = "warn",
}

-- The registers a surface may name for a state line in its own words
-- (`model.tone`): a stand-down that is only waiting reads as info, one that is a
-- limit as warn. Never danger, which is `refused` and `unknown` alone.
ctl.ACTION_TONES = { muted = true, info = true, warn = true, ok = true }

-- The sentence a state says when the caller supplies none. `review` has none of its
-- own (the diff's reason is its sentence) and neither has `done` (the lane's outcome
-- sentence is the surface's to give).
local ACTION_KIND_SENTENCE = {
    pending = UI.PendingText,
    blizzard_confirm = UI.BlizzardConfirmText,
    stale = CONFIRM_CAPTIONS.STALE,
    unknown = UI.UnknownLatchText,
    refused = UI.RefusedNext,
    disarmed = UI.DisarmedText,
    guided = function() return UI.GuidedText("GENERIC") end,
    combat = UI.CombatText,
}

-- The context line's numbers in the order they are KEPT when the line is short:
-- the total (what the action costs), then the count (what the task is: "×20"), then
-- the unit, which the other two already imply. The item's name gives up width
-- before any of them (it truncates, and its hover still names it). Rendered in the
-- 688-px well with a secondary and a Skip, keeping the unit over the count read as
-- two unlabelled prices with the task's size missing.
local CONTEXT_PRIORITY = { "contextTotal", "contextQty", "contextUnit" }
local CONTEXT_ORDER = { "contextItem", "contextQty", "contextUnit", "contextTotal" }

-- A protected (secure-template) press cannot be moved, shown or hidden in combat:
-- insecure code trying is a blocked-action line in the player's chat, and the press
-- keeps its last place until combat ends. Every other press moves freely.
local function movable(button)
    local ok, protected = call(button, "IsProtected")
    if not (ok and protected) then return true end
    local lockdown = _G.InCombatLockdown
    if type(lockdown) ~= "function" then return true end
    local fine, inLockdown = pcall(lockdown)
    return not (fine and inLockdown)
end

-- Mount a press across its slot, and answer the press's OWN width, read BEFORE the
-- anchors are replaced (item 9a). Anchored across the slot, a client answers the
-- SLOT's width from GetWidth — and a slot an earlier SetSecondary(nil) folded to 1 px
-- handed the press back 1 px wide, which the bar then laid out. nil when the press
-- cannot move (combat) or declared no width.
local function mount(button, slot)
    if not movable(button) then return nil end
    call(button, "ClearAllPoints")
    local natural = ownWidth(button)
    call(button, "SetPoint", "TOPLEFT", slot, "TOPLEFT", 0, 0)
    call(button, "SetPoint", "BOTTOMRIGHT", slot, "BOTTOMRIGHT", 0, 0)
    call(button, "Show")
    return natural
end

function UI.ActionBar(parent, opts)
    opts = options(opts) or {}
    -- The words a figure carries where the line has room for them (actionbar-10): the unit
    -- price is "each", the total is "total". Dropped before any figure is.
    local CONTEXT_WORDS = { contextUnit = "contextUnitWord", contextTotal = "contextTotalWord" }
    -- A count the surface hands as bare digits reads as a count on the line: "×20", the
    -- one grammar every surface's line now shares (actionbar-10). Anything else the
    -- resolver answers ("×20" already, "0 of 40") is the surface's own words and is kept.
    local function contextCount(text)
        if type(text) ~= "string" then return text end
        if text:find("^%d[%d,%.' ]*$") then return "×" .. text end
        return text
    end

    local frame = createFrame("Frame", parent)
    if not frame then return nil end
    local rowHeight = themeRow("bar", 24)
    local gap = themeSpace("sm", 4)
    frame._family = opts.family
    frame._rowHeight = rowHeight
    frame._kind = "idle"
    -- Hoisted once: the guided sentence this bar says when a caller names none.
    frame._guidedSentence = function()
        return UI.GuidedTextFor(frame._family) or UI.GuidedText("GENERIC")
    end
    frame._diffHeight = 0
    frame._tertiaries = {}
    frame._moneyWidth = UI.MoneyColumnWidth()
    frame._contextYields = opts.contextYields == true
    frame._onHeightChanged = type(opts.onHeightChanged) == "function"
        and opts.onHeightChanged or nil

    frame.diffPanel = UI.DiffPanel(frame, {
        layout = "bar",
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
        -- ONE REVIEW PRESS PER STOP. Without a review of the surface's own the
        -- primary is that press — its caption says what its next click does, and
        -- that click re-runs the whole path — so the panel offers none. A surface
        -- whose review is a different, non-committing action names it here and the
        -- panel offers it, as a secondary press over the primary — or hands it to its
        -- primary (`UI.ConfirmButton`'s `onReview`, the cancel scan), which then
        -- carries it as the one press and this panel offers none.
        onReview = type(opts.onReview) == "function"
            and function(diff) pcall(opts.onReview, diff) end or nil,
        onSkip = type(opts.onSkip) == "function"
            and function(diff) pcall(opts.onSkip, diff) end or nil,
    })
    if frame.diffPanel then frame.diffPanel._ownerBar = frame end

    -- Every part is the BAR's child, whichever row it sits on: a tertiary moved down
    -- to row 2 is still inside its parent's rectangle.
    frame.row1 = createFrame("Frame", frame)
    frame.row2 = createFrame("Frame", frame)
    -- The state line's own row under row 2, shown only while the tertiaries moved
    -- down to row 2 leave the state line less than it needs beside them.
    frame.row3 = createFrame("Frame", frame)
    if not frame.row1 or not frame.row2 or not frame.row3 then return nil end
    call(frame.row1, "SetHeight", rowHeight)
    call(frame.row2, "SetHeight", rowHeight)
    call(frame.row2, "SetPoint", "TOPLEFT", frame.row1, "BOTTOMLEFT", 0, 0)
    call(frame.row2, "SetPoint", "TOPRIGHT", frame.row1, "BOTTOMRIGHT", 0, 0)
    call(frame.row3, "SetHeight", rowHeight)
    call(frame.row3, "SetPoint", "TOPLEFT", frame.row2, "BOTTOMLEFT", 0, 0)
    call(frame.row3, "SetPoint", "TOPRIGHT", frame.row2, "BOTTOMRIGHT", 0, 0)
    call(frame.row3, "Hide")
    frame._stateRow = frame.row2
    frame._stateExtra = 0

    -- The four slots are anchor PARENTS the surface builds its presses into; the bar
    -- sizes and places them and never builds a press of its own. The primary slot
    -- sits at row 1's right edge, except under a guided row (Layout).
    local slots = {}
    slots.primary = UI.Frame(frame, { width = UI.ACTION_BAR_PRIMARY_WIDTH,
        height = rowHeight, point = { "TOPRIGHT", frame.row1, "TOPRIGHT", 0, 0 } })
    slots.secondary = UI.Frame(frame, { width = 1, height = rowHeight })
    slots.tertiary = UI.Frame(frame, { width = 1, height = rowHeight })
    slots.context = UI.Frame(frame, { height = rowHeight })
    frame.slots = slots
    if not (slots.primary and slots.secondary and slots.tertiary and slots.context) then
        return nil
    end
    frame._primaryAt = "edge"
    call(slots.primary, "Hide")
    call(slots.secondary, "Hide")
    call(slots.tertiary, "Hide")

    -- The context line: the task's own item, quantity, unit and total, each shown
    -- only while set, each as wide as what it shows (actionbar-10): the line has no
    -- column to align with, and a worst-case money column beside a "96s 0c" took the
    -- item's name off the dock. Money keeps every denomination (D2).
    local context = slots.context
    -- The item stands alone at the line's head, so a task with no icon to show (a
    -- recipe's own name) starts its name at the line's edge rather than 24 units in
    -- beside an empty slot.
    frame.contextItem = UI.ItemCell(context, { width = ACTION_BAR_ITEM_WIDTH,
        size = rowHeight - 4, iconSlot = "fit" })
    frame.contextQty = UI.Label(context, { font = "num", color = "text.hi",
        justify = "LEFT", width = ACTION_BAR_QTY_WIDTH })
    frame.contextUnit = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth })
    frame.contextUnitWord = UI.Label(context, { font = "small", color = "text.mid" })
    frame.contextTotal = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth })
    frame.contextTotalWord = UI.Label(context, { font = "small", color = "text.mid" })
    if frame.contextUnitWord then
        frame.contextUnitWord:SetResolver(function()
            return label("UI_ACTION_CONTEXT_EACH", "each")
        end)
    end
    if frame.contextTotalWord then
        frame.contextTotalWord:SetResolver(function()
            return label("UI_ACTION_CONTEXT_TOTAL", "total")
        end)
    end
    frame.contextNote = UI.TextBlock(context, { maxLines = 1, font = "small",
        color = "text.mid" })
    for _, handle in ipairs(CONTEXT_ORDER) do
        if frame[handle] then call(frame[handle], "Hide") end
    end
    for _, handle in pairs(CONTEXT_WORDS) do
        if frame[handle] then call(frame[handle], "Hide") end
    end
    if frame.contextNote then call(frame.contextNote, "Hide") end

    -- The state line: the glyph alone (the title is the word), then the title, a
    -- colon that sets the title off from what follows (actionbar-6: "Something changed
    -- a bid landed…" read as one line run together), and the sentence. Hidden while
    -- idle or ready. The sentence takes up to TWO lines (item 9c) and the bar grows
    -- for them (LayoutSentence), so it is the BAR's child: its lines reach below row
    -- 2, and stay inside the bar that grew for them. The glyph, the title and the
    -- colon are the bar's children for the same reason: the state line can take a
    -- row of its own under row 2 (Layout).
    frame.badge = UI.Badge(frame, { width = 16, state = "muted" })
    frame.title = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.titleSep = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.sentence = UI.TextBlock(frame, { maxLines = 2, font = "small",
        color = "text.mid" })
    frame._sentenceExtra = 0

    -- A run's progress (actionbar-11), along the bar's foot, in the padding under the
    -- state line's last line. Moved only by the surface that observes each step
    -- settle, never by a timer; hidden until handed numbers.
    -- Two pixels, inside the bar's own rows, so a run's progress costs it no height.
    frame.progress = UI.ProgressBar(frame, { height = 2,
        width = 1, color = "accent" })
    if frame.progress then
        call(frame.progress, "ClearAllPoints")
        call(frame.progress, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        call(frame.progress, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        call(frame.progress, "Hide")
    end

    -- ROW 1 FOLDS AWAY WHILE IT HOLDS NOTHING. A bar with no press and no context that
    -- still has something to say ("Nothing selected: pick a row…") kept an empty row
    -- above its state line, 24 units of blank ground under the list (the mail, vendor
    -- and destroy sections). It gives that row back while it is empty and a state line
    -- is shown, and takes it again the moment a press or a context arrives; the host
    -- is told through its stack or `onHeightChanged`, as for any height change. A bar
    -- with nothing to say keeps both rows while it holds a press (ready, or idle with
    -- one), and `collapseEmptyRow = false` keeps them always, for a host that places
    -- something of its own on row 1.
    --
    -- AND THE WHOLE BAR FOLDS AWAY WHILE IT HOLDS NOTHING AT ALL (auction-7): idle,
    -- with no press, no context, no note, no difference and no progress. It drew
    -- nothing and still kept 48 units of blank ground at the foot of a designed empty
    -- state (the Cancel scan dock's "Nothing listed"). It answers no height, so its
    -- stack hands the room to the list's state view, and takes its rows again the
    -- moment anything arrives (`refold`).
    frame._collapseEmpty = opts.collapseEmptyRow ~= false
    frame._row1Folded = false
    frame._emptyFolded = false
    -- A stack anchors this bar where it would start even while it folds to no
    -- height, so its rows always have a place to come back to (UI.Stack).
    frame._stackAnchorEmpty = true

    function frame:Height()
        if self._emptyFolded then return 0 end
        return (self._row1Folded and 1 or 2) * self._rowHeight + self._stateExtra
            + self._sentenceExtra + self._diffHeight
    end
    -- Whether row 1 is folded away now.
    function frame:IsRowFolded() return self._row1Folded end
    -- Whether the whole bar is folded away now (it holds nothing at all).
    function frame:IsEmptyFolded() return self._emptyFolded end
    function frame:ContentHeight() return self:Height() end
    function frame:State() return self._kind end
    -- The model the current state was set with (nil for a state set with none).
    function frame:Model() return self._model end
    function frame:Primary() return self._primary end
    function frame:Secondary() return self._secondary end
    function frame:Tertiaries() return self._tertiaries end
    function frame:TertiaryRow() return self._tertiaryRow end
    -- The row a guided primary's try press sits on: 1 beside the secondary, 2 at the
    -- head of the quiet presses, nil while there is none.
    function frame:TryPressRow() return self._tryRow end
    -- The row the state line sits on: 2 beside the tertiaries, 3 on its own.
    function frame:StateRow() return self._stateRow == self.row3 and 3 or 2 end

    -- Keep the bar's own height, and the stack around it, in step with the diff.
    --
    -- AND TELL THE HOST (`opts.onHeightChanged`, the actionbar review, R3). A surface
    -- that budgets its pane from a measure taken at its own layout (Shopping's dock
    -- sizes itself from compactNeed) never heard the bar grow for a state line that
    -- arrived later (a fight, a stale reading), and the line was drawn past the dock's
    -- foot with the list's spare rows still above it. The host re-lays itself out from
    -- here. Only on a change after the first height, and never from inside its own
    -- answer: a host that re-lays the bar must not re-enter it. A height its answer
    -- moved again is told after it returns, at most twice more, so the host's last
    -- word is about the height the bar ended at.
    local function reheight(self)
        local h = self:Height()
        if self._appliedHeight == h then return false end
        local first = self._appliedHeight == nil
        self._appliedHeight = h
        -- A bar folded away whole answers no height, but its FRAME keeps a hair of
        -- one: the client gives a frame of no size on a single vertical anchor no
        -- rectangle at all, and a frame with none is a frame nothing can be placed on.
        call(self, "SetHeight", h > 0 and h or ACTION_BAR_FOLDED_FRAME)
        call(self.row1, "ClearAllPoints")
        call(self.row1, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -self._diffHeight)
        call(self.row1, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -self._diffHeight)
        local stack = self._stackOwner
        if type(stack) == "table" and type(stack.Reflow) == "function" then
            pcall(stack.Reflow, stack)
        end
        local hook = self._onHeightChanged
        if not first and type(hook) == "function" and not self._tellingHost then
            self._tellingHost = true
            local told = nil
            for _ = 1, 3 do
                if told == self._appliedHeight then break end
                told = self._appliedHeight
                pcall(hook, self, told)
            end
            self._tellingHost = nil
        end
        return true
    end

    -- A figure's width on the line: what it shows, measured. A region the client
    -- cannot measure keeps the width it was built with.
    local function shownWidth(region, fallback)
        local w = UI.TextWidth(region, 0)
        if w <= 0 then return fallback end
        return math.ceil(w)
    end

    local function naturalWidth(self, handle)
        if handle == "contextQty" then
            return shownWidth(self.contextQty, ACTION_BAR_QTY_WIDTH)
        end
        return shownWidth(self[handle], self._moneyWidth)
    end

    -- THE CONTEXT LINE'S MINIMUM: the item's floor and one money column, the total it
    -- keeps first. Measured rather than typed, so it follows the number face; under
    -- the harness's proxy it is the 180 this used to hard-code.
    local function contextMinimum(self)
        return ACTION_BAR_ITEM_MIN + gap + self._moneyWidth
    end

    -- Whether the line carries any of the task's own numbers. A note alone reserves
    -- nothing: it takes what the presses leave, or steps aside.
    local function contextLive(self)
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil and element._contextShown then return true end
        end
        return false
    end

    -- The whole-bar fold (`_emptyFolded`): idle and holding nothing at all. Its rows
    -- and the context slot step down with it, so nothing of the bar's hangs past a
    -- bar of no height; answers whether the fold moved (the caller re-heights).
    local function refold(self)
        local note = self.contextNote
        local empty = self._collapseEmpty and self._kind == "idle"
            and self._primary == nil and self._secondary == nil
            and #self._tertiaries == 0 and self._diffHeight == 0
            and not self._progressShown and not contextLive(self)
            and (note == nil or note._contextShown ~= true)
        if self._emptyFolded == empty then return false end
        self._emptyFolded = empty
        local verb = empty and "Hide" or "Show"
        call(self.row1, verb)
        call(self.row2, verb)
        call(slots.context, verb)
        return true
    end

    -- THE ITEM'S OWN WIDTH (item 9b): its icon, the gap and its name's width. `capped`
    -- holds it to the 180 the cell always had, which is what the numbers are weighed
    -- against; the item then grows into whatever the kept numbers leave (flags-4: a
    -- long recipe name was cut at 180 with 360 px empty beside it). A name the client
    -- has not answered yet keeps the 180: the id standing in for it is narrower than
    -- the name that will replace it, and a cell measured to the id would cut the name
    -- when it lands.
    local function itemNeed(self, capped)
        local cell = self.contextItem
        if cell == nil or cell.text == nil or not self._contextItemNamed then
            return ACTION_BAR_ITEM_WIDTH
        end
        local inset = type(cell.NameInset) == "function" and cell:NameInset()
            or ((tonumber(cell._iconSize) or (rowHeight - 4)) + themeSpace("sm", 4))
        local need = math.ceil(inset + UI.TextWidth(cell.text, 0))
        if capped ~= false and need > ACTION_BAR_ITEM_WIDTH then need = ACTION_BAR_ITEM_WIDTH end
        return need
    end

    function frame:LayoutContext(width)
        local item = self.contextItem
        local itemShown = item ~= nil and item._contextShown == true
        local room = width
        if room ~= nil and itemShown then
            if self._contextYields then
                -- The item's whole name first; the numbers in what it leaves.
                room = room - math.min(itemNeed(self), room) - gap
            else
                room = room - ACTION_BAR_ITEM_MIN - gap
            end
        end
        local numbers = 0
        for _, handle in ipairs(CONTEXT_PRIORITY) do
            local element = self[handle]
            if element ~= nil then
                local fits = false
                if element._contextShown then
                    local w = naturalWidth(self, handle)
                    if room == nil or numbers + w <= room then
                        fits = true
                        numbers = numbers + w + gap
                    end
                end
                element._contextKept = fits
            end
        end
        -- THE FIGURES' WORDS: one for every figure KEPT, or none. A word is the first
        -- thing to go, before any figure and BEFORE THE ITEM'S NAME IS CUT.
        --
        --   * They used to need every figure SHOWN to be kept, so where the unit gave
        --     way (the 356-unit dock) the total that was kept went unlabelled: "Linen
        --     Cloth ×20 23g 80s 00c", a lone money figure with nothing saying it is
        --     the total. A kept figure now keeps its word whatever else gave way.
        --   * And they were weighed against the room the figures have, which leaves
        --     the item only its floor (ACTION_BAR_ITEM_MIN): a line of a count and a
        --     total fitted "total" by cutting "Linen Cloth" 5.4 units short. They now
        --     fit only in what the item's whole name (up to the cell's 180) leaves.
        local words = 0
        for handle, wordHandle in pairs(CONTEXT_WORDS) do
            local element, word = self[handle], self[wordHandle]
            if word ~= nil and element ~= nil and element._contextKept then
                words = words + shownWidth(word, 0) + gap
            end
        end
        local wordsFit = words > 0
        if wordsFit and width ~= nil then
            local wordRoom = room
            if itemShown then wordRoom = width - math.min(itemNeed(self), width) - gap end
            wordsFit = numbers + words <= wordRoom
        end
        for handle, wordHandle in pairs(CONTEXT_WORDS) do
            local element, word = self[handle], self[wordHandle]
            if word ~= nil then
                word._contextKept = wordsFit and element ~= nil and element._contextKept == true
            end
        end
        if wordsFit then numbers = numbers + words end
        local itemWidth = ACTION_BAR_ITEM_WIDTH
        if item ~= nil then
            local want = itemNeed(self, false)
            itemWidth = want
            if itemShown and width ~= nil and width - numbers < itemWidth then
                itemWidth = width - numbers
            end
            -- A name shorter than the floor is kept whole; a long one is kept while
            -- the floor still fits.
            local keep = want < ACTION_BAR_ITEM_MIN and want or ACTION_BAR_ITEM_MIN
            item._contextKept = itemShown and itemWidth >= keep
        end
        local x = 0
        local function place(element, w)
            call(element, "ClearAllPoints")
            call(element, "SetPoint", "LEFT", context, "LEFT", x, 0)
            call(element, "SetWidth", w)
            call(element, "Show")
            x = x + w + gap
        end
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil then
                if element._contextKept then
                    if handle == "contextItem" then
                        call(element, "ClearAllPoints")
                        call(element, "SetPoint", "LEFT", context, "LEFT", x, 0)
                        element:SetCellWidth(itemWidth)
                        call(element, "Show")
                        x = x + itemWidth + gap
                    else
                        place(element, naturalWidth(self, handle))
                    end
                else
                    call(element, "Hide")
                end
                local wordHandle = CONTEXT_WORDS[handle]
                local word = wordHandle and self[wordHandle] or nil
                if word ~= nil then
                    if word._contextKept then
                        place(word, shownWidth(word, 0))
                    else
                        call(word, "Hide")
                    end
                end
            end
        end
        local note = self.contextNote
        if note ~= nil then
            local rest = width ~= nil and (width - x) or nil
            if note._contextShown and (rest == nil or rest >= ACTION_BAR_NOTE_MIN) then
                call(note, "ClearAllPoints")
                call(note, "SetPoint", "LEFT", context, "LEFT", x, 0)
                call(note, "SetPoint", "RIGHT", context, "RIGHT", 0, 0)
                if rest ~= nil then note:SetTextWidth(rest) end
                call(note, "Show")
            else
                call(note, "Hide")
            end
        end
        return x
    end

    -- The press that speaks for a primary: a guided row's try press, else itself.
    local function barPressOf(button)
        if type(button) == "table" and type(button.BarPress) == "function" then
            return button:BarPress()
        end
        return button
    end

    -- A guided row: the player's own move, which takes no primary width.
    local function guidedPrimary(self)
        local button = self._primary
        return type(button) == "table" and type(button.BarPress) == "function"
    end

    -- The guided primary's try row while it offers its press, or nil.
    local function mechanismRow(self)
        if not guidedPrimary(self) then return nil end
        local try = self._primary.tryMechanism
        if type(try) ~= "table" or try.press == nil then return nil end
        local ok, shown = call(try, "IsShown")
        if ok and shown == false then return nil end
        return try
    end

    -- The primary's width (item 9e): its caption plus its padding, never under the
    -- 150 the spec gives the primary (or a wider width it declared), and never over
    -- UI.ACTION_BAR_PRESS_MAX. Zero for a guided row (actionbar-1, actionbar-8): it
    -- presses nothing, and an empty 150-px slot at the bar's right edge stranded the
    -- presses beside it.
    --
    -- AND NEVER WIDER THAN WHAT LEAVES THE CONTEXT LINE ITS MINIMUM, where the line
    -- carries the task's numbers and that minimum is still in reach: in the 356-px
    -- dock a caption wider than the room is cut (its hover carries it whole) rather
    -- than pushing the task's own item and total off the bar. Beside a secondary that
    -- already takes that room the minimum is out of reach whatever the primary does,
    -- so cutting the primary's word there would buy the context nothing.
    --
    -- A context that yields keeps only the item's floor from the primary: its numbers
    -- give way before the primary's word does (LayoutContext drops them whole).
    local function boundForContext(self, width, beside, floor, ceiling)
        if width ~= nil and contextLive(self) then
            local minimum = self._contextYields and ACTION_BAR_ITEM_MIN
                or contextMinimum(self)
            local room = width - gap - minimum - beside
            if room >= floor and room < ceiling then ceiling = room end
        end
        if ceiling < floor then ceiling = floor end
        return ceiling
    end

    local function measurePrimary(self, width, beside)
        local button = self._primary
        if button == nil or guidedPrimary(self) then return 0 end
        local floor = UI.ACTION_BAR_PRIMARY_WIDTH
        if self._primaryNatural ~= nil and self._primaryNatural > floor then
            floor = self._primaryNatural
        end
        local ceiling = boundForContext(self, width, beside, floor, UI.ACTION_BAR_PRESS_MAX)
        -- A press whose word hangs on a child label of its own (the Tasks section's Go
        -- to) says how wide it needs to be.
        local need
        if type(button.BarPressWidth) == "function" then
            need = tonumber(button:BarPressWidth()) or 0
        else
            need = captionNeed(button)
        end
        if need < floor then need = floor end
        if need > ceiling then need = ceiling end
        return need
    end

    -- What the try press needs to show its whole caption (TryMechanismRow fitted it).
    -- Layout holds it to a quiet press's ceiling on row 1, where it shares the row with
    -- the context; it is not cut for the context the way the primary is, it moves down
    -- to row 2 instead. There it may take up to the press maximum where the row has the
    -- room, and only beside tertiaries that leave it less than its caption is it cut,
    -- never under UI.ACTION_BAR_TRY_MIN.
    local function measureMechanism(try)
        local need = captionNeed(try.press)
        if need <= 0 then need = ownWidth(try.press) or 0 end
        return need
    end

    -- The tertiaries, placed across their slot left to right at the widths they were
    -- fitted to (SetTertiary). A press that cannot move (combat) keeps its place.
    local function placeTertiaries(self)
        local x = 0
        for i = 1, #self._tertiaries do
            local button = self._tertiaries[i]
            local w = self._tertiaryWidths[i] or ownWidth(button) or 100
            if movable(button) then
                call(button, "ClearAllPoints")
                call(button, "SetPoint", "TOPLEFT", slots.tertiary, "TOPLEFT", x, 0)
                call(button, "SetWidth", w)
                call(button, "SetHeight", self._rowHeight)
                call(button, "Show")
            end
            boundCaption(button, w)
            x = x + w + gap
        end
        return x > 0 and (x - gap) or 0
    end

    -- Place the slots and the state line for the bar's current width: primary at the
    -- right edge, secondary to its left, the try press to its left, tertiaries to the
    -- left of those — or on row 2 when row 1 would leave the context less than it
    -- needs — and the context in what remains. The TextBlocks are told their widths,
    -- so they truncate (and tooltip) at the bar's edge rather than running under the
    -- presses.
    function frame:Layout()
        local width = self._w
        if self.diffPanel ~= nil then self.diffPanel:LayoutColumns(width) end
        -- The secondary at its caption's width within its own ceiling, from the width
        -- it declared (read before the bar anchored it, item 9a); the primary is
        -- measured against it, then the secondary gives way so row 1 never runs off
        -- the bar's left edge beside the primary, which is the action.
        local secondaryWidth = 0
        if self._secondary ~= nil then
            secondaryWidth = fitWidth(self._secondary, self._secondaryNatural,
                UI.ACTION_BAR_SECONDARY_MAX)
        end
        local primaryWidth = measurePrimary(self, width,
            secondaryWidth > 0 and (secondaryWidth + gap) or 0)
        if secondaryWidth > 0 and width ~= nil then
            local room = width - primaryWidth - (primaryWidth > 0 and gap or 0)
            if secondaryWidth > room then secondaryWidth = math.max(0, room) end
        end
        local guided = guidedPrimary(self)
        local try = mechanismRow(self)
        local tryNeed = 0
        if try ~= nil then tryNeed = measureMechanism(try) end
        local tryWidth = math.min(tryNeed, UI.ACTION_BAR_TERTIARY_MAX)
        -- Each word held inside its press, whatever width it was given (the try press's
        -- once its row is decided, below).
        if primaryWidth > 0 then boundCaption(barPressOf(self._primary), primaryWidth) end
        if self._secondary ~= nil then boundCaption(self._secondary, secondaryWidth) end
        local tertiaryWidth = placeTertiaries(self)

        -- Primary, at the right edge. A GUIDED primary presses nothing, so its slot
        -- leaves the edge: it is laid out to the secondary's left at the width of the
        -- row's try press, a quiet choice among the bar's other presses (actionbar-1),
        -- and stays SHOWN at one pixel while the row offers no press, because a hidden
        -- slot would hide the row that is still this bar's primary. The anchor moves
        -- only when the slot's place changes.
        local at = guided and "beside" or "edge"
        local presses, leftmost = 0, nil
        if at == "edge" then
            if self._primaryAt ~= "edge" then
                call(slots.primary, "ClearAllPoints")
                call(slots.primary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                self._primaryAt = "edge"
            end
            call(slots.primary, "SetWidth", primaryWidth > 0 and primaryWidth or 1)
            call(slots.primary, primaryWidth > 0 and "Show" or "Hide")
            if primaryWidth > 0 then presses, leftmost = primaryWidth, slots.primary end
        end

        -- Secondary, to the primary's left.
        call(slots.secondary, "ClearAllPoints")
        if leftmost ~= nil then
            call(slots.secondary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
        else
            call(slots.secondary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
        end
        call(slots.secondary, "SetWidth", secondaryWidth > 0 and secondaryWidth or 1)
        call(slots.secondary, secondaryWidth > 0 and "Show" or "Hide")
        if secondaryWidth > 0 then
            presses = presses + (leftmost and gap or 0) + secondaryWidth
            leftmost = slots.secondary
        end

        -- A guided primary's slot, to the secondary's left, as wide as its try press —
        -- or, where row 1 would then leave the context less than its minimum (the cancel
        -- scan's dock, beside its 150-px Rescan), at the head of the quiet presses on
        -- row 2: a choice gives way before the task's own item does.
        --
        -- ROW 2 IS THE BAR'S WIDTH TOO (the actionbar review, R1). The try press went
        -- down at its whole caption and the tertiaries followed it, so in ruRU the
        -- 200-px "Включить «Купить следующий»" pushed Skip 57 px past the dock's edge,
        -- off the screen. Down there it takes its whole caption where the row has the
        -- room (up to the press maximum: no context shares row 2, so the quiet press's
        -- 200-px ceiling buys nothing there and cut "Включить «Отменить следующий»"),
        -- else what the tertiaries leave it, its word cut inside the press (the hover
        -- carries it whole), down to UI.ACTION_BAR_TRY_MIN; where even that does not
        -- fit beside them, it stays on row 1 and the context keeps its item's floor
        -- beside it instead.
        --
        -- ONLY A LINE THAT CARRIES THE TASK'S NUMBERS RESERVES ROOM (cancel-8). Both
        -- moves below make way for the context's minimum, and a bar with no context
        -- made way for nothing: in the 356-unit dock Skip, Enable Cancel next and
        -- Rescan (315 with their gaps) fit row 1, but the try press and Skip went down
        -- to row 2 and pushed the state sentence onto a third row. With no live
        -- context the presses keep row 1 for as long as they fit it.
        local reserve = contextLive(self) and (contextMinimum(self) + gap) or 0
        local tryDown = false
        if at == "beside" and tryWidth > 0 and width ~= nil then
            local after = presses + (leftmost and gap or 0) + tryWidth
            if (width - after) < reserve then
                local downRoom = width
                    - (tertiaryWidth > 0 and (tertiaryWidth + gap) or 0)
                local downWant = math.min(tryNeed, UI.ACTION_BAR_PRESS_MAX)
                if downRoom >= downWant then
                    tryDown = true
                    tryWidth = downWant
                elseif downRoom >= UI.ACTION_BAR_TRY_MIN then
                    tryDown = true
                    tryWidth = downRoom
                else
                    local rowRoom = width - presses - (leftmost and gap or 0)
                        - gap - ACTION_BAR_ITEM_MIN
                    if tryWidth > rowRoom then
                        tryWidth = math.max(rowRoom, UI.ACTION_BAR_TRY_MIN)
                    end
                end
            end
        end
        if try ~= nil then boundCaption(try.press, tryWidth) end
        self._tryRow = (at == "beside" and tryWidth > 0) and (tryDown and 2 or 1) or nil
        if at == "beside" then
            self._primaryAt = "beside"
            call(slots.primary, "ClearAllPoints")
            call(slots.primary, "SetWidth", tryWidth > 0 and tryWidth or 1)
            call(slots.primary, "Show")
            if tryDown then
                call(slots.primary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", 0, 0)
            else
                if leftmost ~= nil then
                    call(slots.primary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
                else
                    call(slots.primary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
                end
                if tryWidth > 0 then
                    presses = presses + (leftmost and gap or 0) + tryWidth
                    leftmost = slots.primary
                end
            end
        end

        -- Tertiaries on row 1, unless that starves the context line (or the try press
        -- already went down to row 2, which they follow).
        local withTertiaries = presses + (tertiaryWidth > 0
            and ((leftmost and gap or 0) + tertiaryWidth) or 0)
        local onRow1 = not tryDown and (width == nil or tertiaryWidth == 0
            or (width - withTertiaries) >= reserve)
        local downWidth = 0
        if tryDown then downWidth = tryWidth end
        if not onRow1 and tertiaryWidth > 0 then
            downWidth = downWidth + (downWidth > 0 and gap or 0) + tertiaryWidth
        end
        self._tertiaryRow = tertiaryWidth > 0 and (onRow1 and 1 or 2) or nil
        call(slots.tertiary, "ClearAllPoints")
        call(slots.tertiary, "SetWidth", tertiaryWidth > 0 and tertiaryWidth or 1)
        if onRow1 then
            if leftmost ~= nil then
                call(slots.tertiary, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
            else
                call(slots.tertiary, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
            end
            if tertiaryWidth > 0 then
                presses = withTertiaries
                leftmost = slots.tertiary
            end
        else
            call(slots.tertiary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT",
                tryDown and (tryWidth + gap) or 0, 0)
        end
        call(slots.tertiary, tertiaryWidth > 0 and "Show" or "Hide")

        -- The context takes row 1 up to the leftmost press.
        call(context, "ClearAllPoints")
        call(context, "SetPoint", "TOPLEFT", self.row1, "TOPLEFT", 0, 0)
        if leftmost ~= nil then
            call(context, "SetPoint", "TOPRIGHT", leftmost, "TOPLEFT", -gap, 0)
        else
            call(context, "SetPoint", "TOPRIGHT", self.row1, "TOPRIGHT", 0, 0)
        end
        local contextWidth = nil
        if width ~= nil then
            contextWidth = width - presses - (leftmost and gap or 0)
            if contextWidth < 0 then contextWidth = 0 end
        end
        self:LayoutContext(contextWidth)
        if self.progress ~= nil and width ~= nil then self.progress._barWidth = width end

        -- Row 1 folded away (see `collapseEmptyRow`): nothing pressed, nothing of
        -- the task's shown, and a state line to show. Row 2 then hangs from row 1's
        -- top, and the bar is a row shorter.
        local folded = false
        if self._collapseEmpty and presses == 0 and not contextLive(self)
            and self._kind ~= "idle" and self._kind ~= "ready" then
            local note = self.contextNote
            folded = note == nil or note._contextShown ~= true
        end
        if self._row1Folded ~= folded then
            self._row1Folded = folded
            call(self.row2, "ClearAllPoints")
            call(self.row2, "SetPoint", "TOPLEFT", self.row1,
                folded and "TOPLEFT" or "BOTTOMLEFT", 0, 0)
            call(self.row2, "SetPoint", "TOPRIGHT", self.row1,
                folded and "TOPRIGHT" or "BOTTOMRIGHT", 0, 0)
            reheight(self)
        end
        -- The whole bar, folded away while it holds nothing at all (auction-7).
        if refold(self) then reheight(self) end

        -- The state line starts after the presses that moved down to it — unless they
        -- leave its glyph and title less than they need, and then it takes a row of
        -- its own under them, from the bar's left edge. A title run past the bar's
        -- right edge was drawn off the screen in the dock, which sits at its edge.
        local stateLeft = downWidth > 0 and (downWidth + gap) or 0
        local badgeWidth = self.badge and (16 + themeSpace("xs", 2)) or 0
        local ownRow = false
        if stateLeft > 0 and width ~= nil and self.title ~= nil
            and self._kind ~= "idle" and self._kind ~= "ready" then
            -- The title's colon is part of what must fit (the actionbar review, R6).
            ownRow = stateLeft + badgeWidth + UI.TextWidth(self.title, 0)
                + (self._sepShown and self.titleSep and UI.TextWidth(self.titleSep, 0) or 0)
                > width
        end
        if ownRow then stateLeft = 0 end
        self._stateRow = ownRow and self.row3 or self.row2
        call(self.row3, ownRow and "Show" or "Hide")
        local stateExtra = ownRow and self._rowHeight or 0
        if self._stateExtra ~= stateExtra then
            self._stateExtra = stateExtra
            reheight(self)
        end
        if self.badge then
            call(self.badge, "ClearAllPoints")
            call(self.badge, "SetPoint", "LEFT", self._stateRow, "LEFT", stateLeft, 0)
        end
        if self.title then
            call(self.title, "ClearAllPoints")
            call(self.title, "SetPoint", "LEFT", self._stateRow, "LEFT",
                stateLeft + badgeWidth, 0)
        end
        if self.titleSep and self.title then
            call(self.titleSep, "ClearAllPoints")
            call(self.titleSep, "SetPoint", "LEFT", self.title, "RIGHT", 0, 0)
        end
        if self.sentence then self:LayoutSentence(width, stateLeft + badgeWidth) end
        return true
    end

    -- The sentence's anchors for a shape. Set BEFORE the sentence is measured in it:
    -- the block feeds its own width from its anchors whenever its size moves, so a
    -- block measured under the previous shape's anchors is re-fed that shape's width.
    local function anchorSentence(self, shape, beside, line)
        local sentence = self.sentence
        -- The row the state line is on: row 2, or its own row under it.
        local row = self._stateRow or self.row2
        call(sentence, "ClearAllPoints")
        if shape == "under" then
            call(sentence, "SetPoint", "TOPLEFT", row, "BOTTOMLEFT", 0, 0)
            call(sentence, "SetPoint", "TOPRIGHT", row, "BOTTOMRIGHT", 0, 0)
        elseif shape == "centred" then
            -- One line, centred on the state row exactly where the single line sat.
            call(sentence, "SetPoint", "LEFT", row, "LEFT", beside, 0)
            call(sentence, "SetPoint", "RIGHT", row, "RIGHT", 0, 0)
        else
            -- Two lines beside the title: the first where a centred line would sit,
            -- the second below the state row in the room the bar grew for it.
            local top = -(self._rowHeight - line) / 2
            call(sentence, "SetPoint", "TOPLEFT", row, "TOPLEFT", beside, top)
            call(sentence, "SetPoint", "TOPRIGHT", row, "TOPRIGHT", 0, top)
        end
    end

    -- THE SENTENCE WRAPS, AND THE BAR MAKES ROOM FOR IT (item 9c). It was one
    -- truncating line beside the title, and in the 356-px dock the guided instruction
    -- and the rise's two figures were cut at 158-213 px. Two shapes, in this order:
    --
    --   beside  the title, on row 2, wrapping to a second line where two lines there
    --           hold it, in a column at least UI.ACTION_BAR_BESIDE_MIN wide (or two
    --           fifths of the bar); the bar grows by that one line.
    --   under   the title, from the bar's left edge to its right — the FULL second
    --           row, clear of a tertiary moved down beside the title — where two lines
    --           beside it would still cut it or its column is narrower than that; the
    --           bar grows by the lines it takes, two at most
    --           (UI.ACTION_BAR_SENTENCE_RESERVE), and past that the sentence is cut
    --           with its whole self on the hover.
    --
    -- The badge and the title stay centred on row 2 either way, and the growth goes
    -- through reheight, so the stack holding the bar re-flows around it.
    function frame:LayoutSentence(width, titleLeft)
        local sentence = self.sentence
        local line = lineHeightOf(sentence.text, "small")
        local titleWidth = self.title and UI.TextWidth(self.title, 0) or 0
        local sepWidth = 0
        if self.titleSep then
            local sepShown = self._sepShown == true
            call(self.titleSep, sepShown and "Show" or "Hide")
            if sepShown then sepWidth = UI.TextWidth(self.titleSep, 0) end
        end
        local beside = titleLeft + titleWidth + sepWidth + gap
        local under = false
        anchorSentence(self, "beside", beside, line)
        if width ~= nil then
            local floor = UI.ACTION_BAR_BESIDE_MIN
            if width * 2 / 5 > floor then floor = width * 2 / 5 end
            local column = width - beside
            if column > 0 then sentence:SetTextWidth(column) end
            -- One line beside the title always stays; two lines stay only in a
            -- column at least the floor wide.
            local wraps = math.floor(sentence:ContentHeight() / line + 0.5) > 1
            if column <= 0 or sentence:IsTruncated() or (wraps and column < floor) then
                under = true
                anchorSentence(self, "under", beside, line)
                sentence:SetTextWidth(width)
            end
        end
        local lines = 0
        local shownOk, shown = call(sentence, "IsShown")
        if not shownOk or shown then
            local h = sentence:ContentHeight()
            if h > 0 then lines = math.floor(h / line + 0.5) end
        end
        if not under and lines <= 1 then anchorSentence(self, "centred", beside, line) end
        local extra = 0
        if under and lines > 0 then
            -- Its lines, then row 2's own padding under a line, so the last line sits
            -- as clear of the bar's edge as a single line sits in its row.
            extra = math.ceil(lines * line + (self._rowHeight - line) / 2)
        elseif lines > 1 then
            extra = math.ceil((lines - 1) * line)
        end
        -- Never past the published reserve, which static budgets rely on.
        if extra > UI.ACTION_BAR_SENTENCE_RESERVE then
            extra = UI.ACTION_BAR_SENTENCE_RESERVE
        end
        self._sentenceShape = under and "under" or "beside"
        if self._sentenceExtra ~= extra then
            self._sentenceExtra = extra
            reheight(self)
        end
        return extra
    end

    function frame:SentenceShape() return self._sentenceShape end

    -- The primary press. A guided row renders in BAR MODE: the bar's state line
    -- carries its instruction under "Your move", and the row is laid out beside the
    -- secondary at its try press's width. The bar ATTACHES itself, so the press's states render here
    -- without a second call a surface could forget, and a press it replaces is
    -- detached: the bar speaks for its current primary only.
    function frame:SetPrimary(button)
        local previous = self._primary
        if previous ~= nil and previous ~= button then
            if type(previous.ActionBar) == "function" and previous:ActionBar() == self then
                previous:AttachActionBar(nil)
            end
            if type(previous.SetBarMode) == "function" then previous:SetBarMode(false) end
            if movable(previous) then call(previous, "Hide") end
        end
        self._primary = type(button) == "table" and button or nil
        if self._primary == nil then
            self._primaryNatural = nil
            return self:Layout()
        end
        if type(button.SetBarMode) == "function" then button:SetBarMode(true, self) end
        local natural = mount(button, slots.primary)
        if natural ~= nil or previous ~= button then self._primaryNatural = natural end
        if type(button.AttachActionBar) == "function" then button:AttachActionBar(self) end
        return self:Layout()
    end

    -- The secondary's OWN width is read before it is anchored across its slot
    -- (`mount`, item 9a), and kept: a press still anchored from an earlier mount
    -- would otherwise answer the slot's width, 1 px after SetSecondary(nil).
    function frame:SetSecondary(button)
        local previous = self._secondary
        if previous ~= nil and previous ~= button and movable(previous) then
            call(previous, "Hide")
        end
        self._secondary = type(button) == "table" and button or nil
        if self._secondary == nil then
            self._secondaryNatural = nil
        else
            local natural = mount(self._secondary, slots.secondary)
            if natural ~= nil or previous ~= button then self._secondaryNatural = natural end
        end
        return self:Layout()
    end

    -- Each tertiary at its caption's width (item 9e), from the width it declared; the
    -- bar places them (Layout), so the width it is given is the width it answers.
    function frame:SetTertiary(buttons)
        for i = 1, #self._tertiaries do
            if movable(self._tertiaries[i]) then call(self._tertiaries[i], "Hide") end
        end
        self._tertiaries = {}
        self._tertiaryWidths = {}
        if type(buttons) == "table" then
            for i = 1, #buttons do
                local button = buttons[i]
                if type(button) == "table" then
                    local index = #self._tertiaries + 1
                    self._tertiaries[index] = button
                    -- Anchors off first, for the reason `mount` gives.
                    if movable(button) then call(button, "ClearAllPoints") end
                    self._tertiaryWidths[index] = fitWidth(button, ownWidth(button) or 100,
                        UI.ACTION_BAR_TERTIARY_MAX)
                end
            end
        end
        return self:Layout()
    end
    frame._tertiaryWidths = {}

    -- The context: `{ item, qtyResolver, unit, total, noteResolver }`, every field
    -- optional. Numbers only the current task carries; this bar reads no price.
    function frame:SetContext(ctx)
        ctx = type(ctx) == "table" and ctx or {}
        if self.contextItem then
            self.contextItem._contextShown = ctx.item ~= nil
            -- Whether the client has named the item: the cell answers that, and it is
            -- what lets the line measure the name rather than keep the old 180.
            self._contextItemNamed = ctx.item ~= nil
                and self.contextItem:SetItem(ctx.item) == true
        end
        if self.contextQty then
            local shown = false
            local resolver = ctx.qtyResolver
            if type(resolver) == "function" then
                local ok, text = pcall(resolver)
                shown = ok and type(text) == "string" and text ~= ""
            end
            self.contextQty._contextShown = shown
            if shown then
                self.contextQty:SetResolver(function()
                    local ok, text = pcall(resolver)
                    if not ok then return nil end
                    return contextCount(text)
                end)
            end
        end
        if self.contextUnit then
            self.contextUnit._contextShown = ctx.unit ~= nil
            if ctx.unit ~= nil then self.contextUnit:SetCopper(ctx.unit) end
        end
        if self.contextTotal then
            self.contextTotal._contextShown = ctx.total ~= nil
            if ctx.total ~= nil then self.contextTotal:SetCopper(ctx.total) end
        end
        if self.contextNote then
            local shown = type(ctx.noteResolver) == "function"
            self.contextNote._contextShown = shown
            if shown then self.contextNote:SetResolver(ctx.noteResolver) end
        end
        self:Layout()
        return true
    end

    function frame:ClearContext() return self:SetContext(nil) end

    -- A RUN'S PROGRESS (actionbar-11): `done` of `total`, drawn as a thin strip along
    -- row 1's foot. Only the surface that observes each step settle calls this, so the
    -- strip moves on the game's own answers and never on a clock; nil (or a pair that
    -- is not a progress) takes it down, and so does the bar going idle, ready or done.
    function frame:SetProgress(done, total)
        local bar = self.progress
        if bar == nil then return false end
        local a, b = tonumber(done), tonumber(total)
        if a == nil or b == nil or b <= 0 then
            self._progressShown = false
            call(bar, "Hide")
            if refold(self) then reheight(self) end
            return false
        end
        if self._w ~= nil then bar._barWidth = self._w end
        bar:SetProgress(a, b)
        self._progressShown = true
        call(bar, "Show")
        -- A strip on a bar folded away for holding nothing brings its rows back.
        if refold(self) then reheight(self) end
        return true
    end

    function frame:Progress()
        local bar = self.progress
        if bar == nil or not self._progressShown then return nil end
        return bar._done, bar._total
    end

    -- The titled state line. `model.titleResolver` overrides the kind's own title,
    -- `model.becauseResolver` (or `becauseKey`/`becauseFallback`) supplies the
    -- sentence, and a state given none says its own (ACTION_KIND_SENTENCE).
    -- `model.tone` ("muted", "info", "warn" or "ok") overrides the glyph's register
    -- for a line the surface says in its own words.
    --
    -- THE MODEL IS KEPT (`bar:Model()`), with the kind (`bar:State()`): a host that
    -- stands a bar down over a surface's own words (a fight, a stale read) puts them
    -- back exactly with `bar:SetState(kind, model)` when the stand-down ends, where
    -- it used to have nothing to restore from.
    function frame:SetState(kind, model)
        if kind ~= "idle" and kind ~= "ready" and ACTION_KIND_STATE[kind] == nil then
            return false
        end
        model = type(model) == "table" and model or nil
        self._kind = kind
        self._model = model
        local hidden = kind == "idle" or kind == "ready"
        if hidden or kind == "done" then self:SetProgress(nil) end
        if self.badge then call(self.badge, hidden and "Hide" or "Show") end
        if self.title then call(self.title, hidden and "Hide" or "Show") end
        if self.sentence then call(self.sentence, hidden and "Hide" or "Show") end
        if hidden then
            -- THE WORDS GO WITH THE STATE (item 9d). A hidden region still carries its
            -- string, and every frame-walking fence reads the whole tree, shown or
            -- not: a bar gone idle after "Not confirmed" still said so to a walk. The
            -- resolvers go too, so no later refresh can draw them back.
            if self.title then
                self.title:SetResolver(nil)
                applyText(self.title, nil)
            end
            if self.titleSep then applyText(self.titleSep, nil) end
            self._sepShown = false
            if self.sentence then
                self.sentence:SetResolver(nil)
                self.sentence:Clear()
            end
            -- The lines a sentence took come back with it (item 9c).
            self:Layout()
            return true
        end
        if self.badge then
            -- The kind's own register, unless the surface names one for a line it
            -- says in its own words (ctl.ACTION_TONES; an unknown tone is ignored).
            local tone = model and model.tone or nil
            if not ctl.ACTION_TONES[tone or ""] then tone = nil end
            self.badge:SetState(tone or ACTION_KIND_STATE[kind])
        end
        if self.title then
            local titleResolver = model and model.titleResolver or nil
            -- A review a surface states in its own words is still titled by what
            -- changed, read off the difference this bar is showing (actionbar-5).
            local panel = self.diffPanel
            local reason = kind == "review" and panel ~= nil and panel:Reason() or nil
            if titleResolver == nil and reason ~= nil then
                titleResolver = function() return UI.DiffReasonTitle(reason) end
            end
            self.title:SetResolver(titleResolver or ACTION_TITLES[kind])
        end
        if self.sentence then
            if model and type(model.becauseResolver) == "function" then
                self.sentence:SetResolver(model.becauseResolver)
            elseif model and model.becauseKey ~= nil then
                self.sentence:SetKey(model.becauseKey, model.becauseFallback)
            elseif kind == "guided" then
                -- The bar's own family's words where it has them (item 13).
                self.sentence:SetResolver(self._guidedSentence)
            elseif ACTION_KIND_SENTENCE[kind] ~= nil then
                self.sentence:SetResolver(ACTION_KIND_SENTENCE[kind])
            else
                self.sentence:Clear()
            end
            -- THE PLAYER'S MOVE LEADS (actionbar-1): a guided bar presses nothing of
            -- its own, so its instruction is the line to read and wears the title's
            -- colour; every other state's sentence explains its title.
            paintText(self.sentence.text, kind == "guided" and "text.hi" or "text.mid")
            local said = self.sentence:GetText()
            self._sepShown = type(said) == "string" and said ~= ""
        end
        if self.titleSep then applyText(self.titleSep, self._sepShown and ":" or nil) end
        self:Layout()
        return true
    end

    function frame:ShowDiff(diff)
        local panel = self.diffPanel
        if panel == nil or type(diff) ~= "table" then return false end
        panel:ShowDiff(diff)
        self._diffHeight = panel:BarHeight()
        call(panel, "SetHeight", self._diffHeight)
        refold(self)
        reheight(self)
        return true
    end

    function frame:ClearDiff()
        local panel = self.diffPanel
        if panel ~= nil then panel:Clear() end
        self._diffHeight = 0
        refold(self)
        reheight(self)
        return true
    end

    -- Re-lay the line when the fonts move. The measured money width is re-read, and
    -- the cache that holds it is told first: listeners hear a broadcast in no
    -- particular order.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "scale" then return end
        moneyWidthListener:OnThemeChanged(kind)
        self._moneyWidth = UI.MoneyColumnWidth()
        self:Layout()
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    -- The width follows the frame: installed BEFORE the anchors, so the first layout
    -- reaches it.
    call(frame, "SetScript", "OnSizeChanged", function(self, w)
        local width = tonumber(w)
        if width == nil or width == self._w then return end
        self._w = width
        self:Layout()
    end)
    if type(opts.width) == "number" then
        frame._w = opts.width
        call(frame, "SetWidth", opts.width)
    end
    -- Built holding nothing, so its first height is the folded one (auction-7): a
    -- host that lays out around a fresh bar hears it take its rows when its first
    -- press or line arrives.
    refold(frame)
    reheight(frame)
    anchor(frame, opts.point)
    frame:SetState("idle")
    frame:Layout()
    return frame
end

-- Build the diff between two fingerprint stamps. Used by the secure commit button,
-- whose invalidation events say only THAT something moved: the stamped fields say
-- WHICH, and a diff with no field is a diff the player cannot act on.
local function fingerprintDiff(before, after, order)
    if type(before) ~= "table" or type(after) ~= "table" then return nil end
    local fields, reason = {}, nil
    for i = 1, #order do
        local key = order[i]
        if before[key] ~= after[key] then
            fields[#fields + 1] = {
                key = key, was = before[key], now = after[key],
                kind = UI.DIFF_FIELD_KINDS[key] or "text",
            }
            reason = reason or FIELD_REASONS[key]
        end
    end
    if #fields == 0 then return nil end
    return { reason = reason or "listing_gone", fields = fields }
end

-- ── The private state, which is what makes rule 1 mechanical ────────────────
--
-- `perform`, the stages, the secure attributes and the guided instructions live
-- HERE, keyed by the frame, and never on the frame: a field on the button is a
-- field any consumer can read, call, or replace, and "the only path to the call is
-- the click" stops being true the moment one of them can reach it. Weak keys, so a
-- surface that drops a button drops its wiring with it.
local confirmState = setmetatable({}, { __mode = "k" })

-- One armed button per task, across the window instance and the dock instance of
-- the same surface. Weak VALUES: a button that was collected releases its claim,
-- because a task no live button holds is a task the next one may take.
local armedByTask = setmetatable({}, { __mode = "v" })

-- The unknown latch. A task whose outcome the client never settled is review-only
-- until a fresh observation clears it, and the set is bounded for the same reason
-- every other table here is: an unbounded set fed by a client that answers nothing
-- is a leak that only shows up on the worst client.
local unknownLatch = {}
local unknownLatchCount = 0
local MAX_UNKNOWN_LATCH = 64

local function latchUnknown(taskUid)
    if taskUid == nil or unknownLatch[taskUid] then return end
    if unknownLatchCount >= MAX_UNKNOWN_LATCH then
        -- At the cap the whole set is dropped rather than one entry evicted: a
        -- half-remembered latch is worse than a stated forget, and a client that
        -- produced sixty-four unsettled outcomes has a bigger problem than this
        -- table.
        unknownLatch, unknownLatchCount = {}, 0
    end
    unknownLatch[taskUid] = true
    unknownLatchCount = unknownLatchCount + 1
end

-- The observation seam. A surface that has SEEN what happened to a task — a bag
-- that gained the stack, an auction that vanished from the owned list — clears the
-- latch, and the task can be armed for real again.
function UI.ClearUnknownLatch(taskUid)
    if taskUid == nil or not unknownLatch[taskUid] then return false end
    unknownLatch[taskUid] = nil
    unknownLatchCount = unknownLatchCount - 1
    return true
end

function UI.IsUnknownLatched(taskUid)
    return taskUid ~= nil and unknownLatch[taskUid] == true
end

-- ── Client reads the click path makes, each feature-detected and pcall'd ────

-- Combat, SPLIT BY MECHANISM, and the split is deliberate because it diverges from
-- the rest of this file. For insecure-call and player-executes the check only buys
-- a better message — the client's own protection is the enforcement — so an
-- unreadable InCombatLockdown FAILS OPEN, which is the shipped precedent. For
-- secure-forward it is inverted: arming performs an ATTRIBUTE WRITE, which is
-- precisely what lockdown forbids, so an unreadable answer FAILS CLOSED.
local function inCombat(failClosed)
    local fn = _G.InCombatLockdown
    if type(fn) ~= "function" then return failClosed == true end
    local ok, value = pcall(fn)
    if not ok then return failClosed == true end
    return value and true or false
end

-- Is one of Blizzard's own confirmations standing? READ-ONLY, both spellings, each
-- pcall'd. Nothing in this file clicks one or hides one.
local function blizzardConfirmVisible()
    local visible = _G.StaticPopup_Visible
    if type(visible) == "function" then
        local ok, which = pcall(visible)
        if ok and which then return true end
    end
    local popup = _G.StaticPopup1
    if type(popup) == "table" and type(popup.IsShown) == "function" then
        local ok, shown = pcall(popup.IsShown, popup)
        if ok and shown then return true end
    end
    return false
end

local function frameNow()
    local fn = _G.GetTime
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn)
    if not ok or type(value) ~= "number" then return nil end
    return value
end

-- Is this family's kill switch off? D-H's registry is not on every build — it lands
-- with the action adapters — so BOTH shapes are read: a bare `false`, and a
-- descriptor whose own `enabled()` answers false. An ABSENT registry is not "off":
-- a build without adapters has no action surfaces to switch off.
local function adapterOff(family)
    local adapters = BBB.ACTION_ADAPTERS
    if type(adapters) ~= "table" or family == nil then return false end
    local entry = adapters[family]
    if entry == false then return true end
    if type(entry) ~= "table" or type(entry.enabled) ~= "function" then return false end
    local ok, value = pcall(entry.enabled)
    if not ok then return false end
    return value == false
end

-- The newest protection refusal the shipped listener recorded, or nil. Read through
-- Probe.lua's accessor rather than through a second listener of our own: at an
-- auction house several addons are active, and two listeners is two answers to
-- "whose refusal was that".
local function lastRefusal(since)
    local fn = BBB.LastProtectionRefusal
    if type(fn) ~= "function" then return nil end
    local ok, row = pcall(fn, BBB, since)
    if not ok or type(row) ~= "table" then return nil end
    return row
end

-- Was that refusal OURS, and was it OUR family's call? Both halves, and the addon
-- name is the primary one: a refusal blamed on another addon inside the window
-- leaves the outcome `unknown`, never `refused_by_client`, because attributing it
-- to us would latch a working family into guided-manual on somebody else's mistake.
local function refusalIsOurs(row, calls)
    if type(row) ~= "table" or row.addon ~= ADDON_NAME then return false end
    if type(calls) ~= "table" then return false end
    for i = 1, #calls do
        if calls[i] == row.action then return true end
    end
    return false
end

-- ── The surface's own bar and state view, written through rather than to ────
--
-- Every refusal, every stop and every Blizzard-confirm state lands on the SURFACE —
-- its action bar's state line, and the state view it passed — and never in the chat
-- frame: the player is looking at the list they clicked, and a sentence in chat is a
-- sentence they read after the moment passed.
--
-- ONE KIND, ITS OWN TITLE (A8-6, spec section 2.4). `kind` is the bar's vocabulary
-- (ACTION_TITLES); the bar hears every kind, and the state view hears only the
-- kinds a caller names a `viewVariant` for — the ones it has always shown, now each
-- under its own title rather than one "refused" heading over all of them.
local function renderState(st, kind, model, viewVariant)
    model = type(model) == "table" and model or nil
    local bar = st.actionBar
    if type(bar) == "table" and type(bar.SetState) == "function" then
        pcall(bar.SetState, bar, kind, model)
    end
    if viewVariant == nil then return true end
    local view = st.stateView
    if type(view) ~= "table" or type(view.Set) ~= "function" then return false end
    return (pcall(view.Set, view, viewVariant, {
        titleResolver = model and model.titleResolver or ACTION_TITLES[kind],
        becauseResolver = model and model.becauseResolver or ACTION_KIND_SENTENCE[kind],
        nextResolver = model and model.nextResolver or nil,
        indefinite = model and model.indefinite or nil,
    }))
end

-- Is the state view still showing the one wait this machinery leaves without a
-- deadline? Only an INDEFINITE loading view qualifies, and only this file sets one,
-- so a view the surface has re-rendered since is never taken down by us.
local function viewWaiting(st)
    local view = st.stateView
    if type(view) ~= "table" or type(view.IsIndefinite) ~= "function"
        or type(view.Variant) ~= "function" then
        return false
    end
    local ok, variant = pcall(view.Variant, view)
    if not ok or variant ~= "loading" then return false end
    local fine, indefinite = pcall(view.IsIndefinite, view)
    return fine and indefinite == true
end

-- The difference, drawn where the player will read it: the action bar's mounted
-- panel when a bar is attached (the bar grows and its stack reflows), else the panel
-- the surface passed. A surface that passed a bar's OWN panel as `diffPanel` is
-- routed through that bar as well: drawn behind the bar's back, the panel would sit
-- over rows the bar never grew to make room for.
local function diffBar(st)
    local bar = st.actionBar
    if type(bar) == "table" then return bar end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel._ownerBar) == "table" then
        return panel._ownerBar
    end
    return nil
end

local function showDiff(st, diff)
    local bar = diffBar(st)
    if bar ~= nil and type(bar.ShowDiff) == "function" then
        return (pcall(bar.ShowDiff, bar, diff))
    end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel.ShowDiff) == "function" then
        return (pcall(panel.ShowDiff, panel, diff))
    end
    return false
end

local function clearDiff(st)
    local bar = diffBar(st)
    if bar ~= nil and type(bar.ClearDiff) == "function" then
        pcall(bar.ClearDiff, bar)
    end
    local panel = st.diffPanel
    if type(panel) == "table" and type(panel.Clear) == "function" then
        pcall(panel.Clear, panel)
    end
end

local function emitOutcome(st, ctx, result, code)
    if type(st.outcome) ~= "function" then return false end
    return (pcall(st.outcome, ctx, result, code))
end

-- One registry sentence resolver, asked by name. Answers nil on a build whose
-- Actions.lua never loaded and on any raise, because a surface that cannot resolve
-- a sentence renders the state it already had.
local function registryWords(method, code)
    local fn = BBB[method]
    if type(fn) ~= "function" then return nil end
    local ok, text = pcall(fn, BBB, code)
    if not ok or type(text) ~= "string" or text == "" then return nil end
    return text
end

-- Is this code a member of the registry's closed arm-refusal set? Asked because
-- `BBB:ActionArmRefusalText` answers a GENERIC sentence for everything else, and
-- this file may not print that: `refused_by_client` names a call the client took
-- away for good and `qty_short` belongs to a surface's own vocabulary, so "press
-- the button again" would be wrong advice for both. A build with no registry
-- declares no set, which reads as "no arm-refusal words here" — the answer this
-- file gave before there were any.
local function isArmRefusal(code)
    local set = BBB.ACTION_ARM_REFUSALS
    if type(set) ~= "table" then return false end
    for index = 1, #set do
        if set[index] == code then return true end
    end
    return false
end

-- The player-facing sentence for a refusal code, or nil for one the registry cannot
-- name. Resolved HERE rather than captured at build, because `Locales\enUS.lua`
-- loads after this file and a sentence captured earlier is nil for the session.
--
-- THE ARM VOCABULARY IS ASKED FIRST. A code arriving on a `perform`'s failure return
-- is what `BBB:ArmAction` or `BBB:CommitAction` answered, and those ten sentences
-- say what the player can DO — where the availability map's overlapping member
-- (`kill_switch_off`) only says what is true. `ActionReasonText` stays the fallback,
-- because surfaces also pass codes from that other set through here.
local function failureSentence(code)
    if type(code) ~= "string" then return nil end
    if isArmRefusal(code) then
        local words = registryWords("ActionArmRefusalText", code)
        if words ~= nil then return words end
    end
    return registryWords("ActionReasonText", code)
end

local function releaseTask(st)
    local uid = st.taskUid
    if uid == nil then return end
    if armedByTask[uid] == st.button then armedByTask[uid] = nil end
    st.taskUid = nil
end

-- Every timer this file arms carries the generation it was armed in, and every one
-- of them returns immediately when the button has moved on. A pending deadline that
-- could settle the NEXT task is the same defect as a timer that could perform one.
local function bumpGeneration(st)
    st.generation = (st.generation or 0) + 1
    return st.generation
end

-- Both write through `writeCaption` rather than through the button's own `Refresh`,
-- because the word here comes from the confirm STATE rather than from the opts the
-- button was built with; the caption region and the degraded arm are the parts they
-- borrow from the widget — UI.Button's own note has the rest.
--
-- A NEW CAPTION IS A NEW WIDTH (item 9e): the bar this press is the primary of lays
-- itself out again around the word, which moves with the phase ("Buy next", "Review
-- this action", the stale sentence) where nothing else re-lays the bar.
local function relayoutBar(button)
    local st = confirmState[button]
    local bar = st and st.actionBar or nil
    if type(bar) ~= "table" or type(bar.Layout) ~= "function" then return end
    if type(bar.Primary) == "function" and bar:Primary() ~= button then return end
    pcall(bar.Layout, bar)
end

local function setCaption(button, id)
    local text = UI.ConfirmCaption(id)
    if text == nil then return false end
    local placed = writeCaption(button, text)
    relayoutBar(button)
    return placed
end

local function restoreCaption(button, st)
    if st.captionId ~= nil then return setCaption(button, st.captionId) end
    if st.key ~= nil then
        local placed = writeCaption(button, label(st.key, st.fallback))
        relayoutBar(button)
        return placed
    end
    return false
end

-- The words the press commits under as the player read them on it ("Buy next"), from
-- the caption it was built with, or nil where it was built with none. A completing
-- stage's caption is the stage's, not the action's.
function confirmKit.ownCaptionText(st)
    if st.baseCaptionId ~= nil then return UI.ConfirmCaption(st.baseCaptionId) end
    if st.key ~= nil then return label(st.key, st.fallback) end
    return nil
end

-- A PRESS HELD GREYED BY ITS OWN STATE: a stop a second press cannot clear, or an
-- outcome nobody observed. The hover says why, and the hold is re-applied wherever
-- the press would otherwise come back on its own (the end of a fight); a new task, a
-- Disarm or an observation lets it go.
function confirmKit.holdPress(button, st, key, text)
    st.hold = { key = key, text = text }
    if type(button.SetReason) == "function" then button:SetReason(key, text) end
end

-- STOPS A SECOND PRESS CANNOT CLEAR (actionbar-2). Its next click could only stop on
-- the same difference again, so the press greys with the reason on its hover and the
-- state line names the way out (search again, another task).
--
-- A SHORT PURSE IS NOT ONE. The money can come back without the task changing (junk
-- sold at the merchant the player is standing at), and nothing re-arms the same task
-- while its stop stands (SetContext answers "review"), so a held press stayed greyed
-- under "you no longer have the money" with the gold already back in the bags. Its
-- press stays offered under its own words: a second press re-checks, and stops again,
-- harmlessly, while the purse is still short.
confirmKit.REVIEW_DEAD_ENDS = {
    cap_exceeded = true, listing_gone = true, item_changed = true,
    identity_unprovable = true,
}

-- What a press stopped on a moved price does on its next click, in its own family's
-- words: it acts at the figure the difference shows, after its own fresh re-check.
confirmKit.NEW_PRICE_CAPTIONS = { BUY_NEXT = "BUY_NEW_PRICE", POST_NEXT = "POST_NEW_PRICE" }
confirmKit.PRICE_REASONS = { price_changed = true, quote_changed = true }

-- THE CAPTION OF A STOPPED PRESS SAYS WHAT ITS NEXT CLICK DOES (actionbar-2). It read
-- "Review this action" over a click that re-runs the whole path and buys or posts when
-- the re-check passes; now it wears that action's own words, "Buy at new price" where
-- the price moved (enterReview greys it where nothing a second press does could pass).
function confirmKit.reviewCaption(button, st, diff)
    local reason = type(diff) == "table" and diff.reason or nil
    local priced = confirmKit.PRICE_REASONS[reason]
        and confirmKit.NEW_PRICE_CAPTIONS[st.baseCaptionId] or nil
    if priced ~= nil then return setCaption(button, priced) end
    return restoreCaption(button, st)
end

-- THE NEXT-CLICK CAPTION BELONGS TO AN OFFERED PRESS (the actionbar review, R5). A
-- price stop wears "Buy at new price", and a surface that then greyed the press for a
-- reason of its own (Shopping's reading gone) left that committing caption on a press
-- that cannot commit. Greyed, a price stop wears the press's own words; offered again,
-- it says what its next click does. Every other stop already wears the press's own
-- caption either way, so it is left alone. Called on every enable and disable.
function confirmKit.syncStopCaption(button, st, enabled)
    if st.phase ~= "review" or type(st.reviewDiff) ~= "table" then return false end
    if st.stages ~= nil and st.stageIndex > 1 then return false end
    if type(st.onReview) == "function" then return false end
    local priced = confirmKit.PRICE_REASONS[st.reviewDiff.reason]
        and confirmKit.NEW_PRICE_CAPTIONS[st.baseCaptionId] or nil
    if priced == nil then return false end
    local want = enabled and priced or st.baseCaptionId
    local text = UI.ConfirmCaption(want)
    if text == nil then return false end
    local ok, shown = call(button, "GetText")
    if ok and shown == text then return false end
    return setCaption(button, want)
end

-- Hold a stopped press on a dead end, its reason on the hover.
function confirmKit.holdDeadEnd(button, st, reason)
    if not confirmKit.REVIEW_DEAD_ENDS[reason] then return false end
    confirmKit.holdPress(button, st, "UI_DIFF_REASON_" .. reason:upper(),
        UI.DiffReasonText(reason))
    return true
end

-- THE UNKNOWN LATCH HOLDS THE PRESS UNDER ITS OWN WORDS. It wore "Review this action",
-- enabled, over a click that calls nothing and changes nothing (the gap the
-- 2026-10-12 audit staged): a press that does nothing is the silence the bar exists to
-- prevent. It keeps the action's caption, greyed, the latch's sentence on its hover
-- and on the state line, until an observation clears the latch and the surface arms it
-- again.
function confirmKit.holdUnknown(button, st)
    restoreCaption(button, st)
    confirmKit.holdPress(button, st, "UI_CONFIRM_UNKNOWN_LATCH", UI.UnknownLatchText())
end

-- The caption a stop puts on a press whose surface reviews the stop itself
-- (`opts.onReview`): the diff panel's own words, because the press now does what
-- that press did. A stop about a listing that has left says what its click does
-- instead: "Check the new numbers" over no numbers read as a harmless press to
-- double-click through, and the press it hands on to is a committing one.
local function surfaceReviewCaption(button, diff)
    local gone = type(diff) == "table" and diff.reason == "listing_gone"
    local placed = writeCaption(button,
        gone and UI.DiffNextListingCaption() or UI.DiffReviewCaption())
    relayoutBar(button)
    return placed
end

local function armTimer(seconds, fn)
    local timer = _G.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
    return (pcall(timer.After, seconds, fn))
end

-- Which kind a failure renders as. A refusal the client attributed to us is
-- `refused`. A call that was MADE and then raised is `unknown`: whether the client
-- acted on it is exactly what nobody knows, and "stood down" would invite the second
-- press the unknown latch exists to prevent. Everything else stood down before
-- anything was spent.
local FAILURE_KINDS = {
    refused_by_client = "refused", commit_failed = "unknown", perform_raised = "unknown",
}

-- ── The outcome, which is where an action ENDS ──────────────────────────────
--
-- One exit for every path: a synchronous refusal, an attributed protection refusal,
-- the surface's own observation, a quote that expired, a deadline that passed. It
-- disables the button, releases the task, latches an unknown, moves the family's
-- mechanism record, and emits exactly one outcome. `model` is the render a caller
-- already built (the refusal probe's sentence names the event the client blamed).
local function settle(button, st, result, code, model)
    if st.phase == "done" or st.phase == "idle" then return false end
    local ctx = st.ctx
    bumpGeneration(st)
    st.phase = "done"
    st.stageIndex = 1
    if st.reviewDiff ~= nil then
        st.reviewDiff = nil
        clearDiff(st)
    end
    st.hold = nil
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(false) end
    if result == "unknown" then
        latchUnknown(st.taskUid)
        renderState(st, "unknown", model, "error")
    end
    local mechanismMoved = false
    if code == "refused_by_client" then
        -- The family degrades and STAYS degraded: the player asks for the button
        -- back through the try affordance, and never by clicking the same refusal
        -- again.
        mechanismMoved = UI.DegradeMechanism(st.family, code, confirmKit.refusalKey(ctx))
        -- A refusal a surface settled from its own observation names the press the
        -- game blocked, as the probe's own does.
        if model == nil then
            local caption = confirmKit.ownCaptionText(st)
            model = {
                becauseResolver = function() return UI.RefusedBecauseText(caption) end,
                nextResolver = UI.RefusedNext,
            }
        end
    elseif result == "confirmed" and st.mechanism ~= MECHANISM_GUIDED then
        UI.UpgradeMechanism(st.family, st.mechanism)
    end
    -- The player's own move went through: the refusal that sent them to it is said.
    if result == "confirmed" and type(st.family) == "string" then
        confirmKit.refusals[st.family] = nil
    end
    -- A FAILURE THE REGISTRY HAS WORDS FOR IS SAID. `failed` used to render nothing
    -- at all, so a family that had already fallen to guided manual answered its
    -- click with a button that greyed and no sentence — the one failure mode "fail
    -- visibly" exists to prevent. Only codes the registry can name reach the state
    -- view: a token nobody proof-read is still worse than the generic state. The bar
    -- always states the KIND, under its own title and the kind's own sentence.
    if result == "failed" then
        local kind = FAILURE_KINDS[code] or "disarmed"
        if model == nil then
            local sentence = failureSentence(code)
            if sentence ~= nil then
                model = { becauseResolver = function() return sentence end }
            end
        end
        local variant = nil
        if model ~= nil then variant = kind == "refused" and "refused" or "error" end
        renderState(st, kind, model, variant)
    elseif result == "confirmed" then
        renderState(st, "done", model)
    elseif result == "cancelled" then
        renderState(st, "idle")
    end
    -- THE WAIT COMES DOWN WITH THE OUTCOME. An indefinite view has no deadline of its
    -- own to take it down, so an outcome that renders nothing there (a confirmed
    -- purchase, a cancelled quote) clears it rather than leave "answer the game's
    -- window" standing over an action that already ended.
    if viewWaiting(st) then pcall(st.stateView.Set, st.stateView, "empty", nil) end
    releaseTask(st)
    st.ctx = nil
    emitOutcome(st, ctx, result, code)
    -- THE DEGRADE REACHES THE SURFACE, and it reaches it LAST. This control read its
    -- mechanism when it was built, so a family that has just fallen to guided manual
    -- would otherwise keep a clickable button standing until the next session — the
    -- surface remounts its confirm control from here instead. It runs after the
    -- outcome so the record and the receipt are both already written: the remount
    -- replaces the frame this call is standing on.
    if mechanismMoved and type(st.onMechanismChanged) == "function" then
        pcall(st.onMechanismChanged, st.family, UI.ConfirmMechanism(st.family))
    end
    return true
end

-- The THIRD state between pending and the outcome: one of Blizzard's own
-- confirmations is standing, and the player is reading it. INDEFINITE on purpose
-- (A8-6): the wait belongs to the player, and a deadline here read "given up on" to a
-- player who was reading the game's warning. Titled by what the game is asking,
-- never by a refusal nothing has made.
local function enterAsk(st)
    if st.phase == "blizzard_confirm" then return false end
    st.phase = "blizzard_confirm"
    renderState(st, "blizzard_confirm", { indefinite = true }, "loading")
    return true
end

-- The refusal probe. Runs ONCE per attempt, one second after the click, and it only
-- CLASSIFIES: nothing here calls anything, and a refusal it cannot attribute leaves
-- the outcome exactly where it was. A confirmation the client raised a frame after
-- the call is noticed here too, so the wait is named at once rather than at the
-- deadline's first look.
local function probeRefusal(button, st, generation)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    local row = lastRefusal(st.attemptedAt)
    local ours = refusalIsOurs(row, st.calls)
    if ours then
        local at = tonumber(row.at)
        local since = tonumber(st.attemptedAt)
        if at ~= nil and since ~= nil and (at - since) > UI.CONFIRM_REFUSAL_WINDOW then
            ours = false
        end
    end
    if not ours then
        if st.phase == "pending" and blizzardConfirmVisible() then enterAsk(st) end
        return false
    end
    -- The press the game blocked, by the words the player read on it; the client's
    -- event constant and the family token are not words a player can act on
    -- (actionbar-9).
    local caption = confirmKit.ownCaptionText(st)
    settle(button, st, "failed", "refused_by_client", {
        becauseResolver = function() return UI.RefusedBecauseText(caption) end,
        nextResolver = UI.RefusedNext,
    })
    return true
end

-- The pending deadline, and the THIRD state it has to know about. A visible
-- StaticPopup is neither pending-at-server nor refused: it is the player reading
-- Blizzard's own warning, so the clock is SUSPENDED — the popup is looked at again
-- every CONFIRM_PENDING_TIMEOUT — rather than resolved. When a look finds it gone,
-- the player's answer is what sent the action, so the ordinary deadline RESUMES from
-- that look: a full window for the client to answer before the outcome is unknown.
-- We never click that popup and never hide it.
local function pendingDeadline(button, st, generation)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    if blizzardConfirmVisible() then
        enterAsk(st)
        armTimer(UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    if st.phase == "blizzard_confirm" then
        st.phase = "pending"
        -- The state view leaves "answer the game's window" once the window is gone;
        -- the resumed deadline, not the view, bounds this wait.
        renderState(st, "pending", { indefinite = true },
            viewWaiting(st) and "loading" or nil)
        armTimer(st.deadline or UI.CONFIRM_PENDING_TIMEOUT, function()
            pendingDeadline(button, st, generation)
        end)
        return false
    end
    -- One more look before giving up: a refusal delivered late is still a refusal,
    -- and "unknown" is the answer only when nothing named us.
    if probeRefusal(button, st, generation) then return true end
    -- A stage that was never completed is CANCELLED, not unknown: the quote expired
    -- or the player walked away, and the client offers a call that says so.
    if st.stages and st.stageIndex < #st.stages then
        local house = _G.C_AuctionHouse
        if type(house) == "table" and type(house.CancelCommoditiesPurchase) == "function" then
            pcall(house.CancelCommoditiesPurchase)
        end
        settle(button, st, "cancelled", "quote_expired")
        return true
    end
    settle(button, st, "unknown", "no_outcome_observed")
    return true
end

-- The pending state: disabled, waiting, with a deadline the CLIENT set where it
-- offers one. `deadlineFn` is the stage's own (GetQuoteDurationRemaining, feature-
-- detected and pcall'd by the surface); the flat timeout is what a client that
-- offers nothing gets. A review the click resolved comes down: its difference was
-- what the player just accepted.
local function enterPending(button, st, stage)
    local generation = bumpGeneration(st)
    st.phase = "pending"
    st.attemptedAt = frameNow()
    if st.reviewDiff ~= nil then
        st.reviewDiff = nil
        clearDiff(st)
    end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(false) end
    local deadline = nil
    if stage ~= nil and type(stage.deadlineFn) == "function" then
        local ok, seconds = pcall(stage.deadlineFn)
        if ok then deadline = tonumber(seconds) end
    end
    if deadline == nil or deadline <= 0 then deadline = UI.CONFIRM_PENDING_TIMEOUT end
    st.deadline = deadline
    armTimer(UI.CONFIRM_REFUSAL_WINDOW, function()
        probeRefusal(button, st, generation)
    end)
    armTimer(deadline, function()
        pendingDeadline(button, st, generation)
    end)
    -- A confirmation the client raised INSIDE the call is already standing: the
    -- wait is the player's from this instant, not from the deadline's first look.
    if blizzardConfirmVisible() then
        enterAsk(st)
    else
        renderState(st, "pending")
    end
end

-- The review state's model: the title names what changed (actionbar-5), the
-- sentence says why in the reason's words.
function confirmKit.reviewModel(diff)
    local reason = type(diff) == "table" and diff.reason or nil
    return {
        titleResolver = function() return UI.DiffReasonTitle(reason) end,
        becauseResolver = DIFF_REASONS[reason],
    }
end

-- A revalidation that said no. THE ONLY EXIT that is not an outcome the player
-- asked for: the difference is DRAWN (the bar's mounted panel, or the surface's own),
-- the state line names what changed and why, the caption becomes what the next click
-- does, the context is replaced by the revalidated one, and a task_blocked outcome
-- reaches the receipt lane. `perform` is not called, and a SECOND, SEPARATE click
-- re-runs the whole path against the new context, after its own fresh re-check.
--
-- THE NEXT CLICK'S OWN WORDS (actionbar-2): "Buy at new price" where the price moved,
-- the press's own caption otherwise — never "Review this action" over a click that can
-- buy. A stop a second click could only meet again (past the max price, a listing that
-- is gone or became another item, a row the game cannot name) greys the press, its
-- reason on the hover; the surface's search, Skip or next task is the way on, and a
-- new task (SetContext) or Disarm lets the hold go. A short purse stays offered: the
-- money can come back for the same task (confirmKit.REVIEW_DEAD_ENDS).
--
-- PAST A STAGED ACTION'S FIRST STAGE THE CAPTION STAYS the completing one: the
-- player is still finishing THIS purchase, at whatever the server now says it costs.
--
-- A SURFACE THAT REVIEWS ITS OWN STOPS (`opts.onReview`) captions the press with the
-- diff panel's words, "Check the new numbers": its next click takes the numbers the
-- difference shows (onConfirmClick step 2) instead of re-running a path that can only
-- stop on the same difference again.
local function enterReview(button, st, diff)
    if type(diff) ~= "table" then diff = { reason = "revalidation_raised" } end
    local ctx = st.ctx
    if type(diff.context) == "table" then st.ctx = diff.context end
    st.phase = "review"
    st.reviewDiff = diff
    st.hold = nil
    showDiff(st, diff)
    renderState(st, "review", confirmKit.reviewModel(diff), "error")
    local staged = st.stages ~= nil and st.stageIndex > 1
    -- A STAGED PRESS HELD OVER ITS STOP PAYS ONLY ONCE THE STOP HAS STOOD ON SCREEN.
    -- The press keeps its place and its caption over the new figure, so the second
    -- click of the player's double-click on "Complete purchase" paid the risen total
    -- the stop had drawn a frame earlier, unread (final review auction-1, its Shopping
    -- half). The instant the stop went up is what onConfirmClick step 2c measures.
    st.heldAt = staged and frameNow() or nil
    local ownReview = type(st.onReview) == "function"
    if staged then
        setCaption(button, "COMPLETE_PURCHASE")
    elseif ownReview then
        surfaceReviewCaption(button, diff)
    else
        confirmKit.reviewCaption(button, st, diff)
    end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(true) end
    if not staged and not ownReview then confirmKit.holdDeadEnd(button, st, diff.reason) end
    emitOutcome(st, ctx, "blocked", diff.reason)
    return true
end

-- The bar a press is attached to hears the press's CURRENT state at once, so a bar
-- mounted mid-review shows the review rather than an empty line.
local PHASE_KINDS = {
    idle = "idle", armed = "ready", pending = "pending",
    blizzard_confirm = "blizzard_confirm", stale = "stale", done = "done",
}

local function syncBar(st)
    if st.phase == "review" then
        if st.reviewDiff ~= nil then
            showDiff(st, st.reviewDiff)
            return renderState(st, "review", confirmKit.reviewModel(st.reviewDiff))
        end
        return renderState(st, "unknown")
    end
    return renderState(st, PHASE_KINDS[st.phase] or "idle")
end

-- Whether THIS stage asked for this event. Registration is per BUTTON — the build
-- loop registers every stage's await and fail events on the one frame — so every
-- stage's events reach the handler in every stage, and the stage's own list is the
-- only thing that says which of them is an answer to it.
local function stageAwaits(stage, event)
    local await = stage.awaitEvents
    if await == nil then return false end
    for i = 1, #await do
        if await[i] == event then return true end
    end
    return false
end

-- A staged action's client answer. Stage 1's outcome RE-ARMS THE SAME BUTTON with
-- the completing caption and re-runs the diff over the quote the server returned:
-- a changed unit or total price routes through UI.DiffPanel exactly as invariant 1
-- requires, and click 2 is required either way.
local function onStageEvent(button, st, generation, event, ...)
    if st.generation ~= generation then return false end
    if st.phase ~= "pending" and st.phase ~= "blizzard_confirm" then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    if stage == nil then return false end
    if stage.failEvents ~= nil then
        for i = 1, #stage.failEvents do
            if stage.failEvents[i] == event then
                settle(button, st, "cancelled", "quote_unavailable")
                return true
            end
        end
    end
    -- ONLY THIS STAGE'S OWN AWAIT EVENT ADVANCES IT, and nothing advances past the
    -- last stage. Advancing on whatever arrived meant a client that re-prices a
    -- commodity under a pending confirm — publishing stage one's await event again,
    -- in stage two — walked the index past the end AND bumped the generation, which
    -- is the observation window (deadline and refusal probe) of the money call
    -- already in flight: the purchase then had no deadline, no refusal probe and no
    -- outcome. An event that belongs to no stage here is not an answer; the last
    -- stage is settled by the surface that OBSERVES the action, never from here.
    if not stageAwaits(stage, event) then return false end
    if st.stageIndex >= #st.stages then return false end
    bumpGeneration(st)
    st.stageIndex = st.stageIndex + 1
    st.phase = "armed"
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(true) end
    setCaption(button, "COMPLETE_PURCHASE")
    st.captionId = "COMPLETE_PURCHASE"
    renderState(st, "ready")
    if type(st.quote) == "function" then
        local safe, verdict, diff = pcall(st.quote, st.ctx, event, ...)
        if not safe then verdict, diff = false, { reason = "revalidation_raised" } end
        if verdict == false then
            if type(diff) ~= "table" then diff = { reason = "quote_changed" } end
            -- The caption stays the completing one (enterReview, past stage one).
            enterReview(button, st, diff)
        end
    end
    return true
end

-- ════════════════════════════════════════════════════════════════════════════
-- THE ONE PLACE `perform` IS NAMED. Everything above prepares this call and
-- everything below installs it; nothing else in this addon can reach it.
--
-- The whole click path runs INSIDE this one call frame — no C_Timer, no coroutine
-- yield, no event round trip between the player's click and the call — because the
-- hardware event the client requires exists only for the duration of the handler it
-- delivered. A raise from the family's own call is contained by the outer pcall at
-- the single installation site below rather than by a closure here: a closure would
-- put a second function between the click and the call, and the source guard could
-- no longer say that the handler the client invoked is the function that calls.
-- ════════════════════════════════════════════════════════════════════════════
local function onConfirmClick(button)
    local st = confirmState[button]
    if st == nil then return false end
    if st.phase == "pending" or st.phase == "blizzard_confirm" or st.phase == "done" then
        return false
    end
    local ctx = st.ctx
    if type(ctx) ~= "table" then return false end

    -- 1. The family's kill switch. No call, and the button says which state it is in.
    if adapterOff(st.family) then
        button:Disarm("ADAPTER_OFF")
        return false
    end

    -- 2. A stop the SURFACE reviews (`opts.onReview`). The click takes the numbers the
    --    difference shows, through the surface's own non-committing review, and calls
    --    nothing: the surface re-arms the press on those numbers, and the player's NEXT
    --    click is the one that acts, proven again from step 3 on. Re-running this path
    --    against a record the stop left unchanged could only stop on the same
    --    difference, so a press captioned "Review this action" went nowhere, press
    --    after press. A stop with no difference (the unknown latch) is not this.
    --
    --    A REVIEW THAT FINDS THE NUMBERS MOVED AGAIN STOPS ON THEM. The surface hands
    --    back the new difference rather than taking cells nobody saw, and the press
    --    shows it, still calling nothing: a bid that landed while the stop was on
    --    screen used to be taken unseen, and paid on the second click of a double-click
    --    (round 4, 2026-09-29).
    if st.phase == "review" and st.reviewDiff ~= nil and type(st.onReview) == "function" then
        local reviewed, again = pcall(st.onReview, ctx, st.reviewDiff)
        if reviewed and type(again) == "table" and st.phase == "review" then
            enterReview(button, st, again)
        end
        return false
    end

    -- 2b. AN ACTION THE PLAYER HAS NOT BEEN SHOWN. A context that says when it was
    --    first put on screen (`ctx.shownAt`) acts only once it has stood there
    --    UI.CONFIRM_SETTLE_SECONDS, and a click before that does NOTHING: no call, no
    --    stop, no outcome, and no timer that acts later. The cancel scan hands its
    --    press on to the queue's next listing a frame after the click that took a stop
    --    down, and the second click of a double-click on that stop cancelled a listing
    --    nobody had seen armed (round-5 verifier, 2026-09-29).
    local shownAt = tonumber(ctx.shownAt)
    if shownAt ~= nil then
        local at = frameNow()
        if at ~= nil and (at - shownAt) < UI.CONFIRM_SETTLE_SECONDS then return false end
    end

    -- 2c. A STOP A STAGED PRESS HOLDS (enterReview, `st.heldAt`): the next click pays the
    --    figure the stop drew, so it acts only once that stop has stood on screen
    --    UI.CONFIRM_SETTLE_SECONDS. A click before that does nothing, and no timer acts.
    if st.phase == "review" and st.heldAt ~= nil then
        local at = frameNow()
        if at ~= nil and (at - st.heldAt) < UI.CONFIRM_SETTLE_SECONDS then return false end
    end

    -- 3. Combat. Fail-OPEN for an ordinary call (the client's own protection is the
    --    enforcement and this only buys a better message); fail-CLOSED for a secure
    --    forward, whose arming is an attribute write lockdown forbids.
    if inCombat(st.mechanism == MECHANISM_SECURE) then
        st.fight = true
        button:SetReason("IN_COMBAT")
        renderState(st, "combat")
        return false
    end

    -- 4. Freshness, VISIBLE rather than assumed. Past the bound the click belongs to
    --    the surface's own refresh phase, which is asynchronous and is not ours.
    --
    --    A CONTEXT THAT DECLARES NO READING IS AGED FROM ITS ARM. `ctx.asOf` is the
    --    stronger statement — the instant the facts on the pane were read — and a
    --    surface that supplies one gets the real belt. A surface that supplies none
    --    used to short-circuit the guard entirely, which made this whole step dead
    --    code on every caller that had not thought about it; the arm is the latest
    --    instant this button can honestly claim, so it is what the bound measures
    --    there. Both readings are `nil` only on a client with no frame clock at all,
    --    and that one has nothing to compare.
    local asOf = tonumber(ctx.asOf) or st.armedAt
    local now = frameNow()
    if asOf ~= nil and now ~= nil and (now - asOf) > UI.CONFIRM_FRESHNESS_MAX then
        button:SetStale()
        if type(st.onRefresh) == "function" then pcall(st.onRefresh, ctx) end
        return false
    end

    -- An unsettled outcome on THIS task arms review only. A later observation clears
    -- the latch; until then the call is unreachable, because an unknown that
    -- silently re-arms is how a double purchase happens.
    if UI.IsUnknownLatched(ctx.taskUid) then
        st.phase = "review"
        st.reviewDiff = nil
        confirmKit.holdUnknown(button, st)
        renderState(st, "unknown", nil, "error")
        return false
    end

    -- 5. The revalidation. Cache-only by contract and by source guard; a raise counts
    --    as a refusal carrying its own reason rather than as a pass.
    local safe, verdict, diff = pcall(st.revalidate, ctx)
    if not safe then verdict, diff = false, { reason = "revalidation_raised" } end

    -- 6. Anything moved => STOP. perform is not called.
    if verdict == false or verdict == nil then
        enterReview(button, st, diff)
        return false
    end

    -- 7. The mechanism acts. Only insecure-call reaches a Lua call at all: a
    --    secure-forward click landed on the secure sibling and never here, and a
    --    guided family has no button to click.
    if st.mechanism ~= MECHANISM_INSECURE then return false end
    local stage = st.stages and st.stages[st.stageIndex] or nil
    local perform = (stage ~= nil and stage.perform) or st.perform
    if type(perform) ~= "function" then
        settle(button, st, "failed", "no_perform")
        return false
    end
    -- The session's ONE refusal listener, armed HERE rather than at build: a client
    -- that reports a refusal reports it after the call, so the channel has to be
    -- open before this line and not one frame earlier. Arming at build would put a
    -- frame on every surface that merely SHOWS an action button.
    if type(BBB.ArmProtectionListener) == "function" then
        pcall(BBB.ArmProtectionListener, BBB)
    end
    st.attemptedAt = frameNow()
    emitOutcome(st, ctx, "attempted", nil)
    local performed, code, diff = perform(ctx)
    if performed == false then
        -- THE ONE REFUSAL THAT LEAVES THE ACTION STANDING. A lane that answers
        -- `quote_changed` refused BEFORE its money call because the price moved from
        -- the figure the player agreed to, and the action it refused still stands:
        -- the next press at the new figure is the player's yes. So the press HOLDS
        -- its stage and shows the difference (the lane's own, as the third value)
        -- instead of ending — ending it sent a commodity press back to stage one,
        -- which restarts the purchase, and a risen price could never be paid. Every
        -- other refusal ends the action exactly as before.
        if code == "quote_changed" then
            if type(diff) ~= "table" then diff = { reason = "quote_changed" } end
            enterReview(button, st, diff)
            return false
        end
        settle(button, st, "failed", code or "perform_refused")
        return false
    end
    enterPending(button, st, stage)
    return true
end

-- ── UI.ConfirmButton ────────────────────────────────────────────────────────
--
-- Returns nil, with a locale-keyed reason on the surface's own state view, when the
-- shape cannot be honoured: no revalidate, no mechanism, or a mechanism missing its
-- own required field. FIVE refusals, and every one of them is the same judgement —
-- a button that cannot satisfy invariant 1 does not exist, rather than existing and
-- hoping.
local CONFIRM_EVENTS = { "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }

-- Titled "Stood down" rather than "refused": nothing refused anything — the addon's
-- own shape check declined to offer the action, and the sentence says which part was
-- missing.
local function refuseBuild(opts, id)
    renderState({ actionBar = opts.actionBar, stateView = opts.stateView }, "disarmed",
        { becauseResolver = BUILD_REASONS[id] }, "error")
    return nil
end

-- The guided-manual arm. NO BUTTON: a checklist row carrying the instruction, the
-- surface's own highlight over the target, and an outcome that arrives from
-- OBSERVATION rather than from a call. `perform` is never read here and is not even
-- accepted, which is what makes "this family is not called by us" a property of the
-- object rather than a claim in a comment.
local function buildGuidedRow(parent, opts)
    local guided = opts.guided
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("nav", 24),
        point = opts.point,
    })
    if not frame then return nil end
    frame._mechanism = MECHANISM_GUIDED
    frame.glyph = UI.Label(frame, {
        font = "body", point = { "LEFT", frame, "LEFT", themeSpace("xs", 2), 0 },
    })
    if frame.glyph then applyText(frame.glyph, stateGlyph("warn")) end
    frame.instruction = UI.Label(frame, {
        font = "body", color = "text.hi", wrap = true, maxLines = 2,
        point = { { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT",
            themeSpace("sm", 4), 0 },
            { "RIGHT", frame, "RIGHT", 0, 0 } },
    })

    local st = {
        button = frame, family = opts.family, mechanism = MECHANISM_GUIDED,
        stateView = opts.stateView, outcome = opts.outcome, calls = opts.calls,
        actionBar = type(opts.actionBar) == "table" and opts.actionBar or nil,
        onMechanismChanged = opts.onMechanismChanged,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st

    -- THE TRY-AGAIN AFFORDANCE, and this is the one place it belongs: a guided row
    -- IS the state the ladder degrades to, so mounting the press here gives every
    -- guided family the way back without three surfaces spelling one press three
    -- times. It hides itself the moment the family is no longer guided. It names the
    -- press it would bring back, in the words the surface built that press with.
    frame.tryMechanism = UI.TryMechanismRow(frame, {
        family = opts.family,
        width = opts.width,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -themeSpace("xs", 2) },
        captionFn = function()
            -- A press whose own words are not the family's (Auctioning's "Post the
            -- difference") names the press the upgrade brings back by its caption id.
            if opts.tryCaption ~= nil then return UI.ConfirmCaption(opts.tryCaption) end
            if opts.caption ~= nil then return UI.ConfirmCaption(opts.caption) end
            if opts.key ~= nil then return label(opts.key, opts.fallback) end
            return nil
        end,
        onUpgrade = function(mechanism)
            if type(opts.onMechanismChanged) ~= "function" then return end
            pcall(opts.onMechanismChanged, opts.family, mechanism)
        end,
    })

    -- THE FAMILY'S OWN WORDS OVER THE GENERIC ONES (item 13). A surface declares
    -- GENERIC at build, because its family is a runtime answer and it may not spell a
    -- key of its own; the widget knows the family, so an auction family's row says
    -- what to do and in which tab rather than that the game will not do it.
    function frame:Instruction()
        local id = guided.instructionId
        if id == "GENERIC" or (id == nil and guided.instructionKey == nil) then
            local own = UI.GuidedTextFor(opts.family)
            if own ~= nil then return own end
        end
        if type(id) == "string" then return UI.GuidedText(id) end
        if guided.instructionKey ~= nil then
            return label(guided.instructionKey, guided.instructionFallback)
        end
        return UI.GuidedText("GENERIC")
    end

    function frame:Refresh()
        -- The affordance is refreshed BEFORE the early return: a row whose
        -- instruction label never built is still a row the player must be able to
        -- press their way off.
        call(self.tryMechanism, "Refresh")
        if not self.instruction then return false end
        return applyText(self.instruction, self:Instruction())
    end

    function frame:SetContext(ctx)
        if type(ctx) ~= "table" then return false end
        local uid = ctx.taskUid
        if uid ~= nil then
            local holder = armedByTask[uid]
            if holder ~= nil and holder ~= self then return false, "task_held" end
            armedByTask[uid] = self
            st.taskUid = uid
        end
        st.ctx = ctx
        st.phase = "armed"
        self:Refresh()
        self:RenderGuided()
        if type(guided.highlight) == "function" then pcall(guided.highlight, ctx) end
        -- The checklist row IS the attempt: the addon has identified, valued and
        -- ordered the action and handed it to the player. What happens next arrives
        -- as an observation, never as a return value.
        emitOutcome(st, ctx, "attempted", nil)
        return true
    end

    function frame:Settle(result, code) return settle(self, st, result, code) end

    function frame:Disarm(reasonKey)
        releaseTask(st)
        st.ctx, st.phase = nil, "idle"
        if self.instruction then applyText(self.instruction, nil) end
        if reasonKey == "IN_COMBAT" then
            -- The window stands every press down for a fight and re-arms it after:
            -- the line says that, under its own title, not "something moved".
            renderState(st, "combat")
        elseif reasonKey ~= nil then
            renderState(st, "disarmed", nil, "error")
        else
            renderState(st, "idle")
        end
        return true
    end

    function frame:SetStale()
        st.phase = "stale"
        renderState(st, "stale")
        return true
    end
    function frame:Phase() return st.phase end
    function frame:Mechanism() return MECHANISM_GUIDED end
    function frame:Context() return st.ctx end

    -- The armed row on a bar: "Your move", and the family's own instruction as the
    -- sentence — the row's label says the same thing where there is no bar. Right
    -- after the game refused this family's press in this session, the title says so
    -- over the same instruction ("The game refused that: buy it in the Buy tab…"):
    -- the refusal rebuilt the press as this row at once, and the player never read
    -- why their press became their own move.
    function frame:RenderGuided()
        -- Over the task the game refused, not over every later one (R7).
        local refused = confirmKit.refusalSays(opts.family, confirmKit.refusalKey(st.ctx))
        return renderState(st, "guided", {
            titleResolver = refused and UI.RefusedTitle or nil,
            becauseResolver = function() return frame:Instruction() end,
        })
    end

    function frame:AttachActionBar(bar)
        st.actionBar = type(bar) == "table" and bar or nil
        if st.actionBar == nil then return true end
        if st.phase == "armed" then return self:RenderGuided() end
        return syncBar(st)
    end
    function frame:ActionBar() return st.actionBar end

    -- BAR MODE. On an action bar the state line carries the instruction, so the
    -- row's own glyph and instruction step aside and the row holds its try press
    -- alone; the bar lays the row out as a quiet press beside the surface's others,
    -- not in the accent slot at its right edge (actionbar-1). The warning that sat
    -- beside the press moves into its hover, so the press stays informed rather than
    -- hopeful.
    function frame:SetBarMode(on, bar)
        on = on and true or false
        local try = self.tryMechanism
        if try ~= nil then try._bar = on and type(bar) == "table" and bar or nil end
        if self._barMode == on then return true end
        self._barMode = on
        if self.glyph then call(self.glyph, on and "Hide" or "Show") end
        if self.instruction then call(self.instruction, on and "Hide" or "Show") end
        if try == nil then return true end
        -- On a bar the press FILLS the row, which the bar sized to the press's own
        -- caption (Layout); off a bar the row hangs under this one, its press at its
        -- own width with the warning beside it.
        call(try, "ClearAllPoints")
        if on then
            call(try, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            call(try, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
        else
            call(try, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -themeSpace("xs", 2))
        end
        local press = try.press
        try._onBar = on
        if press ~= nil then
            call(press, "ClearAllPoints")
            if on then
                call(press, "SetPoint", "TOPLEFT", try, "TOPLEFT", 0, 0)
                call(press, "SetPoint", "BOTTOMRIGHT", try, "BOTTOMRIGHT", 0, 0)
            else
                call(press, "SetPoint", "LEFT", try, "LEFT", 0, 0)
                -- Off the bar the press sizes itself again.
                call(try, "Refresh")
            end
        end
        if try.warning then call(try.warning, on and "Hide" or "Show") end
        if on and press and not self._warningHover then
            -- The warning is what a click may meet, so it is the hover's body, in the
            -- body's white, not the orange a greyed press's reason wears.
            --
            -- AND A GREYED PRESS STILL SAYS WHY. This hover runs after the press's own
            -- reason-only one (UI.Button), and its SetOwner wiped that one's lines, so a
            -- greyed try press never said why (ah-modern-bar-shopping-sold-out-hover). It
            -- carries the press's reason itself, and while that reason stands it drops
            -- the warning: a greyed press takes no click for the warning to be about.
            local function greyedReason()
                if type(press.IsUIEnabled) ~= "function" or press:IsUIEnabled() then
                    return nil
                end
                if type(press.Reason) ~= "function" then return nil end
                return press:Reason()
            end
            self._warningHover = UI.AttachTooltip(press, {
                captionFn = function() return try:Words() end,
                bodyFn = function()
                    if greyedReason() ~= nil then return nil end
                    return UI.TryWarningText()
                end,
                reasonFn = greyedReason,
            })
        end
        return true
    end

    -- The press that speaks for this row on a bar: the try press.
    function frame:BarPress()
        return self.tryMechanism and self.tryMechanism.press or nil
    end

    -- What the try press needs: its caption plus its padding (item 9e). nil while the
    -- row offers no try press. The bar measures the press itself for its mechanism
    -- slot; this answers for a caller that asks the row.
    function frame:BarPressWidth()
        local try = self.tryMechanism
        local press = try and try.press
        if press == nil then return nil end
        local ok, shown = call(try, "IsShown")
        if ok and shown == false then return nil end
        local need = captionNeed(press)
        if need > 0 then return need end
        return ownWidth(press)
    end

    frame:Refresh()
    return frame
end

function UI.ConfirmButton(parent, opts)
    opts = options(opts) or {}
    if type(opts.revalidate) ~= "function" then
        return refuseBuild(opts, "NO_REVALIDATE")
    end
    local mechanism = opts.mechanism
    if not MECHANISMS[mechanism] then return refuseBuild(opts, "NO_MECHANISM") end
    if mechanism == MECHANISM_INSECURE and type(opts.perform) ~= "function"
        and type(opts.stages) ~= "table" then
        return refuseBuild(opts, "NO_PERFORM")
    end
    if mechanism == MECHANISM_SECURE and type(opts.secure) ~= "table" then
        return refuseBuild(opts, "NO_SECURE")
    end
    if mechanism == MECHANISM_GUIDED then
        if type(opts.guided) ~= "table" then return refuseBuild(opts, "NO_GUIDED") end
        return buildGuidedRow(parent, opts)
    end

    local frame = UI.Button(parent, {
        kind = opts.kind or "primary", width = opts.width, height = opts.height,
        point = opts.point, key = opts.key, fallback = opts.fallback,
        template = mechanism == MECHANISM_SECURE
            and (opts.template or "SecureActionButtonTemplate") or opts.template,
    })
    -- A client that refuses the secure template is a client with no forward, which
    -- is the state the family's own record degrades to. nil is the honest answer.
    if not frame then return nil end

    local st = {
        button = frame, family = opts.family, calls = opts.calls,
        mechanism = mechanism, revalidate = opts.revalidate, perform = opts.perform,
        secure = opts.secure, stages = opts.stages, quote = opts.quote,
        describe = opts.describe, outcome = opts.outcome, onRefresh = opts.onRefresh,
        onReview = opts.onReview,
        diffPanel = opts.diffPanel, stateView = opts.stateView,
        actionBar = type(opts.actionBar) == "table" and opts.actionBar or nil,
        onMechanismChanged = opts.onMechanismChanged,
        captionId = opts.caption, key = opts.key, fallback = opts.fallback,
        -- The caption the press was built with, which a completing stage replaces
        -- for a while: the words the player knows this action by.
        baseCaptionId = opts.caption,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st

    -- ENABLING GOES THROUGH THE CONFIRM STATE (the actionbar review, R3 and R5).
    --
    -- A PRESS GREYED FOR A FIGHT STAYS GREYED UNTIL THE FIGHT ENDS, whoever asks. The
    -- bar says "In combat" over it, and a surface that repainted mid-fight and handed
    -- the press back (the Warehouse's Paint calls SetUIEnabled(true) after SetContext)
    -- put an enabled press under that line. The fight's own end (PLAYER_REGEN_ENABLED,
    -- which clears `st.fight` first) gives it back; a client whose lockdown already
    -- lifted lets it through, so a missed event strands nothing. A reason the request
    -- cleared on its way (SetReason(nil)) is put back: a greyed press always says why.
    --
    -- And a stopped press's caption follows whether it is offered (syncStopCaption).
    local plainSetUIEnabled = frame.SetUIEnabled
    function frame:SetUIEnabled(enabled)
        if enabled and st.fight and inCombat(false) then
            -- No client call on a press that is already greyed: a secure press's
            -- Enable and Disable are themselves refused in lockdown.
            if self:IsUIEnabled() then plainSetUIEnabled(self, false) end
            if self:Reason() == nil then self._reasonId = "IN_COMBAT" end
            confirmKit.syncStopCaption(self, st, false)
            return false
        end
        local result = plainSetUIEnabled(self, enabled)
        confirmKit.syncStopCaption(self, st, enabled and true or false)
        return result
    end

    if opts.caption ~= nil then setCaption(frame, opts.caption) end

    -- THE SINGLE OnClick INSTALLATION, and the outer pcall is the containment
    -- section 9.4 step 7 names: a raise inside a protected call must not propagate
    -- into the client's own frame dispatch, where the player sees a Lua error
    -- instead of a sentence.
    call(frame, "SetScript", "OnClick", function(self)
        if not self:IsUIEnabled() then return end
        local ok, err = pcall(onConfirmClick, self)
        if ok then return end
        st.faultMessage = tostring(err)
        settle(self, st, "failed", "perform_raised")
    end)

    -- Combat is watched rather than polled, so a button armed before a pull is
    -- disabled the moment it starts and re-armed when it ends. Each registration is
    -- its own pcall: RegisterEvent RAISES on an event this client does not publish.
    if type(frame.RegisterEvent) == "function" then
        for i = 1, #CONFIRM_EVENTS do
            pcall(frame.RegisterEvent, frame, CONFIRM_EVENTS[i])
        end
        if st.stages ~= nil then
            for i = 1, #st.stages do
                local await = st.stages[i].awaitEvents
                for j = 1, (await and #await or 0) do
                    pcall(frame.RegisterEvent, frame, await[j])
                end
                local fail = st.stages[i].failEvents
                for j = 1, (fail and #fail or 0) do
                    pcall(frame.RegisterEvent, frame, fail[j])
                end
            end
        end
    end
    call(frame, "SetScript", "OnEvent", function(self, event, ...)
        if event == "PLAYER_REGEN_DISABLED" then
            st.fight = true
            self:SetReason("IN_COMBAT")
            -- THE LINE SAYS WHY THE PRESS GREYED (the combat gap of the 2026-10-12
            -- audit): an armed press greyed with nothing on the bar but a hover. A
            -- wait on the game, or an outcome already stated, keeps its own line.
            if st.phase == "armed" or st.phase == "review" or st.phase == "stale" then
                renderState(st, "combat")
            end
            return
        end
        if event == "PLAYER_REGEN_ENABLED" then
            st.fight = nil
            if st.ctx ~= nil and st.phase ~= "done" and st.phase ~= "pending"
                and st.phase ~= "blizzard_confirm" then
                self:SetReason(nil)
                -- A press held by its own state stays held after the fight.
                if st.hold ~= nil then self:SetReason(st.hold.key, st.hold.text) end
                -- A stop keeps the words its next click acts on.
                if st.phase == "review" and st.reviewDiff ~= nil
                    and type(st.onReview) == "function" then
                    surfaceReviewCaption(self, st.reviewDiff)
                elseif st.phase == "review" and st.reviewDiff ~= nil
                    and not (st.stages ~= nil and st.stageIndex > 1) then
                    confirmKit.reviewCaption(self, st, st.reviewDiff)
                elseif st.phase == "stale" then
                    setCaption(self, "REFRESH")
                else
                    restoreCaption(self, st)
                end
            end
            -- The combat line comes down with the fight, where this press put it.
            local bar = st.actionBar
            if type(bar) == "table" and type(bar.State) == "function"
                and bar:State() == "combat" and bar:Primary() == self then
                syncBar(st)
            end
            return
        end
        onStageEvent(self, st, st.generation, event, ...)
    end)

    -- Arms the button. NEVER triggers a click, and REFUSES a task another live
    -- button already holds: the window instance and the dock instance of one surface
    -- are two buttons over one task list, and two armed buttons is two hardware
    -- events aimed at one purchase.
    --
    -- AND REFUSES WHILE AN ACTION IS IN FLIGHT (A8-2, A5-5). An incidental repaint
    -- used to re-arm a pending money button: it bumped the generation — voiding the
    -- deadline and the refusal probe of the call already made — re-enabled the press
    -- and restored "Buy next", which is a second press inside the observation window
    -- of the first. Pending or waiting on the game's own window, nothing moves:
    -- `false, "in_flight"`, no generation bump, both clocks keep running. A stop the
    -- player has not read stays too: a review of the SAME task answers `false,
    -- "review"` and keeps its difference on screen (A8-3); another task means the
    -- player moved on, so it proceeds and clears it. A stale button accepts — a
    -- fresh reading is the way out of stale — and a surface abandoning a review
    -- calls Disarm first.
    function frame:SetContext(ctx)
        if type(ctx) ~= "table" then return false end
        if st.phase == "pending" or st.phase == "blizzard_confirm" then
            return false, "in_flight"
        end
        local uid = ctx.taskUid
        if st.phase == "review" and st.reviewDiff ~= nil and uid ~= nil
            and uid == st.taskUid then
            return false, "review"
        end
        if uid ~= nil then
            local holder = armedByTask[uid]
            if holder ~= nil and holder ~= self then
                self:SetReason("UI_CONFIRM_TASK_HELD", UI.TaskHeldText())
                return false, "task_held"
            end
        end
        releaseTask(st)
        bumpGeneration(st)
        st.ctx, st.taskUid = ctx, uid
        st.stageIndex = 1
        st.faultMessage = nil
        st.reviewDiff = nil
        -- When this arm happened, which is what step 4 falls back to for a context
        -- that declares no reading of its own.
        st.armedAt = frameNow()
        -- Back to the caller's own caption. A two-stage purchase left the completing
        -- caption standing, and the NEXT task must not open reading "Complete
        -- purchase" over an action nobody has started.
        st.captionId = opts.caption
        if uid ~= nil then armedByTask[uid] = self end
        clearDiff(st)
        st.hold = nil
        self:SetReason(nil)
        if UI.IsUnknownLatched(uid) then
            st.phase = "review"
            confirmKit.holdUnknown(self, st)
            renderState(st, "unknown")
            return true, "review_only"
        end
        local asOf = tonumber(ctx.asOf)
        local now = frameNow()
        if asOf ~= nil and now ~= nil and (now - asOf) > UI.CONFIRM_FRESHNESS_MAX then
            self:SetStale()
            return true, "stale"
        end
        st.phase = "armed"
        restoreCaption(self, st)
        renderState(st, "ready")
        -- AN ARM IN A FIGHT STAYS GREYED (the combat capture, 2026-10-12): a surface
        -- that repainted mid-fight re-armed its press and SetReason(nil) above handed
        -- the fight's press back, enabled, with nothing on the bar. It arms, greyed,
        -- under the combat line, and the fight's end gives it back as ever.
        if inCombat(false) then
            st.fight = true
            self:SetReason("IN_COMBAT")
            renderState(st, "combat")
        end
        if type(st.describe) == "function" then pcall(st.describe, ctx) end
        return true
    end

    -- The stale presentation. The sentence goes on the STATE LINE rather than
    -- through SetReason, and that is not a stylistic choice: SetReason greys the
    -- control, and a greyed button is exactly what a player who needs to press
    -- "refresh" must not be given. Still clickable, and the click routes to the
    -- surface's own refresh phase. The press says so in one word, "Refresh"
    -- (actionbar-2): the whole sentence used to be its caption as well as the state
    -- line's. A difference drawn from the same old reading goes with it.
    function frame:SetStale()
        st.phase = "stale"
        st.hold = nil
        if st.reviewDiff ~= nil then
            st.reviewDiff = nil
            clearDiff(st)
        end
        setCaption(self, "REFRESH")
        renderState(st, "stale", nil, "error")
        self:SetUIEnabled(true)
        return true
    end

    -- Stands the press down. A difference it was showing goes too: its Review press
    -- would click a disarmed button, which is a press that does nothing. A press held
    -- by its stop or by the unknown latch is let go: the stand-down is the surface's
    -- word now, as it was before the hold existed.
    function frame:Disarm(reasonKey)
        bumpGeneration(st)
        releaseTask(st)
        st.ctx, st.phase = nil, "idle"
        st.reviewDiff = nil
        clearDiff(st)
        local held = st.hold ~= nil
        st.hold = nil
        if reasonKey == "IN_COMBAT" then
            -- The window stands every press down for a fight and arms it again after
            -- (Window.lua OnUIWindowCombatEnd): the line says so under its own title.
            st.fight = true
            self:SetReason(reasonKey)
            renderState(st, "combat")
        elseif reasonKey ~= nil then
            self:SetReason(reasonKey)
            renderState(st, "disarmed", {
                becauseResolver = function() return self:Reason() or UI.DisarmedText() end,
            })
        else
            if held then self:SetReason(nil) end
            renderState(st, "idle")
        end
        return true
    end

    -- The action bar this press renders through (spec section 2.4, item 1): its
    -- state line and its mounted diff panel, in preference to the state view — which
    -- keeps hearing what it always heard, for a surface that passes one. The bar's
    -- own SetPrimary attaches; nil detaches.
    function frame:AttachActionBar(bar)
        st.actionBar = type(bar) == "table" and bar or nil
        if st.actionBar ~= nil then syncBar(st) end
        return true
    end
    function frame:ActionBar() return st.actionBar end

    -- The observation seam. A surface that has SEEN what happened settles the
    -- outcome here; nothing else in this file can, and no timer ever does anything
    -- but classify.
    function frame:Settle(result, code) return settle(self, st, result, code) end

    function frame:Phase() return st.phase end
    function frame:Mechanism() return st.mechanism end
    function frame:Context() return st.ctx end
    function frame:Stage() return st.stageIndex end
    function frame:PendingDeadline() return st.deadline end
    function frame:FaultMessage() return st.faultMessage end

    -- The secure sibling's attributes, written at SetContext time and only outside
    -- combat, are the secure-forward mechanism's whole surface. Published so the
    -- surface that owns the family can hand the player's click to the client.
    if mechanism == MECHANISM_SECURE then
        local secure = opts.secure
        function frame:ArmSecure(ctx)
            if inCombat(true) then
                self:SetReason("UI_CONFIRM_ARM_COMBAT", UI.ArmCombatText())
                return false, "in_combat"
            end
            if type(secure.attributes) ~= "function" then return false, "no_attributes" end
            local ok, attributes = pcall(secure.attributes, ctx)
            if not ok or type(attributes) ~= "table" then return false, "no_attributes" end
            st.written = st.written or {}
            for name, value in pairs(attributes) do
                call(self, "SetAttribute", name, value)
                st.written[name] = true
            end
            return true
        end
    end

    frame:SetUIEnabled(true)
    return frame
end

-- ── UI.SecureCommitButton ───────────────────────────────────────────────────
--
-- Spec 08 section 9.2's arm/commit split, as a widget, and the reason it exists at
-- all: a SecureActionButtonTemplate acts on attributes written BEFORE the player's
-- click, by insecure code, so "prepare runs immediately before commit on the click
-- path" and "commit is the player's secure click" cannot both hold. The interval
-- between our write and their click is a real window in which the world can move,
-- and ARM is where it is made explicit and bounded:
--
--   Arm(prepared)  writes the attributes (out of combat only), STAMPS a fingerprint
--                  over the inputs that decide the action, and opens a bounded
--                  window.
--   the commit     is the player's own click on the secure button; our functions are
--                  nowhere on that stack, which is the whole property #protected
--                  exists to express.
--
-- The armed button DISARMS on anything that could move a stamped input, and
-- disarming CLEARS the declared attributes — so a secure click on a disarmed button
-- declares no action and the client performs nothing. That, not a flag we check, is
-- what makes "no write" true (rows X18 and X19).
local SECURE_DISARM_EVENTS = {
    "AUCTION_ITEM_LIST_UPDATE", "ITEM_SEARCH_RESULTS_UPDATED", "COMMODITY_PRICE_UPDATED",
    "BAG_UPDATE_DELAYED", "ITEM_LOCK_CHANGED", "PLAYER_MONEY", "PLAYER_REGEN_DISABLED",
}

-- The stamped fields, in the order a diff reads them. Ordered rather than a set,
-- because the FIRST moved field names the reason a player is shown and `pairs` has
-- no order at all.
local SECURE_FINGERPRINT_FIELDS = {
    "item", "variant", "qty", "unitPrice", "totalPrice", "slot", "funds", "cap",
    "planFreshness", "realm",
}

function UI.SecureCommitButton(parent, opts)
    opts = options(opts) or {}
    if type(opts.attributes) ~= "function" then return refuseBuild(opts, "NO_SECURE") end
    if type(opts.fingerprint) ~= "function" then return refuseBuild(opts, "NO_REVALIDATE") end

    local frame = UI.Button(parent, {
        kind = opts.kind or "primary", width = opts.width, height = opts.height,
        point = opts.point, key = opts.key, fallback = opts.fallback,
        template = opts.template or "SecureActionButtonTemplate",
    })
    -- CreateFrame raises on a template this client does not know, which is the only
    -- shape "this client cannot carry a secure forward" can take. nil is the answer
    -- the caller degrades to guided-manual on.
    if not frame then return nil end

    local st = {
        button = frame, family = opts.family, calls = opts.calls,
        mechanism = MECHANISM_SECURE, outcome = opts.outcome,
        diffPanel = opts.diffPanel, stateView = opts.stateView,
        captionId = opts.caption, key = opts.key, fallback = opts.fallback,
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st
    if opts.caption ~= nil then setCaption(frame, opts.caption) end

    local fields = type(opts.fields) == "table" and opts.fields or SECURE_FINGERPRINT_FIELDS
    local written = {}
    local pendingClear = false

    local function stampFingerprint(prepared)
        local ok, stamp = pcall(opts.fingerprint, prepared)
        if not ok or type(stamp) ~= "table" then return nil end
        return stamp
    end

    local function clearAttributes(self)
        local cleared = true
        for name in pairs(written) do
            -- In lockdown the client REFUSES this write, so the declared action
            -- outlives our decision to withdraw it. That is the client's rule, not
            -- a gap: we record the debt and pay it on PLAYER_REGEN_ENABLED.
            if not call(self, "SetAttribute", name, nil) then cleared = false end
        end
        if cleared then written = {} end
        return cleared
    end

    function frame:Arm(prepared)
        if inCombat(true) then
            self:SetReason("UI_CONFIRM_ARM_COMBAT", UI.ArmCombatText())
            return false, "in_combat"
        end
        local ok, attributes = pcall(opts.attributes, prepared)
        if not ok or type(attributes) ~= "table" then return false, "no_attributes" end
        local stamp = stampFingerprint(prepared)
        if stamp == nil then return false, "no_fingerprint" end
        local generation = bumpGeneration(st)
        st.prepared, st.stamp = prepared, stamp
        st.armedAt = frameNow()
        st.phase = "armed"
        for name, value in pairs(attributes) do
            call(self, "SetAttribute", name, value)
            written[name] = true
        end
        self:SetReason(nil)
        restoreCaption(self, st)
        self:SetUIEnabled(true)
        local panel = st.diffPanel
        if type(panel) == "table" and type(panel.Clear) == "function" then
            pcall(panel.Clear, panel)
        end
        -- The window, and it closes ONCE: an expiring arm that re-armed itself would
        -- be an action nobody clicked staying live forever.
        armTimer(UI.SECURE_ARM_WINDOW, function()
            if st.generation ~= generation or st.phase ~= "armed" then return end
            frame:Disarm("UI_CONFIRM_ARM_EXPIRED")
        end)
        return true
    end

    function frame:Disarm(reasonKey)
        if st.phase ~= "armed" then return false end
        bumpGeneration(st)
        st.phase = "idle"
        pendingClear = not clearAttributes(self)
        st.stamp, st.armedAt = nil, nil
        self:SetUIEnabled(false)
        if reasonKey == "UI_CONFIRM_ARM_EXPIRED" then
            self:SetReason("UI_CONFIRM_ARM_EXPIRED", UI.ArmExpiredText())
        else
            self:SetReason("UI_CONFIRM_DISARMED", UI.DisarmedText())
        end
        return true
    end

    -- Anything that could move a stamped input stands the button down, and the diff
    -- says WHICH input moved: "something changed, click again" is not a stop the
    -- player can act on.
    function frame:Invalidate(event)
        if st.phase ~= "armed" then return false end
        if event == "PLAYER_REGEN_DISABLED" then
            self:Disarm("UI_CONFIRM_ARM_COMBAT")
            return true
        end
        local stamp = stampFingerprint(st.prepared)
        if stamp == nil then
            self:Disarm()
            return true
        end
        local diff = fingerprintDiff(st.stamp, stamp, fields)
        if diff == nil then return false end
        local panel = st.diffPanel
        if type(panel) == "table" and type(panel.ShowDiff) == "function" then
            pcall(panel.ShowDiff, panel, diff)
        end
        local ctx = st.prepared
        self:Disarm()
        emitOutcome(st, ctx, "blocked", diff.reason)
        return true
    end

    if type(frame.RegisterEvent) == "function" then
        for i = 1, #SECURE_DISARM_EVENTS do
            pcall(frame.RegisterEvent, frame, SECURE_DISARM_EVENTS[i])
        end
        pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
    end
    call(frame, "SetScript", "OnEvent", function(self, event)
        if event == "PLAYER_REGEN_ENABLED" then
            if pendingClear then pendingClear = not clearAttributes(self) end
            return
        end
        self:Invalidate(event)
    end)

    -- PreClick runs on the client immediately before the secure action, so the
    -- fingerprint is checked once more at the last possible moment. It is a belt
    -- over the braces the disarm events already provide, and it is feature-detected:
    -- a client with no PreClick still has every event above.
    call(frame, "SetScript", "PreClick", function(self)
        self:Invalidate("PreClick")
    end)

    function frame:IsArmed() return st.phase == "armed" end
    function frame:Fingerprint() return st.stamp end
    function frame:ArmedAt() return st.armedAt end
    function frame:Prepared() return st.prepared end
    function frame:Phase() return st.phase end
    function frame:Mechanism() return MECHANISM_SECURE end

    -- What the client would perform if the player clicked now, or nil when nothing
    -- is declared. The observable form of "the commit is the player's, not ours".
    function frame:DeclaredAction()
        local out, any = {}, false
        for name in pairs(written) do
            local ok, value = call(self, "GetAttribute", name)
            if ok and value ~= nil then
                out[name] = value
                any = true
            end
        end
        if not any then return nil end
        return out
    end

    function frame:Settle(result, code)
        local ctx = st.prepared
        if st.phase == "armed" then self:Disarm() end
        st.phase = "pending"
        st.ctx = ctx
        st.taskUid = ctx ~= nil and ctx.taskUid or nil
        return settle(self, st, result, code)
    end

    frame:SetUIEnabled(false)
    return frame
end
