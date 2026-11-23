-- FarmRouteView.lua — WoW Forever only: the Farm routes section, its own sidebar row
-- under Leveling, registered only once FarmRoute.lua offers the routes. One card a route of
-- the zone shown, in the data's order: its name, its spots and lap, its ores, the gold an
-- hour its ores bring at the prices the addon holds, and one press that rides it or, while
-- it is ridden, stops it. Where two or more zones have routes, the band's chooser picks the
-- zone shown. On the card ridden or refused, the clause saying why nothing is led stands in
-- the lap line's place, and while the loop ridden is far, a Directions press beside Stop
-- hands Ferryman the trip there. The gold is read here alone, through the quote
-- (BBB:ItemUnitValue) and only for the route's own items; nothing sorts by it or reads it.
local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel
local floor = math.floor

local SECTION_ID = "routes"
local CARDS = 3
local M = { PAD = 8, ROW = 22, LINE = 16, ICON = 20, GAP = 4, CARD_GAP = 8, AGE_GAP = 6,
    ZONES_MIN = 120, ZONES_MAX = 220, ZONES_POPUP = 220, ZONES_ROWS = 10, ZONE_BYTES = 120 }
M.CARD = 2 * M.PAD + M.ROW + M.LINE + M.ICON + M.LINE + 3 * M.GAP

local V = { cards = {} }

local function callable(v) return type(v) == "function" end

local function member(space, name)
    local t = rawget(_G, space)
    local v = type(t) == "table" and rawget(t, name) or nil
    return callable(v) and v or nil
end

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
V.GO = function() return label("TRAVEL_GO", "Directions") end

local NAMES = {
    tight = function() return label("FARM_ROUTE_TIGHT", "Tight") end,
    medium = function() return label("FARM_ROUTE_MEDIUM", "Medium") end,
    wide = function() return label("FARM_ROUTE_WIDE", "Zone-wide") end,
}

-- Why nothing is led, by BBB:FarmRouteWaiting's word or Ride's refusal.
V.WAIT = {
    far = function() return label("FARM_ROUTE_WAIT_FAR", "Too far: the loop is on your world map") end,
    away = function() return label("FARM_ROUTE_WAIT_AWAY", "Too far from the loop") end,
    position = function() return label("FARM_ROUTE_WAIT_POSITION", "Waiting for your position") end,
    dead = function() return label("FARM_ROUTE_WAIT_DEAD", "Waiting while you are dead") end,
    taxi = function() return label("FARM_ROUTE_WAIT_TAXI", "Waiting while you fly") end,
    instance = function() return label("FARM_ROUTE_WAIT_INSTANCE", "Waiting while you are in an instance") end,
    held = function() return label("FARM_ROUTE_WAIT_HELD", "Another addon is using the arrow or trail") end,
    trip = function() return label("FARM_ROUTE_WAIT_TRIP", "Ferryman is leading you to the loop") end,
    tripRefused = function() return label("TRAVEL_REFUSED", "Ferryman refused the trip") end,
    refused = function() return label("FARM_ROUTE_WAIT_REFUSED", "No way found back to the loop") end,
    timer = function() return label("FARM_ROUTE_NO_TIMER", "The game gave no timer") end,
    clock = function() return label("FARM_ROUTE_NO_CLOCK", "The game gave no clock") end,
}

V.LAP_TIP = function()
    return label("FARM_ROUTE_LAP_TIP", "With mining stops and the fights riders met.")
end

-- A line's ink: the warn hue for "warn", else the palette token's.
local function ink(region, token)
    local theme = UI.Theme
    if type(theme) ~= "table" then return end
    local r, g, b, a
    if token == "warn" and callable(theme.state) then
        local ok, state = pcall(theme.state, token)
        if ok and type(state) == "table" then r, g, b = state.r, state.g, state.b end
    elseif callable(theme.color) then
        local ok, cr, cg, cb, ca = pcall(theme.color, token)
        if ok then r, g, b, a = cr, cg, cb, ca end
    end
    if r ~= nil then call(region, "SetTextColor", r, g, b, a) end
end

