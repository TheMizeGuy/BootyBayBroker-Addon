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
    CAP = function() return label("UI_COL_CAP", "Cap") end,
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
    RANGE_ALL = function() return label("UI_FILTER_RANGE_ALL", "All time") end,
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
    return label("UI_SEARCH_PLACEHOLDER", "search, or shift-click an item link")
end

-- The one sentence a loading view converts itself into when its deadline passes.
-- It is a WIDGET string rather than a section's, because the deadline is the
-- widget's rule: there is no indefinite spinner in this product.
function UI.TimedOutText()
    return label("UI_STATE_TIMED_OUT",
        "this took longer than it should have and was given up on.")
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
    if type(region.GetStringWidth) == "function" then
        local ok, value = pcall(region.GetStringWidth, region)
        if ok and type(value) == "number" and value == value then measured = value end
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
        frame.title = UI.Label(frame, {
            key = opts.title, fallback = opts.titleFallback,
            font = "head", color = "text.mid",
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
-- grouping on the gold digits, icons sized to the number face, and no space between
-- denominations. Nothing re-splits copper — the denominations still come from the one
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

-- The table form of a line-form money string, or nil for a nil/non-string input (a
-- refused amount stays refused). A string carrying no coin escape — the plain
-- FormatMoney arm on a client whose icon formatter was overwritten — is returned
-- unchanged: there is nothing to size and nothing to group safely.
function UI.CompactMoney(text, size)
    if type(text) ~= "string" then return nil end
    if not text:find("|TInterface\\MoneyFrame\\", 1, true) then return text end
    local px = math.floor(tonumber(size) or numberFaceSize())
    local tail = sizedTails[px]
    if tail == nil then
        tail = (":%d:%d:2:0|t"):format(px, px)
        sizedTails[px] = tail
    end
    local out = text:gsub(LINE_COIN_TAIL, tail)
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

    -- Two arms in falling order of fidelity, then the refusal. FormatMoneyIcons is
    -- the icon-bearing form every money surface in the game uses; FormatMoney is
    -- the plain one, and it is also the VALIDATOR — a nil first return means the
    -- value was refused, which is what makes the muted glyph correct rather than a
    -- zero somebody will read as a price.
    function region:SetCopper(copper)
        if self._content == "money" and self._copper == copper then
            return self._copperOk == true
        end
        self._copper = copper
        self._content = "money"
        self:Revive()
        local text
        if self._icons and type(BBB.FormatMoneyIcons) == "function" then
            local ok, result = pcall(BBB.FormatMoneyIcons, BBB, copper)
            if ok and type(result) == "string" then text = result end
        end
        if text == nil and type(BBB.FormatMoney) == "function" then
            local ok, result = pcall(BBB.FormatMoney, BBB, copper)
            if ok and type(result) == "string" then text = result end
        end
        if text == nil then
            self._copperOk = false
            applyText(self, stateGlyph("muted"))
            return false
        end
        self._copperOk = true
        if self._moneyMode == "table" then text = UI.CompactMoney(text) or text end
        return applyText(self, text)
    end

    -- A SIGNED amount, for the figures that can be negative (a craft's profit is a
    -- loss when it sells under cost): the magnitude through SetCopper's own formatter,
    -- after a minus. The formatter refuses a negative, so a loss fell to the muted
    -- glyph — the mark a row with NO price carries — and a losing recipe read exactly
    -- like an unpriced one. The minus carries the sign on every ground and in every
    -- colour vision; a caller on a panel ground may add a hue, a list row keeps its
    -- text colour (Theme's rule L2).
    function region:SetSignedCopper(copper)
        local n = tonumber(copper)
        if n == nil or n ~= n or n >= 0 then return self:SetCopper(copper) end
        if self._content == "signed" and self._copper == copper then
            return self._copperOk == true
        end
        local ok = self:SetCopper(-n)
        self._content, self._copper = "signed", copper
        if not ok then return false end
        local fine, shown = call(self, "GetText")
        if not fine or type(shown) ~= "string" then return false end
        return applyText(self, "-" .. shown)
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
-- THREE REGISTERS, one per slot: the head in the client's gold, the body — what the
-- control does — in white, and the reason in orange, which is the greyed-control
-- colour and says "this is why you cannot". A hint about what a click does is body,
-- never reason.
local function drawTooltip(tip, owner, caption, body, reasonFn)
    tip:SetOwner(owner, "ANCHOR_RIGHT")
    if type(caption) == "string" and caption ~= "" then
        tip:AddLine(caption, 1, 0.82, 0)
    end
    if type(body) == "string" and body ~= "" then
        tip:AddLine(body, 1, 1, 1, true)
    end
    local why = reasonFn and reasonFn()
    if type(why) == "string" and why ~= "" then
        tip:AddLine(why, 1, 0.5, 0, true)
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
-- The four kinds are FILLS, not behaviours: primary carries the accent, danger the
-- danger fill, ghost no fill at all, secondary the panel ground. Nothing about a
-- kind changes what a click does.
--
-- `danger.fill` rather than the `danger` STATE hue: that hue is tuned for a glyph and
-- a word on a dark ground, and text.hi on it was 3.48:1 — a caption under the floor
-- on the one button whose caption matters most (Theme.lua's palette, T-T5).
local BUTTON_FILL = {
    primary = "accent",
    secondary = "bg.active",
    danger = "danger.fill",
    ghost = nil,
}

local BUTTON_TEXT = {
    primary = "accent.text",
    secondary = "text.hi",
    danger = "text.hi",
    ghost = "text.mid",
}

-- THE HOVER GROUND, per kind: a texture on the fill's own layer (BACKGROUND), so the
-- border strips (BORDER), an icon (ARTWORK) and the caption (OVERLAY) all stay above
-- it, shown by the button's own scripts while it is offered. The client's HIGHLIGHT
-- layer would draw OVER the caption.
--
--   ghost      bg.hover, the ground a hovered nav row and list row already take.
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

function UI.Button(parent, opts)
    opts = options(opts) or {}
    local frame, template = createNative("Button", parent, opts)
    if not frame then return nil end
    -- BEFORE anything is measured or written: a template rung that built brings the
    -- mixin's own `OnShow`/`OnEvent` with it, and both of them re-size the button
    -- Blizzard's way the next time it is shown. See the native-template block above.
    if template ~= nil then clearTemplateScripts(frame) end
    local kind = BUTTON_FILL[opts.kind] ~= nil and opts.kind
        or (opts.kind == "ghost" and "ghost")
        or "secondary"
    frame._kind = kind
    -- A NATIVE button keeps the template's own height unless the caller states one:
    -- Blizzard's tab and panel buttons carry their art's height (32 for the tab
    -- family, 22 for UIPanelButtonTemplate) and forcing this toolkit's 22 onto a 32px
    -- tab crops the art rather than resizing it.
    local native = opts.native == true and template ~= nil
    frame._native = native
    if native and opts.height == nil then
        sizeFrame(frame, opts.width, nil)
    else
        sizeFrame(frame, opts.width, opts.height or DEFAULT_BUTTON_HEIGHT)
    end
    anchor(frame, opts.point)
    if not native then
        frame.bgTexture = fillBackground(frame, BUTTON_FILL[kind])
        frame.hoverTexture = hoverGround(frame, kind)
        frame.borderArm = applyThemeBorder(frame, "line.hard")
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
        applyThemeFont(caption, "body")
        paintText(caption, BUTTON_TEXT[kind] or "text.hi")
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
        -- A native button reached here only because its template published no font
        -- string at all, so there is no Blizzard font to preserve and the theme's is
        -- better than none.
        applyThemeFont(region, "body")
        paintText(region, BUTTON_TEXT[frame._kind] or "text.hi")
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
            return applyText(self._ownCaption, text)
        end
        return placed
    end

    function frame:SetCaption(id)
        self._captionId, self._key, self._fallback, self._wordsFn = id, nil, nil, nil
        return self:Refresh()
    end

    function frame:SetKey(key, fallback)
        self._captionId, self._key, self._fallback, self._wordsFn = nil, key, fallback, nil
        return self:Refresh()
    end

    -- The words as a RESOLVER the caller owns, for a caption that carries a count
    -- ("Clear 2 older rows"): a key's own translation would render its "%d". The
    -- resolver is the caller's literal key-and-fallback call, so the locale scanner
    -- reads it where it is written, and every Refresh resolves it again.
    function frame:SetWords(fn)
        self._captionId, self._key, self._fallback = nil, nil, nil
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
        -- Painting this theme's "text.low" over that repaints a state the client has
        -- already drawn, in a colour its art was not made for.
        if self.caption and not self._native then
            paintText(self.caption, enabled and (BUTTON_TEXT[self._kind] or "text.hi")
                or "text.low")
        end
        return enabled
    end

    function frame:IsUIEnabled()
        return self._uiEnabled ~= false
    end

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

-- ── 7. UI.IconButton — the same button, one glyph wide ──────────────────────
local DEFAULT_ICON_SIZE = 18

function UI.IconButton(parent, opts)
    opts = options(opts) or {}
    local size = type(opts.size) == "number" and opts.size or DEFAULT_ICON_SIZE
    local frame = UI.Button(parent, {
        kind = opts.kind or "ghost", width = size, height = size,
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
    for i = 1, #tabs do
        local spec = tabs[i]
        if type(spec) == "table" and spec.id ~= nil then
            local width = type(spec.width) == "number" and spec.width
                or (type(opts.tabWidth) == "number" and opts.tabWidth) or 96
            local button = UI.Button(frame, {
                kind = "ghost", width = width,
                -- A native tab keeps its template's own height (32 for the tab
                -- family); a ghost tab is the bar's row, as it always was.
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
                -- The selection ground is the TAB BAR's, not the button kind's: a
                -- ghost button has no fill of its own by construction, so a bar
                -- that relied on one would have nothing to paint the active tab
                -- with. Painted transparent now, tinted on Select. A tab wearing
                -- Blizzard's own art gets none: its selected state is the
                -- template's, and a texture of ours over it is the very thing
                -- `native` exists to stop.
                if not button._native then
                    button.selection = createTexture(button, "BACKGROUND")
                    if button.selection then
                        call(button.selection, "SetAllPoints", button)
                        call(button.selection, "SetColorTexture", 0, 0, 0, 0)
                    end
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
            if not painted and button.selection then
                if active then
                    paintTexture(button.selection, "bg.active")
                else
                    call(button.selection, "SetColorTexture", 0, 0, 0, 0)
                end
            end
            -- A native tab's caption keeps the template's own colours in both states,
            -- for the reason UI.Button states where it declines to paint one.
            if button.caption and not button._native then
                paintText(button.caption, active and "text.hi" or "text.mid")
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
    end

    -- A requested tab that is not in the bar falls back to the first rather than
    -- leaving the bar with nothing selected: a caller restoring a stored section
    -- name from a previous build is exactly the case, and an empty selection there
    -- is a tab bar the player cannot get out of.
    if not frame:Select(opts.selected) then frame:Select(frame.order[1]) end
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

function UI.CheckBox(parent, opts)
    opts = options(opts) or {}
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
function UI.EditBox(parent, opts)
    opts = options(opts) or {}
    local frame = createFrame("EditBox", parent, opts.template)
    if not frame then return nil end
    sizeFrame(frame, opts.width, opts.height or themeRow("header", 22))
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
    -- inside the box instead.
    local inset = themeSpace("sm", 4)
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

    frame:UpdatePlaceholder()
    return frame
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
-- A button plus a pooled popup list, and deliberately NOT UIDropDownMenu: Blizzard's
-- implementation is a global-state singleton every addon in the session shares, so
-- opening one is a taint vector into whatever else touched it last.
--
-- SPEC NOTE. Spec 01 section 9.2 names UI.List at density "compact" as the popup's
-- body. UI/List.lua does not exist yet — it is two stories later — so the popup is a
-- bounded pooled row list local to this file: one row frame per item, built on the
-- first open and REUSED, never rebuilt. That is the property the reference to the
-- list was buying, and swapping the body for UI.List later changes nothing this
-- widget publishes.
function UI.Dropdown(parent, opts)
    opts = options(opts) or {}
    -- Normalized ONCE, at build: an entry with no id can never be selected, so a
    -- dropdown built over a list of them would be a button that opens onto nothing
    -- and answers nil forever. Malformed entries are dropped and a list with none
    -- left is not a dropdown.
    local items = nil
    if type(opts.items) == "table" then
        items = {}
        for i = 1, #opts.items do
            local spec = opts.items[i]
            if type(spec) == "table" and spec.id ~= nil then
                items[#items + 1] = spec
            end
        end
    end
    if not items or #items == 0 then return nil end
    local width = type(opts.width) == "number" and opts.width or 140
    local rowHeight = themeRow("compact", 16)

    local frame = UI.Button(parent, {
        kind = "secondary", width = width, height = opts.height or themeRow("header", 22),
        point = opts.point,
        onClick = function(self) self:Toggle() end,
    })
    if not frame then return nil end
    frame.items = items

    local popup = UI.Frame(frame, {
        width = width, height = rowHeight * #items,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -1 },
        bg = "bg.panel", border = "line.hard", strata = "DIALOG",
    })
    frame.popup = popup
    if popup then
        call(popup, "Hide")
        popup.rows = {}
        for i = 1, #items do
            local spec = items[i]
            local row = UI.Button(popup, {
                kind = "ghost", width = width, height = rowHeight,
                key = spec.key, fallback = spec.fallback, caption = spec.caption,
                point = { "TOPLEFT", popup, "TOPLEFT", 0, -(i - 1) * rowHeight },
                onClick = function()
                    frame:Select(spec.id)
                    frame:Close()
                end,
            })
            if row then
                row._itemId = spec.id
                popup.rows[#popup.rows + 1] = row
            end
        end
    end

    function frame:Selected() return self._selectedId end

    function frame:Select(id)
        for i = 1, #self.items do
            local spec = self.items[i]
            if spec.id == id then
                if self._selectedId == id then return true end
                self._selectedId = id
                if spec.caption ~= nil then
                    self:SetCaption(spec.caption)
                else
                    self:SetKey(spec.key, spec.fallback)
                end
                if type(opts.onSelect) == "function" then pcall(opts.onSelect, id) end
                return true
            end
        end
        return false
    end

    function frame:IsOpen()
        if not self.popup then return false end
        local ok, shown = call(self.popup, "IsShown")
        return ok and shown == true
    end

    function frame:Close()
        if not self.popup then return false end
        return (call(self.popup, "Hide"))
    end

    function frame:Toggle()
        if not self.popup then return false end
        if self:IsOpen() then return self:Close() end
        return (call(self.popup, "Show"))
    end

    -- Same fallback rule the tab bar states: a stored selection naming an item this
    -- build no longer ships leaves the first one showing, never an empty control.
    if not frame:Select(opts.selected) then frame:Select(items[1].id) end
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
    frame.track = fillBackground(frame, "bg.row")

    local fillColor = opts.color or "accent"
    if usesStatusBar then
        call(frame, "SetMinMaxValues", 0, 1)
        call(frame, "SetValue", 0)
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
        local trackToken = valid and "bg.row" or "line.soft"
        if self.track and self._trackToken ~= trackToken then
            self._trackToken = trackToken
            paintTexture(self.track, trackToken)
        end
        return valid
    end

    function frame:Fraction() return self._fraction end
    function frame:IsIndeterminate() return self._indeterminate == true end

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
function UI.Badge(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height or themeRow("compact", 16),
        point = opts.point, bg = opts.bg,
    })
    if not frame then return nil end
    frame.glyph = UI.Label(frame, {
        font = "small",
        point = { "LEFT", frame, "LEFT", themeSpace("xs", 2), 0 },
    })
    frame.text = UI.Label(frame, {
        font = "small",
        point = { "LEFT", frame.glyph or frame, "RIGHT", themeSpace("xs", 2), 0 },
    })
    if not frame.glyph and not frame.text then return nil end
    frame._wordColor = opts.wordColor == "text" and "text" or "state"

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

    function frame:SetState(state, key, fallback)
        if self._state == state and self._key == key then
            if key == nil then return true end
            -- A locale may have arrived since; the word re-resolves, the colour
            -- does not need to.
            if self.text then self.text:SetKey(key, fallback) end
            return true
        end
        self._state, self._key = state, key
        if self.glyph then applyText(self.glyph, stateGlyph(state)) end
        if self.text then
            if key == nil then
                applyText(self.text, nil)
            else
                self.text:SetKey(key, fallback)
            end
        end
        paintHues(self)
        return true
    end

    function frame:StateKey() return self._state end
    function frame:WordColor() return self._wordColor end

    -- The theme broadcast: a colour-vision change repaints the hue of the state
    -- already on screen.
    function frame:OnThemeChanged(kind)
        if kind ~= nil and kind ~= "colour" then return end
        paintHues(self)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    frame:SetState(opts.state or "muted", opts.key, opts.fallback)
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
    if opts.mouse == false then call(frame, "EnableMouse", false) end

    frame.icon = createTexture(frame, "ARTWORK")
    if frame.icon then
        call(frame.icon, "SetPoint", "LEFT", frame, "LEFT", 0, 0)
        call(frame.icon, "SetWidth", size)
        call(frame.icon, "SetHeight", size)
    end
    if frame._showName then
        -- Bounded on BOTH edges: an item name is the widest thing in most rows, and a
        -- name with no right edge ran on under the next column.
        frame.text = UI.Label(frame, {
            font = "body", color = "text.hi",
            point = { { "LEFT", frame.icon or frame, frame.icon and "RIGHT" or "LEFT",
                themeSpace("sm", 4), 0 },
                { "RIGHT", frame, "RIGHT", 0, 0 } },
        })
        if frame.text and type(opts.width) == "number" then
            call(frame.text, "SetWidth", opts.width - size - themeSpace("sm", 4))
        end
    end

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
        if self.text then
            local inner = w - (self.icon and self._iconSize or 0) - themeSpace("sm", 4)
            if inner < 0 then inner = 0 end
            call(self.text, "SetWidth", inner)
        end
        return true
    end

    -- A density change re-sizes the icon a pooled cell already carries.
    function frame:SetIconSize(px)
        local n = tonumber(px)
        if n == nil or n <= 0 or n == self._iconSize then return false end
        self._iconSize = n
        if self.icon then
            call(self.icon, "SetWidth", n)
            call(self.icon, "SetHeight", n)
        end
        call(self, "SetHeight", cellHeight(self, n))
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
            if path ~= nil then
                call(self.icon, "SetTexture", path)
                call(self.icon, "Show")
            else
                call(self.icon, "Hide")
            end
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
            if self.icon then call(self.icon, "Hide") end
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

-- ── 19. UI.StateView — five variants, one model ─────────────────────────────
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
-- cannot be converted by the timer of a state it has left.
UI.STATE_LOADING_TIMEOUT = 8

local STATE_VARIANTS = {
    empty = { state = "muted", color = "text.low", muted = true },
    loading = { state = "muted", color = "text.mid", muted = true },
    error = { state = "danger", color = "text.hi", muted = false },
    unsupported = { state = "muted", color = "text.low", muted = true },
    refused = { state = "danger", color = "text.hi", muted = false },
}

function UI.StateView(parent, opts)
    opts = options(opts) or {}
    local frame = UI.Frame(parent, {
        width = opts.width, height = opts.height, point = opts.point,
    })
    if not frame then return nil end
    local pad = themeSpace("md", 8)
    frame.glyph = UI.Label(frame, {
        font = "head",
        point = { "TOPLEFT", frame, "TOPLEFT", pad, -pad },
    })
    frame.title = UI.Label(frame, {
        font = "head", color = "text.hi",
        point = { "LEFT", frame.glyph or frame, frame.glyph and "RIGHT" or "LEFT", pad, 0 },
    })
    -- BOUNDED on both edges (A8-16): a state sentence runs to eighty-odd characters
    -- in English and further in translation, and it is shown in the 356-px dock as
    -- well as the window. Pinned to the view's own width, two lines at most for the
    -- reason; three for the next step, which nothing sits under and which carries the
    -- longest sentence a view says (a first-run instruction, in German).
    local rowStep = themeRow("nav", 24)
    frame.because = UI.Label(frame, {
        font = "body", color = "text.mid", wrap = true, maxLines = 2,
    })
    frame.nextStep = UI.Label(frame, {
        font = "small", color = "text.low", wrap = true, maxLines = 3,
    })
    frame._generation = 0

    -- The reason and the next step, a row under the title — or, for a view with NO
    -- title in a muted variant, on the title's own row with no glyph beside it: a
    -- muted "-" over an empty title slot is a stray dash, not a state. A danger glyph
    -- is a signal of its own and keeps its row. LATCHED, so a Set that keeps the shape
    -- re-anchors nothing.
    local function placeRow(self, region, y)
        if region == nil then return end
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "TOPLEFT", self, "TOPLEFT", pad, -y)
        call(region, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", -pad, -y)
    end
    local function placeRows(self, compact)
        if self._compact == compact then return end
        self._compact = compact
        if self.glyph then call(self.glyph, compact and "Hide" or "Show") end
        local top = compact and pad or pad + rowStep
        placeRow(self, self.because, top)
        placeRow(self, self.nextStep, top + rowStep)
    end
    placeRows(frame, false)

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
        if self.title then paintText(self.title, shape.color) end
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
            applyText(region, nil)
        end
    end

    function frame:Set(variant, model)
        if STATE_VARIANTS[variant] == nil then return false end
        model = type(model) == "table" and model or nil
        self._generation = self._generation + 1
        self._variant = variant
        paintVariant(self, variant)
        setRow(self.title, model and model.titleResolver,
            model and model.titleKey, model and model.titleFallback)
        local _, title = call(self.title, "GetText")
        placeRows(self, STATE_VARIANTS[variant].muted
            and (type(title) ~= "string" or title == ""))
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
        self:SetAction(variant ~= "unsupported" and model and model.action or nil)
        -- AN INDEFINITE WAIT ARMS NO DEADLINE. The one wait this product does not
        -- bound is the player reading Blizzard's own confirmation window: a deadline
        -- there converted "answer the game's window" into "given up on" while the
        -- window still stood (A8-6). Every other loading view keeps its deadline.
        self._indefinite = variant == "loading" and model ~= nil and model.indefinite == true
        if variant == "loading" and not self._indefinite then self:ArmDeadline() end
        return true
    end

    function frame:IsIndefinite() return self._indefinite == true end

    function frame:SetAction(action)
        if self.action then call(self.action, "Hide") end
        if type(action) ~= "table" or type(action.onClick) ~= "function" then
            return false
        end
        if not self.action then
            self.action = UI.Button(self, {
                kind = "secondary", width = 140,
                point = { "BOTTOMLEFT", self, "BOTTOMLEFT", themeSpace("md", 8),
                    themeSpace("md", 8) },
            })
        end
        if not self.action then return false end
        self.action:SetKey(action.key, action.fallback)
        -- Through the button's OWN enabled reading rather than around it: a
        -- re-arm affordance a surface greyed with SetReason must not fire from a
        -- template that still delivers clicks to a disabled control.
        call(self.action, "SetScript", "OnClick", function(button)
            if not button:IsUIEnabled() then return end
            pcall(action.onClick)
        end)
        call(self.action, "Show")
        return true
    end

    function frame:ArmDeadline()
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then return false end
        local generation = self._generation
        return (pcall(timer.After, UI.STATE_LOADING_TIMEOUT, function()
            if self._generation ~= generation then return end
            if self._variant ~= "loading" then return end
            self:Set("error", {
                titleKey = self.title and self.title._key or nil,
                titleFallback = self.title and self.title._fallback or nil,
                becauseResolver = UI.TimedOutText,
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
        if kind ~= nil and kind ~= "colour" then return end
        if STATE_VARIANTS[self._variant or ""] == nil then return end
        paintVariant(self, self._variant)
    end
    if type(UI.OnThemeChange) == "function" then UI.OnThemeChange(frame) end

    if opts.variant ~= nil then frame:Set(opts.variant, opts.model) end
    return frame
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
    frame.track = fillBackground(frame, "bg.panel")
    frame.borderArm = applyThemeBorder(frame, "line.soft")
    call(frame, "SetValueStep", 1)
    call(frame, "SetObeyStepOnDrag", true)
    call(frame, "SetMinMaxValues", 0, 0)
    call(frame, "SetValue", 0)

    -- The thumb is the client's own region once SetThumbTexture made it, which is
    -- why it is painted and sized rather than built: the client moves it.
    if call(frame, "SetThumbTexture", WHITE_TEXTURE) then
        local ok, thumb = call(frame, "GetThumbTexture")
        if ok and type(thumb) == "table" then
            frame.thumb = thumb
            -- The thumb itself is the one-pixel EDGE (line.hard) and a fill inset by a
            -- pixel carries the body (bg.active): both stay inside the thumb's own
            -- box, which the client keeps inside the track at either end — an edge
            -- drawn OUTSIDE the thumb poked a pixel past the track at the top.
            call(thumb, "SetDrawLayer", "ARTWORK")
            paintTexture(thumb, "line.hard")
            call(thumb, "SetWidth", width - 2)
            call(thumb, "SetHeight", UI.SCROLLBAR_MIN_THUMB)
            frame.thumbFill = createTexture(frame, "OVERLAY")
            if frame.thumbFill then
                paintTexture(frame.thumbFill, "bg.active")
                call(frame.thumbFill, "SetPoint", "TOPLEFT", thumb, "TOPLEFT", 1, -1)
                call(frame.thumbFill, "SetPoint", "BOTTOMRIGHT", thumb, "BOTTOMRIGHT", -1, 1)
            end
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
-- A hidden child costs nothing, and a child that measures ZERO (cleared text) takes
-- no space and no gap. The reflow runs on OnSizeChanged, debounced to one
-- C_Timer.After(0) per frame (the list's Invalidate pattern), and on demand after a
-- paint. `scroll = true` puts the children on a canvas inside a ScrollFrame with a
-- UI.ScrollBar that shows only when the content outgrows the frame; the wheel moves
-- three nav rows a notch.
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

    if frame._scroll then
        frame.scrollFrame = createFrame("ScrollFrame", frame)
        if frame.scrollFrame then
            call(frame.scrollFrame, "SetPoint", "TOPLEFT", frame, "TOPLEFT", 0, 0)
            call(frame.scrollFrame, "SetPoint", "BOTTOMRIGHT", frame, "BOTTOMRIGHT",
                -UI.SCROLLBAR_WIDTH, 0)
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

    function frame:Reflow()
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
            canvasWidth = width - UI.SCROLLBAR_WIDTH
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
            else
                entry.h = nil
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
            end
        end
        local content = y + pad
        if first then content = 0 end
        self._contentHeight = content
        if self._scroll then
            if self.canvas then call(self.canvas, "SetHeight", content) end
            if self.scrollBar then
                self.scrollBar:SetTrackHeight(height)
                self.scrollBar:SetRange(math.floor(content + 0.5), math.floor(height))
            end
            self:ScrollTo(self._scrollOffset)
        end
        return content
    end

    function frame:ScrollTo(offset)
        if not self._scroll then return false end
        local limit = self._contentHeight - self:Height()
        if limit < 0 then limit = 0 end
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

    -- The scroll canvas takes the stack's width less the scrollbar band. Latched, so
    -- a reflow that follows a size notice sizes nothing twice.
    function frame:SizeCanvas(width)
        local w = tonumber(width)
        if not self._scroll or self.canvas == nil or w == nil then return false end
        w = w - UI.SCROLLBAR_WIDTH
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

-- ── UI.Stepper — a whole number with a minus and a plus ─────────────────────
--
-- A numeric box between two presses. The value is ALWAYS inside [min, max]: a press
-- past either end stops there, and a typed value is clamped when the player commits
-- it (Enter, or leaving the box). opts: min (1), max, step (1), value, width, point,
-- onChange(value).
function UI.Stepper(parent, opts)
    opts = options(opts) or {}
    local low = tonumber(opts.min) or 1
    local high = tonumber(opts.max)
    local step = tonumber(opts.step) or 1
    if step < 1 then step = 1 end
    local press = themeRow("header", 22)
    local frame = UI.Frame(parent, {
        width = (opts.width or 96), height = opts.height or press, point = opts.point,
    })
    if not frame then return nil end
    frame.minus = UI.Button(frame, {
        kind = "secondary", width = press, height = press, caption = nil,
        point = { "LEFT", frame, "LEFT", 0, 0 },
        onClick = function() frame:Nudge(-step) end,
    })
    frame.plus = UI.Button(frame, {
        kind = "secondary", width = press, height = press,
        point = { "RIGHT", frame, "RIGHT", 0, 0 },
        onClick = function() frame:Nudge(step) end,
    })
    -- The two glyphs are ASCII and need no translation. They go through the one
    -- sink, the way the confirm machinery writes a caption it owns: the button's own
    -- text, and the degraded arm's region on a client with no `SetFontString`.
    local function glyph(button, text)
        if not button then return end
        button:EnsureCaption()
        applyText(button, text)
        if button._ownCaption ~= nil then applyText(button._ownCaption, text) end
    end
    glyph(frame.minus, "-")
    glyph(frame.plus, "+")
    frame.box = UI.EditBox(frame, {
        numeric = true, maxLetters = 7, height = press,
        point = { { "LEFT", frame, "LEFT", press + 2, 0 },
            { "RIGHT", frame, "RIGHT", -(press + 2), 0 } },
    })
    if frame.box then call(frame.box, "SetJustifyH", "CENTER") end

    local function clamp(value)
        value = tonumber(value)
        if not value or value ~= value then return nil end
        value = math.floor(value)
        if value < low then value = low end
        if high and value > high then value = high end
        return value
    end

    function frame:GetValue() return self._value end

    function frame:SetValue(value, quiet)
        local clamped = clamp(value) or self._value or low
        local changed = clamped ~= self._value
        self._value = clamped
        if self.box then self.box:SetContents(tostring(clamped)) end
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

    if frame.box then
        local function commit(self)
            frame:SetValue(self:GetContents())
        end
        call(frame.box, "SetScript", "OnEnterPressed", function(self)
            commit(self)
            call(self, "ClearFocus")
        end)
        call(frame.box, "SetScript", "OnEditFocusLost", commit)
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
    return label("UI_ITEM_DROP_PLACEHOLDER", "shift-click or drag an item here")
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
    call(box, "SetScript", "OnEditFocusGained", function(self)
        hookLinkInsert()
        dropTargetFocus = self
    end)
    call(box, "SetScript", "OnEditFocusLost", function(self)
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
    call(box, "SetScript", "OnHide", function(self)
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
        local text, ticking = nil, false
        if self._quote ~= nil then
            local ok, t, tick = pcall(BBB.PriceAgeText, BBB, self._quote, self._figure)
            if ok then text, ticking = t, tick == true end
        end
        if text ~= self._shown then
            self._shown = text
            applyText(self, text)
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
            if chip._quote ~= nil then reread(chip) end
        end)
    end

    --- Show the sentence for `quote` (an `ItemPriceQuote` answer), or clear the chip
    --- for nil. Answers the text shown.
    function chip:SetQuote(quote, figure)
        if figure ~= nil then self._figure = figure end
        self._quote = quote
        return reread(self)
    end

    function chip:Text() return self._shown end

    return chip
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
    REVIEW = function() return label("UI_CONFIRM_REVIEW", "Review this action") end,
    COMPLETE_PURCHASE = function()
        return label("UI_CONFIRM_COMPLETE_PURCHASE", "Complete purchase")
    end,
    IN_COMBAT = function()
        return label("UI_CONFIRM_IN_COMBAT", "not while you are in combat.")
    end,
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
        return label("UI_DIFF_REASON_CAP_EXCEEDED", "this would go over the cap you set.")
    end,
    realm_changed = function()
        return label("UI_DIFF_REASON_REALM_CHANGED",
            "this task list was built for another realm.")
    end,
    item_changed = function()
        return label("UI_DIFF_REASON_ITEM_CHANGED", "that is not the item this task named.")
    end,
    plan_stale = function()
        return label("UI_DIFF_REASON_PLAN_STALE", "your task list is out of date; sync again.")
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
    cap = function() return label("DIFF_FIELD_CAP", "Cap") end,
    planFreshness = function() return label("DIFF_FIELD_PLAN_FRESHNESS", "Plan age") end,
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

function UI.BlizzardConfirmText()
    return label("UI_STATE_BLIZZARD_CONFIRM",
        "the game is asking you to confirm. Answer its window and this carries on.")
end

function UI.TryButtonText()
    return label("UI_CONFIRM_TRY_BUTTON", "let the addon try the button")
end

function UI.TryWarningText()
    return label("UI_CONFIRM_TRY_WARNING",
        "the game may answer with a blocked-action message; nothing else happens if it does.")
end

function UI.TaskHeldText()
    return label("UI_CONFIRM_TASK_HELD",
        "another copy of this list already has that task armed.")
end

function UI.UnknownLatchText()
    return label("UI_CONFIRM_UNKNOWN_LATCH",
        "the game never said whether that went through. Check your bags and mail"
        .. " before trying again.")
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
        return label("UI_ACTION_TITLE_STALE", "These numbers are out of date")
    end,
    unknown = function() return label("UI_ACTION_TITLE_UNKNOWN", "Not confirmed") end,
    refused = UI.RefusedTitle,
    disarmed = function() return label("UI_ACTION_TITLE_DISARMED", "Stood down") end,
    guided = function() return label("UI_ACTION_TITLE_GUIDED", "Your move") end,
    done = function() return label("UI_ACTION_TITLE_DONE", "Done") end,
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
function UI.UpgradeMechanism(family, mechanism)
    if mechanism == MECHANISM_GUIDED or not MECHANISMS[mechanism] then return false end
    return registryAnswer("RememberActionMechanism", family, mechanism) and true or false
end

-- The degrade half, and it is the one that must never be skipped: a family the
-- client refused goes to guided-manual and STAYS there until the player asks again.
-- The registry's own degrade is what runs, so the same refusal that stops this
-- surface building a button also drops the family's standing arm and states why.
function UI.DegradeMechanism(family, reason)
    if type(reason) ~= "string" then reason = "refused_by_client" end
    return registryAnswer("DegradeActionMechanism", family, reason) and true or false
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

    local pressFloor = opts.pressWidth or 200
    frame.press = UI.Button(frame, {
        kind = "secondary", width = pressFloor,
        -- The catalog's own pair, resolved by `UI.TryButtonText` as well: one key,
        -- one sentence, and a translator who changes it changes both readers.
        key = "UI_CONFIRM_TRY_BUTTON", fallback = "let the addon try the button",
        point = { "LEFT", frame, "LEFT", 0, 0 },
        onClick = function() frame:Try() end,
    })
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
            return false
        end
        call(self.press, "Refresh")
        -- As wide as its own word (item 9e): a caption longer than the press's
        -- declared width used to run past its edge. On a bar the BAR sizes it — the
        -- press fills the slot the bar measured from this same word — and a refit
        -- here would undo the bar's bound on a slot it had to cut.
        if not self._onBar then fitPress(self.press, pressFloor, UI.ACTION_BAR_PRESS_MAX) end
        if self.warning ~= nil then applyText(self.warning, UI.TryWarningText()) end
        call(self, "Show")
        return true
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

-- The bar layout's own figures (spec section 2.4): a 24-px head row carrying the
-- panel's presses, then one 16-px row per moved field, the whole panel capped at 96.
-- THE HEAD ROW EXISTS ONLY WHILE IT CARRIES A PRESS: a panel with no review of its
-- own to offer and no Skip starts its field rows at its top edge (item 9f).
local DIFF_BAR_HEAD = 24
local DIFF_BAR_MAX = 96
-- The panel's two presses' declared widths, the floors their captions size them from.
local DIFF_REVIEW_WIDTH = 160
local DIFF_SKIP_WIDTH = 120

-- A bar-layout row: the two values anchored from the RIGHT and the field's name
-- taking what is left, so a row fits the 356-px dock as well as the 688-px well.
-- Money renders in table form here, in the measured column width, so the
-- difference a player reads carries every denomination (D2).
local function barDiffRow(panel, index)
    local gap = themeSpace("sm", 4)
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
    local valueWidth = UI.MoneyColumnWidth()
    row.nowMoney = UI.MoneyText(row, { mode = "table", width = valueWidth,
        point = { "RIGHT", row, "RIGHT", 0, 0 } })
    row.nowValue = UI.Value(row, { width = valueWidth,
        point = { "RIGHT", row, "RIGHT", 0, 0 } })
    row.arrow = UI.Label(row, { font = "body", color = "text.mid", width = 16,
        justify = "CENTER",
        point = { "RIGHT", row, "RIGHT", -(valueWidth + gap), 0 } })
    local wasRight = -(valueWidth + gap + 16 + gap)
    row.wasMoney = UI.MoneyText(row, { mode = "table", width = valueWidth,
        point = { "RIGHT", row, "RIGHT", wasRight, 0 } })
    row.wasValue = UI.Value(row, { width = valueWidth,
        point = { "RIGHT", row, "RIGHT", wasRight, 0 } })
    row.name = UI.Label(row, {
        font = "body", color = "text.mid",
        point = { { "LEFT", row, "LEFT", 0, 0 },
            { "RIGHT", row, "RIGHT", wasRight - valueWidth - gap, 0 } },
    })
    panel.rows[index] = row
    return row
end

-- THE BAR ROWS' COLUMNS ARE MEASURED (item 9g). Each value column took a fixed
-- money-column width and the arrow a fixed 16, whatever the diff carried: "20 -> 8"
-- sat in two 116-px columns and the field's name got what was left. Now both value
-- columns are as wide as the widest value this diff shows — one width for both sides
-- and every row, so the arrows line up — and the arrow as wide as its glyphs. A long
-- text value (an item's name) is held to what leaves the field's name its floor, and
-- is cut at its column past that.
local DIFF_NAME_MIN = 60

local function shownDiffCell(row, side)
    local money = side == "was" and row.wasMoney or row.nowMoney
    local ok, shown = call(money, "IsShown")
    if ok and shown then return money end
    return side == "was" and row.wasValue or row.nowValue
end

local function placeDiffCell(region, width, offset, row)
    call(region, "ClearAllPoints")
    call(region, "SetPoint", "RIGHT", row, "RIGHT", offset, 0)
    call(region, "SetWidth", width)
end

local function layoutDiffColumns(panel)
    local count = panel._rowCount or 0
    if panel._layout ~= "bar" or count == 0 then return false end
    local gap = themeSpace("sm", 4)
    local valueW, arrowW = 0, 0
    for i = 1, count do
        local row = panel.rows[i]
        local was = UI.TextWidth(shownDiffCell(row, "was"), 0)
        local now = UI.TextWidth(shownDiffCell(row, "now"), 0)
        if was > valueW then valueW = was end
        if now > valueW then valueW = now end
        local arrow = UI.TextWidth(row.arrow, 0)
        if arrow > arrowW then arrowW = arrow end
    end
    valueW, arrowW = math.ceil(valueW), math.ceil(arrowW)
    if valueW < 1 then valueW = 1 end
    if panel._rowWidth ~= nil then
        local cap = math.floor((panel._rowWidth - DIFF_NAME_MIN - arrowW - 3 * gap) / 2)
        if cap < 1 then cap = 1 end
        if valueW > cap then valueW = cap end
    end
    local arrowRight = -(valueW + gap)
    local wasRight = arrowRight - arrowW - gap
    for i = 1, count do
        local row = panel.rows[i]
        placeDiffCell(row.nowMoney, valueW, 0, row)
        placeDiffCell(row.nowValue, valueW, 0, row)
        placeDiffCell(row.arrow, arrowW, arrowRight, row)
        placeDiffCell(row.wasMoney, valueW, wasRight, row)
        placeDiffCell(row.wasValue, valueW, wasRight, row)
        if row.name then
            call(row.name, "ClearAllPoints")
            call(row.name, "SetPoint", "LEFT", row, "LEFT", 0, 0)
            call(row.name, "SetPoint", "RIGHT", row, "RIGHT", wasRight - valueW - gap, 0)
        end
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
    local pressHeight = bar and (DIFF_BAR_HEAD - 4) or nil
    frame.skip = UI.Button(frame, {
        kind = "ghost", width = DIFF_SKIP_WIDTH, height = pressHeight,
        point = bar and { "TOPRIGHT", frame, "TOPRIGHT", -pad, -2 }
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
                reviewPoint = { "TOPRIGHT", frame, "TOPRIGHT", -pad, -2 }
            end
        else
            reviewPoint = { "BOTTOMLEFT", frame, "BOTTOMLEFT", pad, pad }
        end
        frame.review = UI.Button(frame, {
            kind = "primary", width = DIFF_REVIEW_WIDTH, height = pressHeight,
            point = reviewPoint,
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
--   row 1 (24)  context on the left · tertiaries · secondary (<= 200) · primary (150)
--   row 2 (24)  state glyph · title (body, text.hi) · sentence (small, text.mid, one
--               line, truncated with its whole self in a tooltip)
--   diff panel  mounted ABOVE row 1, full width, 24 + 16 per field (<= 96)
--
-- When row 1 cannot also carry the context (the 356-px dock), the tertiaries move to
-- the far left of row 2 and the state line starts after them — or, where they leave
-- the glyph and title less than they need, on a row of its own under them. The bar's
-- height is 48 plus the diff panel while one is shown (plus that row, and the
-- sentence's lines), and a UI.Stack holding it is re-flowed the moment that changes:
-- the list above shrinks rather than the bar overlapping it.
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
local ACTION_BAR_ITEM_WIDTH = 180
local ACTION_BAR_ITEM_MIN = 60
local ACTION_BAR_QTY_WIDTH = 60
local ACTION_BAR_NOTE_MIN = 40

-- The register a state's glyph wears on the state line. The danger register is
-- `refused` and `unknown` only (spec section 1.4); a wait is info, a stop is warn.
local ACTION_KIND_STATE = {
    pending = "info", blizzard_confirm = "warn", review = "warn", stale = "warn",
    unknown = "danger", refused = "danger", disarmed = "muted", guided = "warn",
    done = "ok",
}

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
}

-- The context line's numbers in the order they are KEPT when the line is short:
-- the total (what the action costs), then the count (what the task is: "20"), then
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

    frame.diffPanel = UI.DiffPanel(frame, {
        layout = "bar",
        point = { { "TOPLEFT", frame, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", frame, "TOPRIGHT", 0, 0 } },
        -- ONE REVIEW PRESS PER STOP. Without a review of the surface's own the
        -- primary is that press — the confirm machinery captions it "Review this
        -- action", and its second, separate click re-runs the whole path — so the
        -- panel offers none. A surface whose review is a different, non-committing
        -- action names it here and the panel offers it — or hands it to its primary
        -- (`UI.ConfirmButton`'s `onReview`, the cancel scan), which then carries it as
        -- the one press and this panel offers none.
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
    -- sizes and places them and never builds a press of its own.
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
    call(slots.primary, "Hide")
    call(slots.secondary, "Hide")
    call(slots.tertiary, "Hide")

    -- The context line: the task's own item, quantity, unit and total, each shown
    -- only while set. Money is TABLE money in the measured column (D2).
    local context = slots.context
    frame.contextItem = UI.ItemCell(context, { width = ACTION_BAR_ITEM_WIDTH,
        size = rowHeight - 4 })
    frame.contextQty = UI.Label(context, { font = "num", color = "text.hi",
        justify = "RIGHT", width = ACTION_BAR_QTY_WIDTH })
    frame.contextUnit = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth })
    frame.contextTotal = UI.MoneyText(context, { mode = "table",
        width = frame._moneyWidth })
    frame.contextNote = UI.TextBlock(context, { maxLines = 1, font = "small",
        color = "text.mid" })
    for _, handle in ipairs(CONTEXT_ORDER) do
        if frame[handle] then call(frame[handle], "Hide") end
    end
    if frame.contextNote then call(frame.contextNote, "Hide") end

    -- The state line: the glyph alone (the title is the word), then the title and
    -- the sentence. Hidden while idle or ready. The sentence takes up to TWO lines
    -- (item 9c) and the bar grows for them (LayoutSentence), so it is the BAR's
    -- child: its lines reach below row 2, and stay inside the bar that grew for them.
    -- The glyph and the title are the bar's children for the same reason: the state
    -- line can take a row of its own under row 2 (Layout).
    frame.badge = UI.Badge(frame, { width = 16, state = "muted" })
    frame.title = UI.Label(frame, { font = "body", color = "text.hi" })
    frame.sentence = UI.TextBlock(frame, { maxLines = 2, font = "small",
        color = "text.mid" })
    frame._sentenceExtra = 0

    function frame:Height()
        return 2 * self._rowHeight + self._stateExtra + self._sentenceExtra
            + self._diffHeight
    end
    function frame:ContentHeight() return self:Height() end
    function frame:State() return self._kind end
    function frame:Primary() return self._primary end
    function frame:Secondary() return self._secondary end
    function frame:Tertiaries() return self._tertiaries end
    function frame:TertiaryRow() return self._tertiaryRow end
    -- The row the state line sits on: 2 beside the tertiaries, 3 on its own.
    function frame:StateRow() return self._stateRow == self.row3 and 3 or 2 end

    -- Keep the bar's own height, and the stack around it, in step with the diff.
    local function reheight(self)
        local h = self:Height()
        if self._appliedHeight == h then return false end
        self._appliedHeight = h
        call(self, "SetHeight", h)
        call(self.row1, "ClearAllPoints")
        call(self.row1, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -self._diffHeight)
        call(self.row1, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -self._diffHeight)
        local stack = self._stackOwner
        if type(stack) == "table" and type(stack.Reflow) == "function" then
            pcall(stack.Reflow, stack)
        end
        return true
    end

    -- The context elements for a width: the numbers the item's floor leaves room
    -- for, kept in CONTEXT_PRIORITY order, then the item in what they leave (up to
    -- its own measured width), then the note in the rest. A nil width is a bar nobody
    -- has laid out yet, and keeps every element at its natural size.
    local function naturalWidth(self, handle)
        if handle == "contextQty" then return ACTION_BAR_QTY_WIDTH end
        return self._moneyWidth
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

    -- THE ITEM'S OWN WIDTH (item 9b): its icon, the gap and its name's width, up to
    -- the 180 the cell always had — a fixed 180 left a short name's count, prices
    -- and note stranded far to its right. A name the client has not answered yet
    -- keeps the 180: the id standing in for it is narrower than the name that will
    -- replace it, and a cell measured to the id would cut the name when it lands.
    local function itemNeed(self)
        local cell = self.contextItem
        if cell == nil or cell.text == nil or not self._contextItemNamed then
            return ACTION_BAR_ITEM_WIDTH
        end
        local icon = tonumber(cell._iconSize) or (rowHeight - 4)
        local need = math.ceil(icon + themeSpace("sm", 4) + UI.TextWidth(cell.text, 0))
        if need > ACTION_BAR_ITEM_WIDTH then need = ACTION_BAR_ITEM_WIDTH end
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
        local itemWidth = ACTION_BAR_ITEM_WIDTH
        if item ~= nil then
            local want = itemNeed(self)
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
        for _, handle in ipairs(CONTEXT_ORDER) do
            local element = self[handle]
            if element ~= nil then
                if element._contextKept then
                    local w = handle == "contextItem" and itemWidth or naturalWidth(self, handle)
                    call(element, "ClearAllPoints")
                    call(element, "SetPoint", "LEFT", context, "LEFT", x, 0)
                    if handle == "contextItem" then element:SetCellWidth(w) end
                    call(element, "Show")
                    x = x + w + gap
                else
                    call(element, "Hide")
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

    -- The primary's width (item 9e): its caption plus its padding — a guided row's
    -- try press speaks for it — never under the 150 the spec gives the primary (or a
    -- wider width it declared), and never over UI.ACTION_BAR_PRESS_MAX.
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
    local function measurePrimary(self, width, beside)
        local button = self._primary
        if button == nil then return 0 end
        local floor = UI.ACTION_BAR_PRIMARY_WIDTH
        if self._primaryNatural ~= nil and self._primaryNatural > floor then
            floor = self._primaryNatural
        end
        local ceiling = UI.ACTION_BAR_PRESS_MAX
        if width ~= nil and contextLive(self) then
            local minimum = self._contextYields and ACTION_BAR_ITEM_MIN
                or contextMinimum(self)
            local room = width - gap - minimum - beside
            if room >= floor and room < ceiling then ceiling = room end
        end
        if ceiling < floor then ceiling = floor end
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

    -- Place the slots and the state line for the bar's current width: primary at the
    -- right edge, secondary to its left, tertiaries to the left of those — or on row 2
    -- when row 1 would leave the context less than it needs — and the context in what
    -- remains. The TextBlocks are told their widths, so they truncate (and tooltip)
    -- at the bar's edge rather than running under the presses.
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
        -- Each word held inside its press, whatever width it was given.
        boundCaption(barPressOf(self._primary), primaryWidth)
        if self._secondary ~= nil then boundCaption(self._secondary, secondaryWidth) end
        -- Each tertiary was sized to its caption when it was handed over.
        local tertiaryWidth = 0
        for i = 1, #self._tertiaries do
            if i > 1 then tertiaryWidth = tertiaryWidth + gap end
            local w = ownWidth(self._tertiaries[i]) or 100
            if w > UI.ACTION_BAR_TERTIARY_MAX then w = UI.ACTION_BAR_TERTIARY_MAX end
            tertiaryWidth = tertiaryWidth + w
        end

        -- Primary, at the right edge; the widths of what sits on row 1 to its left.
        call(slots.primary, "SetWidth", primaryWidth > 0 and primaryWidth or 1)
        call(slots.primary, primaryWidth > 0 and "Show" or "Hide")
        local presses, leftmost = 0, nil
        if primaryWidth > 0 then presses, leftmost = primaryWidth, slots.primary end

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

        -- Tertiaries on row 1, unless that starves the context line.
        local withTertiaries = presses + (tertiaryWidth > 0
            and ((leftmost and gap or 0) + tertiaryWidth) or 0)
        local onRow1 = width == nil or tertiaryWidth == 0
            or (width - withTertiaries - gap) >= contextMinimum(self)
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
            call(slots.tertiary, "SetPoint", "TOPLEFT", self.row2, "TOPLEFT", 0, 0)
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

        -- The state line starts after tertiaries that moved down to it — unless they
        -- leave its glyph and title less than they need, and then it takes a row of
        -- its own under them, from the bar's left edge. A title run past the bar's
        -- right edge was drawn off the screen in the dock, which sits at its edge.
        local stateLeft = (not onRow1) and (tertiaryWidth + gap) or 0
        local badgeWidth = self.badge and (16 + themeSpace("xs", 2)) or 0
        local ownRow = false
        if stateLeft > 0 and width ~= nil and self.title ~= nil
            and self._kind ~= "idle" and self._kind ~= "ready" then
            ownRow = stateLeft + badgeWidth + UI.TextWidth(self.title, 0) > width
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
    --           hold it; the bar grows by that one line.
    --   under   the title, from the bar's left edge to its right — the FULL second
    --           row, clear of a tertiary moved down beside the title — where two lines
    --           beside it would still cut it; the bar grows by the lines it takes,
    --           two at most (UI.ACTION_BAR_SENTENCE_RESERVE), and past that the
    --           sentence is cut with its whole self on the hover.
    --
    -- The badge and the title stay centred on row 2 either way, and the growth goes
    -- through reheight, so the stack holding the bar re-flows around it.
    function frame:LayoutSentence(width, titleLeft)
        local sentence = self.sentence
        local line = lineHeightOf(sentence.text, "small")
        local titleWidth = self.title and UI.TextWidth(self.title, 0) or 0
        local beside = titleLeft + titleWidth + gap
        local under = false
        anchorSentence(self, "beside", beside, line)
        if width ~= nil then
            if width - beside > 0 then sentence:SetTextWidth(width - beside) end
            if width - beside <= 0 or sentence:IsTruncated() then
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
    -- carries its instruction under "Your move", and the slot keeps its try press.
    -- The bar ATTACHES itself, so the press's states render here without a second
    -- call a surface could forget, and a press it replaces is detached: the bar
    -- speaks for its current primary only.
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
        -- A guided row speaks for its try press (BarPressWidth); either way the
        -- press's width is its caption's (measurePrimary).
        if type(button.SetBarMode) == "function" then button:SetBarMode(true) end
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

    -- Each tertiary at its caption's width (item 9e), from the width it declared, on
    -- one anchor, so the width it is given is the width it answers.
    function frame:SetTertiary(buttons)
        for i = 1, #self._tertiaries do
            if movable(self._tertiaries[i]) then call(self._tertiaries[i], "Hide") end
        end
        self._tertiaries = {}
        if type(buttons) == "table" then
            local x = 0
            for i = 1, #buttons do
                local button = buttons[i]
                if type(button) == "table" then
                    self._tertiaries[#self._tertiaries + 1] = button
                    local canMove = movable(button)
                    -- Anchors off first, for the reason `mount` gives.
                    if canMove then call(button, "ClearAllPoints") end
                    local w = fitWidth(button, ownWidth(button) or 100,
                        UI.ACTION_BAR_TERTIARY_MAX)
                    if canMove then
                        call(button, "SetPoint", "TOPLEFT", slots.tertiary, "TOPLEFT", x, 0)
                        call(button, "SetWidth", w)
                        call(button, "SetHeight", self._rowHeight)
                        call(button, "Show")
                    end
                    boundCaption(button, w)
                    x = x + w + gap
                end
            end
        end
        return self:Layout()
    end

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
            if type(ctx.qtyResolver) == "function" then
                local ok, text = pcall(ctx.qtyResolver)
                shown = ok and type(text) == "string" and text ~= ""
            end
            self.contextQty._contextShown = shown
            if shown then self.contextQty:SetResolver(ctx.qtyResolver) end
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

    -- The titled state line. `model.titleResolver` overrides the kind's own title,
    -- `model.becauseResolver` (or `becauseKey`/`becauseFallback`) supplies the
    -- sentence, and a state given none says its own (ACTION_KIND_SENTENCE).
    function frame:SetState(kind, model)
        if kind ~= "idle" and kind ~= "ready" and ACTION_KIND_STATE[kind] == nil then
            return false
        end
        model = type(model) == "table" and model or nil
        self._kind = kind
        local hidden = kind == "idle" or kind == "ready"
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
            if self.sentence then
                self.sentence:SetResolver(nil)
                self.sentence:Clear()
            end
            -- The lines a sentence took come back with it (item 9c).
            self:Layout()
            return true
        end
        if self.badge then self.badge:SetState(ACTION_KIND_STATE[kind]) end
        if self.title then
            local titleResolver = model and model.titleResolver or ACTION_TITLES[kind]
            self.title:SetResolver(titleResolver)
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
        end
        self:Layout()
        return true
    end

    function frame:ShowDiff(diff)
        local panel = self.diffPanel
        if panel == nil or type(diff) ~= "table" then return false end
        panel:ShowDiff(diff)
        self._diffHeight = panel:BarHeight()
        call(panel, "SetHeight", self._diffHeight)
        reheight(self)
        return true
    end

    function frame:ClearDiff()
        local panel = self.diffPanel
        if panel ~= nil then panel:Clear() end
        self._diffHeight = 0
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
        if self.contextUnit then call(self.contextUnit, "SetWidth", self._moneyWidth) end
        if self.contextTotal then call(self.contextTotal, "SetWidth", self._moneyWidth) end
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
        mechanismMoved = UI.DegradeMechanism(st.family, code)
    elseif result == "confirmed" and st.mechanism ~= MECHANISM_GUIDED then
        UI.UpgradeMechanism(st.family, st.mechanism)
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
    local family, event = tostring(st.family), tostring(row.event)
    settle(button, st, "failed", "refused_by_client", {
        becauseResolver = function()
            return BBB.FormatLabel("UI_REFUSED_BECAUSE",
                "the game blocked %s (%s).", family, event)
        end,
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

-- A revalidation that said no. THE ONLY EXIT that is not an outcome the player
-- asked for: the difference is DRAWN (the bar's mounted panel, or the surface's own),
-- the state line names the reason under "Something changed", the caption becomes
-- Review, the context is replaced by the revalidated one, and a task_blocked outcome
-- reaches the receipt lane. `perform` is not called, and a SECOND, SEPARATE click
-- re-runs the whole path against the new context.
--
-- PAST A STAGED ACTION'S FIRST STAGE THE CAPTION STAYS the completing one: the
-- player is still finishing THIS purchase, at whatever the server now says it costs,
-- and "Review this action" over a quote they already asked for reads as a new one.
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
    showDiff(st, diff)
    renderState(st, "review", { becauseResolver = DIFF_REASONS[diff.reason] }, "error")
    if st.stages ~= nil and st.stageIndex > 1 then
        setCaption(button, "COMPLETE_PURCHASE")
    elseif type(st.onReview) == "function" then
        surfaceReviewCaption(button, diff)
    else
        setCaption(button, "REVIEW")
    end
    if type(button.SetUIEnabled) == "function" then button:SetUIEnabled(true) end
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
            return renderState(st, "review", {
                becauseResolver = DIFF_REASONS[st.reviewDiff.reason],
            })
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

    -- 3. Combat. Fail-OPEN for an ordinary call (the client's own protection is the
    --    enforcement and this only buys a better message); fail-CLOSED for a secure
    --    forward, whose arming is an attribute write lockdown forbids.
    if inCombat(st.mechanism == MECHANISM_SECURE) then
        button:SetReason("IN_COMBAT")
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
        setCaption(button, "REVIEW")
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
    -- times. It hides itself the moment the family is no longer guided.
    frame.tryMechanism = UI.TryMechanismRow(frame, {
        family = opts.family,
        width = opts.width,
        point = { "TOPLEFT", frame, "BOTTOMLEFT", 0, -themeSpace("xs", 2) },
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
        if reasonKey ~= nil then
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
    -- sentence — the row's label says the same thing where there is no bar.
    function frame:RenderGuided()
        return renderState(st, "guided", {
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
    -- row's own glyph and instruction step aside and the primary slot holds the
    -- try-the-button press alone; its warning, which sat beside it, moves into the
    -- press's hover so the press stays informed rather than hopeful.
    function frame:SetBarMode(on)
        on = on and true or false
        if self._barMode == on then return true end
        self._barMode = on
        if self.glyph then call(self.glyph, on and "Hide" or "Show") end
        if self.instruction then call(self.instruction, on and "Hide" or "Show") end
        local try = self.tryMechanism
        if try == nil then return true end
        call(try, "ClearAllPoints")
        if on then
            call(try, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, 0)
            call(try, "SetPoint", "BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, 0)
        else
            call(try, "SetPoint", "TOPLEFT", self, "BOTTOMLEFT", 0, -themeSpace("xs", 2))
        end
        -- On a bar the press FILLS the slot, which the bar sized to the press's own
        -- caption (BarPressWidth); off a bar it sits at the row's left at its own
        -- width, with the warning beside it.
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
            self._warningHover = UI.AttachTooltip(press, {
                captionFn = UI.TryButtonText, reasonFn = UI.TryWarningText,
            })
        end
        return true
    end

    -- The press that speaks for this row on a bar: the try press.
    function frame:BarPress()
        return self.tryMechanism and self.tryMechanism.press or nil
    end

    -- What the try press needs on a bar: its caption plus its padding (item 9e). nil
    -- while the row offers no try press, so the bar lays the slot out at its floor.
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
        generation = 0, phase = "idle", stageIndex = 1,
    }
    confirmState[frame] = st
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
            self:SetReason("IN_COMBAT")
            return
        end
        if event == "PLAYER_REGEN_ENABLED" then
            if st.ctx ~= nil and st.phase ~= "done" and st.phase ~= "pending" then
                self:SetReason(nil)
                -- A stop the surface reviews keeps the words its next click acts on.
                if st.phase == "review" and st.reviewDiff ~= nil
                    and type(st.onReview) == "function" then
                    surfaceReviewCaption(self, st.reviewDiff)
                else
                    restoreCaption(self, st)
                end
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
        self:SetReason(nil)
        if UI.IsUnknownLatched(uid) then
            st.phase = "review"
            setCaption(self, "REVIEW")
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
        if type(st.describe) == "function" then pcall(st.describe, ctx) end
        return true
    end

    -- The stale presentation. The sentence goes on the STATE LINE rather than
    -- through SetReason, and that is not a stylistic choice: SetReason greys the
    -- control, and a greyed button is exactly what a player who needs to press
    -- "refresh" must not be given. Still clickable, and the click routes to the
    -- surface's own refresh phase. A difference drawn from the same old reading
    -- goes with it.
    function frame:SetStale()
        st.phase = "stale"
        if st.reviewDiff ~= nil then
            st.reviewDiff = nil
            clearDiff(st)
        end
        setCaption(self, "STALE")
        renderState(st, "stale", nil, "error")
        self:SetUIEnabled(true)
        return true
    end

    -- Stands the press down. A difference it was showing goes too: its Review press
    -- would click a disarmed button, which is a press that does nothing.
    function frame:Disarm(reasonKey)
        bumpGeneration(st)
        releaseTask(st)
        st.ctx, st.phase = nil, "idle"
        st.reviewDiff = nil
        clearDiff(st)
        if reasonKey ~= nil then
            self:SetReason(reasonKey)
            renderState(st, "disarmed", {
                becauseResolver = function() return self:Reason() or UI.DisarmedText() end,
            })
        else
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
