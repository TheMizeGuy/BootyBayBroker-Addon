-- UI/Theme.lua — the in-game design system (palette, named surfaces, state register,
-- typography, spacing, row metrics, the pixel grid, borders, icons, glyphs), published as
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

-- A degraded arm another kit file took (UI/Material.lua's flat ones). Such a key has no
-- sentence: a surface drawn flat is the look every earlier release had, which is no
-- difference worth a line in Settings.
function Theme.note(key)
    if type(key) == "string" and key ~= "" then note(key) end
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

-- The recorded notes, each resolved to the string a player reads AT READ TIME (nil for a
-- note with no sentence). A translation installed after this file loaded — which is
-- every translation, since the locale files load after it — must still be seen.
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
-- Dark and nearly neutral, every value stated once as #RRGGBB and converted to WoW's 0..1
-- triples. SURFACES SEPARATE BY TONE AND BY LIGHT, so the grounds are a ladder a player
-- reads as depth:
--
--   bg.well < bg.field < bg.row < bg.window < bg.chrome = bg.panel < bg.card < bg.hover
--   < bg.active
--
-- (the field a step over the well and a step under the window it is set in)
--
-- A well is sunk under the window and a card stands over the panel; a list's rows are the
-- well's own floor (bg.rowAlt) and its stripe (bg.row); a field is an inset of the well's
-- family a step lighter than it, so a slot to type in beside a press reads as sunk next
-- to raised and never as a hole. The tonal steps are as wide as the range allows: above
-- it bg.card is held where the danger word still reads on it and bg.active where a state
-- glyph does, so the rest of the depth is light (UI/Material.lua: lips, shades, a dark
-- brow over a sunk edge, a lit foot under it, the shadow a card drops). A press plate
-- (plate.*) stands outside the ladder, about twice the luminance of the ground it is on.
-- CONTRAST IS MEASURED (WCAG 2.1, pinned in test_ui_theme), and two rules follow:
--
--   L1. `text.low` clears the text floor on the resting grounds only (well, window,
--       chrome, panel, card, the two row grounds, a tab). On bg.hover and bg.active it is
--       under it, so a hovered or selected list row repaints its low cells to `text.mid`,
--       which UI.List does and nothing else needs to.
--   L2. A state WORD takes the state's hue on a resting surface (window, chrome, panel,
--       card) only; inside a list row the word is `text.hi` and the glyph alone carries
--       the hue, because a row can be hovered or selected and the hue clears only the
--       graphic floor there.
--
-- EVERY GROUND IS OPAQUE, the window's included: the contrast figures assume it, and a
-- translucent window showed the Blizzard frame behind it through every section. The
-- translucent tokens are light and shade laid OVER a ground (lip, foot, shade, sheen,
-- wash, grain, the shadows, a press's edge); nothing is ever drawn on one.
local PALETTE = {
    ["bg.well"]     = { hex = "#111216" },            -- lists, tables, state views: sunk
    ["bg.field"]    = { hex = "#16171B" },            -- fields, troughs: a lighter inset
    ["bg.window"]   = { hex = "#1C1D20" },            -- window ground
    ["bg.chrome"]   = { hex = "#24252A" },            -- title bar, sidebar, footer
    ["bg.panel"]    = { hex = "#24252A" },            -- section panels
    -- THE GROUND INSIDE A CLIENT'S FRAME (a dock's): the panel's step, a shade under it, in
    -- the hue of the frame's own art, so the body reads as that frame's: the stone the
    -- client lays under its bronze and gold frames, and the panel's own cool hue inside
    -- grey steel. The shade is what keeps every ink at the text floor under the grain's
    -- brightest speck.
    ["bg.stone"]    = { hex = "#26221E" },
    ["bg.slate"]    = { hex = "#222328" },
    ["bg.card"]     = { hex = "#2A2D32" },            -- tiles, cards, floating layers: raised
    ["bg.rowAlt"]   = { hex = "#111216" },            -- list row, odd: the well's floor
    ["bg.row"]      = { hex = "#18191E" },            -- list row, even: the stripe
    -- Still dark enough that `text.low` on it stays under the text floor, which is what
    -- rule L1's repaint is measured against.
    ["bg.hover"]    = { hex = "#313439" },            -- row hover, nav hover
    ["bg.active"]   = { hex = "#3A3D44" },            -- selected row, active nav
    ["line.hard"]   = { hex = "#42464D" },            -- dividers, a floating layer's edge
    ["line.soft"]   = { hex = "#34373D" },            -- inner rules, column separators
    -- A CHECK BOX'S EDGE: the box is the control and its edge is all an unticked one
    -- shows, so it is a graphic held to the graphic floor on every ground a box stands
    -- on, a hovered row's included.
    ["line.control"] = { hex = "#7A7F89" },
    -- THE EDGE OF A SECONDARY OR GHOST PRESS drawn flat: line.control's hue, translucent.
    -- Its caption is what names it a press; the edge draws its extent.
    ["edge.press"]  = { hex = "#7A7F89", a = 0.6 },
    -- THE EDGE OF A PRIMARY PRESS drawn flat: the pressed accent.
    ["edge.primary"] = { hex = "#A87C2E" },
    -- The window's outline against the game world, and the dim gold line inside its top.
    ["edge.window"] = { hex = "#050506" },
    ["rim"]         = { hex = "#84642B" },
    ["text.hi"]     = { hex = "#F2F0EA" },            -- values, primary text
    ["text.mid"]    = { hex = "#B9B4A8" },            -- secondary text, column captions
    ["text.low"]    = { hex = "#9B968C" },            -- metadata, hints (rule L1)
    -- THE HEADING REGISTER: card and pane titles, group headings, the sorted column's
    -- caption, an empty state's title. A warm gold quieter than the accent, so a heading
    -- is told from a value by hue and never mistaken for a press.
    ["text.head"]   = { hex = "#D9B872" },
    -- The shadow every dressed string casts (Theme.applyFont), as each client font has.
    ["text.shadow"] = { hex = "#000000" },
    -- A SCROLLBAR'S THUMB at rest, under the pointer and held: graphics, held to the
    -- graphic floor on every ground a list stands on.
    ["thumb"]       = { hex = "#9B968C" },
    ["thumb.hover"] = { hex = "#B9B4A8" },
    ["thumb.drag"]  = { hex = "#DAD6CC" },
    ["accent"]      = { hex = "#E8B04B" },            -- BootyBay gold: marks and words
    ["accent.dim"]  = { hex = "#A87C2E" },            -- pressed accent, accent borders
    ["accent.text"] = { hex = "#1A1509" },            -- text on an accent fill
    -- THE PRESS PLATES. A plate is named by its tone, not by an outline: the primary a
    -- gold a shade deeper than the accent mark, which it rises to under the pointer; the
    -- secondary a neutral; each darker held. A ghost rests on a faint plate, far quieter
    -- than the secondary's, and takes a full one under the pointer. The danger plate is
    -- danger.fill, .hover and .press below; a greyed one is fill.disabled.
    ["plate.primary"]         = { hex = "#D9A23E" },
    ["plate.primary.hover"]   = { hex = "#E8B04B" },
    ["plate.primary.press"]   = { hex = "#A87C2E" },
    ["plate.secondary"]       = { hex = "#4C4F55" },
    ["plate.secondary.hover"] = { hex = "#585B62" },
    ["plate.secondary.press"] = { hex = "#3E4146" },
    ["plate.ghost"]           = { hex = "#36393E" },
    ["plate.ghost.hover"]     = { hex = "#40434A" },
    ["plate.ghost.press"]     = { hex = "#2D3035" },
    -- A TAB that is not the chosen one: sunk a step under the window at rest, lifted a
    -- step over it under the pointer. The chosen tab takes the tone of the surface it
    -- opens into.
    ["tab"]         = { hex = "#141519" },
    ["tab.hover"]   = { hex = "#212327" },
    -- The danger BUTTON's fill, not the `danger` state hue (a glyph's).
    ["danger.fill"] = { hex = "#A83A34" },
    -- The danger press under the pointer and held down: opaque steps of the same hue, so
    -- the caption keeps the floor in every state where a white veil over the fill did
    -- not. Text.hi caps how light the hover may go; it stands near that cap, so the step
    -- reads in lightness to a player who cannot see its added saturation.
    ["danger.hover"] = { hex = "#C7392C" },
    ["danger.press"] = { hex = "#8E302B" },
    -- THE GREYED PRESS, a token pair of its own (rule L1 holds on it). A disabled
    -- primary that kept the accent fill under a text.low caption read as the one
    -- button to press, the most prominent dead thing on the surface. Every filled kind
    -- steps down to this ground while greyed: still a plate, a step over a card and the
    -- panel, because one darker than what it stands on reads as an empty field.
    ["fill.disabled"] = { hex = "#33363B" },
    ["text.disabled"] = { hex = "#A39E94" },
    -- The greyed primary's edge: the accent slot is still recognisable as the place
    -- the next action lands, without reading as pressable.
    ["accent.muted"] = { hex = "#6E5526" },
    -- WHERE THE PLAYER IS. The selection mark (a tab's line, the current row's leading
    -- bar in a dropdown or a list) and the focused input's edge are both the accent: a
    -- graphic on every ground, the selected one included.
    ["select.mark"] = { hex = "#E8B04B" },
    ["line.focus"]  = { hex = "#E8B04B" },
    ["mark.bag"]    = { hex = "#FFFFFF" },            -- the bag highlight's ring
    -- THE PROGRESS BAR'S TRACK, the share still to read: a quiet groove a step off every
    -- ground a bar stands on, dark enough that the accent fill is a graphic against it
    -- and a bar with nothing read looks empty. The figure the bar draws is always
    -- written beside it.
    ["bar.track"]   = { hex = "#383B41" },
    -- The track's rim, the one-pixel line round it: what shows a bar with nothing read is
    -- there, so a graphic on every ground a bar stands on.
    ["bar.rim"]     = { hex = "#757A83" },
    -- The registers of a tooltip the addon writes itself, drawn on the client's own
    -- tooltip ground: the head in the client's gold, the body in white, a warning on a
    -- live control in the warn state's hue (the same "!" a state line uses), and the
    -- reason a control is greyed or refused in the client's own red, as its error line.
    ["tip.head"]    = { hex = "#FFD100" },
    ["tip.body"]    = { hex = "#FFFFFF" },
    ["tip.reason"]  = { hex = "#E0A33E" },
    ["tip.refusal"] = { hex = "#FF2020" },
    -- LIGHT AND SHADE (UI/Material.lua draws them), from above. The lip is the light a
    -- raised surface catches along its top, added to whatever it lies on, stronger on the
    -- gold plate where a faint one would not show, and the base the shade along its foot;
    -- the brow is the dark line over a sunk surface's top edge and the foot the light on
    -- the rim under it. The shade falls inside a sunk surface from its top (shade.side from
    -- its left), and shadow.drop under a raised one onto what it stands on. The sheen and
    -- the wash are added light, the wash under the pointer and, in the accent, on the
    -- chosen row. A LIST'S ROW HAS A PAIR OF ITS OWN: wash.row is stronger than the plain
    -- wash, which on a well lifts a floor row only as far as the stripe beside it, and
    -- wash.row.select is quieter than the plain selection; the ink a row carries is lifted
    -- against the lightest ground the two make together (Theme.rowLightest).
    ["lip"]         = { hex = "#FFFFFF", a = 0.14 },
    ["lip.accent"]  = { hex = "#FFFFFF", a = 0.40 },
    ["lip.chrome"]  = { hex = "#FFFFFF", a = 0.06 },
    ["base"]        = { hex = "#000000", a = 0.35 },
    ["brow"]        = { hex = "#000000", a = 0.70 },
    ["foot"]        = { hex = "#FFFFFF", a = 0.12 },
    ["shade"]       = { hex = "#000000", a = 0.55 },
    ["shade.side"]  = { hex = "#000000", a = 0.40 },
    ["shade.field"] = { hex = "#000000", a = 0.35 },
    ["shadow.drop"] = { hex = "#000000", a = 0.40 },
    -- THE HOST'S BEVEL: what the client's own inset bevel is darkened by round the ground
    -- a dock stands on inside a client's frame, so its lit edge stays quieter than that
    -- frame's own.
    ["tint.host"]   = { hex = "#B3B3B3" },
    -- The window's frame, lit from above: its top band catches the light, its foot does not.
    ["bevel.lit"]   = { hex = "#41444B" },
    ["bevel.shade"] = { hex = "#141518" },
    ["sheen"]       = { hex = "#FFFFFF", a = 0.04 },
    ["wash"]        = { hex = "#FFFFFF", a = 0.07 },
    ["wash.row"]    = { hex = "#FFFFFF", a = 0.105 },
    ["wash.select"] = { hex = "#E8B04B", a = 0.18 },
    ["wash.row.select"] = { hex = "#E8B04B", a = 0.10 },
    ["grain"]      = { hex = "#FFFFFF", a = 0.055 },
    ["grain.well"] = { hex = "#FFFFFF", a = 0.045 },
    -- THE FLAT SHADOW under a layer that opens over the page, drawn right and down of
    -- it, and the tint of the soft one a floating surface casts all round.
    ["shadow"]      = { hex = "#000000", a = 0.45 },
    ["shadow.cast"] = { hex = "#000000", a = 0.70 },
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

