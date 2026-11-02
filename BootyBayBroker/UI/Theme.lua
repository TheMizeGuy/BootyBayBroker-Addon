-- UI/Theme.lua — the in-game design system (palette, state register, typography,
-- spacing, row metrics, borders, icons), published as BBB.UI.Theme. It creates no frame,
-- registers no event, reads no price, and touches SavedVariables only through
-- BBB:ProfileTable. State is never carried by hue alone (glyph + colour, ASCII-safe
-- glyphs). The face comes from the client's own font objects, never a literal path (WoW
-- swaps the font FILE per client locale) and never CreateFont (which publishes a named
-- global). Every client call is feature-detected and pcall'd; what degraded is readable
-- through Theme.diagnostics(). Strings resolve at CALL time (this loads before enUS).

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local Theme = {}
UI.Theme = Theme

-- Captured as a function, resolved as a string at call time. See the load-position
-- note above: this is the shape the shipped localized files already use.
local label = BBB.LocaleLabel

-- ── The shell kill switch ───────────────────────────────────────────────────
--
-- BBB.UI_SHELL_ENABLED is declared in Constants.lua (first in every TOC, beside
-- IN_GAME_PRICE_DELIVERY_ENABLED) and read through this ONE call-time accessor, so a
-- switch thrown mid-session is seen on the next call. ABSENT MEANS SEVERED: it grants
-- nothing, and /bbb still reaches the player.
function UI.ShellEnabled()
    return BBB.UI_SHELL_ENABLED == true
end

-- ── Diagnostics ─────────────────────────────────────────────────────────────
--
-- Which degraded arm this client actually took, recorded ONCE per kind rather than
-- once per call: a list that grew with every row bound would be a leak dressed as a
-- diagnostic. The Settings section reads this; nothing else acts on it.
local notes, noted = {}, {}

local FALLBACK_FONT = "UI_THEME_FALLBACK_FONT"
local FALLBACK_BORDER = "UI_THEME_FALLBACK_BORDER"