-- A lap rounded, never cut down: seconds under two minutes, else minutes.
function V.meta(route)
    local seconds = floor(route.lap + 0.5)
    if seconds < 120 then
        return BBB.FormatLabel("FARM_ROUTE_META_SECONDS", "%d spots · %d s a lap", route.spots, seconds)
    end
    return BBB.FormatLabel("FARM_ROUTE_META_MINUTES", "%d spots · %d min a lap", route.spots,
        floor(route.lap / 60 + 0.5))
end

-- The gold an hour a route's items bring: each one's modelled units an hour at what one is
-- worth by the quote (min buyout, else market value), and the age of the oldest figure among
-- them, an undated one counting as the oldest. nil where any of them has no figure, or no
-- age can be said.
function V.gold(route)
    if not (callable(BBB.ItemUnitValue) and callable(BBB.PriceAgeText) and callable(BBB.QuoteFigureStamp)) then
        return nil
    end
    local total, oldest, oldestAt, oldestBasis = 0, nil, nil, nil
    for _, id in ipairs(route.items) do
        local units = route.yield[id]
        if units > 0 then
            local ok, copper, basis, quote = pcall(BBB.ItemUnitValue, BBB, id)
            if not ok or type(copper) ~= "number" or type(quote) ~= "table" then return nil end
            total = total + units * copper
            local at = BBB:QuoteFigureStamp(quote, basis == "market" and "market" or nil)
            at = type(at) == "number" and at or 0
            if oldest == nil or at < oldestAt then oldest, oldestAt, oldestBasis = quote, at, basis end
        end
    end
    if oldest == nil then return nil end
    local ok, age = pcall(BBB.PriceAgeText, BBB, oldest, oldestBasis == "market" and "market" or nil, true)
    if not ok or type(age) ~= "string" or age == "" then return nil end
    return floor(total + 0.5), age
end

-- An estimate carries no copper: the figure in whole silver, and from 100 gold up in whole
-- gold; nil under half a silver.
function V.rounded(copper)
    if type(copper) ~= "number" then return nil end
    local shown = floor(copper / 100 + 0.5) * 100
    if shown >= 1000000 then shown = floor(copper / 10000 + 0.5) * 10000 end
    return shown >= 100 and shown or nil
end

-- The rounded figure as coins, gold and silver only (gold alone from 100 gold up).
function V.money(copper)
    local shown = V.rounded(copper)
    if shown == nil then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, shown)
    if not ok or type(text) ~= "string" then return nil end
    text = text:gsub(" ?0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    if shown >= 1000000 then text = text:gsub(" ?0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "") end
    return text
end

-- The press as wide as the wider of its two words, so pressing it never moves its edge.
function V.layPress(press, riding)
    local widest = 0
    for _, words in ipairs({ V.RIDE, V.STOP }) do
        call(press, "SetWords", words)
        local ok, width = call(press, "FitWidth")
        if ok and type(width) == "number" and width > widest then widest = width end
    end
    call(press, "SetWords", riding and V.STOP or V.RIDE)
    if widest > 0 then call(press, "SetWidth", widest) end
end

-- Directions, as wide as its words.
function V.layGo(go)
    if go == nil then return end
    call(go, "SetWords", V.GO)
    local ok, width = call(go, "FitWidth")
    if ok and type(width) == "number" and width > 0 then call(go, "SetWidth", width) end
end

-- The trip's title in Ferryman's readout: the route's name and its zone.
function V.tripTitle(route)
    local name = NAMES[route.id]
    local title = name and name() or nil
    local zone = V.zoneName(V.uiMap)
    if title ~= nil and zone ~= nil then title = BBB.FormatLabel("TRAVEL_WHERE", "%s, %s", title, zone) end
    return title or zone
end

-- Directions on the card ridden: the trip there is Ferryman's, and its refusal is said on
-- the card until the next press or the route's word changing.
function V.directions(card)
    local route = card.route
    if route == nil or V.uiMap == nil then return end
    V.refused = nil
    local taken = BBB:FarmRouteDirectionsTo(V.uiMap, route.id, V.tripTitle(route))
    if taken == false then
        V.refused = { uiMap = V.uiMap, id = route.id, word = "tripRefused", ridden = true }
    end
    BBB:RefreshFarmRouteSection()
end