-- The refusal is the client's own red (RED_FONT_COLOR, from its colour table) where the
-- client publishes one; its hex is restated so the triple and the hex still agree.
do
    local red, entry = _G.RED_FONT_COLOR, PALETTE["tip.refusal"]
    if type(red) == "table" and type(red.r) == "number" and type(red.g) == "number"
        and type(red.b) == "number" then
        local function byte(c) return math.floor(math.max(0, math.min(1, c)) * 255 + 0.5) end
        entry.hex = ("#%02X%02X%02X"):format(byte(red.r), byte(red.g), byte(red.b))
        entry.r, entry.g, entry.b = fromHex(entry.hex)
    end
end

-- The host theme in force (Theme.SetHostTheme): its spec, its face and flags, and the
-- palette entries it overrides, each shaped like a PALETTE entry.
local host = { spec = nil, font = nil, flags = nil, overrides = {} }
-- Whether a host face sets text too wide to wear (the typography below measures it).
local hostFaceTooWide

local function paletteEntry(token)
    if type(token) ~= "string" then return nil end
    return host.overrides[token] or PALETTE[token]
end

-- ── Hue scopes ──────────────────────────────────────────────────────────────
--
-- A HUE SCOPE is a frame of ours standing inside a client frame whose art is of another
-- hue than the palette's cool slate (the auction pane's well inside WoW Forever's bronze):
-- what is drawn under it, at any depth, wears that hue's twins of the grounds, the lines
-- and the neutral plates. Each twin stands at its slate token's own luminance, so every
-- contrast and every step of depth reads as it does on the slate and only the hue moves:
-- to the stone the client lays under its frames (OKLCH hue 70, the slate's own chroma
-- times 0.85, then the 8-bit neighbour nearest the luminance with red over green over
-- blue). Inks, the accent, the state hues, the gold plate, light and shade have no twin.
-- The press edge is the bronze the client's own controls are ringed with on that frame,
-- translucent so it follows the plate's state. A host theme's override wins over a twin.
local HUES = {
    stone = {
        ["bg.well"] = { hex = "#131210" }, ["bg.rowAlt"] = { hex = "#131210" },
        ["bg.field"] = { hex = "#181715" }, ["bg.row"] = { hex = "#1B1915" },
        ["bg.window"] = { hex = "#1E1D1A" }, ["bg.chrome"] = { hex = "#272521" },
        ["bg.panel"] = { hex = "#272521" }, ["bg.card"] = { hex = "#312C27" },
        ["bg.hover"] = { hex = "#38332E" }, ["bg.active"] = { hex = "#423C36" },
        ["line.hard"] = { hex = "#4A453F" }, ["line.soft"] = { hex = "#3B3632" },
        ["line.control"] = { hex = "#847E75" }, ["bar.rim"] = { hex = "#7E7973" },
        ["bar.track"] = { hex = "#3F3A36" }, ["fill.disabled"] = { hex = "#3A3530" },
        ["plate.secondary"] = { hex = "#534E4A" },
        ["plate.secondary.hover"] = { hex = "#605A54" },
        ["plate.secondary.press"] = { hex = "#45403B" },
        ["plate.ghost"] = { hex = "#3D3833" }, ["plate.ghost.hover"] = { hex = "#48423C" },
        ["plate.ghost.press"] = { hex = "#342F2A" },
        ["tab"] = { hex = "#161513" }, ["tab.hover"] = { hex = "#24231F" },
        ["edge.press"] = { hex = "#B08850", a = 0.6 },
    },
}
-- Every token some hue twins, and the scopes in force: `frames` the scope frames by hue,
-- `at` each region's resolved hue (false for none) stamped with the generation `seen`
-- it was read in; the generation moves whenever a scope or a tree's place may have
-- changed. `painted` is the hue each moved tree was last drawn in (Theme.Rescope).
local hueScope = {
    twinned = {}, count = 0, generation = 0,
    frames = setmetatable({}, { __mode = "k" }),
    at = setmetatable({}, { __mode = "k" }),
    seen = setmetatable({}, { __mode = "k" }),
    painted = setmetatable({}, { __mode = "k" }),
}
for _, twins in pairs(HUES) do
    for token, entry in pairs(twins) do
        entry.r, entry.g, entry.b = fromHex(entry.hex)
        entry.a = entry.a or 1
        hueScope.twinned[token] = true
    end
