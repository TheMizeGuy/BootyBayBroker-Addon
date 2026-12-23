-- UI/Material.lua — what a surface is made of, published as BBB.UI.Material, and the
-- sound helper BBB.UI.Sound. Loads after UI/Theme.lua and before UI/Widgets.lua. It
-- creates no frame and registers no event at load, reads no price and sets no text.
-- Every colour is a Theme token and every size a whole number of PHYSICAL pixels; the art
-- is the addon's own white-on-transparent files under Media\Surfaces, tinted here.
--
-- THE CONTRACT
--
-- Every builder takes (frame, opts), draws on `frame`, and answers a HANDLE; none ever
-- raises, and a frame that cannot make a texture gets a handle that draws nothing.
--   handle:Paint(token, alpha)  re-tint in place (alpha overrides the token's own)
--   handle:Repaint()            re-read the palette with the token last painted
--   handle:Recut()              re-size to the pixel grid (call after resizing the frame)
--   handle:Show() / :Hide() / :SetShown(v) / :IsShown()
--   handle.regions              the textures it made, in the order drawn
--   handle.flat                 true on the flat arm (below)
--   handle.frame                the frame it made, for a shadow or a spinner
-- A builder creates every region it will ever need; Paint, Repaint, Recut, Show and Hide
-- create none. Every handle follows the theme's "colour" and "scale" broadcasts by
-- itself, and reads its token as painted on its frame: under a hue scope (Theme's hue
-- scopes) that hue's twin. Common opts: token, alpha, and layer and sublevel where the
-- builder draws on the frame itself. The defaults stack as drawn: BACKGROUND fill -7,
-- sheen -6, grain -5, shade -4; BORDER wash -6, bevel -5, lip -4, ring -2; ARTWORK pill
-- and dot.
--
--   Material.fill(frame, opts)     a filled shape covering the frame
--       opts: token ("bg.panel"), radius (0, 2, 3 or 4 units; 0), corners ("all", "top",
--             "bottom", "left" or "right": the rounded side), lit (0..1: how far the
--             fill darkens from its top to its foot), lift (0..1: how far its top is
--             lifted toward white)
--       regions: 7 rounded all round, 4 rounded on one side, 1 square
--   Material.ring(frame, opts)     a line one physical pixel wide round the frame, inside
--                                  its edge: corners cut from the Arc sheet's cell for
--                                  their size, strips between them
--       opts: token ("line.hard"), radius (0, 2, 3 or 4), capsule ("h" or "v": round ends
--             half the thin side, a pill's; thickness as the pill's)
--       regions: 8 rounded (a capsule's two end runs never shown); square it is
--                Theme.border's four strips
--   Material.pill(frame, opts)     a shape with fully round ends
--       opts: token ("thumb"), axis ("h" or "v": the long side), thickness (units, when
--             the frame's own is not yet known), lit (0..1: rounded by its light across
--             its thickness), rim (a token: a one-pixel capsule ring round it, handle.rim)
--       regions: 3, and the rim's 8
--   Material.dot(frame, opts)      a disc
--       opts: token ("accent"), size (units, 6), point (an anchor tuple, default CENTER)
--       regions: 1
--   Material.shadow(frame, opts)   a soft shadow behind and outside the frame
--       opts: token ("shadow.cast"), spread (units, 8), drop (units down, 2)
--       makes one frame (handle.frame, flagged `_decoration`, one level under its owner,
--       outside the owner's rectangle); regions: 9
--   Material.lip(frame, opts)      a light line along the top edge, added to the fill
--       opts: token ("lip"), edge ("top" or "bottom"), radius (the fill's, so the line
--             stops where the corner turns), offset (whole pixels in from the edge, 0;
--             negative lies outside it, flagged `_decoration`: the light a sunk surface
--             throws on the rim under it), pixels (thickness, 1), blend ("ADD"; "BLEND"
--             for a line that is a colour)
--       regions: 1
--   Material.shade(frame, opts)    the shade inside a sunk surface, from its top edge
--       opts: token ("shade"), height (units deep, 6; "corner": as deep as the corner is
--             cut, the margin rows inset by the corner leave), radius (as the lip's), edge
--             ("top"; "left" from the left edge; "below": outside, down from the bottom
--             edge, flagged `_decoration`: the shadow a raised surface drops)
--       regions: 1
--   Material.bevel(frame, opts)    a square frame's thickness inside its edge, lit from above
--       opts: token (the top band's, "lip"), foot (the bottom band's), units (deep, 2),
--             inset (whole pixels in from the edge, 0); the sides grade between the two
--       regions: 4
--   Material.sheen(frame, opts)    a top-lit band of light over the whole frame
--       opts: token ("sheen"), top (alpha at the top; the token's), bottom (at the foot; 0),
--             blend ("ADD")
--       regions: 1
--   Material.grain(frame, opts)    the tiled grain over a large ground
--       opts: token ("grain"), top and bottom (its alpha there as shares of the token's,
--             graded between them, for a grain fading with a band; drawn only where the
--             client grades)
--       regions: 1
--   Material.wash(frame, opts)     added light over a row or a plate
--       opts: token ("wash"), fade (true: from the leading edge to nothing at the far
--             one), points (anchor tuples; default the whole frame), blend ("ADD"),
--             shown (false builds it hidden)
--       regions: 1
--   Material.spinner(frame, opts)  the turning mark of a wait
--       opts: token ("text.mid"), size (units, 16), point (an anchor tuple, default
--             CENTER), seconds (one turn, 1)
--       makes one frame (handle.frame) holding one region and one animation group
--       (handle.group), which plays while the frame is shown and stops when it hides
--   Material.inset(frame, opts)    the client's own inset bevel inside the frame's edge,
--                                  for a ground that stands inside a client's frame
--       opts: token ("tint.host"), inset (units in from the edge, 0)
--       regions: 8 (its corners, then its top, bottom, left and right edges)
--
--   Material.surface(frame, name, opts)   a named surface, composed from Theme.material(name)
--       opts: state (the state to build in), layer, pill ("h" or "v": the fill is a pill
--             along that side, for a frame as round-ended as it is thin whatever the
--             recipe's radius: a scrollbar's track and thumb), quiet (true: at rest it
--             wears the recipe's `quiet` fields, a glyph-only chrome press's), grain
--             (false: none), sideDepth (the left shade's depth for this one; "corner")
--       answers a SURFACE, or nil for a name the theme does not ship:
--         surface:SetState(state)   "hover", "press", "disabled", "focus", "selected",
--                                   "drag" as the recipe names them; nil is rest. Re-tints,
--                                   re-lights (a state's own `lit`) and shows or hides the
--                                   parts made at build; a ring only
--                                   a state lights (a focused field's) is made the first
--                                   time a state lights it, once, and never again.
--         surface:State()           the state in force, nil at rest
--         surface:SetRecipe(name)   wear another named recipe on the parts already made, in
--                                   the state in force; false, changing nothing, for a name
--                                   the theme does not ship or a recipe of another shape
--                                   or with a part the build did not make
--         surface:Ink()             the token a caption on it wears in that state, and
--                                   whether the caption casts its shadow (false: pass
--                                   it to Theme.SetTextShadow)
--         surface:Show() / :Hide() / :SetShown(v) / :IsShown()
--         surface:Repaint() / :Recut()
--         surface:Count()           regions drawn on the frame and its shadow
--         surface.parts             the handles by role: fill, lip, base, drop, brow, foot,
--                                   shade, side, edge, ring, rim, bevel, shadow, grain
--         surface.flat              true on the flat arm
--         surface.hue               the hue scope it was built under (Theme.hueOf), whose
--                                   recipe it wears (Theme.material(name, hue)), or nil
--       regions: window 11 + a shadow's 9, chrome 2, stone 2, slate 2, well 12, card 10,
--                band 9, overlay 16 + 9, field 10 (and its ring's 8 at its first focus), a
--                press plate 9 (17 under the stone, its ring's 8 with them), tab 5, track
--                10, thumb 7; as a pill, the pill's 3 and no line or shade
--
--   Material.Rehue()   every surface whose recipe a hue changes wears the recipe of the hue
--       it stands in now (Theme.Rescope calls it when a tree moved between scopes).
--
--   UI.Sound(key)   play one of the client's interface sounds; true when it was asked for.
--       keys: press, checkOn, checkOff, tab, menuOpen, menuClose, windowOpen,
--             windowClose, page, coin, alert, alarm, sale (UI.SOUND_KEYS). The id is read
--             from SOUNDKIT by name at the call; an unknown key, a client without the id or
--             without PlaySound plays nothing, and so does every key while the player's
--             Settings switch (`sound.enabled`) is off. The caller decides when: never for a
--             greyed control.
--
-- THE FLAT ARM. Radius 0 is flat by definition: one colour texture, and a ring is four
-- strips. Anything else falls to it when the client does not load the art (SetTexture
-- answers false): the fill is one colour texture, a ring is four strips, a pill or a dot
-- a square, and a shadow, the grain and a spinner's mark draw nothing; a named surface
-- then wears its recipe's `flatEdge` as a four-strip border and no light. A client
-- without SetGradient gets fills of one tone and no shade or sheen; one without
-- SetBlendMode gets its light blended instead of added; one without texture tiling no
-- grain; one without animation groups a spinner that stands still. A client that lacks
-- one of the host bevel's atlases draws none of it (handle.flat). Each is recorded once
-- in Theme.diagnostics(), under a key in Material.NOTES.

local ADDON_NAME, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI
local Theme = UI.Theme

local floor = math.floor

local Material = {}
UI.Material = Material

local FOLDER = (type(ADDON_NAME) == "string" and ADDON_NAME ~= "")
    and ("Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\Surfaces\\") or nil

local NOTE = {
    art = "material.art", gradient = "material.gradient", blend = "material.blend",
    animation = "material.animation", tile = "material.tile", host = "material.host",
}
Material.NOTES = NOTE

-- The share of a `Round` file one corner spans, per radius, and of the `Shadow` file.
local CORNER = { [2] = 0.125, [3] = 0.1875, [4] = 0.25 }
local SHADOW_CORNER = 0.25

-- The Arc sheet has one 64-texel cell per corner size. The cell for a corner of n physical pixels
-- holds, in its top-left 4n texels, a quarter ring 4 texels wide, so the ring is drawn one pixel
-- wide. Larger corners take the last cell.
local ARC = { cells = 15, columns = 8, cell = 64, density = 4, width = 512, height = 128 }

local EMPTY = {}

local function options(opts)
    if type(opts) == "table" then return opts end
    return EMPTY
end

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

-- Makes a run of calls under one `pcall`. The run numbers its calls, sets `step` to a call's number
-- before making it, and makes only those past `from`. So a call that raises, or that the client
-- lacks, is skipped and the rest are still made.
local step = 0

local function guarded(run, ...)
    local outer, from = step, 0
    step = 0
    while not pcall(run, from, ...) and step > from do from = step end
    step = outer
end

local function has(object, method)
    return type(object) == "table" and type(object[method]) == "function"
end

local function newTexture(frame, layer, sublevel)
    if not has(frame, "CreateTexture") then return nil end
    local ok, texture = pcall(frame.CreateTexture, frame, nil, layer, nil, sublevel)
    if not ok or type(texture) ~= "table" then return nil end
    return texture
end

-- Files the client refused this session, so each is asked for once.
local refused = {}

-- Only an explicit `false` or a raise is a refusal. The filter is dropped where a client does not
-- take it.
local function load(texture, path, wrap)
    if path == nil or refused[path] or not has(texture, "SetTexture") then return false end
    local ok, loaded = pcall(texture.SetTexture, texture, path, wrap, wrap, "TRILINEAR")
    if not ok then ok, loaded = pcall(texture.SetTexture, texture, path, wrap, wrap) end
    if not ok or loaded == false then
        refused[path] = true
        return false
    end
    return true
end

local function file(name)
    return FOLDER and (FOLDER .. name) or nil
end

-- ── Handles ─────────────────────────────────────────────────────────────────

local Handle = {}
Handle.__index = Handle

function Handle:Repaint()
    local r, g, b, a = Theme.color(self.token, self.owner)
    if r == nil then return false end
    if self.alpha ~= nil then a = self.alpha end
    local paint = self.paint
    if paint ~= nil then paint(self, r, g, b, a) end
    return true
end

function Handle:Paint(token, alpha)
    if Theme.color(token) == nil then return false end
    self.token, self.alpha = token, alpha
    return self:Repaint()
end

-- `grid` keeps the frame's pixel ratio and shorter side while the parts of one surface are cut, so
-- all of them must lie on one frame. Never keep a `grid` for a later cut.
function Handle:Recut(grid)
    local cut = self.cut
    if cut ~= nil then cut(self, grid or {}) end
end

function Handle:SetShown(shown)
    shown = shown and true or false
    if self.shown == shown then return end
    self.shown = shown
    local show = self.show
    if show ~= nil then
        show(self, shown)
        return
    end
    local method = shown and "Show" or "Hide"
    if self.frame ~= nil then
        call(self.frame, method)
        return
    end
    local regions = self.regions
    for i = 1, #regions do call(regions[i], method) end
end

function Handle:Show() self:SetShown(true) end
function Handle:Hide() self:SetShown(false) end
function Handle:IsShown() return self.shown end

-- Kept on its owner, because the theme holds its followers weakly.
local function newHandle(owner, token, alpha)
    local handle = setmetatable({ owner = owner, token = token, alpha = alpha, regions = {},
        flat = false, shown = true }, Handle)
    if type(owner) == "table" then
        local kept = owner._materials
        if type(kept) ~= "table" then
            kept = {}
            owner._materials = kept
        end
        kept[#kept + 1] = handle
        Theme.Follow(handle)
    end
    return handle
end

local function vertexRun(from, regions, r, g, b, a)
    for i = from + 1, #regions do
        step = i
        regions[i]:SetVertexColor(r, g, b, a)
    end
end

local function paintVertex(handle, r, g, b, a)
    guarded(vertexRun, handle.regions, r, g, b, a)
end

local function paintColor(handle, r, g, b, a)
    local regions = handle.regions
    for i = 1, #regions do call(regions[i], "SetColorTexture", r, g, b, a) end
end

-- ── The pixel grid ──────────────────────────────────────────────────────────

local function sideOf(frame, method)
    local ok, value = call(frame, method)
    value = ok and tonumber(value) or nil
    if value == nil or value ~= value or value <= 0 or value == math.huge then return nil end
    return value
end

local function ratioOf(frame, grid)
    local ratio = grid.ratio
    if ratio == nil then
        ratio = Theme.pixelRatio(frame)
        grid.ratio = ratio
    end
    return ratio
end

-- `units` as whole physical pixels: at least one, and at most half of `within`, the side two of
-- them share.
local function wholeUnits(ratio, units, within)
    local pixels = floor(units * ratio + 0.5)
    if within ~= nil then
        local most = floor(within * ratio / 2 + 1e-6)
        if pixels > most then pixels = most end
    end
    if pixels < 1 then pixels = 1 end
    return pixels / ratio
end

local function thinSide(frame, grid)
    local thin = grid.thin
    if thin == nil then
        local wide, tall = sideOf(frame, "GetWidth"), sideOf(frame, "GetHeight")
        thin = wide or tall or false
        if wide ~= nil and tall ~= nil and tall < wide then thin = tall end
        grid.thin = thin
    end
    return thin or nil
end

local function cornerOf(handle, grid)
    local owner = handle.owner
    return wholeUnits(ratioOf(owner, grid), handle.radius, thinSide(owner, grid))
end

-- A piece covers columns a..b and rows p..q of a three-by-three grid whose inner lines stand one
-- corner in from each edge. All are anchored to the frame's corners by that one length, so
-- neighbours meet with no gap and no overlap.
local SIDE_H = { [0] = "LEFT", "LEFT", "RIGHT", "RIGHT" }
local SIDE_V = { [0] = "TOP", "TOP", "BOTTOM", "BOTTOM" }
local INWARD = { [0] = 0, 1, -1, 0 }
local POINT = {
    TOP = { LEFT = "TOPLEFT", RIGHT = "TOPRIGHT" },
    BOTTOM = { LEFT = "BOTTOMLEFT", RIGHT = "BOTTOMRIGHT" },
}

-- Works out once where each piece's two anchors hang: the frame's corner (`from`, `to`), and how
-- many corner lengths in from it each way (`fromX`, `fromY`, `toX`, `toY`).
local function settleCells(layouts)
    for _, cells in pairs(layouts) do
        for i = 1, #cells do
            local cell = cells[i]
            local a, b, p, q = cell[1] - 1, cell[2], cell[3] - 1, cell[4]
            cell.from, cell.fromX, cell.fromY = POINT[SIDE_V[p]][SIDE_H[a]], INWARD[a], -INWARD[p]
            cell.to, cell.toX, cell.toY = POINT[SIDE_V[q]][SIDE_H[b]], INWARD[b], -INWARD[q]
        end
    end
end

local function placeRun(from, regions, layout, frame, x, y, again)
    for i = floor(from / 3) + 1, #regions do
        local piece, cell, n = regions[i], layout[i], 3 * i
        if n - 2 > from then
            step = n - 2
            if again then piece:ClearAllPoints() end
        end
        if n - 1 > from then
            step = n - 1
            piece:SetPoint("TOPLEFT", frame, cell.from, cell.fromX * x, cell.fromY * y)
        end
        if n > from then
            step = n
            piece:SetPoint("BOTTOMRIGHT", frame, cell.to, cell.toX * x, cell.toY * y)
        end
    end
end

local function hangRun(from, region, owner, again, a, ra, ax, ay, b, rb, bx, by)
    if again and from < 1 then
        step = 1
        region:ClearAllPoints()
    end
    if from < 2 then
        step = 2
        region:SetPoint(a, owner, ra, ax, ay)
    end
    if from < 3 then
        step = 3
        region:SetPoint(b, owner, rb, bx, by)
    end
end

-- A piece that spans bands samples the middle one, which is solid.
local function band(k, first, last)
    if first ~= last or first == 2 then return k, 1 - k end
    if first == 1 then return 0, k end
    return 1 - k, 1
end

local function sampleRun(from, regions, layout, k)
    for i = from + 1, #regions do
        local cell = layout[i]
        local left, right = band(k, cell[1], cell[2])
        local top, bottom = band(k, cell[3], cell[4])
        step = i
        regions[i]:SetTexCoord(left, right, top, bottom)
    end
end

-- A fill's pieces by which side is rounded; a square side is one piece with the body.
local FILL = {
    all = { { 1, 1, 1, 1 }, { 2, 2, 1, 1 }, { 3, 3, 1, 1 }, { 1, 3, 2, 2 },
        { 1, 1, 3, 3 }, { 2, 2, 3, 3 }, { 3, 3, 3, 3 } },
    top = { { 1, 1, 1, 1 }, { 2, 2, 1, 1 }, { 3, 3, 1, 1 }, { 1, 3, 2, 3 } },
    bottom = { { 1, 3, 1, 2 }, { 1, 1, 3, 3 }, { 2, 2, 3, 3 }, { 3, 3, 3, 3 } },
    left = { { 1, 1, 1, 1 }, { 1, 1, 2, 2 }, { 1, 1, 3, 3 }, { 2, 3, 1, 3 } },
    right = { { 1, 2, 1, 3 }, { 3, 3, 1, 1 }, { 3, 3, 2, 2 }, { 3, 3, 3, 3 } },
}
local LAYOUT = {
    ring = { { 1, 1, 1, 1 }, { 2, 2, 1, 1 }, { 3, 3, 1, 1 }, { 1, 1, 2, 2 }, { 3, 3, 2, 2 },
        { 1, 1, 3, 3 }, { 2, 2, 3, 3 }, { 3, 3, 3, 3 } },
    nine = { { 1, 1, 1, 1 }, { 2, 2, 1, 1 }, { 3, 3, 1, 1 }, { 1, 1, 2, 2 }, { 2, 2, 2, 2 },
        { 3, 3, 2, 2 }, { 1, 1, 3, 3 }, { 2, 2, 3, 3 }, { 3, 3, 3, 3 } },
    pillH = { { 1, 1, 1, 3 }, { 2, 2, 1, 3 }, { 3, 3, 1, 3 } },
    pillV = { { 1, 3, 1, 1 }, { 1, 3, 2, 2 }, { 1, 3, 3, 3 } },
}
settleCells(FILL)
settleCells(LAYOUT)

-- `Theme.unsnap` for every piece of a part, under one guard.
local function unsnapRun(from, regions)
    for i = floor(from / 2) + 1, #regions do
        local piece, n = regions[i], 2 * i
        if n - 1 > from and piece.SetSnapToPixelGrid ~= nil then
            step = n - 1
            piece:SetSnapToPixelGrid(false)
        end
        if n > from and piece.SetTexelSnappingBias ~= nil then
            step = n
            piece:SetTexelSnappingBias(0)
        end
    end
end

-- Makes the pieces past the first: an odd step makes one, the even step after it loads its file.
-- `buildPieces` tells by the step which of the two failed.
local function makeRun(from, frame, regions, count, path, layer, sublevel)
    for i = floor(from / 2) + 2, count do
        local n = 2 * i - 3
        if n > from then
            step = n
            local piece = frame:CreateTexture(nil, layer, nil, sublevel)
            if type(piece) ~= "table" then return end
            regions[i] = piece
        end
        step = n + 1
        if not refused[path]
            and regions[i]:SetTexture(path, nil, nil, "TRILINEAR") == false then
            refused[path] = true
        end
    end
end

-- False when the client does not load the file or cannot make every piece. The first texture then
-- stays in `handle.regions` for the flat arm.
local function buildPieces(handle, frame, layout, path, layer, sublevel)
    local regions = handle.regions
    local first = newTexture(frame, layer, sublevel)
    if first == nil then return false end
    regions[1] = first
    if not load(first, path) then return false end
    local outer, from = step, 0
    step = 0
    while not pcall(makeRun, from, frame, regions, #layout, path, layer, sublevel) do
        if step % 2 == 1 then break end
        -- Asks again without the filter, which a client may not take (as in `load`).
        from = step
        local piece = regions[from / 2 + 1]
        if has(piece, "SetTexture") then
            local ok, loaded = pcall(piece.SetTexture, piece, path, nil, nil)
            if not ok or loaded == false then refused[path] = true end
        end
    end
    step = outer
    if #regions < #layout then
        for made = #regions, 2, -1 do
            call(regions[made], "Hide")
            regions[made] = nil
        end
        return false
    end
    guarded(unsnapRun, regions)
    handle.layout = layout
    return true
end

local function cutPieces(handle, grid)
    local corner, was = cornerOf(handle, grid), handle.corner
    if was == corner then return end
    handle.corner = corner
    guarded(placeRun, handle.regions, handle.layout, handle.owner, corner, corner, was ~= nil)
end

-- ── Gradients ───────────────────────────────────────────────────────────────

-- Shared by every gradient, since `SetGradient` reads them at the call.
local stops = { low = nil, high = nil, tried = false }

local function gradientStops()
    if not stops.tried then
        stops.tried = true
        local create = _G.CreateColor
        if type(create) == "function" then
            local okLow, low = pcall(create, 1, 1, 1, 1)
            local okHigh, high = pcall(create, 1, 1, 1, 1)
            if okLow and okHigh and type(low) == "table" and type(high) == "table" then
                stops.low, stops.high = low, high
            end
        end
    end
    return stops.low, stops.high
end

local function canGrade(texture)
    if has(texture, "SetGradient") and gradientStops() ~= nil then return true end
    Theme.note(NOTE.gradient)
    return false
end

-- Low is the bottom when vertical and the left when horizontal.
local function grade(texture, orientation, r1, g1, b1, a1, r2, g2, b2, a2)
    local low, high = gradientStops()
    low.r, low.g, low.b, low.a = r1, g1, b1, a1
    high.r, high.g, high.b, high.a = r2, g2, b2, a2
    return call(texture, "SetGradient", orientation, low, high)
end

-- A client without blend modes blends the light instead of adding it, which looks the same at these
-- strengths.
local function blend(texture, mode)
    if mode == nil or mode == "BLEND" then return end
    if has(texture, "SetBlendMode") and call(texture, "SetBlendMode", mode) then return end
    Theme.note(NOTE.blend)
end

-- ── Fill ────────────────────────────────────────────────────────────────────

-- The top row is `high`, the bottom row `low`, and the rows between grade from one to the other.
local function litRun(from, regions, layout, low, high)
    for i = from + 1, #regions do
        local piece, cell = regions[i], layout[i]
        step = i
        if cell[4] == 1 then
            piece:SetVertexColor(high.r, high.g, high.b, high.a)
        elseif cell[3] == 3 then
            piece:SetVertexColor(low.r, low.g, low.b, low.a)
        else
            piece:SetGradient("VERTICAL", low, high)
        end
    end
end

local function paintFill(handle, r, g, b, a)
    local regions, lit = handle.regions, handle.lit
    local lift = handle.lift or 0
    local tr, tg, tb = r + (1 - r) * lift, g + (1 - g) * lift, b + (1 - b) * lift
    local fr, fg, fb = r * (1 - lit), g * (1 - lit), b * (1 - lit)
    local graded = (lit > 0 or lift > 0) and handle.graded
    if handle.flat then
        local texture = regions[1]
        if graded then
            call(texture, "SetColorTexture", 1, 1, 1, 1)
            grade(texture, "VERTICAL", fr, fg, fb, a, tr, tg, tb, a)
        else
            call(texture, "SetColorTexture", r, g, b, a)
        end
        return
    end
    if not graded then
        paintVertex(handle, r, g, b, a)
        return
    end
    local low, high = gradientStops()
    low.r, low.g, low.b, low.a = fr, fg, fb, a
    high.r, high.g, high.b, high.a = tr, tg, tb, a
    guarded(litRun, regions, handle.layout, low, high)
end

local function litOf(value)
    local lit = tonumber(value) or 0
    if lit ~= lit or lit < 0 then return 0 end
    if lit > 1 then return 1 end
    return lit
end

function Material.fill(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "bg.panel", opts.alpha)
    handle.radius = CORNER[opts.radius] and opts.radius or 0
    handle.lit, handle.lift = litOf(opts.lit), litOf(opts.lift)
    handle.paint = paintFill
    local layout = FILL[opts.corners] or FILL.all
    local layer, sublevel = opts.layer or "BACKGROUND", opts.sublevel or -7
    local rounded = false
    if handle.radius > 0 then
        rounded = buildPieces(handle, frame, layout, file("Round" .. handle.radius), layer,
            sublevel)
    else
        handle.regions[1] = newTexture(frame, layer, sublevel)
    end
    local first = handle.regions[1]
    if first == nil then return handle end
    if rounded then
        guarded(sampleRun, handle.regions, layout, CORNER[handle.radius])
        handle.cut = cutPieces
        cutPieces(handle, opts.grid or {})
    else
        if handle.radius > 0 then Theme.note(NOTE.art) end
        handle.flat = true
        call(first, "SetAllPoints", frame)
    end
    handle.graded = (handle.lit > 0 or handle.lift > 0) and canGrade(first)
    handle:Repaint()
    return handle
end

-- ── Ring ────────────────────────────────────────────────────────────────────

local function paintStrips(handle, r, g, b, a)
    if handle.shown then Theme.paintBorder(handle.owner, handle.token, handle.alpha) end
end

local function showStrips(handle, shown)
    if shown then
        Theme.paintBorder(handle.owner, handle.token, handle.alpha)
    else
        Theme.paintBorder(handle.owner, handle.token, 0)
    end
end

-- By index in `LAYOUT.ring`: the corners are art, the runs between them strips one physical pixel
-- thick.
local RING_CORNERS = { [1] = { false, false }, [3] = { true, false }, [6] = { false, true },
    [8] = { true, true } }
local RING_RUNS = {
    [2] = { "TOPLEFT", "TOPRIGHT", "h", 1, 0 }, [7] = { "BOTTOMLEFT", "BOTTOMRIGHT", "h", 1, 0 },
    [4] = { "TOPLEFT", "BOTTOMLEFT", "w", 0, 1 }, [5] = { "TOPRIGHT", "BOTTOMRIGHT", "w", 0, 1 },
}
-- The direction inward from each end of a run, as signs for x and y.
for _, run in pairs(RING_RUNS) do
    run.x1, run.y1 = run[1]:find("LEFT") and 1 or -1, run[1]:find("TOP") and -1 or 1
    run.x2, run.y2 = run[2]:find("LEFT") and 1 or -1, run[2]:find("TOP") and -1 or 1
end

local function arcCell(pixels)
    local n = math.max(1, math.min(ARC.cells, pixels))
    local column = (n - 1) % ARC.columns
    local row = (n - 1 - column) / ARC.columns
    local x0, y0, span = column * ARC.cell, row * ARC.cell, n * ARC.density
    return x0 / ARC.width, (x0 + span) / ARC.width, y0 / ARC.height, (y0 + span) / ARC.height
end

local function ringRun(from, regions, owner, x, y, again, left, right, top, bottom)
    local n = 0
    for i, mirror in pairs(RING_CORNERS) do
        local piece, cell = regions[i], LAYOUT.ring[i]
        if again and n + 1 > from then
            step = n + 1
            piece:ClearAllPoints()
        end
        if n + 2 > from then
            step = n + 2
            piece:SetPoint("TOPLEFT", owner, cell.from, cell.fromX * x, cell.fromY * y)
        end
        if n + 3 > from then
            step = n + 3
            piece:SetPoint("BOTTOMRIGHT", owner, cell.to, cell.toX * x, cell.toY * y)
        end
        n = n + 4
        if n > from then
            step = n
            local mirrorX, mirrorY = mirror[1], mirror[2]
            piece:SetTexCoord(mirrorX and right or left, mirrorX and left or right,
                mirrorY and bottom or top, mirrorY and top or bottom)
        end
    end
    for i, run in pairs(RING_RUNS) do
        local strip, dx, dy = regions[i], run[4] * x, run[5] * y
        if again and n + 1 > from then
            step = n + 1
            strip:ClearAllPoints()
        end
        if n + 2 > from then
            step = n + 2
            strip:SetPoint(run[1], owner, run[1], run.x1 * dx, run.y1 * dy)
        end
        n = n + 3
        if n > from then
            step = n
            strip:SetPoint(run[2], owner, run[2], run.x2 * dx, run.y2 * dy)
        end
    end
end

local function cutRing(handle, grid)
    local owner = handle.owner
    local corner, cornerX, cornerY, thin
    if handle.capsule ~= nil then
        -- Round ends: the cap along the pill, which must match `cutPill`'s, and half the thin side
        -- across it, so the arcs meet at the middle of each end.
        local ratio = ratioOf(owner, grid)
        thin = handle.thickness
            or sideOf(owner, handle.capsule == "v" and "GetWidth" or "GetHeight") or 6
        corner = math.max(1, floor(thin * ratio / 2 + 0.5)) / ratio
        if handle.capsule == "v" then
            cornerX, cornerY = thin / 2, corner
        else
            cornerX, cornerY = corner, thin / 2
        end
    else
        corner = cornerOf(handle, grid)
        cornerX, cornerY = corner, corner
    end
    local pixels, again = floor(corner * ratioOf(owner, grid) + 0.5), handle.corner ~= nil
    if handle.corner == corner and handle.cutPixels == pixels and handle.cutThin == thin then
        return
    end
    handle.corner, handle.cutPixels = corner, pixels
    if thin ~= nil then handle.cutThin = thin end
    guarded(ringRun, handle.regions, owner, cornerX, cornerY, again, arcCell(pixels))
end

local function ringInkRun(from, regions, r, g, b, a)
    for i = from + 1, #regions do
        step = i
        if RING_CORNERS[i] then
            regions[i]:SetVertexColor(r, g, b, a)
        else
            regions[i]:SetColorTexture(r, g, b, a)
        end
    end
end

local function paintRing(handle, r, g, b, a)
    guarded(ringInkRun, handle.regions, r, g, b, a)
end

-- A capsule's runs across its round ends have no length, so they are never shown.
local CAPSULE_SPARE = { h = { [4] = true, [5] = true }, v = { [2] = true, [7] = true } }

local function showRing(handle, shown)
    local regions, spare = handle.regions, CAPSULE_SPARE[handle.capsule or ""]
    for i = 1, #regions do
        call(regions[i], (shown and not (spare and spare[i])) and "Show" or "Hide")
    end
end

-- On false the first piece is left for the flat arm.
local function buildRing(handle, frame, layer, sublevel, grid)
    local regions, path = handle.regions, file("Arc")
    for i = 1, #LAYOUT.ring do
        local piece = newTexture(frame, layer, sublevel)
        if piece == nil or (RING_CORNERS[i] and not load(piece, path)) then
            for made = #regions, 2, -1 do
                call(regions[made], "Hide")
                regions[made] = nil
            end
            if piece ~= nil and regions[1] == nil then regions[1] = piece end
            return false
        end
        regions[i] = piece
        Theme.unsnap(piece)
        local run = RING_RUNS[i]
        if run ~= nil then Theme.SetPixelSize(piece, 1, run[3], ratioOf(frame, grid)) end
    end
    handle.layout = LAYOUT.ring
    return true
end

function Material.ring(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "line.hard", opts.alpha)
    handle.radius = CORNER[opts.radius] and opts.radius or 0
    if opts.capsule == "h" or opts.capsule == "v" then
        handle.capsule, handle.thickness = opts.capsule, tonumber(opts.thickness)
    end
    local grid = opts.grid or {}
    local rounded = (handle.radius > 0 or handle.capsule ~= nil)
        and buildRing(handle, frame, opts.layer or "BORDER", opts.sublevel or -2, grid)
    if rounded then
        handle.paint, handle.cut, handle.show = paintRing, cutRing, showRing
        cutRing(handle, grid)
        handle:Repaint()
        showRing(handle, true)
        return handle
    end
    -- The flat arm: the frame's own border strips, one set per frame, re-tinted for every state.
    local spare = handle.regions[1]
    if spare ~= nil then
        call(spare, "Hide")
        handle.regions[1] = nil
    end
    if handle.radius > 0 or handle.capsule ~= nil then Theme.note(NOTE.art) end
    handle.flat = true
    if type(frame) == "table" then
        if frame._borderPath == nil then Theme.border(frame, handle.token) end
        if type(frame._borderStrips) == "table" then handle.regions = frame._borderStrips end
    end
    handle.paint, handle.show = paintStrips, showStrips
    handle:Repaint()
    return handle
end

-- ── Pill and dot ────────────────────────────────────────────────────────────

-- The run between the caps samples one texel about the disc's middle column, because some renderers
-- skip a sample of no width.
local MID_LOW, MID_HIGH = 0.5 - 1 / 128, 0.5 + 1 / 128
local PILL_COORDS = {
    h = { { 0, 0.5, 0, 1 }, { MID_LOW, MID_HIGH, 0, 1 }, { 0.5, 1, 0, 1 } },
    v = { { 0, 1, 0, 0.5 }, { 0, 1, MID_LOW, MID_HIGH }, { 0, 1, 0.5, 1 } },
}

local function cutPill(handle, grid)
    local owner = handle.owner
    local thickness = handle.thickness
        or sideOf(owner, handle.axis == "v" and "GetWidth" or "GetHeight") or 6
    local ratio = ratioOf(owner, grid)
    local pixels = floor(thickness * ratio / 2 + 0.5)
    if pixels < 1 then pixels = 1 end
    local cap, was = pixels / ratio, handle.corner
    if was == cap then return end
    handle.corner = cap
    guarded(placeRun, handle.regions, handle.layout, owner, cap, cap, was ~= nil)
end

local function paintSolid(handle, r, g, b, a)
    if handle.flat then
        paintColor(handle, r, g, b, a)
    else
        paintVertex(handle, r, g, b, a)
    end
end

local function showPill(handle, shown)
    local regions = handle.regions
    for i = 1, #regions do call(regions[i], shown and "Show" or "Hide") end
    if handle.rim ~= nil then handle.rim:SetShown(shown) end
end

-- Lighter on the side the light comes from: the top of a lying pill, the left of a standing one.
local function paintPill(handle, r, g, b, a)
    local lit = handle.lit
    if handle.flat or not handle.graded or lit <= 0 then
        paintSolid(handle, r, g, b, a)
        return
    end
    local lr, lg, lb = r + (1 - r) * lit, g + (1 - g) * lit, b + (1 - b) * lit
    local dr, dg, db = r * (1 - lit), g * (1 - lit), b * (1 - lit)
    local regions = handle.regions
    for i = 1, #regions do
        if handle.axis == "v" then
            grade(regions[i], "HORIZONTAL", lr, lg, lb, a, dr, dg, db, a)
        else
            grade(regions[i], "VERTICAL", dr, dg, db, a, lr, lg, lb, a)
        end
    end
end

function Material.pill(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "thumb", opts.alpha)
    handle.axis = opts.axis == "v" and "v" or "h"
    handle.thickness = tonumber(opts.thickness)
    handle.lit = litOf(opts.lit)
    handle.paint = paintPill
    local layout = handle.axis == "v" and LAYOUT.pillV or LAYOUT.pillH
    local layer, sublevel = opts.layer or "ARTWORK", opts.sublevel
    if buildPieces(handle, frame, layout, file("Disc"), layer, sublevel) then
        local coords, grid = PILL_COORDS[handle.axis], opts.grid or {}
        for i = 1, #handle.regions do
            local c = coords[i]
            call(handle.regions[i], "SetTexCoord", c[1], c[2], c[3], c[4])
        end
        handle.cut = cutPill
        cutPill(handle, grid)
        handle.graded = handle.lit > 0 and canGrade(handle.regions[1])
        if Theme.color(opts.rim) ~= nil then
            handle.rim = Material.ring(frame, { token = opts.rim, capsule = handle.axis,
                thickness = handle.thickness, layer = layer, sublevel = (sublevel or 0) + 1,
                grid = grid })
            handle.show = showPill
        end
    elseif handle.regions[1] ~= nil then
        Theme.note(NOTE.art)
        handle.flat = true
        call(handle.regions[1], "SetAllPoints", frame)
    end
    handle:Repaint()
    return handle
end

-- `tuple` is { point, relativeTo, relativePoint, x, y }.
local function anchor(region, parent, tuple)
    if type(tuple) ~= "table" or type(tuple[1]) ~= "string" then
        call(region, "SetPoint", "CENTER", parent, "CENTER", 0, 0)
        return
    end
    local relative = tuple[2]
    if relative == nil then relative = parent end
    call(region, "SetPoint", tuple[1], relative, tuple[3] or tuple[1],
        tonumber(tuple[4]) or 0, tonumber(tuple[5]) or 0)
end

local function cutSquare(handle, grid)
    local size = wholeUnits(ratioOf(handle.owner, grid), handle.size)
    if handle.cutSize == size then return end
    handle.cutSize = size
    call(handle.sized, "SetSize", size, size)
end

function Material.dot(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "accent", opts.alpha)
    handle.size = tonumber(opts.size) or 6
    handle.paint, handle.cut = paintSolid, cutSquare
    local texture = newTexture(frame, opts.layer or "ARTWORK", opts.sublevel)
    if texture == nil then return handle end
    handle.regions[1], handle.sized = texture, texture
    if load(texture, file("Disc")) then
        Theme.unsnap(texture)
    else
        Theme.note(NOTE.art)
        handle.flat = true
    end
    anchor(texture, frame, opts.point)
    cutSquare(handle, opts.grid or {})
    handle:Repaint()
    return handle
end

-- ── Shadow ──────────────────────────────────────────────────────────────────

local function cutShadow(handle, grid)
    local owner, decor = handle.owner, handle.frame
    local ratio = ratioOf(owner, grid)
    local spread = wholeUnits(ratio, handle.spread)
    local drop = handle.drop > 0 and wholeUnits(ratio, handle.drop) or 0
    local was = handle.corner
    if was == spread and handle.cutDrop == drop then return end
    handle.corner, handle.cutDrop = spread, drop
    guarded(hangRun, decor, owner, was ~= nil, "TOPLEFT", "TOPLEFT", -spread, spread - drop,
        "BOTTOMRIGHT", "BOTTOMRIGHT", spread, -spread - drop)
    if was ~= spread then
        guarded(placeRun, handle.regions, LAYOUT.nine, decor, spread, spread, was ~= nil)
    end
end

function Material.shadow(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "shadow.cast", opts.alpha)
    handle.spread = tonumber(opts.spread) or 8
    handle.drop = tonumber(opts.drop) or 2
    handle.paint = paintVertex
    handle.flat = true
    local path = file("Shadow")
    local create = _G.CreateFrame
    if type(create) ~= "function" or type(frame) ~= "table" then return handle end
    if path == nil or refused[path] then
        Theme.note(NOTE.art)
        return handle
    end
    local ok, decor = pcall(create, "Frame", nil, frame)
    if not ok or type(decor) ~= "table" then return handle end
    -- `_decoration` marks scenery that may lie outside its owner, which the layout tests then
    -- allow.
    decor._decoration = true
    handle.frame = decor
    local okLevel, level = call(frame, "GetFrameLevel")
    level = okLevel and tonumber(level) or nil
    if level ~= nil then call(decor, "SetFrameLevel", math.max(0, level - 1)) end
    call(decor, "EnableMouse", false)
    if not buildPieces(handle, decor, LAYOUT.nine, path, "BACKGROUND", -8) then
        Theme.note(NOTE.art)
        call(decor, "Hide")
        return handle
    end
    handle.flat = false
    guarded(sampleRun, handle.regions, LAYOUT.nine, SHADOW_CORNER)
    handle.cut = cutShadow
    cutShadow(handle, opts.grid or {})
    handle:Repaint()
    return handle
end

-- ── Light and shade ─────────────────────────────────────────────────────────

-- In from each end by the corner, and in from the edge by `offset` pixels (out from it when
-- negative).
local function cutLine(handle, grid)
    local owner, line = handle.owner, handle.regions[1]
    local inset = handle.radius > 0 and cornerOf(handle, grid) or 0
    local offset = handle.offset ~= 0 and Theme.px(owner, handle.offset, ratioOf(owner, grid)) or 0
    local was = handle.corner
    if was == inset and handle.cutOffset == offset then return end
    handle.corner, handle.cutOffset = inset, offset
    if offset > 0 then inset = inset + offset end
    if handle.edge == "bottom" then
        guarded(hangRun, line, owner, was ~= nil, "BOTTOMLEFT", "BOTTOMLEFT", inset, offset,
            "BOTTOMRIGHT", "BOTTOMRIGHT", -inset, offset)
    else
        guarded(hangRun, line, owner, was ~= nil, "TOPLEFT", "TOPLEFT", inset, -offset,
            "TOPRIGHT", "TOPRIGHT", -inset, -offset)
    end
end

function Material.lip(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "lip", opts.alpha)
    handle.radius = CORNER[opts.radius] and opts.radius or 0
    handle.edge = opts.edge == "bottom" and "bottom" or "top"
    handle.offset = tonumber(opts.offset) or 0
    handle.offset = handle.offset < 0 and math.ceil(handle.offset) or math.floor(handle.offset)
    handle.paint, handle.cut = paintColor, cutLine
    local line = newTexture(frame, opts.layer or "BORDER", opts.sublevel or -4)
    if line == nil then return handle end
    handle.regions[1] = line
    if handle.offset < 0 then line._decoration = true end
    local grid = opts.grid or {}
    Theme.SetPixelSize(line, opts.pixels, "h", ratioOf(frame, grid))
    blend(line, opts.blend or "ADD")
    cutLine(handle, grid)
    handle:Repaint()
    return handle
end

-- Falls inward from the top or left edge, or outside, down from the bottom one: the shadow a raised
-- surface drops.
local function cutShade(handle, grid)
    local owner, texture = handle.owner, handle.regions[1]
    local inset = handle.radius > 0 and cornerOf(handle, grid) or 0
    local depth = handle.height == "corner" and inset
        or Theme.snap(owner, handle.height, ratioOf(owner, grid))
    local was = handle.corner
    handle.corner = inset
    if was == inset then
        depth = handle.cutDepth ~= depth and depth or nil
    elseif handle.edge == "left" then
        guarded(hangRun, texture, owner, was ~= nil, "TOPLEFT", "TOPLEFT", 0, -inset,
            "BOTTOMLEFT", "BOTTOMLEFT", 0, inset)
    elseif handle.edge == "below" then
        guarded(hangRun, texture, owner, was ~= nil, "TOPLEFT", "BOTTOMLEFT", inset, 0,
            "TOPRIGHT", "BOTTOMRIGHT", -inset, 0)
    else
        guarded(hangRun, texture, owner, was ~= nil, "TOPLEFT", "TOPLEFT", inset, 0,
            "TOPRIGHT", "TOPRIGHT", -inset, 0)
    end
    if depth == nil then return end
    handle.cutDepth = depth
    call(texture, handle.edge == "left" and "SetWidth" or "SetHeight", depth)
end

local function paintShade(handle, r, g, b, a)
    if handle.edge == "left" then
        grade(handle.regions[1], "HORIZONTAL", r, g, b, a, r, g, b, 0)
    else
        grade(handle.regions[1], "VERTICAL", r, g, b, 0, r, g, b, a)
    end
end

-- Nil, and nothing drawn, where the client cannot grade.
local function gradedTexture(handle, frame, layer, sublevel)
    local texture = newTexture(frame, layer, sublevel)
    if texture == nil then return nil end
    handle.regions[1] = texture
    if not canGrade(texture) then
        handle.flat = true
        handle.paint = nil
        call(texture, "Hide")
        return nil
    end
    call(texture, "SetColorTexture", 1, 1, 1, 1)
    return texture
end

function Material.shade(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "shade", opts.alpha)
    handle.radius = CORNER[opts.radius] and opts.radius or 0
    handle.height = opts.height == "corner" and "corner" or tonumber(opts.height) or 6
    handle.edge = (opts.edge == "left" or opts.edge == "below") and opts.edge or "top"
    handle.paint = paintShade
    local texture = gradedTexture(handle, frame, opts.layer or "BACKGROUND", opts.sublevel or -4)
    if texture == nil then return handle end
    if handle.edge == "below" then texture._decoration = true end
    handle.cut = cutShade
    cutShade(handle, opts.grid or {})
    handle:Repaint()
    return handle
end

local function paintSheen(handle, r, g, b, a)
    local top, bottom = handle.top, handle.bottom
    grade(handle.regions[1], "VERTICAL", r, g, b, bottom, r, g, b, top == nil and a or top)
end

function Material.sheen(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "sheen", opts.alpha)
    handle.top, handle.bottom = tonumber(opts.top), tonumber(opts.bottom) or 0
    handle.paint = paintSheen
    local texture = gradedTexture(handle, frame, opts.layer or "BACKGROUND", opts.sublevel or -6)
    if texture == nil then return handle end
    call(texture, "SetAllPoints", frame)
    blend(texture, opts.blend or "ADD")
    handle:Repaint()
    return handle
end

-- `top` and `bottom` are shares of the token's own alpha.
local function paintGrainFade(handle, r, g, b, a)
    grade(handle.regions[1], "VERTICAL", r, g, b, a * handle.bottom, r, g, b, a * handle.top)
end

function Material.grain(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "grain", opts.alpha)
    handle.paint = paintVertex
    local texture = newTexture(frame, opts.layer or "BACKGROUND", opts.sublevel or -5)
    if texture == nil then return handle end
    handle.regions[1] = texture
    local tiles = has(texture, "SetHorizTile") and has(texture, "SetVertTile")
    local fades = opts.top ~= nil or opts.bottom ~= nil
    local drawn = tiles and load(texture, file("Grain"), "REPEAT")
    if not drawn then Theme.note(tiles and NOTE.art or NOTE.tile) end
    -- A grain that should fade but cannot is not drawn at all.
    if not drawn or (fades and not canGrade(texture)) then
        handle.flat = true
        handle.paint = nil
        call(texture, "Hide")
        return handle
    end
    if fades then
        handle.top, handle.bottom = tonumber(opts.top) or 1, tonumber(opts.bottom) or 1
        handle.paint = paintGrainFade
    end
    call(texture, "SetHorizTile", true)
    call(texture, "SetVertTile", true)
    call(texture, "SetAllPoints", frame)
    handle:Repaint()
    return handle
end

local function paintFade(handle, r, g, b, a)
    grade(handle.regions[1], "HORIZONTAL", r, g, b, a, r, g, b, 0)
end

function Material.wash(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "wash", opts.alpha)
    handle.paint = paintColor
    local texture = newTexture(frame, opts.layer or "BORDER", opts.sublevel or -6)
    if texture == nil then return handle end
    handle.regions[1] = texture
    local points = opts.points
    if type(points) == "table" and #points > 0 then
        for i = 1, #points do anchor(texture, frame, points[i]) end
    else
        call(texture, "SetAllPoints", frame)
    end
    blend(texture, opts.blend or "ADD")
    if opts.fade == true and canGrade(texture) then
        call(texture, "SetColorTexture", 1, 1, 1, 1)
        handle.paint = paintFade
    end
    handle:Repaint()
    if opts.shown == false then handle:Hide() end
    return handle
end

-- ── Bevel ───────────────────────────────────────────────────────────────────

-- Pieces in order: top, bottom, left, right. The sides grade from the top's token to the foot's.
local function span(region, owner, again, fromPoint, x1, y1, toPoint, x2, y2)
    guarded(hangRun, region, owner, again, "TOPLEFT", fromPoint, x1, y1,
        "BOTTOMRIGHT", toPoint, x2, y2)
end

local function cutBevel(handle, grid)
    local owner, regions = handle.owner, handle.regions
    local ratio = ratioOf(owner, grid)
    local depth = wholeUnits(ratio, handle.units, thinSide(owner, grid))
    local inset = handle.inset > 0 and Theme.px(owner, handle.inset, ratio) or 0
    local again = handle.corner ~= nil
    if handle.corner == depth and handle.cutInset == inset then return end
    handle.corner, handle.cutInset = depth, inset
    local o, d = inset, inset + depth
    span(regions[1], owner, again, "TOPLEFT", o, -o, "TOPRIGHT", -o, -d)
    span(regions[2], owner, again, "BOTTOMLEFT", o, d, "BOTTOMRIGHT", -o, o)
    span(regions[3], owner, again, "TOPLEFT", o, -d, "BOTTOMLEFT", d, d)
    span(regions[4], owner, again, "TOPRIGHT", -d, -d, "BOTTOMRIGHT", -o, d)
end

local function paintBevel(handle, r, g, b, a)
    local regions = handle.regions
    local fr, fg, fb, fa = Theme.color(handle.foot, handle.owner)
    if fr == nil then fr, fg, fb, fa = r, g, b, a end
    call(regions[1], "SetColorTexture", r, g, b, a)
    call(regions[2], "SetColorTexture", fr, fg, fb, fa)
    for i = 3, 4 do
        if handle.graded then
            grade(regions[i], "VERTICAL", fr, fg, fb, fa, r, g, b, a)
        else
            call(regions[i], "SetColorTexture", r, g, b, a)
        end
    end
end

function Material.bevel(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "lip", opts.alpha)
    handle.foot = opts.foot or handle.token
    handle.units = tonumber(opts.units) or 2
    handle.inset = math.max(0, math.floor(tonumber(opts.inset) or 0))
    handle.paint, handle.cut = paintBevel, cutBevel
    for i = 1, 4 do
        local strip = newTexture(frame, opts.layer or "BORDER", opts.sublevel or -5)
        if strip == nil then
            for made = #handle.regions, 1, -1 do
                call(handle.regions[made], "Hide")
                handle.regions[made] = nil
            end
            handle.paint, handle.cut, handle.flat = nil, nil, true
            return handle
        end
        Theme.unsnap(strip)
        handle.regions[i] = strip
    end
    handle.graded = canGrade(handle.regions[3])
    if handle.graded then
        for i = 3, 4 do call(handle.regions[i], "SetColorTexture", 1, 1, 1, 1) end
    end
    cutBevel(handle, opts.grid or {})
    handle:Repaint()
    return handle
end

-- ── The host's own art ──────────────────────────────────────────────────────

-- The art of the client's `InsetFrameTemplate`: four corners, then each edge tiled between two of
-- them. The bottom corners stay inside the frame, where the client hangs them a unit under it.
local INSET = {
    { atlas = "UI-Frame-InnerTopLeft", point = "TOPLEFT" },
    { atlas = "UI-Frame-InnerTopRight", point = "TOPRIGHT" },
    { atlas = "UI-Frame-InnerBotLeftCorner", point = "BOTTOMLEFT" },
    { atlas = "UI-Frame-InnerBotRight", point = "BOTTOMRIGHT" },
    { atlas = "_UI-Frame-InnerTopTile", from = 1, to = 2, point = "TOPLEFT", far = "TOPRIGHT" },
    { atlas = "_UI-Frame-InnerBotTile", from = 3, to = 4, point = "BOTTOMLEFT",
        far = "BOTTOMRIGHT" },
    { atlas = "!UI-Frame-InnerLeftTile", from = 1, to = 3, point = "TOPLEFT", far = "BOTTOMLEFT" },
    { atlas = "!UI-Frame-InnerRightTile", from = 2, to = 4, point = "TOPRIGHT",
        far = "BOTTOMRIGHT" },
}

local function atlasInfo(name)
    local api = _G.C_Texture
    local fn = type(api) == "table" and api.GetAtlasInfo or nil
    if type(fn) ~= "function" then return nil end
    local ok, info = pcall(fn, name)
    if not ok or type(info) ~= "table" then return nil end
    return info
end

local function cutInset(handle)
    local owner, regions = handle.owner, handle.regions
    local inset = handle.inset ~= 0 and Theme.snap(owner, handle.inset) or 0
    for i = 1, #INSET do
        local piece, region = INSET[i], regions[i]
        call(region, "ClearAllPoints")
        if piece.from == nil then
            local x = (piece.point == "TOPLEFT" or piece.point == "BOTTOMLEFT") and inset or -inset
            local y = (piece.point == "TOPLEFT" or piece.point == "TOPRIGHT") and -inset or inset
            call(region, "SetPoint", piece.point, owner, piece.point, x, y)
        else
            call(region, "SetPoint", piece.point, regions[piece.from], piece.far, 0, 0)
            call(region, "SetPoint", piece.far, regions[piece.to], piece.point, 0, 0)
        end
    end
end

function Material.inset(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "tint.host", opts.alpha)
    handle.inset = tonumber(opts.inset) or 0
    handle.flat = true
    local infos = {}
    for i = 1, #INSET do
        infos[i] = atlasInfo(INSET[i].atlas)
        if infos[i] == nil then
            Theme.note(NOTE.host)
            return handle
        end
    end
    for i = 1, #INSET do
        local texture = newTexture(frame, opts.layer or "BORDER", opts.sublevel or -5)
        local drawn = texture ~= nil
        if drawn then
            call(texture, "SetHorizTile", infos[i].tilesHorizontally and true or false)
            call(texture, "SetVertTile", infos[i].tilesVertically and true or false)
            drawn = call(texture, "SetAtlas", INSET[i].atlas, true)
        end
        if not drawn then
            call(texture, "Hide")
            for made = #handle.regions, 1, -1 do
                call(handle.regions[made], "Hide")
                handle.regions[made] = nil
            end
            -- A frame that makes no texture says nothing about the client's art.
            if texture ~= nil then Theme.note(NOTE.host) end
            return handle
        end
        handle.regions[i] = texture
    end
    handle.flat = false
    handle.paint, handle.cut = paintVertex, cutInset
    cutInset(handle)
    handle:Repaint()
    return handle
end

-- ── Spinner ─────────────────────────────────────────────────────────────────

local function spinnerShown(holder)
    local handle = holder._spinner
    if handle ~= nil and handle.group ~= nil then call(handle.group, "Play") end
end

local function spinnerHidden(holder)
    local handle = holder._spinner
    if handle ~= nil and handle.group ~= nil then call(handle.group, "Stop") end
end

-- Another size in pixels may need another glyph sheet.
local function cutSpinner(handle, grid)
    cutSquare(handle, grid)
    local mark = handle.regions[1]
    if mark == nil or handle.flat then return end
    local ratio = ratioOf(handle.owner, grid)
    local glyph = Theme.glyph("spinner",
        Theme.glyphPixels(handle.owner, wholeUnits(ratio, handle.size), ratio))
    if glyph == nil or handle.sheet == glyph.path then return end
    if Theme.loadGlyph(mark, glyph.path) then
        handle.sheet = glyph.path
        call(mark, "SetTexCoord", glyph.left, glyph.right, glyph.top, glyph.bottom)
    end
end

function Material.spinner(frame, opts)
    opts = options(opts)
    local handle = newHandle(frame, opts.token or "text.mid", opts.alpha)
    handle.size = tonumber(opts.size) or 16
    handle.paint, handle.cut = paintVertex, cutSquare
    local create = _G.CreateFrame
    if type(create) ~= "function" or type(frame) ~= "table" then return handle end
    local ok, holder = pcall(create, "Frame", nil, frame)
    if not ok or type(holder) ~= "table" then return handle end
    handle.frame, handle.sized = holder, holder
    holder._spinner = handle
    anchor(holder, frame, opts.point)
    local grid = opts.grid or {}
    cutSquare(handle, grid)
    local ratio = ratioOf(frame, grid)
    local glyph = Theme.glyph("spinner",
        Theme.glyphPixels(frame, wholeUnits(ratio, handle.size), ratio))
    local mark = newTexture(holder, "ARTWORK")
    if mark == nil then return handle end
    handle.regions[1] = mark
    call(mark, "SetAllPoints", holder)
    if glyph == nil or not Theme.loadGlyph(mark, glyph.path) then
        Theme.note(NOTE.art)
        handle.flat = true
        call(mark, "Hide")
        return handle
    end
    handle.sheet, handle.cut = glyph.path, cutSpinner
    call(mark, "SetTexCoord", glyph.left, glyph.right, glyph.top, glyph.bottom)
    handle:Repaint()
    local _, group = call(mark, "CreateAnimationGroup")
    local _, turn = call(group, "CreateAnimation", "Rotation")
    if type(turn) ~= "table" then
        Theme.note(NOTE.animation)
        return handle
    end
    call(turn, "SetDegrees", -360)
    call(turn, "SetDuration", tonumber(opts.seconds) or 1)
    call(group, "SetLooping", "REPEAT")
    handle.group = group
    call(holder, "SetScript", "OnShow", spinnerShown)
    call(holder, "SetScript", "OnHide", spinnerHidden)
    local okVisible, visible = call(holder, "IsVisible")
    if okVisible and visible then call(group, "Play") end
    return handle
end

-- ── Named surfaces ──────────────────────────────────────────────────────────

local Surface = {}
Surface.__index = Surface

-- Both rely on recipes never being changed. `looks`: a recipe's fields as each state wears them,
-- with rest under `quiet` (true or false). `drawn`: the names that some state draws.
local looks = setmetatable({}, { __mode = "k" })
local drawn = setmetatable({}, { __mode = "k" })

-- What the surface wears now: the state's own fields over the recipe's. A field set to `false`
-- hides its part, and reads nil here.
local function lookOf(surface)
    local recipe, state = surface.recipe, surface.state
    local kept, key = looks[recipe], state
    if kept == nil then
        kept = {}
        looks[recipe] = kept
    end
    if key == nil then key = surface.quiet end
    local look = kept[key]
    if look == nil then
        look = {}
        for name, value in pairs(recipe) do look[name] = value or nil end
        local over = recipe.quiet
        if state ~= nil then over = recipe.states and recipe.states[state] end
        if over and key then
            for name, value in pairs(over) do look[name] = value or nil end
        end
        kept[key] = look
    end
    return look
end

-- Whether any state draws `key`, so the part must be made at build.
local function uses(recipe, key)
    local names = drawn[recipe]
    if names == nil then
        names = {}
        for name, value in pairs(recipe) do names[name] = value and true or nil end
        for _, state in pairs(recipe.states or EMPTY) do
            for name, value in pairs(state) do names[name] = value and true or names[name] end
        end
        drawn[recipe] = names
    end
    return names[key] == true
end

local function dress(part, token, shown)
    if part == nil then return end
    if token ~= nil and (part.token ~= token or part.alpha ~= nil) then part:Paint(token) end
    part:SetShown(shown and token ~= nil)
end

-- Made at the first state that asks for it, since most fields are never focused.
local function lateRing(surface, look)
    if surface.parts.ring ~= nil or look.ring == nil then return end
    surface.parts.ring = Material.ring(surface.frame, { token = "line.focus",
        radius = surface.recipe.radius or 0, sublevel = -1 })
end

local LIGHTS = { "lip", "foot", "shade", "side", "brow", "base", "drop" }

local function apply(surface)
    local parts, frame, look = surface.parts, surface.frame, lookOf(surface)
    local visible = surface.shown and not look.hidden
    local fill, ground = parts.fill, look.ground
    -- A state may change the light: a greyed plate is of one tone.
    if fill ~= nil and fill.lit ~= nil and fill.axis == nil then
        local lit, lift = litOf(look.lit), litOf(look.lift)
        if fill.lit ~= lit or fill.lift ~= lift then
            fill.lit, fill.lift = lit, lift
            fill.graded = (lit > 0 or lift > 0) and fill.regions[1] ~= nil
                and canGrade(fill.regions[1])
            if fill.token == ground and fill.alpha == nil then fill:Repaint() end
        end
    end
    dress(fill, ground, visible)
    if surface.flat then
        -- The edge names the control where no plate does, so it stays when the fill goes.
        local edge = look.flatEdge
        if frame._borderPath ~= nil then
            if surface.shown and edge ~= nil then
                Theme.paintBorder(frame, edge)
            else
                Theme.paintBorder(frame, "line.hard", 0)
            end
        end
        return
    end
    for i = 1, #LIGHTS do
        local key = LIGHTS[i]
        dress(parts[key], look[key], visible)
    end
    dress(parts.edge, look.edge, visible)
    lateRing(surface, look)
    dress(parts.ring, look.ring, visible)
    dress(parts.rim, look.rim, visible)
    if parts.grain ~= nil then parts.grain:SetShown(visible) end
    if parts.shadow ~= nil then parts.shadow:SetShown(visible) end
    if parts.bevel ~= nil then parts.bevel:SetShown(visible) end
end

function Surface:SetState(state)
    if state == "rest" then state = nil end
    if self.state == state then return end
    self.state = state
    apply(self)
end

function Surface:State() return self.state end

local PARTS = { "lip", "foot", "shade", "side", "brow", "base", "drop", "edge", "ring", "rim",
    "grain", "shadow", "bevel" }

-- The same shape, and no part the build did not make. The ring is made later, on demand.
local function fits(surface, recipe)
    local built = surface.recipe
    if surface.pill == nil and ((recipe.radius or 0) ~= (built.radius or 0)
        or recipe.corners ~= built.corners) then
        return false
    end
    if surface.flat then
        return surface.frame._borderPath ~= nil or not uses(recipe, "flatEdge")
    end
    for i = 1, #PARTS do
        local key = PARTS[i]
        if key ~= "ring" and surface.parts[key] == nil and uses(recipe, key) then
            return false
        end
    end
    return true
end

function Surface:SetRecipe(name)
    local recipe = Theme.material(name, self.hue)
    if recipe == nil then return false end
    if recipe == self.recipe then return true end
    if not fits(self, recipe) then return false end
    self.name, self.recipe = name, recipe
    apply(self)
    return true
end

function Surface:Ink()
    local look = lookOf(self)
    return look.ink, not look.inkPlain
end

function Surface:SetShown(shown)
    shown = shown and true or false
    if self.shown == shown then return end
    self.shown = shown
    apply(self)
end

function Surface:Show() self:SetShown(true) end
function Surface:Hide() self:SetShown(false) end
function Surface:IsShown() return self.shown end

function Surface:Repaint()
    for _, part in pairs(self.parts) do part:Repaint() end
    if self.flat then apply(self) end
end

function Surface:Recut()
    local grid = {}
    for _, part in pairs(self.parts) do part:Recut(grid) end
end

function Surface:Count()
    local count = 0
    for _, part in pairs(self.parts) do count = count + #part.regions end
    return count
end

local hued = setmetatable({}, { __mode = "k" })

-- Called when a tree may have moved between hue scopes. A surface keeps its recipe where the new
-- one has another shape.
function Material.Rehue()
    for surface in pairs(hued) do
        local hue = Theme.hueOf(surface.frame)
        if hue ~= surface.hue then
            surface.hue = hue
            local recipe = Theme.material(surface.name, hue)
            if recipe ~= nil and recipe ~= surface.recipe then
                if surface.parts.edge == nil and not surface.flat and surface.pill == nil
                    and uses(recipe, "edge") then
                    surface.parts.edge = Material.ring(surface.frame, {
                        token = recipe.edge or "line.hard", radius = recipe.radius or 0 })
                end
                if fits(surface, recipe) then
                    surface.recipe = recipe
                    apply(surface)
                end
            end
        end
    end
end

function Material.surface(frame, name, opts)
    if type(frame) ~= "table" then return nil end
    local hue = Theme.hueOf(frame)
    local recipe = Theme.material(name, hue)
    if recipe == nil then return nil end
    opts = options(opts)
    local radius = recipe.radius or 0
    local surface = setmetatable({ frame = frame, name = name, recipe = recipe, parts = {},
        state = nil, shown = true, flat = false, quiet = opts.quiet == true, hue = hue },
        Surface)
    local huedNames = Theme.HUED_MATERIALS
    if type(huedNames) == "table" and huedNames[name] then hued[surface] = true end
    local parts, grid = surface.parts, {}
    if type(opts.state) == "string" and opts.state ~= "rest" then surface.state = opts.state end
    if recipe.shadow then
        parts.shadow = Material.shadow(frame, { token = recipe.shadow, grid = grid })
    end
    if opts.pill == "h" or opts.pill == "v" then
        surface.pill = opts.pill
        parts.fill = Material.pill(frame, { token = recipe.ground, axis = opts.pill,
            lit = recipe.lit, layer = opts.layer or "BACKGROUND", sublevel = -7, grid = grid })
    else
        parts.fill = Material.fill(frame, { token = recipe.ground, radius = radius,
            corners = recipe.corners, lit = recipe.lit, lift = recipe.lift, layer = opts.layer,
            grid = grid })
    end
    if (radius > 0 or surface.pill ~= nil) and parts.fill.flat then
        surface.flat = true
        local edge = recipe.flatEdge
        if uses(recipe, "flatEdge") and frame._borderPath == nil then
            Theme.border(frame, edge or "line.hard")
        end
        apply(surface)
        return surface
    end
    -- `opts.grain = false` is for a ground that rows of words stand on.
    if recipe.grain and opts.grain ~= false then
        parts.grain = Material.grain(frame, { token = recipe.grain })
    end
    -- A pill is round where a line would end, so it carries none of these.
    local lined = surface.pill == nil
    if lined and uses(recipe, "shade") then
        parts.shade = Material.shade(frame, { token = recipe.shade or "shade", radius = radius,
            height = recipe.shadeDepth, grid = grid })
    end
    -- `opts.sideDepth` is "corner" where rows stand in from the corner (`UI.List`): the left shade
    -- then lies in their margin, where no opaque row ground cuts it.
    if lined and uses(recipe, "side") then
        parts.side = Material.shade(frame, { token = recipe.side or "shade", radius = radius,
            height = opts.sideDepth or recipe.sideDepth or 4, edge = "left", grid = grid })
    end
    if lined and uses(recipe, "drop") then
        parts.drop = Material.shade(frame, { token = recipe.drop or "shade", radius = radius,
            height = recipe.dropDepth or 4, edge = "below", grid = grid })
    end
    if lined and uses(recipe, "brow") then
        parts.brow = Material.lip(frame, { token = recipe.brow or "brow", radius = radius,
            blend = "BLEND", offset = -1, grid = grid })
    end
    -- `lipInset`: whole pixels in from the edge, where a ring holds the outermost one.
    if lined and uses(recipe, "lip") then
        parts.lip = Material.lip(frame, { token = recipe.lip or "lip", radius = radius,
            offset = recipe.lipInset, grid = grid })
    end
    if lined and uses(recipe, "base") then
        parts.base = Material.lip(frame, { token = recipe.base or "base", radius = radius,
            edge = "bottom", blend = "BLEND", offset = recipe.lipInset, grid = grid })
    end
    if lined and uses(recipe, "foot") then
        parts.foot = Material.lip(frame, { token = recipe.foot or "foot", radius = radius,
            edge = "bottom", offset = -1, grid = grid })
    end
    if uses(recipe, "edge") then
        parts.edge = Material.ring(frame, { token = recipe.edge or "line.hard", radius = radius,
            grid = grid })
    end
    if recipe.rim then
        parts.rim = Material.lip(frame, { token = recipe.rim, blend = "BLEND",
            offset = parts.edge and 1 or 0, grid = grid })
    end
    if recipe.bevel then
        parts.bevel = Material.bevel(frame, { token = recipe.bevel, foot = recipe.bevelFoot,
            units = recipe.bevelUnits, inset = parts.edge and 1 or 0, grid = grid })
    end
    apply(surface)
    return surface
end

-- ── Sound ───────────────────────────────────────────────────────────────────

-- The client's own sounds, by their `SOUNDKIT` names, so they follow the player's sound settings.
local SOUNDS = {
    press = "IG_MAINMENU_OPTION_CHECKBOX_ON",
    checkOn = "IG_MAINMENU_OPTION_CHECKBOX_ON",
    checkOff = "IG_MAINMENU_OPTION_CHECKBOX_OFF",
    tab = "IG_CHARACTER_INFO_TAB",
    menuOpen = "IG_MAINMENU_OPTION_CHECKBOX_ON",
    menuClose = "IG_MAINMENU_OPTION_CHECKBOX_OFF",
    windowOpen = "IG_CHARACTER_INFO_OPEN",
    windowClose = "IG_CHARACTER_INFO_CLOSE",
    page = "U_CHAT_SCROLL_BUTTON",
    coin = "LOOT_WINDOW_COIN_SOUND",
    -- Watch found a listing. The client pairs this sound with `FlashClientIcon`.
    alert = "READY_CHECK",
    -- A price alert: the client's own alarm clock, as it rings at the time the player set.
    alarm = "ALARM_CLOCK_WARNING_2",
    -- An auction sold: the auction house's window as it opens.
    sale = "AUCTION_WINDOW_OPEN",
}

UI.SOUND_KEYS = {}
for key in pairs(SOUNDS) do UI.SOUND_KEYS[#UI.SOUND_KEYS + 1] = key end
table.sort(UI.SOUND_KEYS)

local function soundCell()
    local read = BBB.ProfileTable
    if type(read) ~= "function" then return nil end
    local section = read(BBB, "sound")
    return section and section.enabled
end

function UI.Sound(key)
    local name = type(key) == "string" and SOUNDS[key] or nil
    if name == nil then return false end
    -- Off only on a stored `false`: an unreadable section plays.
    local read, enabled = pcall(soundCell)
    if read and enabled == false then return false end
    local kit, play = _G.SOUNDKIT, _G.PlaySound
    local id = type(kit) == "table" and kit[name] or nil
    if type(id) ~= "number" or type(play) ~= "function" then return false end
    -- The third argument is `forceNoDuplicates`: a burst of presses is one click.
    local ok, willPlay = pcall(play, id, nil, true)
    return ok and willPlay ~= false
end