-- A press forgets the last refusal; a Ride the game refuses is said on its own card.
function V.press(card)
    local route = card.route
    if route == nil or V.uiMap == nil then return end
    local held = V.refused
    V.refused = nil
    local uiMap, id = BBB:FarmRouteRiding()
    if uiMap == V.uiMap and id == route.id then
        BBB:FarmRouteStop()
        return
    end
    local ok, why = BBB:FarmRouteRide(V.uiMap, route.id)
    if not ok and V.WAIT[why] then V.refused = { uiMap = V.uiMap, id = route.id, word = why } end
    if not ok and (held or V.refused) then BBB:RefreshFarmRouteSection() end
end

local function buildCard(host)
    local card = UI.Panel(host, {})
    if card == nil then return nil end
    local function row(height, below, gap)
        local frame = UI.Frame(card, { height = height })
        if frame == nil then return nil end
        local anchor, y = below or card, below and -gap or -M.PAD
        local from = below and "BOTTOMLEFT" or "TOPLEFT"
        local to = below and "BOTTOMRIGHT" or "TOPRIGHT"
        call(frame, "SetPoint", "TOPLEFT", anchor, from, below and 0 or M.PAD, y)
        call(frame, "SetPoint", "TOPRIGHT", anchor, to, below and 0 or -M.PAD, y)
        return frame
    end
    card.head = row(M.ROW)
    card.metaRow = row(M.LINE, card.head, M.GAP)
    card.oreRow = row(M.ICON, card.metaRow, M.GAP)
    card.goldRow = row(M.LINE, card.oreRow, M.GAP)
    if not (card.head and card.metaRow and card.oreRow and card.goldRow) then return nil end
    card.press = UI.Button(card.head, { kind = "secondary", height = M.ROW,
        width = UI.BUTTON_FIT_FLOOR, key = "FARM_ROUTE_RIDE", fallback = "Ride",
        point = { "RIGHT", card.head, "RIGHT", 0, 0 },
        onClick = function() V.press(card) end })
    card.go = UI.Button(card.head, { kind = "secondary", height = M.ROW,
        width = UI.BUTTON_FIT_FLOOR, key = "TRAVEL_GO", fallback = "Directions",
        point = { "RIGHT", card.press or card.head, card.press and "LEFT" or "RIGHT", -M.GAP, 0 },
        onClick = function() V.directions(card) end })
    setShown(card.go, false)
    card.name = UI.Label(card.head, { font = "head", color = "text.head",
        point = { { "LEFT", card.head, "LEFT", 0, 0 },
            { "RIGHT", card.press or card.head, card.press and "LEFT" or "RIGHT", -M.PAD, 0 } } })
    card.name:SetResolver(function() return card.nameText end)
    card.meta = UI.Label(card.metaRow, { font = "small", color = "text.mid",
        point = { { "LEFT", card.metaRow, "LEFT", 0, 0 }, { "RIGHT", card.metaRow, "RIGHT", 0, 0 } } })
    card.meta:SetResolver(function() return card.waitText or card.metaText end)
    -- The line's hover, over its words: a frame of its own, since a text region takes no
    -- pointer. Over a clause it leads with the lap the clause stands in for.
    card.lapHover = UI.Frame(card.metaRow, {})
    if card.lapHover ~= nil then
        call(card.lapHover, "SetPoint", "TOPLEFT", card.meta, "TOPLEFT", 0, 0)
        call(card.lapHover, "SetPoint", "BOTTOMLEFT", card.meta, "BOTTOMLEFT", 0, 0)
        call(card.lapHover, "EnableMouse", true)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(card.lapHover, { bodyFn = V.LAP_TIP,
                captionFn = function() return card.waitText and card.metaText or nil end })
        end
    end
    card.ores = {}
    card.gold = UI.Label(card.goldRow, { font = "body", color = "text.hi",
        point = { "LEFT", card.goldRow, "LEFT", 0, 0 } })
    card.gold:SetResolver(function() return card.goldText end)
    card.age = UI.Label(card.goldRow, { font = "small", color = "text.mid",
        point = { { "LEFT", card.gold, "RIGHT", M.AGE_GAP, 0 }, { "RIGHT", card.goldRow, "RIGHT", 0, 0 } } })
    card.age:SetResolver(function() return card.ageText end)
    -- The stack tells a measured card its width before it measures it: the ores wrap to it.
    function card:SetTextWidth(width)
        if type(width) == "number" then self.oreWidth = width - 2 * M.PAD end
        V.layOres(self)
        V.layLapHover(self)
    end
    function card:ContentHeight() return M.CARD + ((self.oreLines or 1) - 1) * (M.ICON + M.GAP) end
    return card
