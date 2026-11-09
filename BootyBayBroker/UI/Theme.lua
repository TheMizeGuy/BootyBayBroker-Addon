-- UI/Theme.lua — the in-game design system (palette, state register, typography,
-- spacing, row metrics, the pixel grid, borders, icons, glyphs), published as
-- BBB.UI.Theme. It creates no frame, registers no event, reads no price, and touches
-- SavedVariables only through BBB:ProfileTable. State is never carried by hue alone
-- (glyph + colour, ASCII-safe glyphs). The face is the one the addon ships, loaded from
-- its own folder, on the clients whose script that face draws; every other client keeps
-- the face of its own font objects (WoW swaps the font FILE per client locale). Never a
-- client font file literal and never CreateFont (which publishes a named global). Every
-- client call is feature-detected and pcall'd; what degraded is readable through
-- Theme.diagnostics(). Strings resolve at CALL time (this loads before enUS).

local ADDON_NAME, BBB = ...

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
    return nil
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
-- Flat dark, every value stated once as #RRGGBB and converted to WoW's 0..1 triples: a
-- near-black, nearly neutral ladder (window, panel, rowAlt, row, hover, active) in
-- luminance steps a player reads as layers rather than as colours. bg.row and bg.rowAlt
-- are a 1.03:1 step, banding without stripes. CONTRAST IS MEASURED (spec 2026-09-22
-- section 1.1, WCAG 2.1, pinned in test_ui_theme), and two rules follow:
--
--   L1. `text.low` sits at >= 4.5:1 on the four resting grounds only (window, panel,
--       row, rowAlt: 5.87 / 5.52 / 5.19 / 5.37). On bg.hover (4.48) and bg.active
--       (3.50) it is under the floor, so a hovered or selected list row repaints its
--       low cells to `text.mid`, which UI.List does and nothing else needs to.
--   L2. A state WORD takes the state's hue on a panel or window ground only; inside a
--       list row the word is `text.hi` and the glyph alone carries the hue, because a
--       row can be hovered or selected: `danger` is 4.12:1 on bg.hover and 3.22:1 on
--       bg.active — enough for a glyph (3:1), not for small text.
--
-- EVERY GROUND IS OPAQUE, the window's included: the contrast figures assume it, and a
-- translucent window showed the Blizzard frame behind it through every section.
local PALETTE = {
    ["bg.window"]   = { hex = "#101114" },            -- window ground
    ["bg.panel"]    = { hex = "#16181C" },            -- section panels, sidebar
    ["bg.row"]      = { hex = "#1B1E23" },            -- list row, even
    ["bg.rowAlt"]   = { hex = "#181B20" },            -- list row, odd
    -- One step lighter than the row it lifts, and still dark enough that `text.low` on
    -- it stays under 4.5:1, which is what rule L1's repaint is measured against.
    ["bg.hover"]    = { hex = "#262A30" },            -- row hover, nav hover
    ["bg.active"]   = { hex = "#353B45" },            -- selected row, active nav
    ["line.hard"]   = { hex = "#2E333B" },            -- dividers, panel borders
    ["line.soft"]   = { hex = "#22262C" },            -- inner rules, column separators
    -- A CHECK BOX'S EDGE: the box is the control and its edge is all an unticked one
    -- shows, so it is a graphic held to 3:1 (WCAG 1.4.11) on every ground a box stands
    -- on, its own bg.row fill and a hovered row's included; line.hard is 1.32:1 there.
    ["line.control"] = { hex = "#7A7F89" },
    -- THE EDGE OF A SECONDARY OR GHOST PRESS: line.control's hue, translucent. Its
    -- caption is what names it a press; the edge draws its extent, so it is quieter than
    -- a check box's, whose edge is the control.
    ["edge.press"]  = { hex = "#7A7F89", a = 0.6 },
    -- THE EDGE OF A PRIMARY PRESS: the pressed accent.
    ["edge.primary"] = { hex = "#A87C2E" },
    ["text.hi"]     = { hex = "#F2F0EA" },            -- primary text
    ["text.mid"]    = { hex = "#B9B4A8" },            -- secondary text, column headers
    ["text.low"]    = { hex = "#948F85" },            -- metadata, hints (rule L1)
    -- A SCROLLBAR'S THUMB at rest and under the pointer: graphics, held to the graphic
    -- floor on the panel a list stands on (test_ui_theme measures them).
    ["thumb"]       = { hex = "#948F85" },
    ["thumb.hover"] = { hex = "#B9B4A8" },
    ["accent"]      = { hex = "#E8B04B" },            -- BootyBay gold
    ["accent.dim"]  = { hex = "#A87C2E" },            -- pressed accent, accent borders
    ["accent.text"] = { hex = "#1A1509" },            -- text on an accent fill
    -- The danger BUTTON's fill, not the `danger` state hue (a glyph's): text.hi on it is
    -- 5.55:1.
    ["danger.fill"] = { hex = "#A83A34" },
    -- The danger press under the pointer and held down: opaque steps of the same hue, so
    -- the caption keeps the floor in every state where a white veil over the fill did
    -- not. Text.hi caps how light the hover may go, so it lifts by saturation as well as
    -- lightness, which is what makes it read as a change.
    ["danger.hover"] = { hex = "#C6362F" },
    ["danger.press"] = { hex = "#8E302B" },
    -- THE GREYED PRESS, a token pair of its own (rule L1 holds on it). A disabled
    -- primary that kept the accent fill under a text.low caption read as the one
    -- button to press at 1.65:1, the most prominent dead thing on the surface. Every
    -- filled kind steps down to this ground while greyed: text.disabled on it is
    -- 5.01:1, and the ground sits 1.17:1 off the window, a box that recedes.
    ["fill.disabled"] = { hex = "#1E2128" },
    ["text.disabled"] = { hex = "#948F85" },
    -- The greyed primary's edge: the accent slot is still recognisable as the place
    -- the next action lands, at 2.69:1 on the window, without reading as pressable.
    ["accent.muted"] = { hex = "#6E5526" },
    -- WHERE THE PLAYER IS. The selection mark (a tab's underline, a chip's underline,
    -- the current row's leading bar in a dropdown or a list) and the focused input's
    -- edge are both the accent, never the bg.active block a plain secondary button
    -- also wears: 9.66:1 on the window and 5.77:1 on bg.active, a graphic everywhere.
    ["select.mark"] = { hex = "#E8B04B" },
    ["line.focus"]  = { hex = "#E8B04B" },
    -- THE PROGRESS BAR'S TRACK, the share still to read: a graphic at 3.22:1 on the panel
    -- and 3.43:1 on the window; the accent fill stays a 3.5x luminance step off it. The
    -- figure the bar draws is always written beside it.
    ["bar.track"]   = { hex = "#646973" },
    -- The three registers of a tooltip the addon writes itself, drawn on the client's
    -- own tooltip ground: the head in the client's gold, the body in white, and the
    -- reason a control is greyed in the warn state's hue, the same "!" a state line
    -- uses, rather than a hard-coded orange no other surface carried.
    ["tip.head"]    = { hex = "#FFD100" },
    ["tip.body"]    = { hex = "#FFFFFF" },
    ["tip.reason"]  = { hex = "#E0A33E" },
    -- THE SHADOW UNDER A LAYER THAT OPENS OVER THE PAGE (the Dashboard's picker; a
    -- dropdown's list lifts by its ground instead): black at 45 %, drawn right and down
    -- of the layer.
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

-- The host theme in force (Theme.SetHostTheme): its spec, its face and flags, and the
-- palette entries it overrides, each shaped like a PALETTE entry.
local host = { spec = nil, font = nil, flags = nil, overrides = {} }

local function paletteEntry(token)
    if type(token) ~= "string" then return nil end
    return host.overrides[token] or PALETTE[token]
end

-- r, g, b, a for a palette token, or nil for one this build does not ship (a colour is
-- optional at every call site). A host theme's override is read first.
function Theme.color(token)
    local entry = paletteEntry(token)
    if not entry then return nil end
    return entry.r, entry.g, entry.b, entry.a
end

function Theme.hex(token)
    local entry = paletteEntry(token)
    return entry and entry.hex or nil
end

-- ── The host theme ──────────────────────────────────────────────────────────
--
-- Another UI suite's look, taken as token overrides so every surface keeps drawing
-- through the tokens it already reads (UI/HostSkin.lua reads the suite and hands the
-- spec here, then broadcasts). spec = { font = path, fontFlag = "" or "OUTLINE",
-- accent = { r, g, b }, ground = { r, g, b, a } }, each part optional, channels 0..1.
--   accent  becomes accent, select.mark and line.focus; accent.dim, edge.primary and
--           accent.muted are it darkened by the shipped palette's own factors; the
--           text on it is whichever of accent.text and text.hi reads better there.
--   ground  becomes bg.window (its alpha included), and the panel, row, hover,
--           selection and rule tokens climb from it by the shipped ladder's own steps
--           in linear luminance, so the order a player reads as layers is kept.
--   font    replaces the face of every token, its flags following fontFlag.

-- The shipped accent.dim and accent.muted over the shipped accent, per channel.
local ACCENT_DIM, ACCENT_MUTED = 0.72, 0.48
local ACCENT_TEXT_DARK = "#1A1509"
local DERIVED_GROUNDS = { "bg.panel", "bg.row", "bg.rowAlt", "bg.hover", "bg.active",
    "line.hard", "line.soft" }

local function toLinear(c)
    if c <= 0.04045 then return c / 12.92 end
    return ((c + 0.055) / 1.055) ^ 2.4
end

local function toEncoded(l)
    if l <= 0.0031308 then return l * 12.92 end
    return 1.055 * l ^ (1 / 2.4) - 0.055
end

local function luminanceOf(r, g, b)
    return 0.2126 * toLinear(r) + 0.7152 * toLinear(g) + 0.0722 * toLinear(b)
end

local function contrastOf(l1, l2)
    if l1 < l2 then l1, l2 = l2, l1 end
    return (l1 + 0.05) / (l2 + 0.05)
end

-- Each derived token's luminance over the shipped window's, computed once.
local GROUND_STEPS = {}
do
    local window = PALETTE["bg.window"]
    local base = luminanceOf(window.r, window.g, window.b)
    for i = 1, #DERIVED_GROUNDS do
        local entry = PALETTE[DERIVED_GROUNDS[i]]
        GROUND_STEPS[DERIVED_GROUNDS[i]] = luminanceOf(entry.r, entry.g, entry.b) - base
    end
end

local function channel(value)
    local v = tonumber(value)
    if v == nil or v ~= v or v < 0 or v > 1 then return nil end
    return v
end

-- A palette-shaped entry, rounded to 8 bits first so its hex and its triple agree.
local function overrideEntry(r, g, b, a)
    local function byte(c)
        if c < 0 then c = 0 elseif c > 1 then c = 1 end
        return math.floor(c * 255 + 0.5)
    end
    local rb, gb, bb = byte(r), byte(g), byte(b)
    return { hex = ("#%02X%02X%02X"):format(rb, gb, bb), r = rb / 255, g = gb / 255,
        b = bb / 255, a = a or 1 }
end

local function readTriple(value, withAlpha)
    if type(value) ~= "table" then return nil end
    local r, g, b = channel(value[1]), channel(value[2]), channel(value[3])
    if not (r and g and b) then return nil end
    local a = 1
    if withAlpha and value[4] ~= nil then
        a = channel(value[4])
        if a == nil then return nil end
    end
    return { r, g, b, a }
end

-- The text pairs the host's tokens stand in (4.5:1) and the marks (3:1), measured on the
-- palette as it now reads.
local HOST_TEXT_PAIRS = {}
for _, ground in ipairs({ "bg.window", "bg.panel", "bg.row", "bg.rowAlt", "bg.hover",
    "bg.active" }) do
    HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "text.hi", ground, 4.5 }
    HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "text.mid", ground, 4.5 }
    HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "select.mark", ground, 3 }
    HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "line.focus", ground, 3 }