local function note(key)
    if noted[key] then return end
    noted[key] = true
    notes[#notes + 1] = key
end

-- One arm per key, each handing its LITERAL key and its inline fallback straight to
-- the resolver, which is the shape the locale guards read: a key passed as a
-- variable is invisible to test_locales' scanner, so a table lookup here would
-- leave both keys orphaned and both fallbacks unchecked against the shipped values.
local function diagnosticText(key)
    if key == FALLBACK_FONT then
        return label("UI_THEME_FALLBACK_FONT",
            "The game refused the addon's font size, so text uses Blizzard's own"
            .. " fonts instead.")
    end
    return label("UI_THEME_FALLBACK_BORDER",
        "The game has no frame backdrop here, so borders are plain one-pixel edges.")
end

-- The recorded notes, each resolved to the string a player reads AT READ TIME. A
-- translation installed after this file loaded — which is every translation, since
-- the locale files load after it — must still be seen.
function Theme.diagnostics()
    local out = {}
    for i = 1, #notes do
        local key = notes[i]
        out[i] = { key = key, text = diagnosticText(key) }
    end
    return out
end

-- ── The player's own presentation settings ──────────────────────────────────
--
-- db.profile.ui through BBB:ProfileTable (nil for a corrupt scalar), deliberately NOT in
-- DB_DEFAULTS (AceDB strips a stored scalar equal to its default at logout), so every read
-- fills field-wise.
local function uiSettings()
    if type(BBB.ProfileTable) ~= "function" then return nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    if ok and type(section) == "table" then return section end
    return nil
end

local function uiField(name)
    local section = uiSettings()
    if section == nil then return nil end
    return section[name]
end

-- ── Palette ─────────────────────────────────────────────────────────────────
--
-- Flat dark, every value stated once as #RRGGBB and converted to WoW's 0..1 triples.
-- bg.row and bg.rowAlt are a two-percent luminance step. CONTRAST IS MEASURED (spec
-- 2026-09-22 section 1.1, WCAG 2.1, pinned in test_ui_theme), and two rules follow:
--
--   L1. `text.low` sits at >= 4.5:1 on the four resting grounds only (window, panel,
--       row, rowAlt: 5.63 / 5.19 / 4.71 / 4.95). On bg.hover and bg.active it is under
--       the floor, so a hovered or selected list row repaints its low cells to
--       `text.mid`, which UI.List does and nothing else needs to.
--   L2. A state WORD takes the state's hue on a panel or window ground only; inside a
--       list row the word is `text.hi` and the glyph alone carries the hue, because
--       `danger` on bg.row is 4.33:1 — enough for a glyph (3:1), not for small text.
--
-- EVERY GROUND IS OPAQUE, the window's included: the contrast figures assume it, and a
-- translucent window showed the Blizzard frame behind it through every section.
local PALETTE = {
    ["bg.window"]   = { hex = "#14161A" },            -- window ground
    ["bg.panel"]    = { hex = "#1B1E24" },            -- section panels, sidebar
    ["bg.row"]      = { hex = "#22262E" },            -- list row, even
    ["bg.rowAlt"]   = { hex = "#1E222A" },            -- list row, odd
    ["bg.hover"]    = { hex = "#2B3038" },            -- row hover, nav hover
    ["bg.active"]   = { hex = "#33394A" },            -- selected row, active nav
    ["line.hard"]   = { hex = "#333943" },            -- dividers, panel borders
    ["line.soft"]   = { hex = "#262B33" },            -- inner rules, column separators
    -- A CHECK BOX'S EDGE: the box is the control and its edge is all an unticked one
    -- shows, so it is a graphic held to 3:1 (WCAG 1.4.11) on every ground a box stands
    -- on, its own bg.row fill and a hovered row's included; line.hard is 1.44:1 there.
    ["line.control"] = { hex = "#7A7F89" },
    ["text.hi"]     = { hex = "#F2F0EA" },            -- primary text
    ["text.mid"]    = { hex = "#B9B4A8" },            -- secondary text, column headers
    ["text.low"]    = { hex = "#948F85" },            -- metadata, hints (rule L1)
    ["accent"]      = { hex = "#E8B04B" },            -- BootyBay gold
    ["accent.dim"]  = { hex = "#A87C2E" },            -- pressed accent, accent borders
    ["accent.text"] = { hex = "#1A1509" },            -- text on an accent fill
    -- The danger BUTTON's fill, not the `danger` state hue (a glyph's): text.hi on it is
    -- 5.55:1.
    ["danger.fill"] = { hex = "#A83A34" },
    -- THE GREYED PRESS, a token pair of its own (rule L1 holds on it). A disabled
    -- primary that kept the accent fill under a text.low caption read as the one
    -- button to press at 1.65:1, the most prominent dead thing on the surface. Every
    -- filled kind steps down to this ground while greyed: text.disabled on it is
    -- 5.01:1, and the ground sits 1.12:1 off the window, a box that recedes.
    ["fill.disabled"] = { hex = "#1E2128" },
    ["text.disabled"] = { hex = "#948F85" },
    -- The greyed primary's edge: the accent slot is still recognisable as the place
    -- the next action lands, at 2.58:1 on the window, without reading as pressable.
    ["accent.muted"] = { hex = "#6E5526" },
    -- WHERE THE PLAYER IS. The selection mark (a tab's underline, a chip's underline,
    -- the current row's leading bar in a dropdown or a list) and the focused input's
    -- edge are both the accent, never the bg.active block a plain secondary button
    -- also wears: 9.27:1 on the window and 5.89:1 on bg.active, a graphic everywhere.
    ["select.mark"] = { hex = "#E8B04B" },
    ["line.focus"]  = { hex = "#E8B04B" },
    -- THE PROGRESS BAR'S TRACK, the share still to read: a graphic at 3.03:1 on the panel
    -- and 3.29:1 on the window; the accent fill stays a 3.5x luminance step off it. The
    -- figure the bar draws is always written beside it.
    ["bar.track"]   = { hex = "#646973" },
    -- The three registers of a tooltip the addon writes itself, drawn on the client's
    -- own tooltip ground: the head in the client's gold, the body in white, and the
    -- reason a control is greyed in the warn state's hue, the same "!" a state line
    -- uses, rather than a hard-coded orange no other surface carried.
    ["tip.head"]    = { hex = "#FFD100" },
    ["tip.body"]    = { hex = "#FFFFFF" },
    ["tip.reason"]  = { hex = "#E0A33E" },
    -- THE SHADOW UNDER A LAYER THAT OPENS OVER THE PAGE (a dropdown's list, the
    -- Dashboard's picker): black at 45 %, drawn 3 units right and down of the layer.
    -- The one ground that is not opaque, because it is not a ground: nothing is ever
    -- drawn on it, so no contrast is measured against it.
    ["shadow"]      = { hex = "#000000", a = 0.45 },
}

-- One converter, used by the palette and by the state register, so there is exactly
-- one place a channel can be got wrong.
local function fromHex(hex)
    local r = tonumber(hex:sub(2, 3), 16) / 255
    local g = tonumber(hex:sub(4, 5), 16) / 255
    local b = tonumber(hex:sub(6, 7), 16) / 255
    return r, g, b
end

for _, entry in pairs(PALETTE) do
    entry.r, entry.g, entry.b = fromHex(entry.hex)
    entry.a = entry.a or 1
end

-- r, g, b, a for a palette token, or nil for one this build does not ship (a colour is
-- optional at every call site).
function Theme.color(token)
    local entry = type(token) == "string" and PALETTE[token] or nil
    if not entry then return nil end
    return entry.r, entry.g, entry.b, entry.a
end

function Theme.hex(token)
    local entry = type(token) == "string" and PALETTE[token] or nil
    return entry and entry.hex or nil
end

-- ── The state register ──────────────────────────────────────────────────────
--
-- No U+2713 / U+2715: the Dingbats block is outside the Latin UI faces, and WoW swaps the
-- font file per locale, so a glyph can render as a box or a blank. The ok/danger states
-- use TEXTURE ESCAPES over client atlas paths with ASCII fallbacks; no byte above 0x7F
-- ships in any state glyph.
--
-- THE DICHROMAT COLUMN is blue/orange (the pair that survives protanopia, deuteranopia
-- and tritanopia) with its own luminance step; `tritan` swaps `info` only. The ok/danger
-- step is 1.65x in the default palette and 1.69x in the dichromat one (above the 1.4x
-- that survives greyscale); `muted` follows `text.low`.
local STATES = {
    ok = {
        hex = "#5CBF83", dichromat = "#7FC4FF",
        glyphTexture = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12|t",
        glyphText = "+",
    },
    warn = {
        hex = "#E0A33E", dichromat = "#E0A33E",
        glyphTexture = "!", glyphText = "!",
    },
    danger = {
        hex = "#E0605C", dichromat = "#E07B39",
        glyphTexture = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:12|t",
        glyphText = "x",
    },
    info = {
        hex = "#5B9BD5", dichromat = "#8E8BE8", tritan = "#8E8BE8",
        glyphTexture = "i", glyphText = "i",
    },
    muted = {
        hex = "#948F85", dichromat = "#948F85",
        glyphTexture = "-", glyphText = "-",
    },
}

-- The closed set of colour-vision selections. An unknown member — a cell written by
-- a newer build, or a hand-edited SavedVariables file — yields the shipped palette
-- for that field alone, never a raise and never a wholesale reset.
local COLOR_VISION = { off = true, deuter = true, protan = true, tritan = true }

-- muted is the quietest state, and it is what an unrecognized id answers: every
-- call site renders state.glyphText, so a nil here would be a raise inside somebody
-- else's OnShow rather than a wrong colour on ours.
local UNKNOWN_STATE = "muted"

local function colorVision()
    local mode = uiField("colorblind")
    if type(mode) ~= "string" or not COLOR_VISION[mode] then return "off" end
    return mode
end

function Theme.state(id)
    local key = (type(id) == "string" and STATES[id]) and id or UNKNOWN_STATE
    local entry = STATES[key]
    local mode = colorVision()
    local hex = entry.hex
    if mode == "deuter" or mode == "protan" then
        hex = entry.dichromat
    elseif mode == "tritan" and entry.tritan then
        hex = entry.tritan
    end
    local r, g, b = fromHex(hex)
    return {
        key = key,
        r = r, g = g, b = b, hex = hex,
        glyphTexture = entry.glyphTexture,
        glyphText = entry.glyphText,
    }
end

-- ── Typography ──────────────────────────────────────────────────────────────
--
-- Sizes are the type steps; the FACE is probed off the client's own font objects in order,
-- the object itself the fallback. Two faces: the text face for prose, the client's number
-- face for right-aligned numeric columns. `display` is the headline-figure step (the
-- Dashboard's KPI strip), only in the number face (`numLarge`). head sits two points over
-- body and two under title, so every step is visible; 14 points still fits a 20-unit row.
local SIZES = { title = 16, head = 14, body = 12, small = 11, display = 18 }

-- The step ladder the legible-size floor climbs. head is the ceiling: raising past
-- it would start rewriting the layout rather than rescuing the text, and title and
-- display are already above the floor wherever head is.
local STEP_UP = { small = "body", body = "head", head = "head", title = "title",
    display = "display" }

-- THE FLOOR IS IN PHYSICAL PIXELS: a UI unit is (physical rows / 768) pixels at scale 1,
-- so 12 pt at scale 0.65 on a 1440-row display (14.6 pixels) keeps its step.
local MIN_LEGIBLE_PIXELS = 9
local REFERENCE_HEIGHT = 768

-- The shipped window scale and the range the Settings slider offers. A readable
-- value outside that range is still a readable value, so the clamp lives here
-- rather than inside StoredBound, which answers "readable?" and never "sensible?".
local SHIPPED_SCALE, MIN_SCALE, MAX_SCALE = 1.0, 0.70, 1.40

local TEXT_FACE = { "GameFontNormal" }
local NUM_FACE = { "NumberFontNormal", "GameFontNormal" }

local FONTS = {
    title = { step = "title", face = TEXT_FACE,
        objects = { "GameFontNormalLarge", "GameFontNormal" } },
    head  = { step = "head",  face = TEXT_FACE,
        objects = { "GameFontNormal" } },
    body  = { step = "body",  face = TEXT_FACE,
        objects = { "GameFontHighlight", "GameFontNormal" } },
    small = { step = "small", face = TEXT_FACE,
        objects = { "GameFontHighlightSmall", "GameFontHighlight", "GameFontNormal" } },
    num   = { step = "body",  face = NUM_FACE,
        objects = { "NumberFontNormal", "GameFontNormal" } },
    -- The headline figure: the number face at the display step, so a balance in the
    -- KPI strip reads in the same digits as every money column under it.
    numLarge = { step = "display", face = NUM_FACE,
        objects = { "NumberFontNormalLarge", "NumberFontNormal", "GameFontNormal" } },
}

local DEFAULT_FONT_TOKEN = "body"

local function fontEntry(token)
    return (type(token) == "string" and FONTS[token]) or FONTS[DEFAULT_FONT_TOKEN]
end

-- The path off a shipped font object, each rung type-checked then pcall'd. A client
-- that publishes the name without a working GetFont is a real shape and must cost
-- the probe, not the call.
local function probePath(face)
    for i = 1, #face do
        local object = _G[face[i]]
        if type(object) == "table" and type(object.GetFont) == "function" then
            local ok, path = pcall(object.GetFont, object)
            if ok and type(path) == "string" and path ~= "" then return path end
        end
    end
    -- FrameXML's own global, where the client publishes it. Last rather than first:
    -- an object's answer is what that object will actually render with.
    local standard = _G.STANDARD_TEXT_FONT
    if type(standard) == "string" and standard ~= "" then return standard end
    return nil
end

local function probeObject(names)
    for i = 1, #names do
        local object = _G[names[i]]
        if type(object) == "table" then return object, names[i] end
    end
    return nil, nil
end

local function uiScale()
    local stored = BBB.StoredBound(uiField("scale"), SHIPPED_SCALE)
    if stored < MIN_SCALE then return MIN_SCALE end
    if stored > MAX_SCALE then return MAX_SCALE end
    return stored
end

local function clientScale()
    local parent = _G.UIParent
    if type(parent) ~= "table" or type(parent.GetEffectiveScale) ~= "function" then
        return 1
    end
    local ok, scale = pcall(parent.GetEffectiveScale, parent)
    if not ok then return 1 end
    return BBB.StoredBound(scale, 1)
end

-- Physical display rows over the 768-row reference, or 1 where the client does not publish
-- the physical size (feature-detected, pcall'd; a nonsense answer degrades to UI units).
local function physicalRatio()
    local fn = _G.GetPhysicalScreenSize
    if type(fn) ~= "function" then return 1 end
    local ok, _, height = pcall(fn)
    height = ok and tonumber(height) or nil
    if height == nil or height ~= height or height <= 0 or height == math.huge then
        return 1
    end
    return height / REFERENCE_HEIGHT
end

-- The UI-unit size a token's NOMINAL step renders at on this client. Reported
-- unescalated on purpose: Theme.font applies the escalation, and a caller that
-- wants to know how small the client really is has to be able to see it.
function Theme.effectiveSize(token)
    local entry = fontEntry(token)
    return SIZES[entry.step] * uiScale() * clientScale()
end

-- The PHYSICAL pixel size of a token's nominal step: the number the legibility
-- floor is compared against (spec section 1.2, pinned by T-T4).
function Theme.physicalPixels(token)
    local entry = fontEntry(token)
    return SIZES[entry.step] * uiScale() * clientScale() * physicalRatio()
end

-- A descriptor rather than a font object (CreateFont publishes a named global; per-region
-- SetFont needs none). BELOW THE LEGIBLE FLOOR THE TYPE STEP RISES, never the window scale
-- the player set.
function Theme.font(token)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    local entry = FONTS[requested]
    local step = entry.step
    local toPixels = uiScale() * clientScale() * physicalRatio()
    while SIZES[step] * toPixels < MIN_LEGIBLE_PIXELS and STEP_UP[step] ~= step do
        step = STEP_UP[step]
    end
    local object, objectName = probeObject(entry.objects)
    return {
        requested = requested,
        token = step,
        path = probePath(entry.face),
        size = SIZES[step],
        -- CLEARED, deliberately, and it is not "left to the template": SetFont with
        -- an empty flags string REMOVES any outline the face's object carries. That
        -- is the point for the number token — the client's number face is outlined
        -- ARIALN at 14, and outlined 14-px digits in a 20-px row read as bold noise
        -- — and it is harmless for the text tokens, whose objects carry none.
        flags = "",
        object = object,
        objectName = objectName,
    }
end

-- ── Fonts follow the settings ───────────────────────────────────────────────
--
-- Every region Theme.applyFont dressed, with its token, in a WEAK-KEYED registry, so one
-- still on screen is re-dressed by Theme.Reapply when the scale moves.
local dressed = setmetatable({}, { __mode = "k" })

local applyFont

-- Re-run applyFont over every recorded region. Answers how many regions it reached.
function Theme.Reapply()
    local count = 0
    for region, token in pairs(dressed) do
        applyFont(region, token)
        count = count + 1
    end
    return count
end

-- Two arms, in falling order of fidelity: the client's own path at our size, then the
-- shipped Blizzard object at its own size. Returns which arm was taken, or nil when the
-- region has neither setter.
function Theme.applyFont(region, token)
    if type(region) ~= "table" then return nil end
    return applyFont(region, token)
end

applyFont = function(region, token)
    if type(region.SetFont) == "function" or type(region.SetFontObject) == "function" then
        dressed[region] = token
    end
    local descriptor = Theme.font(token)
    if descriptor.path and type(region.SetFont) == "function" then
        local ok = pcall(region.SetFont, region, descriptor.path,
            descriptor.size, descriptor.flags)
        if ok then return "path" end
    end
    if descriptor.object and type(region.SetFontObject) == "function" then
        local ok = pcall(region.SetFontObject, region, descriptor.object)
        if ok then
            note(FALLBACK_FONT)
            return "object"
        end
    end
    return nil
end

-- ── Spacing and row metrics ─────────────────────────────────────────────────
--
-- Four-based. Every widget's padding is one of these steps and nothing is
-- hand-typed, which is what keeps twelve sections looking like one product.
local SPACE = { xs = 2, sm = 4, md = 8, lg = 12, xl = 16, xxl = 24, xxxl = 32 }
local DEFAULT_SPACE = "md"

-- A mistyped step costs a wrong margin, never a raised frame in the middle of a
-- build: a nil into SetPoint raises, and the shipped token set is pinned by
-- test_ui_theme, so a typo is caught in CI rather than in a player's session.
function Theme.space(token)
    local step = type(token) == "string" and SPACE[token] or nil
    return step or SPACE[DEFAULT_SPACE]
end

-- `bar` is one row of an action bar: the bar is two of them (the context and the
-- presses, then the state line), and the diff panel grows it from there.
local ROWS = { regular = 20, compact = 16, header = 22, nav = 24, bar = 24 }
local DEFAULT_DENSITY = "regular"

-- No argument asks for the player's own density, which is why this reads the
-- profile rather than taking a cached value: the Settings switch has to be visible
-- on the next list refresh, not at the next /reload.
function Theme.row(density)
    local key = density
    if key == nil then
        local stored = uiField("density")
        key = (type(stored) == "string" and ROWS[stored]) and stored or DEFAULT_DENSITY
    end
    local height = type(key) == "string" and ROWS[key] or nil
    return height or ROWS[DEFAULT_DENSITY]
end

-- ── Control heights ─────────────────────────────────────────────────────────
--
-- THREE HEIGHTS, EACH ONE OF THE ROW METRICS, so a press, a field and a choice on one line
-- share a top and a bottom:
--   sm  20  the hit-target floor (a regular row): a compact control inside a row
--   md  22  every inline control: buttons, fields, steppers, dropdowns, tabs, chips
--   lg  24  an action-bar press (the `bar` row), the one place a press is taller
-- Read from ROWS, so a row metric that moves takes its controls with it. An unknown size
-- is the inline one.
local CONTROLS = { sm = "regular", md = "header", lg = "bar" }
local DEFAULT_CONTROL = "md"

function Theme.control(size)
    local row = type(size) == "string" and CONTROLS[size] or nil
    return ROWS[row or CONTROLS[DEFAULT_CONTROL]]
end

-- The thickness of the marks every control draws from the palette rather than from an
-- art path: the selection underline under a tab or a chip and the leading bar beside
-- the current row of a dropdown or a list, both `select.mark`. Units, like every
-- other metric here; the nav row's own leading bar is three.
local MARKS = { select = 2 }

function Theme.mark(name)
    return (type(name) == "string" and MARKS[name]) or MARKS.select
end

-- ── Borders ─────────────────────────────────────────────────────────────────
--
-- WoW has no corner radius, so the border is a one-pixel line.hard edge. Two paths,
-- visually identical at 1 px: the client's own backdrop where the frame carries it,
-- and four SetColorTexture strips where it does not — which is every plain frame on
-- a client that moved the backdrop onto BackdropTemplate.
--
-- WHITE8X8 is FrameXML's own flat white, so an edgeSize of 1 draws the same line
-- the strips do rather than the ornate tooltip border.
local EDGE_TEXTURE = "Interface\\Buttons\\WHITE8X8"
local BORDER_PIXELS = 1

local STRIPS = {
    { "TOPLEFT", "TOPRIGHT", "height" },
    { "BOTTOMLEFT", "BOTTOMRIGHT", "height" },
    { "TOPLEFT", "BOTTOMLEFT", "width" },
    { "TOPRIGHT", "BOTTOMRIGHT", "width" },
}

local function drawStrips(frame, r, g, b, a)
    if type(frame.CreateTexture) ~= "function" then return nil end
    local drawn = 0
    -- Kept on the frame, so Theme.paintBorder can re-tint the same four rather than
    -- draw four more: a control whose edge follows its state (a greyed press, a
    -- focused field) repaints on every change, and WoW never frees a texture.
    local kept = {}
    for i = 1, #STRIPS do
        local spec = STRIPS[i]
        local ok, strip = pcall(frame.CreateTexture, frame, nil, "BORDER")
        if ok and type(strip) == "table" then
            if type(strip.SetColorTexture) == "function" then
                pcall(strip.SetColorTexture, strip, r, g, b, a)
            end
            if type(strip.SetPoint) == "function" then
                pcall(strip.SetPoint, strip, spec[1], frame, spec[1], 0, 0)
                pcall(strip.SetPoint, strip, spec[2], frame, spec[2], 0, 0)
            end
            local setter = spec[3] == "height" and strip.SetHeight or strip.SetWidth
            if type(setter) == "function" then pcall(setter, strip, BORDER_PIXELS) end
            drawn = drawn + 1
            kept[#kept + 1] = strip
        end
    end
    if drawn == 0 then return nil end
    frame._borderStrips = kept
    return "strips"
end

-- Returns which path was drawn ("backdrop" / "strips") or nil when the frame can do
-- neither: a frame without a border is still a frame.
function Theme.border(frame, token)
    if type(frame) ~= "table" then return nil end
    local r, g, b, a = Theme.color(token or "line.hard")
    if r == nil then return nil end
    if type(frame.SetBackdrop) == "function"
        and type(frame.SetBackdropBorderColor) == "function" then
        local ok = pcall(frame.SetBackdrop, frame, {
            edgeFile = EDGE_TEXTURE, edgeSize = BORDER_PIXELS,
        })
        if ok then
            pcall(frame.SetBackdropBorderColor, frame, r, g, b, a)
            frame._borderPath = "backdrop"
            return "backdrop"
        end
    end
    note(FALLBACK_BORDER)
    local arm = drawStrips(frame, r, g, b, a)
    frame._borderPath = arm
    return arm
end

-- Re-tint a border Theme.border already drew, on whichever path it took, and draw
-- nothing new. `alpha` overrides the token's own (0 puts the edge away while keeping
-- it, for a control whose edge comes and goes with its state). Answers the path
-- repainted, or nil for a frame Theme.border never reached or a token this build
-- does not ship: an unpainted edge is a missing tint, never a raise.
function Theme.paintBorder(frame, token, alpha)
    if type(frame) ~= "table" then return nil end
    local r, g, b, a = Theme.color(token or "line.hard")
    if r == nil then return nil end
    if alpha ~= nil then a = alpha end
    local path = frame._borderPath
    if path == "backdrop" then
        if type(frame.SetBackdropBorderColor) ~= "function" then return nil end
        if not pcall(frame.SetBackdropBorderColor, frame, r, g, b, a) then return nil end
        return path
    end
    local strips = frame._borderStrips
    if path ~= "strips" or type(strips) ~= "table" then return nil end
    for i = 1, #strips do
        local strip = strips[i]
        if type(strip.SetColorTexture) == "function" then
            pcall(strip.SetColorTexture, strip, r, g, b, a)
        end
    end
    return path
end

-- ── Icons ───────────────────────────────────────────────────────────────────
--
-- The client's own paths (the minimap launcher uses the packaged logo). Each path is
-- documented rather than verified (no Lua harness can resolve art), so every call site
-- renders the state glyph where Theme.icon answers nil or the texture fails. Two families,
-- GossipFrame's service icons and Minimap\Tracking's; INV_Misc_Coin_02 (the addon's own
-- `## IconTexture:`) and UI-GoldIcon (Bridge.lua's `coin`) are proven on every flavor.
local ICONS = {
    dashboard  = "Interface\\Icons\\INV_Misc_Coin_02",
    task       = "Interface\\GossipFrame\\ActiveQuestIcon",
    shopping   = "Interface\\GossipFrame\\VendorGossipIcon",
    auctioning = "Interface\\Minimap\\Tracking\\Auctioneer",
    cancel     = "Interface\\GossipFrame\\IncompleteQuestIcon",
    crafting   = "Interface\\GossipFrame\\TrainerGossipIcon",
    mail       = "Interface\\Minimap\\Tracking\\Mailbox",
    vendor     = "Interface\\Minimap\\Tracking\\Repair",
    warehouse  = "Interface\\GossipFrame\\BankerGossipIcon",
    destroy    = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",
    ledger     = "Interface\\GossipFrame\\PetitionGossipIcon",
    settings   = "Interface\\Buttons\\UI-OptionsButton",
    gold       = "Interface\\MoneyFrame\\UI-GoldIcon",
}

function Theme.icon(id)
    if type(id) ~= "string" then return nil end
    return ICONS[id]
end

-- ── The theme broadcast ─────────────────────────────────────────────────────
--
-- ONE CALL, EVERY MOUNTED WIDGET: the Settings section persists a choice and broadcasts it,
-- and every widget that registered here repaints without a /reload:
--   "scale"    fonts are re-dressed through Theme.Reapply, then every listener hears it;
--   "density"  lists following the player's density re-read it and re-pool;
--   "colour"   badges, state views and action bars repaint their state hues.
-- A nil kind is all three. Listeners are held WEAKLY; one that raises costs only its own
-- repaint.
local themeListeners = setmetatable({}, { __mode = "k" })

local THEME_KINDS = { scale = "scale", density = "density", colour = "colour",
    color = "colour" }

function UI.OnThemeChange(listener)
    if type(listener) ~= "table" or type(listener.OnThemeChanged) ~= "function" then
        return false
    end
    themeListeners[listener] = true
    return true
end

function UI.BroadcastThemeChange(kind)
    local normalized = kind ~= nil and THEME_KINDS[kind] or nil
    if kind ~= nil and normalized == nil then return 0 end
    if normalized == nil or normalized == "scale" then Theme.Reapply() end
    local reached = 0
    for listener in pairs(themeListeners) do
        if pcall(listener.OnThemeChanged, listener, normalized) then
            reached = reached + 1
        end
    end
    return reached
end