end

-- The card's `i`th ore cell, made the first time a route names that many.
function V.oreCell(card, i)
    local cell = card.ores[i]
    if cell == nil then
        cell = UI.ItemCell(card.oreRow, { size = M.ICON, width = M.ICON, height = M.ICON,
            showName = false, iconSlot = "fit" })
        card.ores[i] = cell
    end
    return cell
end

-- The line's hover as wide as the words it shows, never past the card's text.
function V.layLapHover(card)
    local hover = card.lapHover
    if hover == nil then return end
    local width = callable(UI.TextWidth) and UI.TextWidth(card.meta, 0) or 0
    if type(card.oreWidth) == "number" and width > card.oreWidth then width = card.oreWidth end
    call(hover, "SetWidth", math.max(1, width))
end

-- The route's ore cells in lines as wide as the card, the ore row as tall as they need.
function V.layOres(card)
    local count, step = card.oreCount or 0, M.ICON + M.GAP
    local per = type(card.oreWidth) == "number" and floor((card.oreWidth + M.GAP) / step) or count
    if per < 1 then per = 1 end
    for i = 1, count do
        local cell = card.ores[i]
        call(cell, "ClearAllPoints")
        call(cell, "SetPoint", "TOPLEFT", card.oreRow, "TOPLEFT", (i - 1) % per * step,
            -floor((i - 1) / per) * step)
    end
    card.oreLines = math.max(1, math.ceil(count / per))
    call(card.oreRow, "SetHeight", card.oreLines * step - M.GAP)
end

-- The name runs to the nearest press on its right: Directions where it stands, else Ride.
function V.layName(card, go)
    local right = go and card.go or card.press
    call(card.name, "ClearAllPoints")
    call(card.name, "SetPoint", "LEFT", card.head, "LEFT", 0, 0)
    if right ~= nil then
        call(card.name, "SetPoint", "RIGHT", right, "LEFT", -M.PAD, 0)
    else
        call(card.name, "SetPoint", "RIGHT", card.head, "RIGHT", 0, 0)
    end
end

-- One card for `route`, ridden or not, saying why nothing is led where `waiting` names a
-- word, with Directions beside its press where `go`; answers whether it drew a figure.
function V.paintCard(card, route, riding, waiting, go)
    card.route = route
    setShown(card, route ~= nil)
    go = go == true and route ~= nil and card.go ~= nil
    if card.go ~= nil then
        if go then V.layGo(card.go) end
        setShown(card.go, go)
    end
    if route == nil then return false end
    V.layName(card, go)
    local name = NAMES[route.id]
    card.nameText = name and name() or nil
    local caption = card.waitText and card.metaText or nil
    card.metaText = V.meta(route)
    local why = waiting and V.WAIT[waiting]
    card.waitText = why and why() or nil
    card.name:Refresh()
    ink(card.meta, (card.waitText and waiting ~= "trip") and "warn" or "text.mid")
    card.meta:Refresh()
    V.layLapHover(card)
    -- A hover open over the line follows the clause in its place.
    if (card.waitText and card.metaText or nil) ~= caption and callable(UI.RefreshTooltip) then
        pcall(UI.RefreshTooltip, card.lapHover)
    end
    local count = 0
    for i, id in ipairs(route.ores) do
        local cell = V.oreCell(card, i)
        if cell == nil then break end
        call(cell, "SetItem", id)
        setShown(cell, true)
        count = i
    end
    for i = count + 1, #card.ores do setShown(card.ores[i], false) end
    card.oreCount = count
    V.layOres(card)
    local copper, age = V.gold(route)
    local money = V.money(copper)
    card.goldText = money and BBB.FormatLabel("FARM_ROUTE_GOLD", "About %s an hour", money) or nil
    card.ageText = money and age or nil
    card.gold:Refresh()
    card.age:Refresh()
    setShown(card.goldRow, money ~= nil)
    V.layPress(card.press, riding)
    return money ~= nil