end
for _, ground in ipairs({ "bg.window", "bg.panel", "bg.row", "bg.rowAlt" }) do
    HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "text.low", ground, 4.5 }
end
HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "accent", "bg.window", 4.5 }
HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "accent", "bg.panel", 4.5 }
HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { "accent.text", "accent", 4.5 }

local function tokenLuminance(token)
    local r, g, b = Theme.color(token)
    return luminanceOf(r, g, b)
end

local function hostShortfalls()
    local out = {}
    for i = 1, #HOST_TEXT_PAIRS do
        local pair = HOST_TEXT_PAIRS[i]
        local ratio = contrastOf(tokenLuminance(pair[1]), tokenLuminance(pair[2]))
        if ratio < pair[3] then
            out[#out + 1] = { fg = pair[1], ground = pair[2], ratio = ratio, floor = pair[3] }
        end
    end
    return out
end

-- Install `spec`, or clear the host theme with nil. Answers the pairs that now read under
-- their floor ({ fg, ground, ratio, floor }, empty when every pair clears), so the caller
-- can decline a theme this palette cannot carry; nil for a spec that is not a table,
-- which changes nothing. Repainting is the caller's: UI.BroadcastThemeChange().
function Theme.SetHostTheme(spec)
    if spec ~= nil and type(spec) ~= "table" then return nil end
    host.spec, host.font, host.flags, host.overrides = nil, nil, nil, {}
    if spec == nil then return {} end
    local accent, ground = readTriple(spec.accent, false), readTriple(spec.ground, true)
    local font = (type(spec.font) == "string" and spec.font ~= "") and spec.font or nil
    local flags = spec.fontFlag
    if type(flags) ~= "string" or #flags > 32 or not flags:match("^[A-Z, ]*$") then
        flags = ""
    end
    local overrides = host.overrides
    if accent then
        local r, g, b = accent[1], accent[2], accent[3]
        for _, token in ipairs({ "accent", "select.mark", "line.focus" }) do
            overrides[token] = overrideEntry(r, g, b)
        end
        local dim = overrideEntry(r * ACCENT_DIM, g * ACCENT_DIM, b * ACCENT_DIM)
        overrides["accent.dim"], overrides["edge.primary"] = dim, dim
        overrides["accent.muted"] = overrideEntry(r * ACCENT_MUTED, g * ACCENT_MUTED,
            b * ACCENT_MUTED)
        local lit = luminanceOf(overrides.accent.r, overrides.accent.g, overrides.accent.b)
        local dr, dg, db = fromHex(ACCENT_TEXT_DARK)
        local light = PALETTE["text.hi"]
        local darkRatio = contrastOf(lit, luminanceOf(dr, dg, db))
        local lightRatio = contrastOf(lit, luminanceOf(light.r, light.g, light.b))
        overrides["accent.text"] = darkRatio >= lightRatio
            and overrideEntry(dr, dg, db) or overrideEntry(light.r, light.g, light.b)
    end
    if ground then
        overrides["bg.window"] = overrideEntry(ground[1], ground[2], ground[3], ground[4])
        local lr, lg, lb = toLinear(ground[1]), toLinear(ground[2]), toLinear(ground[3])
        for i = 1, #DERIVED_GROUNDS do
            local token = DERIVED_GROUNDS[i]
            local step = GROUND_STEPS[token]
            overrides[token] = overrideEntry(toEncoded(math.min(1, lr + step)),
                toEncoded(math.min(1, lg + step)), toEncoded(math.min(1, lb + step)))
        end
    end
    host.font, host.flags = font, flags
    host.spec = {
        font = font, fontFlag = flags,
        accent = accent and { accent[1], accent[2], accent[3] } or nil,
        ground = ground and { ground[1], ground[2], ground[3], ground[4] } or nil,
    }
    return hostShortfalls()
end

-- The host theme in force, as installed (a copy), or nil.
function Theme.HostTheme()
    local spec = host.spec
    if spec == nil then return nil end
    return {
        font = spec.font, fontFlag = spec.fontFlag,
        accent = spec.accent and { spec.accent[1], spec.accent[2], spec.accent[3] } or nil,
        ground = spec.ground and { spec.ground[1], spec.ground[2], spec.ground[3],
            spec.ground[4] } or nil,
    }
end

-- ── Ink the palette does not own ────────────────────────────────────────────
--
-- A colour the client hands over (an item quality's), mixed toward white in whole-percent
-- steps until it reads at `floor` (4.5 when nil) on the palette's `ground` as it now
-- reads: a colour already there comes back as it was, and one no mix lifts that far
-- comes back white. The hue stays the client's; only its lightness moves. nil for a
-- ground this build does not ship or a channel that is not a number.
function Theme.liftInk(r, g, b, ground, floor)
    local gr, gg, gb = Theme.color(ground)
    if gr == nil or type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then
        return nil
    end
    local need = tonumber(floor) or 4.5
    local base = luminanceOf(gr, gg, gb)
    for step = 0, 100 do
        local t = step / 100
        local lr, lg, lb = r + (1 - r) * t, g + (1 - g) * t, b + (1 - b) * t
        if contrastOf(luminanceOf(lr, lg, lb), base) >= need then return lr, lg, lb end
    end
    return 1, 1, 1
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

local function buildState(key, mode)
    local entry = STATES[key]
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

-- The descriptors, every state of a colour-vision mode built together on that mode's
-- first read and shared after it: a state read on a bind path (a row emptying to the
-- muted mark) allocates nothing. Callers read a descriptor, never write one.
local stateCache = {}

function Theme.state(id)
    local key = (type(id) == "string" and STATES[id]) and id or UNKNOWN_STATE
    local mode = colorVision()
    local byMode = stateCache[mode]
    if byMode == nil then
        byMode = {}
        for name in pairs(STATES) do byMode[name] = buildState(name, mode) end
        stateCache[mode] = byMode
    end
    return byMode[key]
end

-- ── Typography ──────────────────────────────────────────────────────────────
--
-- Sizes are the type steps. The FACE is the shipped one where the client's script is one
-- it draws, else it is probed off the client's own font objects in order, the object
-- itself the fallback. Two weights of the shipped face: Medium for the title, head and
-- display steps, Regular for body, small and the numeric columns. On the probe ladder
-- the numeric columns read the client's number face. `display` is the headline-figure
-- step (the Dashboard's KPI strip, `numLarge`). head sits two points over body and two
-- under title, so every step is visible; 14 points still fits a 20-unit row.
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
    title = { step = "title", face = TEXT_FACE, weight = "medium",
        objects = { "GameFontNormalLarge", "GameFontNormal" } },
    head  = { step = "head",  face = TEXT_FACE, weight = "medium",
        objects = { "GameFontNormal" } },
    body  = { step = "body",  face = TEXT_FACE, weight = "regular",
        objects = { "GameFontHighlight", "GameFontNormal" } },
    small = { step = "small", face = TEXT_FACE, weight = "regular",
        objects = { "GameFontHighlightSmall", "GameFontHighlight", "GameFontNormal" } },
    num   = { step = "body",  face = NUM_FACE, weight = "regular",
        objects = { "NumberFontNormal", "GameFontNormal" } },
    -- The headline figure at the display step: the same tabular figures as every money
    -- column under it (on the probe ladder the client's number face), one weight
    -- heavier in the shipped face.
    numLarge = { step = "display", face = NUM_FACE, weight = "medium",
        objects = { "NumberFontNormalLarge", "NumberFontNormal", "GameFontNormal" } },
}

-- THE SHIPPED FACE: IBM Plex Sans Condensed (SIL OFL 1.1, Media\Fonts\OFL.txt). It is
-- condensed, so a full-precision money string fits its measured column, and its figures
-- are tabular, so numeric columns align without a second face. Its character set is
-- Latin and Vietnamese only: the locales below take it, and every other client (koKR,
-- zhCN, zhTW, ruRU, anything unknown) keeps the probe ladder, where a Western file would
-- render the names the client supplies as boxes. The path is built from the folder the
-- client loaded this addon from, so a renamed install still finds its own file.
local SHIPPED_FACE_LOCALES = { enUS = true, enGB = true, deDE = true, frFR = true,
    esES = true, esMX = true, ptBR = true, itIT = true }
local SHIPPED_FACES = {}
if type(ADDON_NAME) == "string" and ADDON_NAME ~= "" then
    local folder = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Fonts\\"
    SHIPPED_FACES.medium = folder .. "IBMPlexSansCondensed-Medium.ttf"
    SHIPPED_FACES.regular = folder .. "IBMPlexSansCondensed-Regular.ttf"
end

-- Paths a SetFont answered false for this session: a file the client could not load.
local refusedFaces = {}

-- Read once: a client's locale does not change within a session, and Theme.font runs
-- for every region a broadcast re-dresses.
local cachedLocale = nil
local function clientLocale()
    if cachedLocale ~= nil then return cachedLocale or nil end
    local fn = _G.GetLocale
    local ok, locale = false, nil
    if type(fn) == "function" then ok, locale = pcall(fn) end
    cachedLocale = (ok and type(locale) == "string") and locale or false
    return cachedLocale or nil
end

-- Files this release added are invisible to a client that took the update while it ran
-- (Constants.lua's UpdateAwaitingRestart): a font the client cannot see answers false
-- and falls back on its own, but a texture answers nothing, so the shipped files stand
-- down together until the restart.
local function shippedFilesUnseen()
    local fn = BBB.UpdateAwaitingRestart
    return type(fn) == "function" and fn() ~= nil
end

-- One weight refused means the install is short a file: both weights stand down, so the
-- window never mixes two faces.
local function shippedFace(weight)
    local path = SHIPPED_FACES[weight]
    if path == nil or not SHIPPED_FACE_LOCALES[clientLocale() or ""] then return nil end
    if shippedFilesUnseen() then return nil end
    if refusedFaces[SHIPPED_FACES.medium] or refusedFaces[SHIPPED_FACES.regular] then
        return nil
    end
    return path
end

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
-- `clientFace` true asks for the client's own face whatever the host and the shipped
-- rungs offer: the rung for a string in a script neither of those files carries (a
-- Cyrillic character or realm name on a Western client), which the kit's text sink
-- detects per region (UI/Widgets.lua applyText) and Theme.SetClientFace applies.
function Theme.font(token, clientFace)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    local entry = FONTS[requested]
    local step = entry.step
    local toPixels = uiScale() * clientScale() * physicalRatio()
    while SIZES[step] * toPixels < MIN_LEGIBLE_PIXELS and STEP_UP[step] ~= step do
        step = STEP_UP[step]
    end
    local object, objectName = probeObject(entry.objects)
    local path, face = nil, nil
    if clientFace ~= true then
        if host.font ~= nil and not refusedFaces[host.font] then
            path, face = host.font, "host"
        end
        if path == nil then
            path = shippedFace(entry.weight)
            face = path and "shipped" or nil
        end
    end
    if path == nil then
        path = probePath(entry.face)
        face = path and "client" or nil
    end
    return {
        requested = requested,
        token = step,
        path = path,
        -- Which rung the path came from: "host", "shipped" or "client" (nil with none).
        face = face,
        size = SIZES[step],
        -- CLEARED, deliberately, and it is not "left to the template": SetFont with
        -- an empty flags string REMOVES any outline the face's object carries. That
        -- is the point for the number token on the probe ladder — the client's number
        -- face is outlined ARIALN at 14, and outlined 14-px digits in a 20-px row read
        -- as bold noise — and it is harmless for every other token. A host theme's
        -- flags are the player's own choice in that suite and ride its face alone.
        flags = face == "host" and host.flags or "",
        object = object,
        objectName = objectName,
    }
end

-- ── Fonts follow the settings ───────────────────────────────────────────────
--
-- Every region Theme.applyFont dressed, with its token, in a WEAK-KEYED registry, so one
-- still on screen is re-dressed by Theme.Reapply when the scale moves.
local dressed = setmetatable({}, { __mode = "k" })
-- The regions set in the client's own face for the script of their text, weak-keyed too.
local clientFaced = setmetatable({}, { __mode = "k" })

local applyFont
local reapplying = false

-- Re-run applyFont over every recorded region. Answers how many regions it reached.
function Theme.Reapply()
    local count = 0
    reapplying = true
    for region, token in pairs(dressed) do
        applyFont(region, token, clientFaced[region])
        count = count + 1
    end
    reapplying = false
    return count
end

-- Two arms, in falling order of fidelity: a face path at our size (the shipped face, else
-- the client's own), then the shipped Blizzard object at its own size. Returns which arm
-- was taken ("path" / "object"), or nil when the region has neither setter.
function Theme.applyFont(region, token, clientFace)
    if type(region) ~= "table" then return nil end
    return applyFont(region, token, clientFace == true)
end

-- Re-dress a region Theme.applyFont has dressed, in the client's own face (`on`) or back
-- in the theme's; nil for a region never dressed.
function Theme.SetClientFace(region, on)
    local token = type(region) == "table" and dressed[region] or nil
    if token == nil then return nil end
    return applyFont(region, token, on == true)
end

applyFont = function(region, token, clientFace)
    if type(region.SetFont) == "function" or type(region.SetFontObject) == "function" then
        dressed[region] = token
        clientFaced[region] = clientFace or nil
    end
    local descriptor = Theme.font(token, clientFace)
    local refusedNow = false
    local arm = nil
    if type(region.SetFont) == "function" then
        -- A refused file is skipped by Theme.font from then on, so each pass tries the
        -- next rung down; a raising SetFont goes straight to the object arm.
        for _ = 1, 3 do
            local path = descriptor.path
            if path == nil or refusedFaces[path] then break end
            local ok, accepted = pcall(region.SetFont, region, path,
                descriptor.size, descriptor.flags)
            if not ok then break end
            -- Only an explicit false is a refusal: a client whose SetFont answers
            -- nothing has set the face.
            if accepted ~= false then
                arm = "path"
                break
            end
            refusedFaces[path] = true
            refusedNow = true
            if descriptor.face == "shipped" then note(FALLBACK_FONT) end
            descriptor = Theme.font(token, clientFace)
        end
    end
    if arm ~= nil then
        -- A refusal stands a whole face down, so every region dressed in it before this
        -- one is re-dressed now rather than at the next scale broadcast.
        if refusedNow and not reapplying then Theme.Reapply() end
        return arm
    end
    if descriptor.object and type(region.SetFontObject) == "function" then
        local ok = pcall(region.SetFontObject, region, descriptor.object)
        if ok then
            note(FALLBACK_FONT)
            arm = "object"
        end
    end
    if refusedNow and not reapplying then Theme.Reapply() end
    return arm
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

-- ── The pixel grid ──────────────────────────────────────────────────────────
--
-- One UI unit is (physical rows / 768) x the effective scale in pixels, a fraction on
-- most displays, so a one-unit line covers one row or two depending on where it lands. A hairline is therefore sized in PHYSICAL pixels with the
-- client's pixel snapping turned off on that texture alone: a span exactly one pixel
-- thick contains exactly one pixel centre wherever it falls. Nothing here hooks a shared
-- metatable, so no other addon's or Blizzard's texture changes how it rasterises.

-- A ratio that is not a finite positive number draws as if one unit were one pixel.
local function saneRatio(ratio)
    if type(ratio) ~= "number" or ratio ~= ratio or ratio <= 0 or ratio == math.huge then
        return 1
    end
    return ratio
end

local function effectiveScaleOf(object)
    if type(object) == "table" and type(object.GetEffectiveScale) == "function" then
        local ok, scale = pcall(object.GetEffectiveScale, object)
        if ok then return tonumber(scale) end
    end
    return clientScale()
end

-- Physical pixels per unit of `frame` (UIParent's scale for anything that is not a frame).
function Theme.pixelRatio(frame)
    local scale = effectiveScaleOf(frame)
    if scale == nil then return 1 end
    return saneRatio(physicalRatio() * scale)
end

-- A whole number of pixels, never 0 for a nonzero ask: a hairline that rounded away
-- would be a missing edge rather than a thin one.
local function wholePixels(pixels)
    local v = tonumber(pixels)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return nil end
    if v == 0 then return 0 end
    local n = math.floor(math.abs(v) + 0.5)
    if n < 1 then n = 1 end
    return v < 0 and -n or n
end

-- The unit size `frame` draws as exactly `pixels` physical pixels (1 when omitted).
function Theme.px(frame, pixels)
    local n = wholePixels(pixels == nil and 1 or pixels) or 1
    return n / Theme.pixelRatio(frame)
end

-- `units` moved to the nearest whole physical pixel of `frame`: the window's size and
-- offsets go through this so its outer edges sit on pixel boundaries.
function Theme.snap(frame, units)
    local v = tonumber(units)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then return 0 end
    local ratio = Theme.pixelRatio(frame)
    return (wholePixels(v * ratio) or 0) / ratio
end

-- Every hairline the theme sized, weak-keyed so a texture whose frame is gone drops out.
-- The value names no frame: a value that reached its own key would pin the entry.
local hairlines = setmetatable({}, { __mode = "k" })

local function unsnapped(texture)
    if type(texture.SetSnapToPixelGrid) == "function" then
        pcall(texture.SetSnapToPixelGrid, texture, false)
    end
    if type(texture.SetTexelSnappingBias) == "function" then
        pcall(texture.SetTexelSnappingBias, texture, 0)
    end
end

-- The object whose scale a texture renders at: its own where it reports one, else its
-- frame's.
local function scaleHost(texture)
    if type(texture.GetEffectiveScale) == "function" then return texture end
    if type(texture.GetParent) == "function" then
        local ok, parent = pcall(texture.GetParent, texture)
        if ok then return parent end
    end
    return nil
end

local function sizeHairline(texture, entry)
    local size = Theme.px(scaleHost(texture), entry.pixels)
    local setter = entry.axis == "w" and texture.SetWidth or texture.SetHeight
    if type(setter) ~= "function" or not pcall(setter, texture, size) then return nil end
    return size
end

-- Size a texture made elsewhere to `pixels` physical pixels on `axis` ("h", the default:
-- the height is the hairline; "w": the width is), turn its snapping off and keep it on
-- the grid through every later re-snap. Answers the unit size applied, or nil.
function Theme.SetPixelSize(texture, pixels, axis)
    if type(texture) ~= "table" then return nil end
    local entry = { pixels = wholePixels(pixels == nil and 1 or pixels) or 1,
        axis = axis == "w" and "w" or "h" }
    unsnapped(texture)
    hairlines[texture] = entry
    return sizeHairline(texture, entry)
end

-- Paints, and remembers the token and alpha on the hairline's registry entry (where it
-- has one) so Theme.RepaintHairlines can re-read the palette under a host theme.
local function paintTexture(texture, token, alpha)
    local r, g, b, a = Theme.color(token)
    if r == nil or type(texture.SetColorTexture) ~= "function" then return end
    if alpha ~= nil then a = alpha end
    pcall(texture.SetColorTexture, texture, r, g, b, a)
    local entry = hairlines[texture]
    if entry ~= nil then entry.token, entry.alpha = token, alpha end
end

-- An anchor tuple { point, relativeTo, relativePoint, x, y }: relativeTo defaults to the
-- parent, relativePoint to the point, the offsets to 0.
local function anchorTo(texture, parent, tuple)
    if type(tuple) ~= "table" or type(tuple[1]) ~= "string" then return end
    local relative = tuple[2]
    if relative == nil then relative = parent end
    pcall(texture.SetPoint, texture, tuple[1], relative, tuple[3] or tuple[1],
        tonumber(tuple[4]) or 0, tonumber(tuple[5]) or 0)
end

-- A colour texture on `parent` that is exactly `opts.pixels` physical pixels thick.
-- opts: layer ("BORDER"), sublevel, token ("line.hard"), alpha (the token's own),
-- pixels (1), points (anchor tuples), axis ("h" or "w", which dimension is the line).
-- Answers the texture, or nil where the parent cannot make one.
function Theme.hairline(parent, opts)
    if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function" then return nil end
    if type(opts) ~= "table" then opts = {} end
    local ok, texture = pcall(parent.CreateTexture, parent, nil, opts.layer or "BORDER", nil,
        opts.sublevel)
    if not ok or type(texture) ~= "table" then return nil end
    local points = opts.points
    if type(points) == "table" and type(texture.SetPoint) == "function" then
        for i = 1, #points do anchorTo(texture, parent, points[i]) end
    end
    Theme.SetPixelSize(texture, opts.pixels, opts.axis)
    paintTexture(texture, opts.token or "line.hard", opts.alpha)
    return texture
end

-- Re-size every live hairline to the grid it renders on now. Answers how many it reached.
function Theme.ResnapHairlines()
    local count = 0
    for texture, entry in pairs(hairlines) do
        sizeHairline(texture, entry)
        count = count + 1
    end
    return count
end

-- Re-read every painted hairline's token (a host theme installed or changed while the
-- window is up): the alpha it was last painted with rides along, so an edge put away at
-- zero stays away. Answers how many it repainted.
function Theme.RepaintHairlines()
    local count = 0
    for texture, entry in pairs(hairlines) do
        if entry.token ~= nil then
            paintTexture(texture, entry.token, entry.alpha)
            count = count + 1
        end
    end
    return count
end

-- ── Borders ─────────────────────────────────────────────────────────────────
--
-- WoW has no corner radius, so the border is a one-pixel edge: four hairlines. The top
-- and bottom run the full width and the sides hang between them, so no pixel is painted
-- twice and a translucent edge keeps one alpha all the way round. A frame backdrop is
-- never used: its edge size is in units, which no pixel grid can hold.

local function drawStrips(frame, token)
    -- Kept on the frame, so Theme.paintBorder can re-tint the same four rather than
    -- draw four more: a control whose edge follows its state (a greyed press, a
    -- focused field) repaints on every change, and WoW never frees a texture.
    local kept = {}
    local top = Theme.hairline(frame, { token = token, axis = "h",
        points = { { "TOPLEFT" }, { "TOPRIGHT" } } })
    local bottom = Theme.hairline(frame, { token = token, axis = "h",
        points = { { "BOTTOMLEFT" }, { "BOTTOMRIGHT" } } })
    local left = Theme.hairline(frame, { token = token, axis = "w", points = {
        top and { "TOPLEFT", top, "BOTTOMLEFT" } or { "TOPLEFT" },
        bottom and { "BOTTOMLEFT", bottom, "TOPLEFT" } or { "BOTTOMLEFT" } } })
    local right = Theme.hairline(frame, { token = token, axis = "w", points = {
        top and { "TOPRIGHT", top, "BOTTOMRIGHT" } or { "TOPRIGHT" },
        bottom and { "BOTTOMRIGHT", bottom, "TOPRIGHT" } or { "BOTTOMRIGHT" } } })
    local drawn = { top, bottom, left, right }
    for i = 1, 4 do
        if drawn[i] ~= nil then kept[#kept + 1] = drawn[i] end
    end
    if #kept == 0 then return nil end
    frame._borderStrips = kept
    return "strips"
end

-- Returns "strips", or nil when the frame cannot make a texture: a frame without a
-- border is still a frame.
function Theme.border(frame, token)
    if type(frame) ~= "table" then return nil end
    token = token or "line.hard"
    if Theme.color(token) == nil then return nil end
    local arm = drawStrips(frame, token)
    frame._borderPath = arm
    return arm
end

-- Re-tint a border Theme.border already drew, and draw nothing new. `alpha` overrides
-- the token's own (0 puts the edge away while keeping it, for a control whose edge
-- comes and goes with its state). Answers the path repainted, or nil for a frame
-- Theme.border never reached or a token this build does not ship: an unpainted edge is
-- a missing tint, never a raise.
function Theme.paintBorder(frame, token, alpha)
    if type(frame) ~= "table" then return nil end
    local r, g, b, a = Theme.color(token or "line.hard")
    if r == nil then return nil end
    if alpha ~= nil then a = alpha end
    local path = frame._borderPath
    local strips = frame._borderStrips
    if path ~= "strips" or type(strips) ~= "table" then return nil end
    for i = 1, #strips do
        local strip = strips[i]
        if type(strip.SetColorTexture) == "function" then
            pcall(strip.SetColorTexture, strip, r, g, b, a)
            local entry = hairlines[strip]
            if entry ~= nil then entry.token, entry.alpha = token or "line.hard", alpha end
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
-- `## IconTexture:`) and UI-GoldIcon (Bridge.lua's `coin`) are proven on every flavor, and
-- the Market's spyglass is one of the item icons every client ships.
local ICONS = {
    dashboard  = "Interface\\Icons\\INV_Misc_Coin_02",
    task       = "Interface\\GossipFrame\\ActiveQuestIcon",
    shopping   = "Interface\\GossipFrame\\VendorGossipIcon",
    auctioning = "Interface\\Minimap\\Tracking\\Auctioneer",
    cancel     = "Interface\\GossipFrame\\IncompleteQuestIcon",
    market     = "Interface\\Icons\\INV_Misc_Spyglass_02",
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

-- ── Glyphs ──────────────────────────────────────────────────────────────────
--
-- One shipped 128x128 atlas, Media\Glyphs.tga, drawn by scripts/make-glyph-atlas.mjs:
-- sixteen white glyphs on transparent in a 4x4 grid of 32-texel cells (a mark is scaled
-- down to its size, never up), tinted by the caller with
-- SetVertexColor. The order is the generator's (test_ui_theme reads it there). The path
-- is built from the addon's own folder like the shipped face's, and a caller keeps its
-- text fallback wherever this answers nil or the texture fails.
local GLYPH_ORDER = {
    "close", "menu", "chevronDown", "chevronUp",
    "chevronLeft", "chevronRight", "plus", "minus",
    "check", "search", "info", "warn",
    "external", "sortDown", "sortUp", "grip",
}
local GLYPH_COLUMNS = 4
local GLYPH_INDEX = {}
for i = 1, #GLYPH_ORDER do GLYPH_INDEX[GLYPH_ORDER[i]] = i - 1 end
local GLYPH_PATH = (type(ADDON_NAME) == "string" and ADDON_NAME ~= "")
    and ("Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Glyphs") or nil

-- The names, as a copy: a caller that edits it cannot move a cell.
Theme.GLYPH_NAMES = {}
for i = 1, #GLYPH_ORDER do Theme.GLYPH_NAMES[i] = GLYPH_ORDER[i] end

-- { path, left, right, top, bottom } for one glyph (SetTexture(path) then
-- SetTexCoord(left, right, top, bottom)), or nil for a name the atlas does not carry.
-- Built once per name and shared: a mark changing glyph on a bind path allocates nothing.
local glyphCache = {}

function Theme.glyph(name)
    local index = type(name) == "string" and GLYPH_INDEX[name] or nil
    if index == nil or GLYPH_PATH == nil or shippedFilesUnseen() then return nil end
    local cached = glyphCache[name]
    if cached ~= nil then return cached end
    local column = index % GLYPH_COLUMNS
    local row = (index - column) / GLYPH_COLUMNS
    cached = {
        path = GLYPH_PATH,
        left = column / GLYPH_COLUMNS, right = (column + 1) / GLYPH_COLUMNS,
        top = row / GLYPH_COLUMNS, bottom = (row + 1) / GLYPH_COLUMNS,
    }
    glyphCache[name] = cached
    return cached
end

-- ── The theme broadcast ─────────────────────────────────────────────────────
--
-- ONE CALL, EVERY MOUNTED WIDGET: the Settings section persists a choice and broadcasts it,
-- and every widget that registered here repaints without a /reload:
--   "scale"    fonts are re-dressed through Theme.Reapply and every hairline re-snapped
--              through Theme.ResnapHairlines, then every listener hears it;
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
    if normalized == nil or normalized == "scale" then
        Theme.Reapply()
        Theme.ResnapHairlines()
    end
    if normalized == nil or normalized == "colour" then Theme.RepaintHairlines() end
    local reached = 0
    for listener in pairs(themeListeners) do
        if pcall(listener.OnThemeChanged, listener, normalized) then
            reached = reached + 1
        end
    end
    return reached
end