end

function hueScope.parent(object)
    local get = type(object) == "table" and object.GetParent or nil
    if type(get) ~= "function" then return nil end
    local ok, parent = pcall(get, object)
    if ok and type(parent) == "table" then return parent end
    return nil
end

-- The hue `region` is drawn in, or false: the nearest scope up its parents, each step
-- read once a generation, so a repaint of anything already read walks nothing.
function hueScope.of(region, depth)
    if hueScope.seen[region] == hueScope.generation then return hueScope.at[region] end
    local hue = hueScope.frames[region]
    if hue == nil then
        local parent = depth < 64 and hueScope.parent(region) or nil
        hue = parent ~= nil and hueScope.of(parent, depth + 1) or false
    end
    hueScope.at[region], hueScope.seen[region] = hue, hueScope.generation
    return hue
end

-- The same answer read fresh, for a tree that may just have moved.
function hueScope.walk(region)
    local node, depth = region, 0
    while node ~= nil and depth < 64 do
        local hue = hueScope.frames[node]
        if hue ~= nil then return hue end
        node, depth = hueScope.parent(node), depth + 1
    end
    return false
end

-- Make `frame` a scope of `hue` ("stone"), or no scope (nil, or a hue with no twins, so a
-- frame whose host is already the slate's hue costs nothing). Set before anything is drawn
-- under it, or follow with Theme.Rescope. Answers whether that changed anything.
function Theme.SetHueScope(frame, hue)
    if type(frame) ~= "table" then return false end
    if HUES[hue] == nil then hue = nil end
    local was = hueScope.frames[frame]
    if was == hue then return false end
    if was == nil then
        hueScope.count = hueScope.count + 1
    elseif hue == nil then
        hueScope.count = hueScope.count - 1
    end
    hueScope.frames[frame] = hue
    hueScope.generation = hueScope.generation + 1
    return true
end

-- The hue `region` is drawn in ("stone"), or nil outside every scope.
function Theme.hueOf(region)
    if hueScope.count == 0 or type(region) ~= "table" then return nil end
    return hueScope.of(region, 0) or nil
end

-- r, g, b, a for a palette token, or nil for one this build does not ship (a colour is
-- optional at every call site). A host theme's override is read first; then, for a token
-- painted on `region` (a texture or a frame) under a hue scope, that hue's twin.
function Theme.color(token, region)
    local entry = paletteEntry(token)
    if not entry then return nil end
    if region ~= nil and hueScope.count > 0 and hueScope.twinned[token]
        and host.overrides[token] == nil and type(region) == "table" then
        local hue = hueScope.of(region, 0)
        local twin = hue and HUES[hue][token]
        if twin then entry = twin end
    end
    return entry.r, entry.g, entry.b, entry.a
end

function Theme.hex(token)
    local entry = paletteEntry(token)
    return entry and entry.hex or nil
end

-- ── Named surfaces ──────────────────────────────────────────────────────────
--
-- THE LOOK IS TUNED HERE: one recipe per surface, read by UI.Material.surface, each field
-- a token or a measure and never a colour.
--   ground    the fill's token
--   radius    corner radius in units: 0 (square), 2, 3 or 4
--   corners   which corners are round ("top" for a tab); all of them when absent
--   lit       how far the fill darkens from its top to its foot (0..1), light from above;
--             a greyed plate is unlit, so its whole face holds its step over the ground
--   lift      how far its top is lifted toward white (0..1), the other half of that light
--   lip       the light along the top edge of a raised surface
--   base      the shade along its foot, inside the bottom edge
--   drop      the shadow it drops on what it stands on, under its bottom edge
--             (dropDepth units deep, 4)
--   brow      the dark line just over a sunk surface's top edge
--   foot      the light a sunk surface throws on the rim just under its bottom edge
--   shade     the shade falling inside a sunk surface from its top (shadeDepth units, 6)
--   side      the shade falling inside it from its left (sideDepth units, 4)
--   edge      a visible outline: a floating layer's, the window's, a ringed press's
--   lipInset  whole pixels the lip and the base stand in from the edge, inside a ring
--   bevel     a square frame's thickness inside its edge, its top band in this token,
--             its foot in bevelFoot, bevelUnits deep (2): the window's
--   rim       the line inside the window's top edge
--   shadow    the soft shadow a floating surface casts
--   grain     the faint texture over a large ground
--   ring      a ring a state lights (a focused field's)
--   hidden    the fill and its light put away (a quiet press at rest)
--   ink       the token a caption on this surface wears
--   inkPlain  that caption casts no shadow: dark ink on a light plate
--   flatEdge  the outline the surface wears where the shipped art cannot draw, as every
--             surface did before it had a material
--   states    per state, the fields that differ; a field set false is put away
--   quiet     the fields that differ at rest on a surface built quiet
local MATERIALS = {
    window = { ground = "bg.window", radius = 0, edge = "edge.window", rim = "rim",
        bevel = "bevel.lit", bevelFoot = "bevel.shade", bevelUnits = 2,
        shadow = "shadow.cast", grain = "grain" },
    chrome = { ground = "bg.chrome", radius = 0, lit = 0.16, lip = "lip.chrome" },
    -- The chrome in the host frame's hue: the ground of a dock inside a client's frame.
    stone = { ground = "bg.stone", radius = 0, lit = 0.16, lip = "lip.chrome" },
    slate = { ground = "bg.slate", radius = 0, lit = 0.16, lip = "lip.chrome" },
    well = { ground = "bg.well", radius = 4, shade = "shade", shadeDepth = 12,
        side = "shade.side", sideDepth = 6, brow = "brow", foot = "foot", grain = "grain.well",
        flatEdge = "line.hard" },
    -- Its depth is its foot's: a top lifted further puts text.low under 4.5:1 there.
    card = { ground = "bg.card", radius = 4, lit = 0.14, lift = 0.01, lip = "lip",
        base = "base", drop = "shadow.drop", dropDepth = 5, flatEdge = "line.hard" },
    -- A card's band flush with a pane's foot (an action bar): the card's light, and no
    -- shadow to fall past the pane.
    band = { ground = "bg.card", radius = 4, lit = 0.14, lift = 0.01, lip = "lip",
        base = "base", flatEdge = "line.hard" },
    overlay = { ground = "bg.card", radius = 4, lit = 0.08, lip = "lip", edge = "line.hard",
        shadow = "shadow.cast", flatEdge = "line.hard" },
    field = { ground = "bg.field", radius = 3, shade = "shade.field", shadeDepth = 5,
        brow = "brow", foot = "foot", flatEdge = "line.hard", ink = "text.hi", states = {
            focus = { ring = "line.focus", flatEdge = "line.focus" },
            -- Level with a panel: a field that takes no typing is no slot.
            disabled = { ground = "bg.panel", foot = false, brow = false, shade = false,
                flatEdge = "line.soft", ink = "text.disabled" },
        } },
    -- A press's bevel is all inside it, light along its top and shade along its foot, so
    -- a press set against a pane's edge never throws light or shade past it; held, it
    -- loses its lit top.
    ["plate.primary"] = { ground = "plate.primary", radius = 3, lit = 0.22, lift = 0.10,
        lip = "lip.accent", base = "base", flatEdge = "edge.primary", ink = "accent.text",
        inkPlain = true, states = {
            hover = { ground = "plate.primary.hover" },
            -- Held, level: its gradient would take the dark caption under 4.5:1.
            press = { ground = "plate.primary.press", lip = false, lift = 0, lit = 0 },
            disabled = { ground = "fill.disabled", lit = 0, lift = 0, lip = "lip",
                flatEdge = "accent.muted", ink = "text.disabled", inkPlain = false },
        } },
    ["plate.secondary"] = { ground = "plate.secondary", radius = 3, lit = 0.22, lift = 0.08,
        lip = "lip", base = "base", flatEdge = "edge.press", ink = "text.hi", states = {
            hover = { ground = "plate.secondary.hover" },
            press = { ground = "plate.secondary.press", lip = false, lift = 0 },
            disabled = { ground = "fill.disabled", lit = 0, lift = 0, flatEdge = "line.hard",
                ink = "text.disabled" },
        } },
    ["plate.danger"] = { ground = "danger.fill", radius = 3, lit = 0.22, lift = 0.08,
        lip = "lip", base = "base", flatEdge = "line.hard", ink = "text.hi", states = {
            hover = { ground = "danger.hover" },
            press = { ground = "danger.press", lip = false, lift = 0 },
            disabled = { ground = "fill.disabled", lit = 0, lift = 0, ink = "text.disabled" },
        } },
    -- Quiet, a glyph-only chrome press: no plate until the pointer finds it.
    ["plate.ghost"] = { ground = "plate.ghost", radius = 3, flatEdge = "edge.press",
        ink = "text.hi", quiet = { hidden = true, ink = "text.mid" }, states = {
            hover = { ground = "plate.ghost.hover", lip = "lip", base = "base" },
            press = { ground = "plate.ghost.press" },
            disabled = { ground = "fill.disabled", flatEdge = "line.soft",
                ink = "text.disabled" },
        } },
    tab = { ground = "tab", radius = 3, corners = "top", lit = 0.12, ink = "text.low",
        states = {
            hover = { ground = "tab.hover", ink = "text.mid" },
            -- Unlit, so its foot is the panel it opens into.
            selected = { ground = "bg.panel", lit = 0, lip = "lip", ink = "text.hi" },
        } },
    track = { ground = "bg.field", radius = 4, shade = "shade.field", shadeDepth = 5,
        brow = "brow", foot = "foot" },
    thumb = { ground = "thumb", radius = 3, lit = 0.18, states = {
        hover = { ground = "thumb.hover" },
        drag = { ground = "thumb.drag" },
    } },
}

-- The names, as a copy: a caller that edits it cannot remove a surface.
Theme.MATERIAL_NAMES = {}
for name in pairs(MATERIALS) do Theme.MATERIAL_NAMES[#Theme.MATERIAL_NAMES + 1] = name end
table.sort(Theme.MATERIAL_NAMES)

-- THE RECIPES A HUE SCOPE CHANGES, each the shipped recipe with these fields over it (a
-- state's fields over that state's). On the stone every filled press and the ghost under
-- the pointer is ringed, as the client rings its own controls on that frame: a bronze
-- edge on the neutral plates and the danger one, the pressed accent on the gold one,
-- their greyed edges while greyed, the lip and base one pixel in so the ring keeps them.
-- An action band is the foot of the page, as the frame's own foot strip is: the page's
-- tone, unlit, told from it by the light along its top and the shade along its foot.
local HUE_RECIPES = { stone = {
    band = { ground = "bg.panel", lit = 0, lift = 0 },
    ["plate.primary"] = { edge = "edge.primary", lipInset = 1,
        states = { disabled = { edge = "accent.muted" } } },
    ["plate.secondary"] = { edge = "edge.press", lipInset = 1,
        states = { disabled = { edge = "line.hard" } } },
    ["plate.danger"] = { edge = "edge.press", lipInset = 1,
        states = { disabled = { edge = "line.hard" } } },
    ["plate.ghost"] = { edge = "edge.press", lipInset = 1,
        states = { disabled = { edge = "line.soft" } } },
} }
-- The names some hue's recipe changes, read, never written.
Theme.HUED_MATERIALS = {}
for _, set in pairs(HUE_RECIPES) do
    for name, over in pairs(set) do
        Theme.HUED_MATERIALS[name] = true
        local base, recipe = MATERIALS[name], {}
        for key, value in pairs(base) do recipe[key] = value end
        for key, value in pairs(over) do
            if key ~= "states" then recipe[key] = value end
        end
        if base.states ~= nil or over.states ~= nil then
            recipe.states = {}
            for state, fields in pairs(base.states or {}) do
                local copy = {}
                for key, value in pairs(fields) do copy[key] = value end
                recipe.states[state] = copy
            end
            for state, fields in pairs(over.states or {}) do
                local copy = recipe.states[state] or {}
                for key, value in pairs(fields) do copy[key] = value end
                recipe.states[state] = copy
            end
        end
        set[name] = recipe
    end
end

-- The recipe for a named surface, shared and read, never written; nil for a name this
-- build does not ship. `hue` (Theme.hueOf) asks for that scope's recipe where it has one.
function Theme.material(name, hue)
    if type(name) ~= "string" then return nil end
    local set = hue ~= nil and HUE_RECIPES[hue] or nil
    return (set and set[name]) or MATERIALS[name]
end

-- ── The host theme ──────────────────────────────────────────────────────────
--
-- Another UI suite's look, taken as token overrides so every surface keeps drawing
-- through the tokens it already reads (UI/HostSkin.lua reads the suite and hands the
-- spec here, then broadcasts). spec = { font = path, fontFlag = "" or "OUTLINE",
-- accent = { r, g, b }, ground = { r, g, b, a } }, each part optional, channels 0..1.
--   accent  becomes accent, select.mark, line.focus and the primary plate; accent.dim,
--           edge.primary, the held plate, accent.muted and the rim are it darkened by the
--           shipped palette's own factors; the text on it is whichever of accent.text
--           and text.hi reads better there, and the plate under the pointer steps away
--           from that text; text.head is it mixed toward text.hi, and wash.select and
--           wash.row.select are it at their shipped alphas.
--   ground  becomes bg.window (its alpha included), and every other ground, the neutral
--           plates, the greyed one, the tabs, the bar's track and the rules are placed
--           from it by the shipped ladder's own steps in linear luminance, so the order a
--           player reads as depth is kept. A ground too dark to sink a well under lifts
--           the rest of the ladder until the well is black.
--   font    replaces the face of every token, its flags following fontFlag, unless it
--           sets text wider than the face it replaces by more than HOST_FACE_WIDEST.

-- The shipped accent.dim, accent.muted and rim over the shipped accent, per channel; how
-- far the hovered plate steps toward white or black; how far text.head leans to text.hi.
local ACCENT_DIM, ACCENT_MUTED, ACCENT_RIM = 0.72, 0.48, 0.57
local ACCENT_HOVER, HEAD_MIX = 0.15, 0.4
local ACCENT_TEXT_DARK = "#1A1509"
local DERIVED_GROUNDS = { "bg.field", "bg.well", "bg.chrome", "bg.panel", "bg.stone", "bg.slate",
    "bg.card", "bg.row", "bg.rowAlt", "bg.hover", "bg.active", "line.hard", "line.soft",
    "plate.secondary", "plate.secondary.hover", "plate.secondary.press", "plate.ghost",
    "plate.ghost.hover", "plate.ghost.press", "tab", "tab.hover", "fill.disabled",
    "bar.track", "bevel.lit", "bevel.shade" }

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

-- Each derived token's luminance over the shipped window's (under it for the field, the
-- well and the rows), computed once, and how far the well sinks: the well's room decides
-- the lift, and under a ground that dark a field is black with it.
local GROUND_STEPS = {}
do
    local window = PALETTE["bg.window"]
    local base = luminanceOf(window.r, window.g, window.b)
    for i = 1, #DERIVED_GROUNDS do
        local entry = PALETTE[DERIVED_GROUNDS[i]]
        GROUND_STEPS[DERIVED_GROUNDS[i]] = luminanceOf(entry.r, entry.g, entry.b) - base
    end
end
local GROUND_SINK = math.max(0, -GROUND_STEPS["bg.well"])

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
do
    local function pair(fg, ground, floor)
        HOST_TEXT_PAIRS[#HOST_TEXT_PAIRS + 1] = { fg, ground, floor }
    end
    -- The grounds a surface rests on, where every ink stands (rule L1), then the two a
    -- row is lifted to.
    local resting = { "bg.field", "bg.well", "bg.window", "bg.chrome", "bg.panel", "bg.card",
        "bg.row", "bg.rowAlt" }
    for _, ground in ipairs(resting) do pair("text.low", ground, 4.5) end
    resting[#resting + 1], resting[#resting + 2] = "bg.hover", "bg.active"
    for _, ground in ipairs(resting) do
        pair("text.hi", ground, 4.5)
        pair("text.mid", ground, 4.5)
        pair("text.head", ground, 4.5)
        pair("select.mark", ground, 3)
        pair("line.focus", ground, 3)
    end
    for _, ground in ipairs({ "bg.window", "bg.chrome", "bg.panel" }) do
        pair("accent", ground, 4.5)
    end
    pair("accent.text", "accent", 4.5)
    -- A caption on its plate, at rest, under the pointer and held; a tab's caption.
    for _, plate in ipairs({ "plate.secondary", "plate.secondary.hover",
        "plate.secondary.press" }) do
        pair("text.hi", plate, 4.5)
    end
    for _, plate in ipairs({ "plate.ghost", "plate.ghost.hover", "plate.ghost.press" }) do
        pair("text.hi", plate, 4.5)
    end
    pair("text.disabled", "fill.disabled", 4.5)
    pair("text.low", "tab", 4.5)
    pair("text.mid", "tab.hover", 4.5)
end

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
    if font ~= nil then
        local okWide, wide = pcall(hostFaceTooWide, font, flags)
        if okWide and wide then font, flags = nil, "" end
    end
    local overrides = host.overrides
    if accent then
        local r, g, b = accent[1], accent[2], accent[3]
        for _, token in ipairs({ "accent", "select.mark", "line.focus", "plate.primary" }) do
            overrides[token] = overrideEntry(r, g, b)
        end
        local dim = overrideEntry(r * ACCENT_DIM, g * ACCENT_DIM, b * ACCENT_DIM)
        overrides["accent.dim"], overrides["edge.primary"] = dim, dim
        overrides["plate.primary.press"] = dim
        overrides["accent.muted"] = overrideEntry(r * ACCENT_MUTED, g * ACCENT_MUTED,
            b * ACCENT_MUTED)
        overrides["rim"] = overrideEntry(r * ACCENT_RIM, g * ACCENT_RIM, b * ACCENT_RIM)
        local lit = luminanceOf(overrides.accent.r, overrides.accent.g, overrides.accent.b)
        local dr, dg, db = fromHex(ACCENT_TEXT_DARK)
        local light = PALETTE["text.hi"]
        local darkRatio = contrastOf(lit, luminanceOf(dr, dg, db))
        local lightRatio = contrastOf(lit, luminanceOf(light.r, light.g, light.b))
        local darkText = darkRatio >= lightRatio
        overrides["accent.text"] = darkText
            and overrideEntry(dr, dg, db) or overrideEntry(light.r, light.g, light.b)
        local away = darkText and 1 or 0
        overrides["plate.primary.hover"] = overrideEntry(r + (away - r) * ACCENT_HOVER,
            g + (away - g) * ACCENT_HOVER, b + (away - b) * ACCENT_HOVER)
        overrides["text.head"] = overrideEntry(r + (light.r - r) * HEAD_MIX,
            g + (light.g - g) * HEAD_MIX, b + (light.b - b) * HEAD_MIX)
        overrides["wash.select"] = overrideEntry(r, g, b, PALETTE["wash.select"].a)
        overrides["wash.row.select"] = overrideEntry(r, g, b, PALETTE["wash.row.select"].a)
    end
    if ground then
        overrides["bg.window"] = overrideEntry(ground[1], ground[2], ground[3], ground[4])
        local lr, lg, lb = toLinear(ground[1]), toLinear(ground[2]), toLinear(ground[3])
        local lift = math.max(0, GROUND_SINK - math.min(lr, lg, lb))
        local function placed(l, step)
            return toEncoded(math.max(0, math.min(1, l + step)))
        end
        for i = 1, #DERIVED_GROUNDS do
            local token = DERIVED_GROUNDS[i]
            local step = GROUND_STEPS[token] + lift
            overrides[token] = overrideEntry(placed(lr, step), placed(lg, step),
                placed(lb, step))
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
-- `ground` is a palette token or an { r, g, b } triple (Theme.rowLightest's, for one).
function Theme.liftInk(r, g, b, ground, floor)
    local gr, gg, gb
    if type(ground) == "table" then
        gr, gg, gb = channel(ground[1]), channel(ground[2]), channel(ground[3])
        if gg == nil or gb == nil then gr = nil end
    else
        gr, gg, gb = Theme.color(ground)
    end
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

-- The lightest ground a list row takes, r, g, b: the stripe (bg.row, the lighter row
-- ground) under the selection's wash at its leading edge and the pointer's wash at once,
-- each added in encoded space as the client adds light. Read from the palette as it now
-- reads, so a host theme moves it.
local ROW_LIGHTS = { "wash.row.select", "wash.row" }

function Theme.rowLightest()
    local r, g, b = Theme.color("bg.row")
    if r == nil then return nil end
    for i = 1, #ROW_LIGHTS do
        local lr, lg, lb, la = Theme.color(ROW_LIGHTS[i])
        if lr ~= nil then
            r, g, b = math.min(1, r + lr * la), math.min(1, g + lg * la), math.min(1, b + lb * la)
        end
    end
    return r, g, b
end

-- ── The state register ──────────────────────────────────────────────────────
--
-- No U+2713 / U+2715: the Dingbats block is outside the Latin UI faces, and WoW swaps the
-- font file per locale, so a glyph can render as a box or a blank. The ok/danger states
-- use TEXTURE ESCAPES over client atlas paths with ASCII fallbacks; no byte above 0x7F
-- ships in any state glyph.
--
-- THE DICHROMAT COLUMN is blue/orange (the pair that survives protanopia, deuteranopia
-- and tritanopia) with its own luminance step; `tritan` swaps `info` only. In both
-- palettes ok is far enough above danger in luminance to survive greyscale, and every
-- word reads on a dock's ground under the grain's brightest speck, which sets how light
-- danger is and so how light ok is; `muted` follows `text.low`.
local STATES = {
    ok = {
        hex = "#61C287", dichromat = "#7FC4FF",
        glyphTexture = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12|t",
        glyphText = "+",
    },
    warn = {
        hex = "#E0A33E", dichromat = "#E0A33E",
        glyphTexture = "!", glyphText = "!",
    },
    danger = {
        hex = "#EC706C", dichromat = "#E07C3A",
        glyphTexture = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:12|t",
        glyphText = "x",
    },
    info = {
        hex = "#5B9BD5", dichromat = "#8F8CEA", tritan = "#8F8CEA",
        glyphTexture = "i", glyphText = "i",
    },
    muted = {
        hex = "#9B968C", dichromat = "#9B968C",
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
-- itself the fallback; the headings (title, head, the window's own title) always take the
-- client's heading face. Two weights of the shipped face: Medium for the display step,
-- Regular for body, small and the numeric columns. On the probe ladder the numeric
-- columns read the client's number face.
-- `title` is the page's title and the loudest text in the window; the window names itself
-- in `windowTitle`, a body-sized Medium, so the two are never one size. `display` is the
-- headline-figure step (the Dashboard's KPI strip, `numLarge`). head sits two points over
-- body, so every step is visible; 14 points still fits a 20-unit row.
local SIZES = { title = 20, head = 14, body = 12, small = 11, display = 18 }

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
-- The client's table and money fonts lead: NumberFontNormal is its outlined item-count
-- font, the last number face to ask.
local NUM_FACE = { "Number14FontWhite", "PriceFontWhite", "NumberFontNormal",
    "GameFontNormal" }

-- THE HEADING FACE: the face the client's own panels title themselves in, read off its
-- heading font objects, so every locale gets its own file (Friz Quadrata on the Latin
-- clients). The page title, a card's or a group's heading and the window's title wear it;
-- data, labels and body text keep the shipped face.
local HEAD_FACE = { "GameFontNormalLarge", "GameFontNormal" }

local FONTS = {
    title = { step = "title", face = HEAD_FACE, weight = "medium", heading = true,
        objects = { "GameFontNormalLarge", "GameFontNormal" } },
    head  = { step = "head",  face = HEAD_FACE, weight = "medium", heading = true,
        objects = { "GameFontNormal" } },
    body  = { step = "body",  face = TEXT_FACE, weight = "regular",
        objects = { "GameFontHighlight", "GameFontNormal" } },
    small = { step = "small", face = TEXT_FACE, weight = "regular",
        objects = { "GameFontHighlightSmall", "GameFontHighlight", "GameFontNormal" } },
    num   = { step = "body",  face = NUM_FACE, weight = "regular", objects = NUM_FACE },
    windowTitle = { step = "body", face = HEAD_FACE, weight = "medium", heading = true,
        objects = { "GameFontNormal" } },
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

-- One weight refused means the install is short a file: both weights stand down, so the
-- window never mixes two faces.
local function shippedFace(weight)
    local path = SHIPPED_FACES[weight]
    if path == nil or not SHIPPED_FACE_LOCALES[clientLocale() or ""] then return nil end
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

-- THE WIDEST HOST FACE the theme wears, over the width the face it replaces sets the same
-- words in at the body size. Every layout is measured in that face, and the client faces
-- the layout is checked in run up to 22 % wider; a face wider still cuts text.
Theme.HOST_FACE_WIDEST = 1.25
local FACE_PROBE = "Auction House 0123456789 Buy Sell Posting"
-- One hidden kit label on UIParent holding the probe, made the first time a host face is
-- measured (UI/Widgets.lua loads after this file and before any host theme arrives).
local faceProbe = nil

local function probeText() return FACE_PROBE end

-- The width `path` sets the probe in at the body size, or nil where it cannot be measured.
local function faceWidth(path, flags)
    if faceProbe == nil then
        faceProbe = false
        local parent = _G.UIParent
        if type(UI.Label) == "function" and type(parent) == "table" then
            local ok, region = pcall(UI.Label, parent, { font = "body" })
            if ok and type(region) == "table" and type(region.SetResolver) == "function"
                and pcall(region.SetResolver, region, probeText) then
                faceProbe = region
                if type(region.Hide) == "function" then pcall(region.Hide, region) end
            end
        end
    end
    local probe = faceProbe
    if not probe or type(probe.SetFont) ~= "function"
        or type(probe.GetStringWidth) ~= "function" then
        return nil
    end
    local ok, accepted = pcall(probe.SetFont, probe, path, SIZES.body, flags)
    if not ok or accepted == false then return nil end
    local okWidth, width = pcall(probe.GetStringWidth, probe)
    if not okWidth or type(width) ~= "number" or width ~= width or width <= 0
        or width == math.huge then
        return nil
    end
    return width
end

-- A face the client cannot load or a probe it cannot measure is no evidence: the face is
-- worn, and a refused file falls through at the dress as it always did.
hostFaceTooWide = function(path, flags)
    local own = shippedFace("regular") or probePath(TEXT_FACE)
    if own == nil or own == path then return false end
    local theirs, ours = faceWidth(path, flags), faceWidth(own, "")
    if theirs == nil or ours == nil then return false end
    return theirs / ours > Theme.HOST_FACE_WIDEST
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

-- A TREE OF OURS HELD BY A CLIENT'S WINDOW (the auction pane, in the house) renders at that
-- window's effective scale, a window mover's included, never at the scale the player set
-- for ours: the legible floor of the text under it reads the holder.
local scaleHolders = { frames = setmetatable({}, { __mode = "k" }), count = 0,
    placed = setmetatable({}, { __mode = "k" }) }

-- Make `frame` the scale the text under it is measured at, or let it go with `on` false.
-- Set before anything under it is dressed, or follow with Theme.Rescope. Answers whether
-- that changed anything.
function Theme.SetScaleHolder(frame, on)
    if type(frame) ~= "table" then return false end
    on = on ~= false
    if (scaleHolders.frames[frame] == true) == on then return false end
    scaleHolders.frames[frame] = on or nil
    scaleHolders.count = scaleHolders.count + (on and 1 or -1)
    return true
end

-- The effective scale of the holder over `region`, or nil outside every holder.
local function holderScale(region)
    if scaleHolders.count == 0 then return nil end
    local node, depth = region, 0
    while node ~= nil and depth < 64 do
        if scaleHolders.frames[node] then
            local get = node.GetEffectiveScale
            if type(get) ~= "function" then return nil end
            local ok, scale = pcall(get, node)
            if not ok or type(scale) ~= "number" or scale ~= scale or scale <= 0
                or scale == math.huge then
                return nil
            end
            return scale
        end
        node, depth = hueScope.parent(node), depth + 1
    end
    return nil
end

-- BELOW THE LEGIBLE FLOOR THE TYPE STEP RISES, never the window scale the player set.
-- `scale` is a holder's effective scale, which stands in for the window's and the client's.
local function legibleStep(entry, scale)
    local step = entry.step
    local toPixels = (scale or uiScale() * clientScale()) * physicalRatio()
    while SIZES[step] * toPixels < MIN_LEGIBLE_PIXELS and STEP_UP[step] ~= step do
        step = STEP_UP[step]
    end
    return step
end

-- The size Theme.font(token) answers, with nothing built: for a caller on a path that
-- may allocate nothing.
function Theme.fontSize(token)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    return SIZES[legibleStep(FONTS[requested])]
end

-- The size a token's own step asks for, before the legible floor raises it.
function Theme.nominalFontSize(token)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    return SIZES[FONTS[requested].step]
end

-- A descriptor rather than a font object (CreateFont publishes a named global; per-region
-- SetFont needs none), at the step the legible floor leaves the token.
-- `clientFace` true asks for the client's own face whatever the host and the shipped
-- rungs offer: the rung for a string in a script neither of those files carries (a
-- Cyrillic character or realm name on a Western client), which the kit's text sink
-- detects per region (UI/Widgets.lua applyText) and Theme.SetClientFace applies.
-- `scale` is the effective scale of a scale holder the text stands under (nil for none).
function Theme.font(token, clientFace, scale)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    local entry = FONTS[requested]
    local step = legibleStep(entry, scale)
    local object, objectName = probeObject(entry.objects)
    local path, face = nil, nil
    if clientFace ~= true then
        if host.font ~= nil and not refusedFaces[host.font] then
            path, face = host.font, "host"
        end
        if path == nil and not entry.heading then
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
-- The regions whose ink is dark on a light plate, which cast no shadow, weak-keyed too.
local unshadowed = setmetatable({}, { __mode = "k" })

local applyFont, castShadow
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
-- was taken ("path" / "object"), or nil when the region has neither setter. A dressed
-- region casts the text shadow unless Theme.SetTextShadow turned it off.
function Theme.applyFont(region, token, clientFace)
    if type(region) ~= "table" then return nil end
    return applyFont(region, token, clientFace == true)
end

-- A REGION THAT KEEPS ONE LINE'S HEIGHT (a state mark's ASCII stand-in, which holds its
-- box while empty) is set to it again at every re-dress: the client draws no text in a
-- font string shorter than its line, and a scale change can raise the type step.
local lineHeld = setmetatable({}, { __mode = "k" })

local function holdLine(region, token)
    local ok, height = pcall(function() return region:GetLineHeight() end)
    if not ok or type(height) ~= "number" or height <= 0 then
        height = Theme.font(token).size * 1.2
    end
    pcall(function() region:SetHeight(height) end)
end

function Theme.HoldLineHeight(region, token)
    if type(region) ~= "table" then return end
    lineHeld[region] = token or DEFAULT_FONT_TOKEN
    holdLine(region, lineHeld[region])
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
    local scale = holderScale(region)
    local descriptor = Theme.font(token, clientFace, scale)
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
            descriptor = Theme.font(token, clientFace, scale)
        end
    end
    if arm ~= nil then
        castShadow(region)
        if lineHeld[region] ~= nil then holdLine(region, lineHeld[region]) end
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
            castShadow(region)
            if lineHeld[region] ~= nil then holdLine(region, lineHeld[region]) end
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

-- Turn the client's pixel snapping off on a texture sized elsewhere in whole pixels (a
-- piece of a material), so pieces that share an edge keep sharing it.
function Theme.unsnap(texture)
    if type(texture) == "table" then unsnapped(texture) end
end

-- THE FOLLOWERS: what another kit file drew in whole pixels and tinted from tokens (a
-- material's handle), reached by the same two passes that reach the hairlines. A
-- follower carries Recut (the scale moved) and Repaint (the palette moved). Held
-- WEAKLY: whoever owns the drawing keeps the follower alive.
local followers = setmetatable({}, { __mode = "k" })

function Theme.Follow(follower)
    if type(follower) ~= "table" then return false end
    followers[follower] = true
    return true
end

local function reachFollowers(method)
    local count = 0
    for follower in pairs(followers) do
        local fn = follower[method]
        if type(fn) == "function" then
            pcall(fn, follower)
            count = count + 1
        end
    end
    return count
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

-- THE TEXT SHADOW: `text.shadow` one PHYSICAL pixel right and down of the glyphs, the
-- depth every client font object gives its text; an offset in units would be one row
-- or two by position. Re-cut with the font on a scale broadcast.
castShadow = function(region)
    if type(region.SetShadowOffset) ~= "function" then return end
    if unshadowed[region] then
        pcall(region.SetShadowOffset, region, 0, 0)
        return
    end
    local r, g, b, a = Theme.color("text.shadow")
    if r ~= nil and type(region.SetShadowColor) == "function" then
        pcall(region.SetShadowColor, region, r, g, b, a)
    end
    local offset = Theme.px(scaleHost(region), 1)
    pcall(region.SetShadowOffset, region, offset, -offset)
end

-- Turn a dressed region's shadow off (`on` false: dark ink on an accent plate, where a
-- black shadow only smears the glyphs) or back on. Answers whether the region is one
-- Theme.applyFont dressed.
function Theme.SetTextShadow(region, on)
    if type(region) ~= "table" or dressed[region] == nil then return false end
    unshadowed[region] = (on == false) or nil
    castShadow(region)
    return true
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
    local r, g, b, a = Theme.color(token, texture)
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

-- Re-size every live hairline to the grid it renders on now, then re-cut every follower.
-- Answers how many it reached.
function Theme.ResnapHairlines()
    local count = 0
    for texture, entry in pairs(hairlines) do
        sizeHairline(texture, entry)
        count = count + 1
    end
    return count + reachFollowers("Recut")
end

-- Re-read every painted hairline's token (a host theme installed or changed while the
-- window is up), then repaint every follower: the alpha a hairline was last painted with
-- rides along, so an edge put away at zero stays away. Answers how many it repainted.
function Theme.RepaintHairlines()
    local count = 0
    for texture, entry in pairs(hairlines) do
        if entry.token ~= nil then
            paintTexture(texture, entry.token, entry.alpha)
            count = count + 1
        end
    end
    return count + reachFollowers("Repaint")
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
    local r, g, b, a = Theme.color(token or "line.hard", frame)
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
    myauctions = "Interface\\Icons\\INV_Misc_Note_01",
    market     = "Interface\\Icons\\INV_Misc_Spyglass_02",
    crafting   = "Interface\\GossipFrame\\TrainerGossipIcon",
    leveling   = "Interface\\Icons\\Trade_BlackSmithing",
    routes     = "Interface\\Icons\\Trade_Mining",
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
-- Three shipped sheets of one atlas, drawn by scripts/make-glyph-atlas.mjs from the same
-- shapes: white glyphs on transparent in a grid of eight columns by eight rows, at 16, 32
-- and 64 texels a cell (Media\Glyphs8x8_16, _32 and _64), each mark clear of its
-- cell's edge by a gutter so a neighbour never bleeds into it, tinted by the caller with
-- SetVertexColor. The client samples an addon file without mipmaps, so a mark drawn from
-- a cell more than twice its size breaks up: a caller names the physical pixels its cell
-- spans and gets the smallest sheet at least that large, on the same texcoords. The files
-- are named for their grid and cell, so new art never meets an image a client still holds
-- under an older name (an update installs while the game runs). The order is the generator's (test_ui_theme
-- reads it there). The paths are built from the addon's own folder like the shipped
-- face's, and a caller keeps its text fallback wherever this answers nil or the texture
-- fails.
local GLYPH_ORDER = {
    "close", "menu", "chevronDown", "chevronUp",
    "chevronLeft", "chevronRight", "plus", "minus",
    "check", "search", "info", "warn",
    "external", "sortDown", "sortUp", "grip",
    "spinner", "ok", "navDashboard", "navMarket", "navTasks", "navShopping", "navAuctioning",
    "navCancel", "navCrafting", "navMail", "navVendor", "navWarehouse", "navDestroy",
    "navLedger", "navSettings", "navLeveling", "navRoutes",
    "kindKill", "kindHerb", "kindRoute", "navMyauctions",
}
local GLYPH_COLUMNS, GLYPH_ROWS = 8, 8
local GLYPH_INDEX = {}
for i = 1, #GLYPH_ORDER do GLYPH_INDEX[GLYPH_ORDER[i]] = i - 1 end
local GLYPH_STEM = (type(ADDON_NAME) == "string" and ADDON_NAME ~= "")
    and ("Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Glyphs8x8") or nil
-- Texels per cell, smallest first, each sheet's file named for its cell too.
local GLYPH_SHEETS = { 16, 32, 64 }
local GLYPH_PATHS = GLYPH_STEM and {
    [16] = GLYPH_STEM .. "_16", [32] = GLYPH_STEM .. "_32", [64] = GLYPH_STEM .. "_64",
} or nil

-- The names and the sheets, as copies: a caller that edits one cannot move a cell.
Theme.GLYPH_NAMES = {}
for i = 1, #GLYPH_ORDER do Theme.GLYPH_NAMES[i] = GLYPH_ORDER[i] end
Theme.GLYPH_SHEETS = { GLYPH_SHEETS[1], GLYPH_SHEETS[2], GLYPH_SHEETS[3] }

-- The cell size of the sheet a cell spanning `pixels` physical pixels draws from: the
-- smallest at least that large, so the client never shrinks a cell by 2x or more (a
-- cell under 8 pixels excepted); the largest past it, and where `pixels` is not a
-- positive number.
function Theme.glyphSheet(pixels)
    local wanted = tonumber(pixels)
    local last = GLYPH_SHEETS[#GLYPH_SHEETS]
    if wanted == nil or wanted ~= wanted or wanted <= 0 then return last end
    for i = 1, #GLYPH_SHEETS do
        if GLYPH_SHEETS[i] >= wanted - 1e-6 then return GLYPH_SHEETS[i] end
    end
    return last
end

-- The physical pixels `units` span on `region`'s scale, whole: what Theme.glyph is asked.
function Theme.glyphPixels(region, units)
    local n = tonumber(units)
    if n == nil or n ~= n or n <= 0 then return nil end
    local scaled = type(region) == "table" and scaleHost(region) or nil
    return math.max(1, math.floor(n * Theme.pixelRatio(scaled) + 1e-6))
end

-- { path, left, right, top, bottom, cell } for one glyph (SetTexture(path) then
-- SetTexCoord(left, right, top, bottom)) on the sheet for a cell `pixels` physical pixels
-- across (Theme.glyphSheet; the largest when nil), or nil for a name the atlas does not
-- carry. The texcoords are the same on every sheet. Built once per name and sheet and
-- shared: a mark changing glyph on a bind path allocates nothing.
local glyphCache = {}

function Theme.glyph(name, pixels)
    local index = type(name) == "string" and GLYPH_INDEX[name] or nil
    if index == nil or GLYPH_PATHS == nil then return nil end
    local sheet = Theme.glyphSheet(pixels)
    local cells = glyphCache[sheet]
    if cells == nil then
        cells = {}
        glyphCache[sheet] = cells
    end
    local cached = cells[name]
    if cached ~= nil then return cached end
    local column = index % GLYPH_COLUMNS
    local row = (index - column) / GLYPH_COLUMNS
    cached = {
        path = GLYPH_PATHS[sheet], cell = sheet,
        left = column / GLYPH_COLUMNS, right = (column + 1) / GLYPH_COLUMNS,
        top = row / GLYPH_ROWS, bottom = (row + 1) / GLYPH_ROWS,
    }
    cells[name] = cached
    return cached
end

-- Put a glyph sheet on `texture` with the filter named, dropping the argument where a
-- client does not take it. Bilinear, not TRILINEAR: a sheet is never shrunk by 2x, and a
-- mipmap blended in at 1.2x to 1.9x only blurs the strokes. True when the file loaded:
-- only an explicit false, or a raise without the filter too, is a refusal.
Theme.GLYPH_FILTER = "LINEAR"

function Theme.loadGlyph(texture, path)
    if type(texture) ~= "table" or type(texture.SetTexture) ~= "function"
        or type(path) ~= "string" then
        return false
    end
    local ok, loaded = pcall(texture.SetTexture, texture, path, nil, nil, Theme.GLYPH_FILTER)
    if not ok then ok, loaded = pcall(texture.SetTexture, texture, path) end
    return ok and loaded ~= false
end

-- ── The theme broadcast ─────────────────────────────────────────────────────
--
-- ONE CALL, EVERY MOUNTED WIDGET: the Settings section persists a choice and broadcasts it,
-- and every widget that registered here repaints without a /reload:
--   "scale"    fonts are re-dressed through Theme.Reapply, and every hairline re-snapped
--              and every material re-cut through Theme.ResnapHairlines, then every
--              listener hears it;
--   "density"  lists following the player's density re-read it and re-pool;
--   "colour"   hairlines and materials re-read their tokens (Theme.RepaintHairlines),
--              and badges, state views and action bars repaint their state hues.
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

-- A tree of ours that may have moved (the auction dock's content between the pane and the
-- separate window). Where the hue it stands in now is not the one it was drawn in, every
-- region is read again: the surfaces whose recipe that hue changes wear the other one
-- (UI.Material.Rehue), then every painted token is repainted. The first call for a tree
-- only records where it is drawn. Answers whether it repainted.
function Theme.Rescope(root)
    if type(root) ~= "table" then return false end
    -- A tree whose holder's scale is not the one it was last placed at (a window mover
    -- rescaled the holder, or the tree moved in or out of it) takes its type steps again.
    local scale = holderScale(root) or false
    local placed = scaleHolders.placed[root]
    scaleHolders.placed[root] = scale
    if placed ~= nil and placed ~= scale then Theme.Reapply() end
    local now = hueScope.count > 0 and hueScope.walk(root) or false
    local was = hueScope.painted[root]
    hueScope.painted[root] = now
    if was == nil or was == now then return false end
    hueScope.generation = hueScope.generation + 1
    local material = UI.Material
    if type(material) == "table" and type(material.Rehue) == "function" then
        pcall(material.Rehue)
    end
    Theme.RepaintHairlines()
    if type(UI.RepaintAll) == "function" then pcall(UI.RepaintAll) end
    return true
end