end

function V.zoneName(uiMap)
    local info = BBB.PlainValue(BBB.ClientCall(member("C_Map", "GetMapInfo"), uiMap))
    local name = type(info) == "table" and BBB.PlainValue(info.name) or nil
    return type(name) == "string" and name ~= "" and name or nil
end

-- The zone shown: the one the player picked in the band's chooser while it has routes, else
-- FarmRoute.lua's own choice.
function V.zone()
    local zones = callable(BBB.FarmRouteZones) and BBB:FarmRouteZones() or {}
    if V.pick ~= nil then
        for _, uiMap in ipairs(zones) do
            if uiMap == V.pick then return uiMap, zones end
        end
        V.pick = nil
    end
    return BBB:FarmRouteZone(), zones
end

function V.paint()
    local uiMap, zones = V.zone()
    V.uiMap = uiMap
    local routes = uiMap and BBB:FarmRoutes(uiMap) or nil
    local ridingMap, ridingId = BBB:FarmRouteRiding()
    local waiting = ridingMap and callable(BBB.FarmRouteWaiting) and BBB:FarmRouteWaiting() or nil
    local go = ridingMap ~= nil and callable(BBB.FarmRouteDirectionsOffered)
        and BBB:FarmRouteDirectionsOffered() or false
    local refused = V.refused
    local drew = false
    for i = 1, CARDS do
        local card = V.cards[i]
        if card ~= nil then
            local route = routes and routes[i] or nil
            local riding = route ~= nil and ridingMap == uiMap and ridingId == route.id
            local word = riding and waiting or nil
            local mine = refused ~= nil and route ~= nil and refused.uiMap == uiMap
                and refused.id == route.id
            if mine and riding == (refused.ridden == true) then word = refused.word end
            if V.paintCard(card, route, riding, word, riding and go) then drew = true end
        end
    end
    return uiMap and V.zoneName(uiMap) or nil, drew, zones
end

-- The band's chooser where two or more zones have routes, as wide as the widest name; with
-- one, the zone's name stands in the band's meta as before.
function V.paintZones(header, uiMap, zones)
    local chooser = header.zones
    local many = chooser ~= nil and type(zones) == "table" and #zones >= 2 and uiMap ~= nil
    if many then
        local items, widest, signature = {}, 0, {}
        for i, map in ipairs(zones) do
            local name = V.zoneName(map) or tostring(map)
            if callable(BBB.SafeEcho) then name = BBB.SafeEcho(name, M.ZONE_BYTES) or tostring(map) end
            items[i] = { id = map, untrusted = name }
            signature[i] = map .. "=" .. name
            if V.probe ~= nil then
                V.probe:SetUntrusted(name)
                local w = callable(UI.TextWidth) and UI.TextWidth(V.probe, 0) or 0
                if w > widest then widest = w end
            end
        end
        if V.probe ~= nil then V.probe:Clear() end
        signature = table.concat(signature, "\n")
        if V.zonesSignature ~= signature then
            V.zonesSignature = signature
            chooser:SetItems(items, uiMap)
        end
        -- Measured at each paint: a change of text scale widens the names, not the list.
        V.zonesWidth = math.min(M.ZONES_MAX, math.max(M.ZONES_MIN, math.ceil(widest) + 2 * M.PAD + 20))
        chooser:Select(uiMap, true)
        if header:Mounted("search") ~= chooser or V.zonesMounted ~= V.zonesWidth then
            V.zonesMounted = V.zonesWidth
            header:Mount("search", chooser, V.zonesWidth)
        end
        setShown(chooser, true)
    else
        if chooser ~= nil then
            call(chooser, "Close")
            setShown(chooser, false)
            if header:Mounted("search") ~= nil then header:Mount("search", nil) end
        end
        V.zonesMounted = nil
    end
    return many
end

-- A paint that drew a figure keeps it honest while shown (UI.ArmPriceRetraction); one
-- that drew none stands it down.
function V.armRetraction(drew)
    local owner = V.container
    if owner == nil then return end
    if drew and callable(UI.ArmPriceRetraction) then
        pcall(UI.ArmPriceRetraction, owner, V.repaint)
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
end

