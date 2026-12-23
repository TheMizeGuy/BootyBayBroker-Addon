-- UI/Theme.lua: the design tokens every surface draws from (colours, surfaces, states, type,
-- spacing, pixel grid, icons, glyphs), as `BBB.UI.Theme`. It loads before the locale files, so read
-- a string only when it is drawn. Never call `CreateFont`, which publishes a global, and never
-- write the path of a game font, which the game swaps by language.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local huge = math.huge

local Theme = {}
UI.Theme = Theme

-- A function, called when a text is drawn: the locale table does not exist yet at load.
local label = BBB.LocaleLabel

-- ── The interface kill switch ──
-- Read at call time, so a switch thrown in mid-session counts. Unset means off; `/bbb` still works.
function UI.ShellEnabled()
    return BBB.UI_SHELL_ENABLED == true
end

-- ── Diagnostics ──
-- Which fallbacks this client needed, once per kind. Shown in Settings; nothing acts on them.
local notes, noted = {}, {}

local FALLBACK_FONT = "UI_THEME_FALLBACK_FONT"

local function note(key)
    if noted[key] then return end
    noted[key] = true
    notes[#notes + 1] = key
end

-- A fallback another file took, such as flat surfaces. It has no sentence, so Settings shows no
-- line for it.
function Theme.note(key)
    if type(key) == "string" and key ~= "" then note(key) end
end

-- Pass each key as a literal: the scanner in `test_locales.lua` cannot follow a variable.
local function diagnosticText(key)
    if key == FALLBACK_FONT then
        return label("UI_THEME_FALLBACK_FONT",
            "The game could not load the addon's font, so text uses Blizzard's fonts.")
    end
    return nil
end

-- `text` is nil for a note without a sentence, and is read here because translations load after
-- this file.
function Theme.diagnostics()
    local out = {}
    for i = 1, #notes do
        local key = notes[i]
        out[i] = { key = key, text = diagnosticText(key) }
    end
    return out
end

-- ── The player's own display settings ──
-- `db.profile.ui` is not in `DB_DEFAULTS`, because AceDB drops a stored value that equals its
-- default. So every read supplies its own fallback.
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

-- ── Palette ──
-- From sunk to raised: `bg.well` < `bg.field` < `bg.row` < `bg.window` < `bg.chrome` = `bg.panel` <
-- `bg.card` < `bg.hover` < `bg.active`. `test_ui_theme` measures the contrast. `text.low` is too
-- dim on the last two, so a lit row uses `text.mid`. In a list row only a state's mark takes its
-- hue, not its word. Grounds stay opaque; the translucent tokens are light and shade laid over
-- them.
local PALETTE = {
    ["bg.well"]     = { hex = "#111216" },            -- lists, tables, state views: sunk
    ["bg.field"]    = { hex = "#16171B" },            -- fields, troughs: a lighter inset
    ["bg.window"]   = { hex = "#1C1D20" },            -- window ground
    ["bg.chrome"]   = { hex = "#24252A" },            -- title bar, sidebar, footer
    ["bg.panel"]    = { hex = "#24252A" },            -- section panels
    -- The ground of a dock inside a game window, in the hue of that window's art: stone under
    -- bronze and gold frames, slate under grey steel. Dark enough that every text reads over the
    -- brightest speck of grain.
    ["bg.stone"]    = { hex = "#26221E" },
    ["bg.slate"]    = { hex = "#222328" },
    ["bg.card"]     = { hex = "#2A2D32" },            -- tiles, cards, floating layers: raised
    ["bg.rowAlt"]   = { hex = "#111216" },            -- list row, odd: the well's floor
    ["bg.row"]      = { hex = "#18191E" },            -- list row, even: the stripe
    -- `text.low` falls under the text floor here, which is why a lit row repaints it.
    ["bg.hover"]    = { hex = "#313439" },            -- row hover, nav hover
    ["bg.active"]   = { hex = "#3A3D44" },            -- selected row, active nav
    ["line.hard"]   = { hex = "#42464D" },            -- dividers, a floating layer's edge
    ["line.soft"]   = { hex = "#34373D" },            -- inner rules, column separators
    -- An unticked check box shows only this edge, so it must stand out on every ground, a hovered
    -- row included.
    ["line.control"] = { hex = "#7A7F89" },
    -- A secondary or ghost press drawn flat.
    ["edge.press"]  = { hex = "#7A7F89", a = 0.6 },
    -- A primary press drawn flat.
    ["edge.primary"] = { hex = "#A87C2E" },
    -- The window's outline against the game world, and the gold line inside its top.
    ["edge.window"] = { hex = "#050506" },
    ["rim"]         = { hex = "#84642B" },
    ["text.hi"]     = { hex = "#F2F0EA" },            -- values, primary text
    ["text.mid"]    = { hex = "#B9B4A8" },            -- secondary text, column captions
    ["text.low"]    = { hex = "#9B968C" },            -- metadata, hints (rule L1)
    -- Titles, group headings and the sorted column: quieter than the accent, so a heading is not
    -- taken for a press.
    ["text.head"]   = { hex = "#D9B872" },
    ["text.shadow"] = { hex = "#000000" },
    -- A scrollbar's thumb: at rest, under the pointer and held.
    ["thumb"]       = { hex = "#9B968C" },
    ["thumb.hover"] = { hex = "#B9B4A8" },
    ["thumb.drag"]  = { hex = "#DAD6CC" },
    ["accent"]      = { hex = "#E8B04B" },            -- BootyBay gold: marks and words
    ["accent.dim"]  = { hex = "#A87C2E" },            -- pressed accent, accent borders
    ["accent.text"] = { hex = "#1A1509" },            -- text on an accent fill
    -- Press plates. The danger plate is `danger.fill`, `.hover` and `.press`; a greyed one is
    -- `fill.disabled`.
    ["plate.primary"]         = { hex = "#D9A23E" },
    ["plate.primary.hover"]   = { hex = "#E8B04B" },
    ["plate.primary.press"]   = { hex = "#A87C2E" },
    ["plate.secondary"]       = { hex = "#4C4F55" },
    ["plate.secondary.hover"] = { hex = "#585B62" },
    ["plate.secondary.press"] = { hex = "#3E4146" },
    ["plate.ghost"]           = { hex = "#36393E" },
    ["plate.ghost.hover"]     = { hex = "#40434A" },
    ["plate.ghost.press"]     = { hex = "#2D3035" },
    -- A tab that is not chosen; the chosen one takes the tone of the page it opens.
    ["tab"]         = { hex = "#141519" },
    ["tab.hover"]   = { hex = "#212327" },
    -- The danger button's fill; the state's own hue is in `STATES`.
    ["danger.fill"] = { hex = "#A83A34" },
    -- Opaque steps, because a white veil over the fill made the caption hard to read. The hover is
    -- about as light as `text.hi` allows.
    ["danger.hover"] = { hex = "#C7392C" },
    ["danger.press"] = { hex = "#8E302B" },
    -- A greyed press. It is lighter than a card, because a darker plate reads as an empty field,
    -- and never gold, which would still look like the button to press.
    ["fill.disabled"] = { hex = "#33363B" },
    ["text.disabled"] = { hex = "#A39E94" },
    -- The greyed primary's edge, a trace of gold where the next action will be.
    ["accent.muted"] = { hex = "#6E5526" },
    -- The selection mark and the edge of the focused field.
    ["select.mark"] = { hex = "#E8B04B" },
    ["line.focus"]  = { hex = "#E8B04B" },
    ["mark.bag"]    = { hex = "#FFFFFF" },            -- the bag highlight's ring
    -- A progress bar's unfilled track, dark enough for the gold fill to show on it.
    ["bar.track"]   = { hex = "#383B41" },
    -- The line round the track, which shows that a bar is there while it is empty.
    ["bar.rim"]     = { hex = "#757A83" },
    -- Tooltips the addon writes itself, on the game's tooltip ground. `tip.reason` is a warning on
    -- a live control; `tip.refusal` says why a control is greyed.
    ["tip.head"]    = { hex = "#FFD100" },
    ["tip.body"]    = { hex = "#FFFFFF" },
    ["tip.reason"]  = { hex = "#E0A33E" },
    ["tip.refusal"] = { hex = "#FF2020" },
    -- Light and shade, drawn by UI/Material.lua with the light from above. The white ones are added
    -- to what they lie on. List rows have washes of their own: `wash` lifts a row on a well only as
    -- far as the stripe beside it. Text on a row is measured against `Theme.rowLightest`.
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
    -- Darkens the game's own inset bevel round a dock, so its lit edge stays quieter than the game
    -- window's.
    ["tint.host"]   = { hex = "#B3B3B3" },
    -- The window's frame: the top band catches the light, the foot does not.
    ["bevel.lit"]   = { hex = "#41444B" },
    ["bevel.shade"] = { hex = "#141518" },
    ["sheen"]       = { hex = "#FFFFFF", a = 0.04 },
    ["wash"]        = { hex = "#FFFFFF", a = 0.07 },
    ["wash.row"]    = { hex = "#FFFFFF", a = 0.105 },
    ["wash.select"] = { hex = "#E8B04B", a = 0.18 },
    ["wash.row.select"] = { hex = "#E8B04B", a = 0.10 },
    ["grain"]      = { hex = "#FFFFFF", a = 0.055 },
    ["grain.well"] = { hex = "#FFFFFF", a = 0.045 },
    -- The flat shadow right of and below an open layer, and the soft one round a floating surface.
    ["shadow"]      = { hex = "#000000", a = 0.45 },
    ["shadow.cast"] = { hex = "#000000", a = 0.70 },
}

local function fromHex(hex)
    local n = tonumber(hex:sub(2), 16)
    local b = n % 256
    local g = (n - b) / 256 % 256
    return (n - b - g * 256) / 65536 / 255, g / 255, b / 255
end

for _, entry in pairs(PALETTE) do
    entry.r, entry.g, entry.b = fromHex(entry.hex)
    entry.a = entry.a or 1
end

-- The game's own red, where the client publishes it.
do
    local red, entry = _G.RED_FONT_COLOR, PALETTE["tip.refusal"]
    if type(red) == "table" and type(red.r) == "number" and type(red.g) == "number"
        and type(red.b) == "number" then
        local function byte(c) return math.floor(math.max(0, math.min(1, c)) * 255 + 0.5) end
        entry.hex = ("#%02X%02X%02X"):format(byte(red.r), byte(red.g), byte(red.b))
        entry.r, entry.g, entry.b = fromHex(entry.hex)
    end
end

-- The look taken from another interface suite (`Theme.SetHostTheme`); `overrides` holds entries
-- shaped like those in `PALETTE`.
local host = { spec = nil, font = nil, flags = nil, overrides = {} }
-- Defined under Typography.
local hostFaceTooWide

local function paletteEntry(token)
    return host.overrides[token] or PALETTE[token]
end

-- ── Hue scopes ──
-- A frame of ours inside a game window of a warmer hue, such as WoW Forever's bronze auction frame,
-- draws everything under it with these twins. Each twin has the brightness of its own token, so
-- contrast and depth stay the same. A new ground, line or plate token needs a twin here, or it
-- shows as a cold patch. An override from `Theme.SetHostTheme` wins over a twin.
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
-- `frames`: the scope frames by hue. `at`: each region's hue, false for none, valid while its
-- `seen` equals `generation`. `painted`: the hue each tree was last drawn in (`Theme.Rescope`).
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

-- The hue of the nearest scope above `region`, or false; walked once per generation.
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

-- The same without the cache, for a tree that may have moved.
function hueScope.walk(region)
    local node, depth = region, 0
    while node ~= nil and depth < 64 do
        local hue = hueScope.frames[node]
        if hue ~= nil then return hue end
        node, depth = hueScope.parent(node), depth + 1
    end
    return false
end

-- Makes `frame` a scope of `hue`, or none for nil. Call it before drawing under the frame, or call
-- `Theme.Rescope` afterwards. Returns whether anything changed.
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

-- The hue `region` is drawn in, or nil outside every scope.
function Theme.hueOf(region)
    if hueScope.count == 0 or type(region) ~= "table" then return nil end
    return hueScope.of(region, 0) or nil
end

-- r, g, b, a for a token, or nil for an unknown one. Pass the `region` being painted, or a hue
-- scope has no effect.
function Theme.color(token, region)
    local override = host.overrides[token]
    local entry = override or PALETTE[token]
    if not entry then return nil end
    if hueScope.count > 0 and override == nil and hueScope.twinned[token]
        and type(region) == "table" then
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

-- ── Named surfaces ──
-- One recipe per surface, drawn by `UI.Material.surface`. Fields hold tokens or measures, never
-- colours. `radius` can only be 0, 2, 3 or 4. `lit` and `lift` (0 to 1) darken the foot and lighten
-- the top. `flatEdge` is the outline used where the addon's art cannot be drawn. `ink` is the
-- caption's token, and `inkPlain` drops its shadow for dark text on a light plate. In `states` and
-- `quiet` only the fields that differ are given, and false removes one.
local MATERIALS = {
    window = { ground = "bg.window", radius = 0, edge = "edge.window", rim = "rim",
        bevel = "bevel.lit", bevelFoot = "bevel.shade", bevelUnits = 2,
        shadow = "shadow.cast", grain = "grain" },
    chrome = { ground = "bg.chrome", radius = 0, lit = 0.16, lip = "lip.chrome" },
    -- `chrome` in the hue of a game window, for a dock inside it.
    stone = { ground = "bg.stone", radius = 0, lit = 0.16, lip = "lip.chrome" },
    slate = { ground = "bg.slate", radius = 0, lit = 0.16, lip = "lip.chrome" },
    well = { ground = "bg.well", radius = 4, shade = "shade", shadeDepth = 12,
        side = "shade.side", sideDepth = 6, brow = "brow", foot = "foot", grain = "grain.well",
        flatEdge = "line.hard" },
    -- Do not raise `lift`: `text.low` would drop below 4.5:1 at the top.
    card = { ground = "bg.card", radius = 4, lit = 0.14, lift = 0.01, lip = "lip",
        base = "base", drop = "shadow.drop", dropDepth = 5, flatEdge = "line.hard" },
    -- A card along a pane's foot (an action bar), with no shadow to fall past the pane.
    band = { ground = "bg.card", radius = 4, lit = 0.14, lift = 0.01, lip = "lip",
        base = "base", flatEdge = "line.hard" },
    overlay = { ground = "bg.card", radius = 4, lit = 0.08, lip = "lip", edge = "line.hard",
        shadow = "shadow.cast", flatEdge = "line.hard" },
    field = { ground = "bg.field", radius = 3, shade = "shade.field", shadeDepth = 5,
        brow = "brow", foot = "foot", flatEdge = "line.hard", ink = "text.hi", states = {
            focus = { ring = "line.focus", flatEdge = "line.focus" },
            -- Level with a panel, so a field that takes no typing does not look like a slot.
            disabled = { ground = "bg.panel", foot = false, brow = false, shade = false,
                flatEdge = "line.soft", ink = "text.disabled" },
        } },
    -- A press keeps its light and shade inside, because it can stand against a pane's edge.
    ["plate.primary"] = { ground = "plate.primary", radius = 3, lit = 0.22, lift = 0.10,
        lip = "lip.accent", base = "base", flatEdge = "edge.primary", ink = "accent.text",
        inkPlain = true, states = {
            hover = { ground = "plate.primary.hover" },
            -- No gradient while held: it would take the dark caption below 4.5:1.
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
    -- `quiet` is a press that is only a glyph, with no plate until the pointer is on it.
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
            -- Unlit, so its foot matches the panel it opens into.
            selected = { ground = "bg.panel", lit = 0, lip = "lip", ink = "text.hi" },
        } },
    track = { ground = "bg.field", radius = 4, shade = "shade.field", shadeDepth = 5,
        brow = "brow", foot = "foot" },
    thumb = { ground = "thumb", radius = 3, lit = 0.18, states = {
        hover = { ground = "thumb.hover" },
        drag = { ground = "thumb.drag" },
    } },
}

Theme.MATERIAL_NAMES = {}
for name in pairs(MATERIALS) do Theme.MATERIAL_NAMES[#Theme.MATERIAL_NAMES + 1] = name end
table.sort(Theme.MATERIAL_NAMES)

-- What a hue scope changes in the recipes above. On stone every press has a ring, as the game's own
-- controls do there, with its light one pixel inside the ring. An action band takes the page's
-- tone.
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
-- Read-only: the names of the surfaces that some hue changes.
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

-- The shared recipe, never to be written, or nil for an unknown name. `hue` comes from
-- `Theme.hueOf`.
function Theme.material(name, hue)
    if type(name) ~= "string" then return nil end
    local set = hue ~= nil and HUE_RECIPES[hue] or nil
    return (set and set[name]) or MATERIALS[name]
end

-- ── The host theme ──
-- Another suite's look as token overrides: `{ font = path, fontFlag = "" or "OUTLINE", accent = {
-- r, g, b }, ground = { r, g, b, a } }`, each part optional, channels 0 to 1. Every token of the
-- accent is worked out from `accent`. Every other ground and plate is placed from `ground` by the
-- shipped steps in brightness, so the order of depth stays. If `ground` is too dark for a well
-- below it, the rest are lifted.

-- The shipped `accent.dim`, `accent.muted` and `rim` as shares of the accent, then how far the
-- hovered plate moves toward white or black, and how far `text.head` leans to `text.hi`.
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

-- How much brighter or darker each ground is than the shipped window.
local groundSteps = nil

local function shippedSteps()
    if groundSteps == nil then
        local steps = {}
        local window = PALETTE["bg.window"]
        local base = luminanceOf(window.r, window.g, window.b)
        for i = 1, #DERIVED_GROUNDS do
            local entry = PALETTE[DERIVED_GROUNDS[i]]
            steps[DERIVED_GROUNDS[i]] = luminanceOf(entry.r, entry.g, entry.b) - base
        end
        groundSteps = steps
    end
    return groundSteps, math.max(0, -groundSteps["bg.well"])
end

local function channel(value)
    local v = tonumber(value)
    if v == nil or v ~= v or v < 0 or v > 1 then return nil end
    return v
end

-- Rounded to 8 bits first, so the hex and the channels agree.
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

-- The contrast each pair needs: 4.5 for text, 3 for marks.
local hostTextPairs = nil

local function listTextPairs()
    local pairs_ = {}
    local function pair(fg, ground, floor) pairs_[#pairs_ + 1] = { fg, ground, floor } end
    -- `text.low` is held only to the grounds a surface rests on, not to the two of a lit row.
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
    hostTextPairs = pairs_
end

local function tokenLuminance(token)
    local r, g, b = Theme.color(token)
    return luminanceOf(r, g, b)
end

local function hostShortfalls()
    if hostTextPairs == nil then listTextPairs() end
    local out = {}
    for i = 1, #hostTextPairs do
        local pair = hostTextPairs[i]
        local ratio = contrastOf(tokenLuminance(pair[1]), tokenLuminance(pair[2]))
        if ratio < pair[3] then
            out[#out + 1] = { fg = pair[1], ground = pair[2], ratio = ratio, floor = pair[3] }
        end
    end
    return out
end

-- Installs `spec`, or clears the host theme with nil. Returns the pairs that fall below their
-- contrast, so the caller can decline the theme, or nil for a bad `spec`, which changes nothing.
-- The caller repaints with `UI.BroadcastThemeChange()`.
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
        local steps, sink = shippedSteps()
        local lift = math.max(0, sink - math.min(lr, lg, lb))
        local function placed(l, step)
            return toEncoded(math.max(0, math.min(1, l + step)))
        end
        for i = 1, #DERIVED_GROUNDS do
            local token = DERIVED_GROUNDS[i]
            local step = steps[token] + lift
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

-- A copy of the theme in force, or nil.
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

-- ── Colours the game supplies ──
-- Mixes a colour such as an item quality's toward white until it reads at `floor` (4.5 by default)
-- on `ground`, a token or an { r, g, b }. Returns white when no mix is enough, nil for a bad
-- argument.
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

-- The lightest a list row gets: the stripe under the selection's wash and the pointer's together,
-- added as the client adds light.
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

-- ── States ──
-- Every mark has an ASCII stand-in, because the game's fonts may lack check marks and crosses.
-- `dichromat` is a blue and orange pair for red-green colour blindness; `tritan` changes only
-- `info`. In both sets ok is clearly brighter than danger, so the two differ in greyscale. Each
-- word must read on a dock's ground under the brightest grain.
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

-- An unknown value, from a newer build or an edited save, counts as off.
local COLOR_VISION = { off = true, deuter = true, protan = true, tritan = true }

-- Callers read fields of a state without a check, so an unknown id must still return one.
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

-- Shared and never to be written: a row that is being drawn must not allocate.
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

-- ── Typography ──
-- Sizes in points. `title` is the page's title and the largest text; the window's own name uses the
-- smaller `windowTitle`. `display` is for headline figures. At 14, `head` still fits a 20-unit row.
local SIZES = { title = 20, head = 14, body = 12, small = 11, display = 18 }

-- Where a step goes when its text would be too small to read. It stops at `head`: anything larger
-- would break the layout.
local STEP_UP = { small = "body", body = "head", head = "head", title = "title",
    display = "display" }

-- In physical pixels. A UI unit is (screen rows / 768) pixels at scale 1.
local MIN_LEGIBLE_PIXELS = 9
local REFERENCE_HEIGHT = 768

-- The Settings slider's range. `BBB.StoredBound` only tells whether a stored value can be read, so
-- `uiScale` clamps it.
local SHIPPED_SCALE, MIN_SCALE, MAX_SCALE = 1.0, 0.70, 1.40

local TEXT_FACE = { "GameFontNormal" }
-- `NumberFontNormal` comes late because it is the outlined font of item counts.
local NUM_FACE = { "Number14FontWhite", "PriceFontWhite", "NumberFontNormal",
    "GameFontNormal" }

-- The font the game titles its own panels in, read from its font objects so that each language gets
-- the right file.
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
    -- One weight heavier than the money columns under it.
    numLarge = { step = "display", face = NUM_FACE, weight = "medium",
        objects = { "NumberFontNormalLarge", "NumberFontNormal", "GameFontNormal" } },
}

-- IBM Plex Sans Condensed (SIL OFL 1.1, `Media\Fonts\OFL.txt`): narrow enough for full money
-- amounts, with digits of equal width. It has only Latin letters, so clients in other languages
-- keep the game's font, or their names would show as boxes. The path uses the folder this addon was
-- loaded from, so a renamed folder still works.
local SHIPPED_FACE_LOCALES = { enUS = true, enGB = true, deDE = true, frFR = true,
    esES = true, esMX = true, ptBR = true, itIT = true }
local SHIPPED_FACES = {}
if type(ADDON_NAME) == "string" and ADDON_NAME ~= "" then
    local folder = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Fonts\\"
    SHIPPED_FACES.medium = folder .. "IBMPlexSansCondensed-Medium.ttf"
    SHIPPED_FACES.regular = folder .. "IBMPlexSansCondensed-Regular.ttf"
end

-- Font files the client could not load this session.
local refusedFaces = {}

-- Cached, since `Theme.font` runs for every text at each repaint and the language cannot change
-- during a session.
local cachedLocale = nil
local function clientLocale()
    if cachedLocale ~= nil then return cachedLocale or nil end
    local fn = _G.GetLocale
    local ok, locale = false, nil
    if type(fn) == "function" then ok, locale = pcall(fn) end
    cachedLocale = (ok and type(locale) == "string") and locale or false
    return cachedLocale or nil
end

-- If one weight fails to load, neither is used, so the window never mixes two fonts.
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

-- Some clients publish a font object without a working `GetFont`.
local function probePath(face)
    for i = 1, #face do
        local object = _G[face[i]]
        if type(object) == "table" and type(object.GetFont) == "function" then
            local ok, path = pcall(object.GetFont, object)
            if ok and type(path) == "string" and path ~= "" then return path end
        end
    end
    -- Last, because a font object's own answer is what it really draws with.
    local standard = _G.STANDARD_TEXT_FONT
    if type(standard) == "string" and standard ~= "" then return standard end
    return nil
end

-- How much wider than ours a host font may set the same words. Layouts are checked up to 22% wider;
-- past that text is cut.
Theme.HOST_FACE_WIDEST = 1.25
local FACE_PROBE = "Auction House 0123456789 Buy Sell Posting"
-- One hidden label used to measure a host font, made on first use because UI/Widgets.lua loads
-- after this file.
local faceProbe = nil

local function probeText() return FACE_PROBE end

-- The width of the probe text in the font at `path`, or nil when it cannot be measured.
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

-- A font that cannot be measured is used all the same; one that cannot be loaded falls back when
-- text is set.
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

-- Physical rows over 768, or 1 where the client does not give the screen's size.
local function physicalRatio()
    local fn = _G.GetPhysicalScreenSize
    if type(fn) ~= "function" then return 1 end
    local ok, _, height = pcall(fn)
    height = ok and tonumber(height) or nil
    if height == nil or height ~= height or height <= 0 or height == huge then
        return 1
    end
    return height / REFERENCE_HEIGHT
end

-- The size a token's own step has on this client, before `Theme.font` raises it to stay legible.
function Theme.effectiveSize(token)
    local entry = fontEntry(token)
    return SIZES[entry.step] * uiScale() * clientScale()
end

-- The same in physical pixels, the number compared with `MIN_LEGIBLE_PIXELS`.
function Theme.physicalPixels(token)
    local entry = fontEntry(token)
    return SIZES[entry.step] * uiScale() * clientScale() * physicalRatio()
end

-- A tree of ours inside a game window (the auction pane) is drawn at that window's scale, not at
-- the one set for our window, so its text is measured at the holder's scale.
local scaleHolders = { frames = setmetatable({}, { __mode = "k" }), count = 0,
    placed = setmetatable({}, { __mode = "k" }) }

-- Makes `frame` a scale holder, or stops it with `on` false. Call it before setting text under the
-- frame, or call `Theme.Rescope` afterwards. Returns whether anything changed.
function Theme.SetScaleHolder(frame, on)
    if type(frame) ~= "table" then return false end
    on = on ~= false
    if (scaleHolders.frames[frame] == true) == on then return false end
    scaleHolders.frames[frame] = on or nil
    scaleHolders.count = scaleHolders.count + (on and 1 or -1)
    return true
end

-- The nearest scale holder at or above `node`. Raises at a node without `GetParent`.
local function holderOver(node)
    local frames = scaleHolders.frames
    for _ = 1, 64 do
        if frames[node] then return node end
        node = node:GetParent()
        if node == nil then return nil end
    end
    return nil
end

-- Nil outside every holder.
local function holderScale(region)
    if scaleHolders.count == 0 then return nil end
    local found, holder = pcall(holderOver, region)
    if not found or holder == nil then return nil end
    local get = holder.GetEffectiveScale
    if type(get) ~= "function" then return nil end
    local ok, scale = pcall(get, holder)
    if not ok or type(scale) ~= "number" or scale ~= scale or scale <= 0 or scale == huge then
        return nil
    end
    return scale
end

-- Text that would be too small goes up a step; the window scale the player set is never touched.
-- `scale` is a holder's, and replaces the window's and the client's. `physical` saves a second
-- `physicalRatio()`.
local function legibleStep(entry, scale, physical)
    local step = entry.step
    if STEP_UP[step] == step then return step end
    local toPixels = (scale or uiScale() * clientScale()) * (physical or physicalRatio())
    while SIZES[step] * toPixels < MIN_LEGIBLE_PIXELS and STEP_UP[step] ~= step do
        step = STEP_UP[step]
    end
    return step
end

-- The size `Theme.font` would give, without allocating anything.
function Theme.fontSize(token)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    return SIZES[legibleStep(FONTS[requested])]
end

-- The size before it is raised to stay legible.
function Theme.nominalFontSize(token)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    return SIZES[FONTS[requested].step]
end

-- The font file, then whose it is: "host" (the host theme's), "shipped" (ours) or "client".
local function faceOf(entry, clientFace)
    if clientFace ~= true then
        local path = host.font
        if path ~= nil and not refusedFaces[path] then return path, "host" end
        if not entry.heading then
            path = shippedFace(entry.weight)
            if path ~= nil then return path, "shipped" end
        end
    end
    local path = probePath(entry.face)
    return path, path and "client" or nil
end

-- A table for `SetFont`, since `CreateFont` would publish a global. `clientFace` asks for the
-- game's own font, for text in letters our font lacks, such as a Russian name on a Western client.
-- `scale` is that of the scale holder above the text, or nil.
function Theme.font(token, clientFace, scale)
    local requested = (type(token) == "string" and FONTS[token]) and token
        or DEFAULT_FONT_TOKEN
    local entry = FONTS[requested]
    local step = legibleStep(entry, scale)
    local object, objectName = probeObject(entry.objects)
    local path, face = faceOf(entry, clientFace)
    return {
        requested = requested,
        token = step,
        path = path,
        face = face,
        size = SIZES[step],
        -- An empty string removes the outline that the game's number font carries, which reads as
        -- noise at this size. A host theme's flags go only with its own font.
        flags = face == "host" and host.flags or "",
        object = object,
        objectName = objectName,
    }
end

-- ── Fonts follow the settings ──
-- Every text set through `Theme.applyFont`, with its token. Weak keys, so a text that is gone drops
-- out.
local dressed = setmetatable({}, { __mode = "k" })
-- Texts shown in the game's own font because ours lacks their letters.
local clientFaced = setmetatable({}, { __mode = "k" })
-- Dark text on a light plate, which casts no shadow.
local unshadowed = setmetatable({}, { __mode = "k" })

local applyFont, castShadow
local reapplying = false

-- Sets every recorded text again and returns how many there were.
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

-- Sets the font by path, or by the game's font object when no path works. Returns "path", "object"
-- or nil. The text casts a shadow unless `Theme.SetTextShadow` turned it off.
function Theme.applyFont(region, token, clientFace)
    if type(region) ~= "table" then return nil end
    return applyFont(region, token, clientFace == true)
end

-- Keeps a text one line high while it is empty. The client draws nothing in a text shorter than its
-- line, and a change of scale can raise that line, so the height is set again each time.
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

-- Switches a text to the game's own font, or back. Nil for one never set through `Theme.applyFont`.
function Theme.SetClientFace(region, on)
    local token = type(region) == "table" and dressed[region] or nil
    if token == nil then return nil end
    return applyFont(region, token, on == true)
end

applyFont = function(region, token, clientFace)
    local setFont, setObject = region.SetFont, region.SetFontObject
    local takesFile, takesObject = type(setFont) == "function", type(setObject) == "function"
    if takesFile or takesObject then
        dressed[region] = token
        clientFaced[region] = clientFace or nil
    end
    local entry = fontEntry(token)
    local scale, physical = holderScale(region), physicalRatio()
    local path, face = faceOf(entry, clientFace)
    local refusedNow = false
    local arm = nil
    if takesFile then
        local size = SIZES[legibleStep(entry, scale, physical)]
        -- A font file the client refuses is skipped from then on, so each pass tries the next one.
        for _ = 1, 3 do
            if path == nil or refusedFaces[path] then break end
            local ok, accepted = pcall(setFont, region, path, size,
                face == "host" and host.flags or "")
            if not ok then break end
            -- Only false means refused; some clients return nothing from `SetFont`.
            if accepted ~= false then
                arm = "path"
                break
            end
            refusedFaces[path] = true
            refusedNow = true
            if face == "shipped" then note(FALLBACK_FONT) end
            path, face = faceOf(entry, clientFace)
        end
    end
    if arm ~= nil then
        castShadow(region, physical)
        if lineHeld[region] ~= nil then holdLine(region, lineHeld[region]) end
        -- Texts set earlier in the refused font must change too, or the window mixes two fonts.
        if refusedNow and not reapplying then Theme.Reapply() end
        return arm
    end
    local object = takesObject and probeObject(entry.objects) or nil
    if object then
        local ok = pcall(setObject, region, object)
        if ok then
            note(FALLBACK_FONT)
            arm = "object"
            castShadow(region, physical)
            if lineHeld[region] ~= nil then holdLine(region, lineHeld[region]) end
        end
    end
    if refusedNow and not reapplying then Theme.Reapply() end
    return arm
end

-- ── Spacing and row heights ──
-- Take padding from these steps; never type a number.
local SPACE = { xs = 2, sm = 4, md = 8, lg = 12, xl = 16, xxl = 24, xxxl = 32 }
local DEFAULT_SPACE = "md"

-- An unknown step returns the default, because `SetPoint` raises on nil.
function Theme.space(token)
    local step = type(token) == "string" and SPACE[token] or nil
    return step or SPACE[DEFAULT_SPACE]
end

-- `bar` is one row of an action bar, which has two.
local ROWS = { regular = 20, compact = 16, header = 22, nav = 24, bar = 24 }
local DEFAULT_DENSITY = "regular"

-- Without an argument, the player's own density, read each time so that a change shows at the next
-- refresh.
function Theme.row(density)
    local key = density
    if key == nil then
        local stored = uiField("density")
        key = (type(stored) == "string" and ROWS[stored]) and stored or DEFAULT_DENSITY
    end
    local height = type(key) == "string" and ROWS[key] or nil
    return height or ROWS[DEFAULT_DENSITY]
end

-- ── Control heights ──
-- Each is one of the row heights, so everything on one line shares a top and a bottom. `sm` is for
-- a control inside a list row, `md` for every control in a line, `lg` only for an action bar's
-- press.
local CONTROLS = { sm = "regular", md = "header", lg = "bar" }
local DEFAULT_CONTROL = "md"

function Theme.control(size)
    local row = type(size) == "string" and CONTROLS[size] or nil
    return ROWS[row or CONTROLS[DEFAULT_CONTROL]]
end

-- In units: the line under a chosen tab and the bar beside a chosen row.
local MARKS = { select = 2 }

function Theme.mark(name)
    return (type(name) == "string" and MARKS[name]) or MARKS.select
end

-- ── The pixel grid ──
-- A UI unit is rarely a whole number of pixels, so a line one unit thick covers one row of pixels
-- or two, depending on where it falls. Hairlines are sized in physical pixels, with the client's
-- snapping turned off on that texture alone. Never hook the shared texture methods: that would
-- change every other addon's art.

local function saneRatio(ratio)
    if type(ratio) ~= "number" or ratio ~= ratio or ratio <= 0 or ratio == huge then
        return 1
    end
    return ratio
end

local function effectiveScaleOf(object)
    local read = type(object) == "table" and object.GetEffectiveScale or nil
    if type(read) == "function" then
        local ok, scale = pcall(read, object)
        if ok then return tonumber(scale) end
    end
    return clientScale()
end

local function ratioAt(scale, physical)
    if scale == nil then return 1 end
    return saneRatio(physical * scale)
end

-- Physical pixels per unit of `frame`; UIParent's scale when `frame` is not a frame.
function Theme.pixelRatio(frame)
    return ratioAt(effectiveScaleOf(frame), physicalRatio())
end

-- Never 0 for a value that is not 0, or the line would vanish.
local function wholePixels(pixels)
    if pixels == 1 then return 1 end
    local v = tonumber(pixels)
    if v == nil or v ~= v or v == huge or v == -huge then return nil end
    if v == 0 then return 0 end
    local n = math.floor(math.abs(v) + 0.5)
    if n < 1 then n = 1 end
    return v < 0 and -n or n
end

-- The size in units of `pixels` physical pixels (1 by default). `ratio`, here and in `Theme.snap`,
-- saves a second `Theme.pixelRatio(frame)`.
function Theme.px(frame, pixels, ratio)
    local n = pixels == nil and 1 or wholePixels(pixels) or 1
    return n / (ratio or Theme.pixelRatio(frame))
end

-- `units` rounded to a whole physical pixel of `frame`.
function Theme.snap(frame, units, ratio)
    local v = tonumber(units)
    if v == nil or v ~= v or v == huge or v == -huge then return 0 end
    ratio = ratio or Theme.pixelRatio(frame)
    return (wholePixels(v * ratio) or 0) / ratio
end

-- Weak keys, so a hairline whose frame is gone drops out. The value must not name the frame, or it
-- never would.
local hairlines = setmetatable({}, { __mode = "k" })

local function unsnapped(texture)
    if type(texture.SetSnapToPixelGrid) == "function" then
        pcall(texture.SetSnapToPixelGrid, texture, false)
    end
    if type(texture.SetTexelSnappingBias) == "function" then
        pcall(texture.SetTexelSnappingBias, texture, 0)
    end
end

-- For a texture sized elsewhere in whole pixels, so that pieces sharing an edge stay joined.
function Theme.unsnap(texture)
    if type(texture) == "table" then unsnapped(texture) end
end

-- Drawings of other files that follow the theme: `Recut` runs when the scale changes and `Repaint`
-- when the colours do. Held weakly, so the owner must keep the follower alive.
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

-- Physical pixels per unit: at the region's own scale where it reports one, else at its frame's.
local function regionRatio(region, physical)
    local over = region
    if type(region.GetEffectiveScale) ~= "function" then
        local read, parent = false, nil
        if type(region.GetParent) == "function" then
            read, parent = pcall(region.GetParent, region)
        end
        over = read and parent or nil
    end
    return ratioAt(effectiveScaleOf(over), physical or physicalRatio())
end

-- One physical pixel right and down; an offset in units would be one row or two, depending on where
-- it falls.
castShadow = function(region, physical)
    local setOffset, setColor = region.SetShadowOffset, region.SetShadowColor
    if type(setOffset) ~= "function" then return end
    if unshadowed[region] then
        pcall(setOffset, region, 0, 0)
        return
    end
    local r, g, b, a = Theme.color("text.shadow")
    if r ~= nil and type(setColor) == "function" then
        pcall(setColor, region, r, g, b, a)
    end
    local offset = 1 / regionRatio(region, physical)
    pcall(setOffset, region, offset, -offset)
end

-- Turns a text's shadow off (`on` false) or on; a shadow under dark text only smears it. Returns
-- false for a text not set through `Theme.applyFont`.
function Theme.SetTextShadow(region, on)
    if type(region) ~= "table" or dressed[region] == nil then return false end
    unshadowed[region] = (on == false) or nil
    castShadow(region)
    return true
end

local function sizeHairline(texture, entry, ratio)
    local size = entry.pixels / (ratio or regionRatio(texture))
    local setter = entry.axis == "w" and texture.SetWidth or texture.SetHeight
    if type(setter) ~= "function" or not pcall(setter, texture, size) then return nil end
    return size
end

-- Keeps `texture` at `pixels` physical pixels through every change of scale. `axis` is "h" (the
-- height, the default) or "w". `ratio`, for a new texture, is its frame's and saves a read. Returns
-- the size in units, or nil.
function Theme.SetPixelSize(texture, pixels, axis, ratio)
    if type(texture) ~= "table" then return nil end
    local entry = { pixels = pixels == nil and 1 or wholePixels(pixels) or 1,
        axis = axis == "w" and "w" or "h" }
    unsnapped(texture)
    hairlines[texture] = entry
    return sizeHairline(texture, entry, ratio)
end

-- Remembers the token and alpha, so `Theme.RepaintHairlines` can read the palette again.
local function paintTexture(texture, token, alpha)
    local r, g, b, a = Theme.color(token, texture)
    if r == nil or type(texture.SetColorTexture) ~= "function" then return end
    if alpha ~= nil then a = alpha end
    pcall(texture.SetColorTexture, texture, r, g, b, a)
    local entry = hairlines[texture]
    if entry ~= nil then entry.token, entry.alpha = token, alpha end
end

-- `tuple` is { point, relativeTo, relativePoint, x, y }; all but the point may be left out.
local function anchorTo(texture, parent, tuple)
    if type(tuple) ~= "table" or type(tuple[1]) ~= "string" then return end
    local relative = tuple[2]
    if relative == nil then relative = parent end
    pcall(texture.SetPoint, texture, tuple[1], relative, tuple[3] or tuple[1],
        tonumber(tuple[4]) or 0, tonumber(tuple[5]) or 0)
end

-- A coloured line `opts.pixels` physical pixels thick. `opts`: layer ("BORDER"), sublevel, token
-- ("line.hard"), alpha, pixels (1), points (anchor tuples), axis ("h" or "w"), ratio (the parent's,
-- to save a read). Returns the texture, or nil.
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
    Theme.SetPixelSize(texture, opts.pixels, opts.axis, opts.ratio)
    paintTexture(texture, opts.token or "line.hard", opts.alpha)
    return texture
end

-- After a change of scale. Returns how many lines and followers it reached.
function Theme.ResnapHairlines()
    local count = 0
    for texture, entry in pairs(hairlines) do
        sizeHairline(texture, entry)
        count = count + 1
    end
    return count + reachFollowers("Recut")
end

-- After a change of colours. Each line keeps its last alpha, so an edge hidden at 0 stays hidden.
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

-- ── Borders ──
-- Four hairlines. The sides hang between the top and the bottom, so no pixel is painted twice and a
-- translucent edge keeps one alpha. A frame backdrop would not do: its edge is measured in units.

local function drawStrips(frame, token)
    -- Kept so that `Theme.paintBorder` reuses these four: the game never frees a texture.
    local kept = {}
    local ratio = Theme.pixelRatio(frame)
    local top = Theme.hairline(frame, { token = token, axis = "h", ratio = ratio,
        points = { { "TOPLEFT" }, { "TOPRIGHT" } } })
    local bottom = Theme.hairline(frame, { token = token, axis = "h", ratio = ratio,
        points = { { "BOTTOMLEFT" }, { "BOTTOMRIGHT" } } })
    local left = Theme.hairline(frame, { token = token, axis = "w", ratio = ratio, points = {
        top and { "TOPLEFT", top, "BOTTOMLEFT" } or { "TOPLEFT" },
        bottom and { "BOTTOMLEFT", bottom, "TOPLEFT" } or { "BOTTOMLEFT" } } })
    local right = Theme.hairline(frame, { token = token, axis = "w", ratio = ratio, points = {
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

-- Returns "strips", or nil when the frame cannot make a texture.
function Theme.border(frame, token)
    if type(frame) ~= "table" then return nil end
    token = token or "line.hard"
    if Theme.color(token) == nil then return nil end
    local arm = drawStrips(frame, token)
    frame._borderPath = arm
    return arm
end

-- Repaints a border that `Theme.border` drew. `alpha` overrides the token's own; 0 hides the edge
-- but keeps it. Nil for a frame without a border or an unknown token.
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

-- ── Icons ──
-- The game's own art. The tests cannot tell whether a path exists on an edition, so callers show
-- the state's glyph when a texture fails to load.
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

-- ── Glyphs ──
-- White marks in a grid of 8 by 8, drawn by `scripts/make-glyph-atlas.mjs` in this order on three
-- sheets of 16, 32 and 64 pixels a cell. The client shrinks an addon's texture without smoothing,
-- so take the sheet nearest the mark's size. A sheet whose grid changes needs a new file name:
-- updates install while the game runs, and the client may still hold the old image. Callers keep a
-- text to fall back on.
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
-- Pixels per cell, smallest first.
local GLYPH_SHEETS = { 16, 32, 64 }
local GLYPH_PATHS = GLYPH_STEM and {
    [16] = GLYPH_STEM .. "_16", [32] = GLYPH_STEM .. "_32", [64] = GLYPH_STEM .. "_64",
} or nil

Theme.GLYPH_NAMES = {}
for i = 1, #GLYPH_ORDER do Theme.GLYPH_NAMES[i] = GLYPH_ORDER[i] end
Theme.GLYPH_SHEETS = { GLYPH_SHEETS[1], GLYPH_SHEETS[2], GLYPH_SHEETS[3] }

-- The smallest sheet whose cell is at least `pixels` wide; the largest when none is, or when
-- `pixels` is not a positive number.
function Theme.glyphSheet(pixels)
    local wanted = tonumber(pixels)
    local last = GLYPH_SHEETS[#GLYPH_SHEETS]
    if wanted == nil or wanted ~= wanted or wanted <= 0 then return last end
    for i = 1, #GLYPH_SHEETS do
        if GLYPH_SHEETS[i] >= wanted - 1e-6 then return GLYPH_SHEETS[i] end
    end
    return last
end

-- The whole physical pixels that `units` cover at the scale of `region`, for `Theme.glyph`. `ratio`
-- is `Theme.pixelRatio(region)`, to save a read; it is ignored for a region that reports no scale
-- of its own.
function Theme.glyphPixels(region, units, ratio)
    local n = tonumber(units)
    if n == nil or n ~= n or n <= 0 then return nil end
    if type(region) ~= "table" then
        ratio = Theme.pixelRatio(nil)
    elseif ratio == nil or type(region.GetEffectiveScale) ~= "function" then
        ratio = regionRatio(region)
    end
    return math.max(1, math.floor(n * ratio + 1e-6))
end

-- { path, left, right, top, bottom, cell } for `SetTexture` and `SetTexCoord`, or nil for an
-- unknown name. Shared, so changing a mark while a row is drawn allocates nothing.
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

-- Not "TRILINEAR": sheets are never shrunk by half, so blending in a smaller copy only blurs the
-- mark. A client that does not take a filter gets the call without it. Returns whether the file
-- loaded.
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

-- ── The theme broadcast ──
-- Tells everything on screen to follow a changed setting without a `/reload`: "scale" sets fonts,
-- hairlines and surfaces again, "density" the row heights, "colour" every painted token, and nil
-- all three. Listeners are held weakly.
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

-- For a tree that may have moved, such as the auction dock's content between the pane and its own
-- window. Repaints when the tree now stands in another hue, and returns whether it did. The first
-- call for a tree only records its hue.
function Theme.Rescope(root)
    if type(root) ~= "table" then return false end
    -- The holder was rescaled, or the tree moved in or out of one, so its text sizes are worked out
    -- again.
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
