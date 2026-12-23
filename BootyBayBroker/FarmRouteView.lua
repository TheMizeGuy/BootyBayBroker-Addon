-- FarmRouteView.lua — WoW Forever only: the head band of the route selected on the Farm routes
-- page, built into the pane the page hands it (FarmsView.lua), and the band's layout the page's
-- farm head shares (BBB.FarmBandLay). The band: the route's name, its gold an active hour after
-- "Up to" (a ceiling: no one else mining it) with its oldest price's age after it, and one press,
-- Ride, which reads Stop while the route is ridden or led to; under them its place. The press is
-- the page's: what runs and why nothing is led is said in the page's Now line. The figure and its
-- age are the model's (Farms.lua), handed over by the page: this file reads no price.
local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel
local floor = math.floor

local M = { PAD = 8, ROW_A = 24, ROW_B = 14, PRESS = 20, GAP = 4, SLACK = 6 }
M.BAND = M.ROW_A + M.GAP + M.ROW_B

local V = {}

local function callable(v) return type(v) == "function" end

local function call(object, method, ...)
    local fn = type(object) == "table" and object[method] or nil
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function setShown(frame, shown)
    if frame == nil then return end
    call(frame, shown and "Show" or "Hide")
end

V.RIDE = function() return label("FARM_ROUTE_RIDE", "Ride") end
V.STOP = function() return label("FARM_ROUTE_STOP", "Stop") end

function V.meta(route)
    local seconds = floor(route.lap + 0.5)
    if seconds < 120 then
        return BBB.FormatLabel("FARM_ROUTE_LAP_SECONDS", "%d s · %d spots", seconds, route.spots)
    end
    return BBB.FormatLabel("FARM_ROUTE_LAP_VALUE", "%d min · %d spots", floor(route.lap / 60 + 0.5), route.spots)
end

function V.rounded(copper)
    if not callable(BBB.FarmRound) then return nil end
    return BBB.FarmRound(copper)
end

