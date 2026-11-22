-- UI/PriceLine.lua — UI.PriceLine, a line over fourteen numbers inside the rectangle its
-- owner gives the frame. A day's point stands in the middle of its fourteenth of the width,
-- at a height scaled from the series' own lowest to its highest value. Segments are the
-- client's line regions where it publishes them, else a hairline cap over each day joined
-- by risers, the Dashboard's gold chart's fallback. A gap breaks the line, and a value
-- alone between gaps is a dot.
--
-- It is handed numbers and draws them: no text, no timer, no OnUpdate. Every region is made
-- at build and only moved, shown and hidden after it. Its own width and height go through
-- BBB.PlainValue: a measure that is a secret, or no number, draws nothing.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

local P = {
    CELLS = 14,
    -- The line's thickness and a lone value's dot, in physical pixels.
    EDGE_PIXELS = 2,
    DOT_PIXELS = 6,
    -- The share of the height kept clear above the highest point and under the lowest.
    PAD = 0.12,
    -- A spread under this share of the highest value is drawn level.
    FLAT = 0.01,
    LAYER = "ARTWORK",
    TOKEN = "accent",
}

local function theme()
    local t = UI.Theme
    if type(t) ~= "table" then return nil end
    return t
end

local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, result = pcall(fn, object, ...)
    if not ok then return false end
    return true, result
end

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- One of the frame's measures as a plain finite number, else nil.
function P.measure(frame, method)
    local ok, value = call(frame, method)
    if not ok then return nil end
    value = BBB.PlainValue(value)
    if not finite(value) then return nil end
    return value
end

-- Physical pixels per unit of `frame`; 1 where the theme cannot say.
function P.ratio(frame)
    local t = theme()
    if t ~= nil and type(t.pixelRatio) == "function" then
        local ok, ratio = pcall(t.pixelRatio, frame)
        if ok then
            ratio = BBB.PlainValue(ratio)
            if finite(ratio) and ratio > 0 then return ratio end
        end
    end
    return 1
end

-- `units` on the nearest physical pixel boundary at `ratio`.
function P.edge(units, ratio)
    return math.floor(units * ratio + 0.5) / ratio
end

function P.shown(region, on)
    if region._lineShown == on then return end
    region._lineShown = on
    call(region, on and "Show" or "Hide")
end

function P.paint(region)
    local t = theme()
    if t == nil or type(t.color) ~= "function" then return end
    local ok, r, g, b, a = pcall(t.color, P.TOKEN, region)
    if not ok or r == nil then return end
    if region._lineR == r and region._lineG == g and region._lineB == b and region._lineA == a then
        return
    end
    region._lineR, region._lineG, region._lineB, region._lineA = r, g, b, a
    call(region, "SetColorTexture", r, g, b, a)
end

-- A texture `pixels` physical pixels thick on `axis`, kept on the grid through every
-- re-snap; that many units where the theme has no grid.
function P.texture(frame, pixels, axis)
    local ok, texture = call(frame, "CreateTexture", nil, P.LAYER)
    if not ok or type(texture) ~= "table" then return nil end
    local t = theme()
    local sized = false
    if t ~= nil and type(t.SetPixelSize) == "function" then
        sized = pcall(t.SetPixelSize, texture, pixels, axis)
    end
    if not sized then call(texture, axis == "w" and "SetWidth" or "SetHeight", pixels) end
    P.paint(texture)
    P.shown(texture, false)
    return texture
end

-- Thirteen line regions, or nil where the client publishes none or refused one; a line
-- made before a refusal stays hidden.
function P.lines(frame)
    if type(frame.CreateLine) ~= "function" then return nil end
    local lines = {}
    for i = 1, P.CELLS - 1 do
        local ok, line = pcall(frame.CreateLine, frame, nil, P.LAYER)
        if not ok or type(line) ~= "table" then return nil end
        P.paint(line)
        P.shown(line, false)
        lines[i] = line
    end
    return lines
end