--- Repaint the section where it is on screen; off screen it repaints when shown.
function BBB:RefreshFarmRouteSection()
    local container = V.container
    if container == nil then return false end
    local ok, visible = call(container, "IsVisible")
    if not (ok and BBB.PlainValue(visible) == true) then
        V.dirty = true
        return false
    end
    V.dirty = false
    local painted, zone, drew, zones = pcall(V.paint)
    if not painted then
        for i = 1, CARDS do
            if V.cards[i] then setShown(V.cards[i], false) end
        end
        zone, drew, zones = nil, false, nil
    end
    local header = V.header
    if header ~= nil then
        local chose, many = pcall(V.paintZones, header, V.uiMap, zones)
        if chose and many then header.meta:Clear() else header.meta:SetUntrusted(zone) end
        header:Layout()
    end
    V.armRetraction(drew == true)
    call(V.stack, "Reflow")
    call(V.body, "Reflow")
    return true
end

function V.repaint() return BBB:RefreshFarmRouteSection() end

local function buildSection(container)
    V.container = container
    if not (callable(UI.Stack) and callable(UI.SectionHeader) and callable(UI.Panel)) then return true end
    local stack = UI.Stack(container, { gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return true end
    container.stack, V.stack = stack, stack
    local host = stack:Host()
    local header = UI.SectionHeader(host, {
        titleResolver = function() return UI.SectionLabel(SECTION_ID) end,
    })
    if header == nil then return true end
    container.header, V.header = header, header
    if callable(UI.Dropdown) then
        header.zones = UI.Dropdown(header.slots.search, {
            dynamic = true, width = M.ZONES_MIN, popupWidth = M.ZONES_POPUP,
            height = UI.SECTION_SUB_ROW, maxRows = M.ZONES_ROWS,
            onSelect = function(id)
                V.pick, V.refused = id, nil
                BBB:RefreshFarmRouteSection()
            end,
        })
        if header.zones ~= nil then
            header.zones._hintFn = function()
                return label("FARM_ROUTE_ZONE_HINT", "Choose which zone's routes to show.")
            end
            setShown(header.zones, false)
        end
        V.probe = UI.Label(header, { hideOnRefusal = false })
        setShown(V.probe, false)
    end
    stack:Add(header, { measure = true })
    local body = UI.Stack(host, { gap = M.CARD_GAP, scroll = true, scrollBand = "auto" })
    if body == nil then return true end
    container.body, V.body = body, body
    stack:Add(body, { fill = true })
    for i = 1, CARDS do
        local card = buildCard(body:Host())
        V.cards[i] = card
        container["card" .. i] = card
        if card ~= nil then body:Add(card, { measure = true }) end
    end
    container.cards = V.cards
    -- A show that finds changes the section missed repaints them; the activate that follows
    -- it then has nothing left to paint.
    call(container, "HookScript", "OnShow", function()
        if V.dirty then V.shownPaint = BBB:RefreshFarmRouteSection() end
    end)
    return true
end

local entry = {
    build = function(container) return buildSection(container) end,
    activate = function()
        if V.shownPaint then
            V.shownPaint = false
            return true
        end
        return BBB:RefreshFarmRouteSection()
    end,
    refresh = function() return BBB:RefreshFarmRouteSection() end,
    deactivate = function()
        V.shownPaint, V.refused, V.pick = false, nil, nil
        if V.header ~= nil and V.header.zones ~= nil then call(V.header.zones, "Close") end
        if V.container ~= nil and callable(UI.StandDownPriceRetraction) then
            pcall(UI.StandDownPriceRetraction, V.container)
        end
        return true
    end,
}
BBB.FARM_ROUTE_VIEW = { M = M, V = V }

if callable(BBB.FarmRouteListen) then
    pcall(BBB.FarmRouteListen, BBB, function(what)
        if what == "offered" then
            if callable(UI.RegisterSection) then pcall(UI.RegisterSection, SECTION_ID, entry) end
            if callable(BBB.RegisterPriceSourcesListener) then
                pcall(BBB.RegisterPriceSourcesListener, BBB, V.repaint)
            end
        else
            if what == "ride" or what == "waiting" then V.refused = nil end
            BBB:RefreshFarmRouteSection()
        end
    end)
end