-- Cuts an empty copper part, then an empty silver one, so a rounded figure ends at its last coin.
function V.money(copper)
    local shown = V.rounded(copper)
    if shown == nil then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, shown)
    if not ok or BBB.PlainValue(text) == nil or type(text) ~= "string" or text == "" then return nil end
    text = text:gsub(" ?%f[%d]0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    text = text:gsub(" ?%f[%d]0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    return text
end

local function widthOf(press)
    local ok, width = call(press, "GetWidth")
    width = ok and BBB.PlainValue(width) or nil
    return type(width) == "number" and width or 0
end

-- Fits the wider of the two words, so a press never moves its own edge.
function V.layPress(press, riding)
    local widest = 0
    for _, words in ipairs({ V.RIDE, V.STOP }) do
        call(press, "SetWords", words)
        local ok, width = call(press, "FitWidth")
        width = ok and BBB.PlainValue(width) or nil
        if type(width) == "number" and width > widest then widest = width end
    end
    call(press, "SetWords", riding and V.STOP or V.RIDE)
    if widest > 0 then call(press, "SetWidth", widest) end
end

local function textWidth(region)
    if region == nil or not callable(UI.TextWidth) then return 0 end
    local ok, w = pcall(UI.TextWidth, region, 0)
    w = ok and BBB.PlainValue(w) or nil
    return type(w) == "number" and w or 0
end

local function shown(region)
    local ok, on = call(region, "IsShown")
    return ok and BBB.PlainValue(on) ~= false
end

-- `foot` stands the region on the row's foot: a typeface taller than Row B then rises into the gap
-- above and never leaves the band.
local function put(region, row, x, width, foot)
    if region == nil then return end
    call(region, "ClearAllPoints")
    if foot then
        call(region, "SetPoint", "BOTTOMLEFT", row, "BOTTOMLEFT", x, 0)
    else
        call(region, "SetPoint", "LEFT", row, "LEFT", x, 0)
    end
    if width ~= nil then call(region, "SetWidth", math.max(1, width)) end
end

--- A head band laid at `band.width`: `band.presses` (right to left) at Row A's right end,
--- the figure's parts (`band.figure`, left to right) before them and `band.name` from the
--- left, cut where it must; where the name does not fit whole beside the figure, its last part
--- goes first where it is `band.yields`, and then the figure opens Row B and `band.facts` follows
--- it. Every region is the band's own: `band.rowA`, `band.rowB`. Where the facts may be said in fewer
--- words, `band.say(n)` draws them `n` steps shorter and answers false past the last. Answers
--- whether the figure stands in Row A.
function V.layBand(band)
    local width = band.width
    if type(width) ~= "number" or width <= 0 then return true end
    local right = width
    for _, press in ipairs(band.presses or {}) do
        if press ~= nil and shown(press) then
            call(press, "ClearAllPoints")
            call(press, "SetPoint", "RIGHT", band.rowA, "RIGHT", right - width, 0)
            right = right - widthOf(press) - M.GAP
        end
    end
    local parts, figure = {}, 0
    for _, region in ipairs(band.figure or {}) do
        call(region, "Show")
        local w = textWidth(region)
        if w > 0 then
            -- SLACK, because a typeface may draw a hair wider than it measures.
            parts[#parts + 1] = { region = region, w = math.ceil(w) + M.SLACK }
            figure = figure + math.ceil(w) + M.SLACK + (#parts > 1 and M.GAP or 0)
        end
    end
    local name = math.ceil(textWidth(band.name)) + M.SLACK
    local function fits() return figure == 0 or name + M.PAD + figure <= right - M.PAD end
    local last = parts[#parts]
    if not fits() and last ~= nil and last.region == band.yields then
        call(last.region, "Hide")
        parts[#parts] = nil
        figure = figure - last.w - (#parts > 0 and M.GAP or 0)
    end
    local inRowA = fits()
    local x = inRowA and (right - M.PAD - figure) or 0
    local row = inRowA and band.rowA or band.rowB
    for i, part in ipairs(parts) do
        if i > 1 then x = x + M.GAP end
        put(part.region, row, x, part.w, not inRowA)
        x = x + part.w
    end
    if inRowA then
        put(band.name, band.rowA, 0, (figure > 0 and right - 2 * M.PAD - figure or right - M.PAD))
        V.factsIn(band, width)
        put(band.facts, band.rowB, 0, width)
    else
        put(band.name, band.rowA, 0, right - M.PAD)
        -- Where Row B cannot hold the figure and the facts in their fewest words, the figure, which
        -- the list's row carries too, gives way.
        local from = figure > 0 and (figure + M.PAD) or 0
        if not V.factsIn(band, width - from) and from > 0 then
            for _, part in ipairs(parts) do call(part.region, "Hide") end
            from = 0
            V.factsIn(band, width)
        end
        put(band.facts, band.rowB, from, width - from, true)
    end
    band.figureInRowA = inRowA
    return inRowA
end

-- The band's facts with as many of their words as `room` holds (band.say); answers whether they then
-- stand whole.
function V.factsIn(band, room)
    local step = 0
    if band.say ~= nil then band.say(0) end
    while math.ceil(textWidth(band.facts)) + M.SLACK > room do
        step = step + 1
        if band.say == nil or not band.say(step) then return false end
    end
    return true
end
function BBB.FarmBandLay(band) return V.layBand(band) end

function V.layHovers(card)
    for _, pair in ipairs({ { card.lapHover, card.meta }, { card.goldHover, card.gold }, { card.nameHover, card.name } }) do
        local hover, region = pair[1], pair[2]
        if hover ~= nil then
            local w = textWidth(region)
            local ok, room = call(region, "GetWidth")
            room = ok and BBB.PlainValue(room) or nil
            if type(room) == "number" and room < w then w = room end
            call(hover, "SetWidth", math.max(1, w))
        end
    end
    setShown(card.goldHover, card.goldText ~= nil and shown(card.gold))
end

function V.lay(card)
    if type(card.width) == "number" then
        V.layBand({ width = card.width, rowA = card.head, rowB = card.metaRow, name = card.name,
            figure = { card.gold, card.unit, card.age }, yields = card.age, facts = card.meta,
            presses = { card.press } })
    end
    V.layHovers(card)
    card.height = M.BAND
    return M.BAND
end

local function hoverOver(parent, region, opts)
    local hover = UI.Frame(parent, {})
    if hover == nil then return nil end
    call(hover, "SetPoint", "TOPLEFT", region, "TOPLEFT", 0, 0)
    call(hover, "SetPoint", "BOTTOMLEFT", region, "BOTTOMLEFT", 0, 0)
    call(hover, "EnableMouse", true)
    if callable(UI.AttachTooltip) then UI.AttachTooltip(hover, opts) end
    return hover
end

local function cut(region)
    local ok, truncated = call(region, "IsTruncated")
    return ok and BBB.PlainValue(truncated) == true
end

local function buildCard(host)
    local card = UI.Frame(host, { height = M.BAND })
    if card == nil then return nil end
    card.head = UI.Frame(card, { height = M.ROW_A })
    card.metaRow = UI.Frame(card, { height = M.ROW_B })
    if not (card.head and card.metaRow) then return nil end
    call(card.head, "SetPoint", "TOPLEFT", card, "TOPLEFT", 0, 0)
    call(card.head, "SetPoint", "TOPRIGHT", card, "TOPRIGHT", 0, 0)
    call(card.metaRow, "SetPoint", "TOPLEFT", card.head, "BOTTOMLEFT", 0, -M.GAP)
    call(card.metaRow, "SetPoint", "TOPRIGHT", card.head, "BOTTOMRIGHT", 0, -M.GAP)
    card.press = UI.Button(card.head, { kind = "primary", height = M.PRESS,
        width = UI.BUTTON_FIT_FLOOR, key = "FARM_ROUTE_RIDE", fallback = "Ride", font = "small",
        point = { "RIGHT", card.head, "RIGHT", 0, 0 },
        onClick = function()
            if callable(card.onPress) and card.route ~= nil then pcall(card.onPress, card.uiMap, card.route.id) end
        end })
    if card.press ~= nil then
        card.press._hintFn = function()
            return not card.riding and label("FARM_ROUTE_RIDE_TIP", "The arrow leads you round this route.") or nil
        end
    end
    card.name = UI.Label(card.head, { font = "head", color = "text.head",
        point = { "LEFT", card.head, "LEFT", 0, 0 } })
    card.gold = UI.Label(card, { font = "head", color = "text.hi",
        point = { "LEFT", card.head, "LEFT", 0, 0 } })
    card.gold:SetResolver(function() return card.goldText end)
    card.unit = UI.Label(card, { font = "small", color = "text.mid",
        point = { "LEFT", card.head, "LEFT", 0, 0 } })
    card.unit:SetResolver(function() return card.goldText and label("FARMS_HERO_HOUR", "an active hour") or nil end)
    card.age = UI.Label(card, { font = "small", color = "text.low",
        point = { "LEFT", card.head, "LEFT", 0, 0 } })
    card.age:SetResolver(function() return card.goldText and card.ageText or nil end)
    card.goldHover = hoverOver(card, card.gold, { bodyFn = function() return card.goldTip end })
    card.nameHover = hoverOver(card.head, card.name, { captionFn = function()
        return cut(card.name) and card.nameText or nil
    end })
    card.meta = UI.Label(card.metaRow, { font = "small", color = "text.mid",
        point = { "LEFT", card.metaRow, "LEFT", 0, 0 } })
    card.meta:SetResolver(function() return card.metaText end)
    card.lapHover = hoverOver(card.metaRow, card.meta,
        { captionFn = function() return cut(card.meta) and card.metaText or nil end })
    function card:SetTextWidth(width)
        if type(width) == "number" then self.width = width end
        V.lay(self)
    end
    function card:ContentHeight()
        if self.route == nil then return 0 end
        return V.lay(self)
    end
    return card
end

-- The card for `loop` ({ map, id, name, lap, spots, copper, age, where, tip }), its press reading
-- Stop where `riding`; answers whether it drew a figure.
function V.paintCard(card, loop, riding)
    card.route = loop and { id = loop.id, lap = loop.lap, spots = loop.spots } or nil
    card.uiMap, card.riding = loop and loop.map or nil, riding == true
    if loop == nil then
        card.nameText, card.metaText, card.goldText, card.goldTip, card.ageText = nil, nil, nil, nil, nil
        card.name:SetUntrusted(nil)
        card.meta:Refresh()
        card.gold:Refresh()
        card.unit:Refresh()
        card.age:Refresh()
        setShown(card.goldHover, false)
        return false
    end
    -- The zone name comes from the client, so it goes through the setter that sanitizes.
    card.nameText = loop.name
    card.name:SetUntrusted(loop.name)
    card.metaText = loop.where or V.meta(card.route)
    card.meta:Refresh()
    local money = V.money(loop.copper)
    card.goldText = money and BBB.FormatLabel("FARMS_UP_TO", "Up to %s", money) or nil
    card.goldTip, card.ageText = loop.tip, loop.age
    card.gold:Refresh()
    card.unit:Refresh()
    card.age:Refresh()
    setShown(card.goldHover, money ~= nil)
    V.layPress(card.press, riding)
    V.lay(card)
    return money ~= nil
end

--- card:Paint(loop, riding) takes { map, id, name, lap, spots, copper, age, where, tip }, or nil to
--- clear: `lap` is in seconds, `copper` is an hour's worth, `age` the words of its oldest price's
--- age, which give way on a narrow band, and `where` the line under the name. It answers whether a
--- figure was drawn. `onPress(uiMap, id)` runs for Ride and for Stop.
function BBB.FarmRouteCard(_, host, onPress)
    if not (callable(UI.Frame) and callable(UI.Button) and callable(UI.Label)) then return nil end
    local card = buildCard(host)
    if card == nil then return nil end
    card.onPress = onPress
    function card:Paint(loop, riding)
        local ok, figure = pcall(V.paintCard, self, loop, riding == true)
        if not ok then
            self.route = nil
            setShown(self, false)
            return false
        end
        setShown(self, loop ~= nil)
        return figure == true
    end
    setShown(card, false)
    return card
end

BBB.FARM_ROUTE_VIEW = { M = M, V = V }