function P.build(frame)
    frame.segments = P.lines(frame)
    if frame.segments == nil then
        frame.caps, frame.risers = {}, {}
        for i = 1, P.CELLS do frame.caps[i] = P.texture(frame, P.EDGE_PIXELS, "h") end
        for i = 1, P.CELLS - 1 do frame.risers[i] = P.texture(frame, P.EDGE_PIXELS, "w") end
    end
    frame.dots = {}
    for i = 1, P.CELLS do frame.dots[i] = P.texture(frame, P.DOT_PIXELS, "h") end
end

function P.eachRegion(frame, fn)
    for _, pool in ipairs({ frame.segments or false, frame.caps or false,
        frame.risers or false, frame.dots }) do
        if pool then
            for i = 1, P.CELLS do
                if pool[i] ~= nil then fn(pool[i]) end
            end
        end
    end
end

function P.blank(frame)
    P.eachRegion(frame, function(region) P.shown(region, false) end)
    frame._lineDrawn = false
end

-- A region's anchor from the frame's bottom-left, and its size where given; latched.
function P.at(frame, region, x, y, w, h)
    if region._lineX ~= x or region._lineY ~= y then
        region._lineX, region._lineY = x, y
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "BOTTOMLEFT", frame, "BOTTOMLEFT", x, y)
    end
    if w ~= nil and region._lineW ~= w then
        region._lineW = w
        call(region, "SetWidth", w)
    end
    if h ~= nil and region._lineH ~= h then
        region._lineH = h
        call(region, "SetHeight", h)
    end
end

function P.segment(frame, line, x0, y0, x1, y1)
    if line._lineX ~= x0 or line._lineY ~= y0 or line._lineX1 ~= x1 or line._lineY1 ~= y1 then
        line._lineX, line._lineY, line._lineX1, line._lineY1 = x0, y0, x1, y1
        call(line, "SetStartPoint", "BOTTOMLEFT", frame, x0, y0)
        call(line, "SetEndPoint", "BOTTOMLEFT", frame, x1, y1)
    end
end

-- Lay the held cells out at the frame's measured size. Answers whether a line is drawn.
function P.draw(frame)
    local cells, ys = frame._lineCells, frame._lineYs
    local lo, hi, present = nil, nil, 0
    for i = 1, P.CELLS do
        local v = cells[i]
        if v then
            present = present + 1
            if lo == nil or v < lo then lo = v end
            if hi == nil or v > hi then hi = v end
        end
    end
    if present < 2 then
        P.blank(frame)
        return false
    end
    local w, h = P.measure(frame, "GetWidth"), P.measure(frame, "GetHeight")
    if w == nil or h == nil or w <= 0 or h <= 0 then
        P.blank(frame)
        return false
    end
    local ratio = P.ratio(frame)
    local edge, dot = P.EDGE_PIXELS / ratio, P.DOT_PIXELS / ratio
    local pad = math.max(h * P.PAD, dot / 2)
    local span = h - 2 * pad
    local level = span <= 0 or hi - lo < math.max(1, math.abs(hi) * P.FLAT)
    local colW = w / P.CELLS
    for i = 1, P.CELLS do
        local v = cells[i]
        if not v then
            ys[i] = false
        elseif level then
            ys[i] = h / 2
        else
            ys[i] = pad + (v - lo) / (hi - lo) * span
        end
    end
    local segments = frame.segments
    if segments ~= nil then
        if frame._lineRatio ~= ratio then
            frame._lineRatio = ratio
            for i = 1, #segments do call(segments[i], "SetThickness", edge) end
        end
        for i = 1, P.CELLS - 1 do
            local line, a, b = segments[i], ys[i], ys[i + 1]
            if a and b then
                P.segment(frame, line, (i - 0.5) * colW, a, (i + 0.5) * colW, b)
                P.shown(line, true)
            else
                P.shown(line, false)
            end
        end
    else
        -- Each cap runs from one whole physical pixel to the next, so neighbours meet on
        -- one line with no seam.
        for i = 1, P.CELLS do
            local cap, y = frame.caps[i], ys[i]
            local left = P.edge((i - 1) * colW, ratio)
            local run = (i < P.CELLS and P.edge(i * colW, ratio) or w) - left
            local joined = y and (ys[i - 1] or ys[i + 1]) and run > 0
            if cap ~= nil then
                if joined then P.at(frame, cap, left, y - edge / 2, run) end
                P.shown(cap, joined and true or false)
            end
        end
        for i = 1, P.CELLS - 1 do
            local riser, a, b = frame.risers[i], ys[i], ys[i + 1]
            local step = a and b and a ~= b
            if riser ~= nil then
                if step then
                    local low = math.min(a, b) - edge / 2
                    P.at(frame, riser, P.edge(i * colW, ratio) - edge / 2, low, nil,
                        math.abs(a - b) + edge)
                end
                P.shown(riser, step and true or false)
            end
        end
    end
    for i = 1, P.CELLS do
        local region, y = frame.dots[i], ys[i]
        local alone = y and not ys[i - 1] and not ys[i + 1]
        if region ~= nil then
            if alone then
                P.at(frame, region, (i - 0.5) * colW - dot / 2, y - dot / 2, dot, dot)
            end
            P.shown(region, alone and true or false)
        end
    end
    frame._lineW, frame._lineH, frame._lineDrawn = w, h, true
    return true
end

local Line = {}

-- Draw `cells`, read 1 to 14: a finite number is a point, anything else a gap. Answers
-- whether a line is drawn. The same cells again ask the client nothing.
function Line:Set(cells)
    local held, same, present = self._lineCells, true, 0
    for i = 1, P.CELLS do
        local v = type(cells) == "table" and cells[i] or nil
        if not finite(v) then v = false end
        if v then present = present + 1 end
        if held[i] ~= v then
            held[i] = v
            same = false
        end
    end
    if same and (self._lineDrawn or present < 2) then return self._lineDrawn end
    return P.draw(self)
end

function Line:Clear()
    local held = self._lineCells
    for i = 1, P.CELLS do held[i] = false end
    P.blank(self)
end

-- Day `i`'s fourteenth of the rectangle: left, bottom, width and height from the frame's
-- bottom-left, while a line is drawn.
function Line:PointRect(i)
    if not self._lineDrawn or type(i) ~= "number" or i < 1 or i > P.CELLS or i % 1 ~= 0 then
        return nil
    end
    local colW = self._lineW / P.CELLS
    return (i - 1) * colW, 0, colW, self._lineH
end

-- The day whose fourteenth holds `x`, in units from the frame's left, while a line is drawn.
function Line:IndexAt(x)
    x = BBB.PlainValue(x)
    if not self._lineDrawn or not finite(x) or x < 0 or x >= self._lineW then return nil end
    return math.min(P.CELLS, math.floor(x / (self._lineW / P.CELLS)) + 1)
end

-- opts: width, height and point, as UI.Frame takes them. Answers the frame, or nil where
-- the client built none.
function UI.PriceLine(parent, opts)
    if type(UI.Frame) ~= "function" then return nil end
    opts = type(opts) == "table" and opts or {}
    local frame = UI.Frame(parent, { width = opts.width, height = opts.height,
        point = opts.point })
    if frame == nil then return nil end
    frame._lineCells, frame._lineYs, frame._lineDrawn = {}, {}, false
    for i = 1, P.CELLS do frame._lineCells[i], frame._lineYs[i] = false, false end
    for name, fn in pairs(Line) do frame[name] = fn end
    P.build(frame)
    local function relay() P.draw(frame) end
    if not call(frame, "HookScript", "OnSizeChanged", relay) then
        call(frame, "SetScript", "OnSizeChanged", relay)
    end
    -- The theme's broadcasts: a moved scale re-lays the line, a moved palette repaints it.
    frame._lineFollower = {
        Recut = function() P.draw(frame) end,
        Repaint = function() P.eachRegion(frame, P.paint) end,
    }
    local t = theme()
    if t ~= nil and type(t.Follow) == "function" then pcall(t.Follow, frame._lineFollower) end
    return frame
end
