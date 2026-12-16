-- FarmRoute.lua — WoW Forever only: the farm routes the core offers and the follower that
-- rides one. The routes are BBB._farmRouteData (FarmRouteData_Camelot.lua) or the copy the
-- desktop app delivers where FarmDocuments.lua puts it in its place, held to the walking
-- digest Ferryman states, taken at PLAYER_LOGIN (a delivered route's line read only when that
-- route is first needed), when the offered rule is read:
-- a route in the data and a Ferryman global answering Side, SideStop, SideLoop, SideSource
-- and SideArrow. Ride hands
-- Ferryman the whole loop to draw, and the follower, on one timer, points Ferryman's arrow
-- along the loop ahead of the player and, off it, asks a side trail back to it under a
-- source of its own, so Ferryman draws that walk on the minimap beside the loop; it starts a
-- trip only from the player's presses, to a loop (Ride from far, BBB:FarmRouteDirectionsTo)
-- or to a farm's centre (BBB:FarmTripTo, under a source of the farms' own), stops a loop's
-- with the ride and a farm's on the player's Stop, and moves, clicks, loots and prints
-- nothing. The only shipped Lua file that names Ferryman or the data; every call to it is
-- behind its feature test and a pcall. BBB._satelliteCall lends the core's other caller
-- (ChestMarks.lua) Ferryman's two mark calls by name, and no other. A ride its own trip
-- started ends with that trip where the trip ends short of the loop.
local _, BBB = ...

local sqrt, floor, huge = math.sqrt, math.floor, math.huge
local type, rawget, pcall, ipairs, pairs = type, rawget, pcall, ipairs, pairs

-- The loop and the arrow go to Ferryman under SOURCE, the walked way back to the loop under
-- C.WAY: a side trail of the loop's own source is not drawn on the minimap.
local SOURCE = "bbb-route"
-- A farm's trip goes under FARM, so the page can read back which trip is its own.
local FARM = "bbb-farm"
-- Yards and seconds. No stretch of the loop within JOIN is far. The place on the way is
-- sought BEHIND yards back and AHEAD on, takes a pass as near within MARGIN only going on,
-- goes past a turn of the way back on itself (a stretch whose cosine with the place's or
-- the one before it is under -BACK) more than ARRIVE on only MARGIN nearer, and is sought
-- within half a lap either way once another part of the way is LOST yards nearer. The
-- player's way of travel is the line of their last STEP yards; where the place's stretch
-- runs against it (a cosine under -AGREE) and another pass runs with it (over AGREE) no
-- more than SIDE yards farther and within SIDE of the place, that pass is the place: a
-- spur's way back, on or beside its way out. TURN yards back with none, the player rides the other way round. The arrow aims
-- LEAD yards on along the way, short of that turn until the place is within PASS of it, and
-- no farther than the way between stays within WIDE yards of the straight line to it (VERTS
-- points at most), so it never points across a bend, a hairpin's gap or back down the way.
-- It is sent again once its aim moved NUDGE, at most once an EVERY, and a RETRY on while
-- Ferryman would not take it or it does not stand. Past a route's OFF a held rejoin point
-- leads back, chosen again only STRAY yards farther than it stood, until ON or within ARRIVE
-- of it. One new point a RETRY; a target that ends before it stood a SETTLE is a fail, and
-- FAILS of them running are tried a BACKOFF apart. A loading screen whose end goes unheard
-- ends at a position read SCREEN seconds past PLAYER_ENTERING_WORLD. A clock that has not
-- moved on over STUCK looks running is no clock, since looks stand a TICK apart at least. A
-- map read more than MAPS maps' breadth off its map is no position.
local C = {
    ARRIVE = 15, JOIN = 280, OFF = 120, ON = 40, OFF_LEAST = 20, STRAY = 30,
    BEHIND = 20, AHEAD = 80, MARGIN = 5, LOST = 25, TURN = 40, LEAD = 50, NUDGE = 4,
    PASS = 1, BACK = 0.2, STEP = 5, AGREE = 0.5, SIDE = 12, WIDE = 5, VERTS = 64,
    TICK = 0.5, EVERY = 0.5, WAIT = 2, RETRY = 2, SETTLE = 5, BACKOFF = 10, FAILS = 3,
    SCREEN = 30, STUCK = 4, MAPS = 10, TITLE = 120, MAP_MAX = 2 ^ 31 - 1,
    FORMAT = 1, POINTS_MAX = 2000, IDS = { tight = 1, medium = 2, wide = 3 },
    LENT = { Marks = true, MarksStop = true }, WAY = "bbb-route-way", FOLDER = "BootyBayBrokerFerryman",
    LEADS = { walking = true, waiting = true, riding = true }, OVER = { failed = true, dead = true, idle = true },
    DIRECTED = { far = true, away = true },
}
BBB.FARM_ROUTE_SOURCE, BBB.FARM_ROUTE_WAY_SOURCE, BBB.FARM_TRIP_SOURCE = SOURCE, C.WAY, FARM

-- The file's private state: the checked data, the offer, Ferryman's five calls, the ride,
-- its timer, the turn a timer the client cannot cancel was armed in, the aim's list of
-- the way's points it has passed, and the route whose own trip ended short of it.
local S = { zones = nil, offered = false, loggedIn = false, listeners = {}, ride = nil,
    last = nil, loading = false, screen = false, entered = nil, rects = {}, timer = nil,
    turn = 0, frame = nil, mid = {}, ended = nil }
local F = {}

local function callable(v) return type(v) == "function" end

local function whole(v, lo, hi)
    return type(v) == "number" and v == v and v == floor(v) and v >= lo and v <= hi
end

local function plain(v) return BBB.PlainValue(v) end

local function global(name)
    local v = rawget(_G, name)
    return callable(v) and v or nil
end

local function member(space, name)
    local t = rawget(_G, space)
    local v = type(t) == "table" and rawget(t, name) or nil
    return callable(v) and v or nil
end

-- A finite number, or nil.
local function finite(v)
    return type(v) == "number" and v > -huge and v < huge and v or nil
end

local function now()
    local clock = global("GetTime")
    return finite(clock and plain(BBB.ClientCall(clock)) or nil)
end

local function number(v) return finite(plain(v)) end

-- ── The data's format ───────────────────────────────────────────────────────

-- Whether table `t` holds `n` values and no other: an array read to `n` with no hole
-- behind it and no key beside it.
local function only(t, n)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n
end

function F.spot(raw, nOres)
    if type(raw) ~= "table" then return nil end
    local x, y = raw.x or raw[1], raw.y or raw[2]
    if not (whole(x, 0, 10000) and whole(y, 0, 10000)) or type(raw.kinds) ~= "table" then return nil end
    local kinds = {}
    for i, k in ipairs(raw.kinds) do
        if not whole(k, 1, nOres) then return nil end
        kinds[i] = k
    end
    if #kinds == 0 or not only(raw.kinds, #kinds) then return nil end
    return { x = x, y = y, kinds = kinds }
end

function F.indices(list, n, least)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i, v in ipairs(list) do
        if not whole(v, 1, n) then return nil end
        out[i] = v
    end
    return #out >= least and only(list, #out) and out or nil
end

function F.yield(raw)
    if type(raw) ~= "table" then return nil end
    local yield, items = {}, {}
    for id, units in pairs(raw) do
        if not whole(id, 1, 2 ^ 31 - 1) or type(units) ~= "number" or units ~= units
            or units < 0 or units >= 1e9 then
            return nil
        end
        yield[id] = units
        items[#items + 1] = id
    end
    if #items == 0 then return nil end
    table.sort(items)
    return yield, items
end

-- How far off a route of `clearance` the player is off it, and how near back on it.
function F.reach(clearance)
    local off = math.max(math.min(C.OFF, clearance - 10), C.OFF_LEAST)
    return off, math.min(C.ON, off / 2)
end

-- One route as the data ships it, or nil: a route that breaks the format is not offered.
function F.route(raw, ores)
    if type(raw) ~= "table" or C.IDS[raw.id] == nil then return nil end
    local lap, clearance, trail = raw.lap, raw.clearance, raw.trail
    if type(lap) ~= "number" or lap ~= lap or lap <= 0 or lap >= 86400 then return nil end
    if type(clearance) ~= "number" or clearance ~= clearance or clearance < 0 then return nil end
    if type(trail) ~= "table" then return nil end
    local count = #trail
    if count % 2 ~= 0 or count < 6 or count > 2 * C.POINTS_MAX then return nil end
    for i = 1, count do
        if not whole(trail[i], 0, 10000) then return nil end
    end
    if not only(trail, count) then return nil end
    local n = count / 2
    if type(raw.spots) ~= "table" then return nil end
    local spots = {}
    for i, s in ipairs(raw.spots) do
        spots[i] = F.spot(s, #ores)
        if spots[i] == nil then return nil end
    end
    if #spots == 0 or not only(raw.spots, #spots) then return nil end
    local at, stops = F.indices(raw.at, n, #spots), F.indices(raw.stops, n, 2)
    if at == nil or #at ~= #spots or stops == nil then return nil end
    local yield, items = F.yield(raw.yield)
    if yield == nil then return nil end
    -- The route's ores, in the data's own order and each once.
    local seen, kinds = {}, {}
    for _, s in ipairs(spots) do
        for _, k in ipairs(s.kinds) do
            if not seen[k] then seen[k] = true; kinds[#kinds + 1] = k end
        end
    end
    table.sort(kinds)
    local oreIds = {}
    for i, k in ipairs(kinds) do oreIds[i] = ores[k] end
    local off, on = F.reach(clearance)
    return { id = raw.id, lap = lap, clearance = clearance, spots = spots, count = #spots, trail = trail, n = n,
        at = at, stops = stops, yield = yield, items = items, ores = oreIds, off = off, on = on }
end

-- The data's zones by uiMap, each { uiMap, landmass, routes } with its routes in the data's
-- order and each id once; nil when nothing in it can be offered.
function F.check(data)
    if type(data) ~= "table" or data.format ~= C.FORMAT or type(data.ores) ~= "table"
        or type(data.zones) ~= "table" then
        return nil
    end
    local ores = {}
    for i, id in ipairs(data.ores) do
        if not whole(id, 1, 2 ^ 31 - 1) then return nil end
        ores[i] = id
    end
    if not only(data.ores, #ores) then return nil end
    local zones, any = {}, false
    for uiMap, raw in pairs(data.zones) do
        if whole(uiMap, 1, 2 ^ 31 - 1) and type(raw) == "table" and whole(raw.landmass, 0, 2 ^ 31 - 1)
            and type(raw.routes) == "table" then
            local zone, ids = { uiMap = uiMap, landmass = raw.landmass, routes = {} }, {}
            for _, r in ipairs(raw.routes) do
                local route = F.route(r, ores)
                if route and not ids[route.id] then
                    ids[route.id] = true
                    route.uiMap, route.landmass = uiMap, raw.landmass
                    zone.routes[#zone.routes + 1] = route
                end
            end
            if #zone.routes > 0 then zones[uiMap], any = zone, true end
        end
    end
    return any and zones or nil
end
BBB._farmRouteCheck = F.check

-- ── A delivered route, read when first needed ───────────────────────────────

-- A delivered document's routes are records of where their lines lie (FarmDocuments.lua's
-- routesInUse): what the list ranks by is read off a route's line the first time any of it is
-- asked, its spots (and so its ores) and its trail only when that route is ridden, selected or
-- drawn, and each is then the same plain field the data file's route carries. A line that
-- fails its reading drops its route alone, as F.check leaves one out.
F.SMALL = { lap = true, clearance = true, count = true, yield = true, items = true, off = true, on = true }
F.HEAVY = { spots = true, ores = true, trail = true, n = true, at = true, stops = true }
F.WHOLE = { "lap", "clearance", "count", "ores", "yield", "items", "off", "on", "spots", "trail", "n", "at", "stops" }
F.LAZY = { __index = function(r, k)
    if F.SMALL[k] then
        if F.small(r) then return rawget(r, k) end
    elseif F.HEAVY[k] then
        if F.heavy(r) then return rawget(r, k) end
    end
    return nil
end }

-- The zones of a delivered document's routes, as F.check answers the data file's; nil where none.
function F.lazy(data)
    local zones, any = {}, false
    for uiMap, raw in pairs(data.zones) do
        if #raw.routes > 0 then
            local zone = { uiMap = uiMap, landmass = raw.landmass, routes = {} }
            for i, line in ipairs(raw.routes) do
                zone.routes[i] = setmetatable({ id = line.id, uiMap = uiMap, landmass = raw.landmass,
                    src = data.text, from = line.from, to = line.to }, F.LAZY)
            end
            zones[uiMap], any = zone, true
        end
    end
    return any and zones or nil
end

function F.docs()
    local docs = rawget(BBB, "FarmDocuments")
    return type(docs) == "table" and docs or nil
end

-- A route's ranked fields, read off its line the first time one is asked: false, the route
-- dropped, where they do not read. A data file's route has them from F.check.
function F.small(r)
    if rawget(r, "dead") then return false end
    if rawget(r, "count") ~= nil or rawget(r, "src") == nil then return true end
    local docs, ok, small = F.docs(), false, nil
    if docs ~= nil then ok, small = pcall(docs.routeSmall, r.src, r.from, r.to) end
    local yield, items
    if ok and type(small) == "table" then
        local units = {}
        for _, pair in ipairs(small.units) do units[pair[1]] = tonumber(pair[2]) end
        yield, items = F.yield(units)
    end
    if yield == nil then
        F.drop(r)
        return false
    end
    local off, on = F.reach(small.clearance)
    rawset(r, "lap", tonumber(small.lap))
    rawset(r, "clearance", small.clearance)
    rawset(r, "yield", yield)
    rawset(r, "items", items)
    rawset(r, "off", off)
    rawset(r, "on", on)
    rawset(r, "count", small.count)
    return true
end

-- A route's spots and trail, its line read whole and held to F.route as the data file's are,
-- the first time either is asked: false, the route dropped, where it does not read.
function F.heavy(r)
    if rawget(r, "dead") then return false end
    if rawget(r, "trail") ~= nil or rawget(r, "src") == nil then return true end
    if not F.small(r) then return false end
    local docs, ok, raw = F.docs(), false, nil
    if docs ~= nil then ok, raw = pcall(docs.routeLine, r.src, r.from, r.to) end
    local route
    if ok and type(raw) == "table" then
        -- On the data file's table: its kinds as indexes into the route's own ores, rising.
        local ores, index = {}, {}
        for _, spot in ipairs(raw.spots) do
            for _, o in ipairs(spot.kinds) do
                if not index[o] then index[o], ores[#ores + 1] = true, o end
            end
        end
        table.sort(ores)
        for i, o in ipairs(ores) do index[o] = i end
        local spots, yield = {}, {}
        for k, spot in ipairs(raw.spots) do
            local kinds = {}
            for j, o in ipairs(spot.kinds) do kinds[j] = index[o] end
            spots[k] = { x = spot.x, y = spot.y, kinds = kinds }
        end
        for _, pair in ipairs(raw.yield) do yield[pair[1]] = tonumber(pair[2]) end
        route = F.route({ id = raw.id, lap = tonumber(raw.lap), clearance = raw.clearance, spots = spots,
            trail = raw.trail, at = raw.at, stops = raw.stops, yield = yield }, ores)
    end
    if route == nil or route.id ~= r.id then
        F.drop(r)
        return false
    end
    for _, k in ipairs(F.WHOLE) do rawset(r, k, route[k]) end
    return true
end

-- A delivered route whose line failed is let go, once: out of its zone, the zone out where it held
-- no other and the routes no longer offered where no zone is left, counted on /bbb status's row,
-- and the listeners told.
function F.drop(r)
    if rawget(r, "dead") then return end
    rawset(r, "dead", true)
    local zone = S.zones and S.zones[r.uiMap]
    if zone ~= nil then
        for i = #zone.routes, 1, -1 do
            if zone.routes[i] == r then table.remove(zone.routes, i) end
        end
        if #zone.routes == 0 then S.zones[r.uiMap] = nil end
        if next(S.zones) == nil then S.zones, S.offered = nil, false end
    end
    local docs = F.docs()
    if docs ~= nil then pcall(docs.routeDropped) end
    F.notify("routes")
end

-- Every route of `zone` read for what the list ranks by, those that fail dropped.
function F.ranked(zone)
    local list = {}
    for i, r in ipairs(zone.routes) do list[i] = r end
    for _, r in ipairs(list) do F.small(r) end
end

-- The route's spots as map fractions, x1, y1, x2, y2 and on, built once; none where its line
-- failed.
function F.places(r)
    local held = rawget(r, "places")
    if held ~= nil then return held end
    if not F.heavy(r) then return {} end
    held = {}
    for k, spot in ipairs(r.spots) do
        held[2 * k - 1], held[2 * k] = spot.x / 10000, spot.y / 10000
    end
    rawset(r, "places", held)
    return held
end

-- What BBB:FarmRoutes answers for a route reads its places and its ores, read off its spots,
-- the first time either is asked.
function F.spotsField(r)
    local meta = rawget(r, "spotsMeta")
    if meta == nil then
        meta = { __index = function(t, k)
            local v
            if k == "places" then
                v = F.places(r)
            elseif k == "ores" then
                v = F.heavy(r) and rawget(r, "ores") or {}
            else
                return nil
            end
            rawset(t, k, v)
            return v
        end }
        rawset(r, "spotsMeta", meta)
    end
    return meta
end

-- ── The offer ───────────────────────────────────────────────────────────────

-- The global as it stands now, or nil: the file's one read of it.
function F.satellite()
    local fm = rawget(_G, "Ferryman")
    return type(fm) == "table" and fm or nil
end

--- Ferryman's mark call `name` ("Marks" or "MarksStop") as it stands now, or nil. The
--- caller makes the call under pcall, as every call here is made.
function BBB._satelliteCall(name)
    local fm = F.satellite()
    if fm == nil or not C.LENT[name] then return nil end
    local ok, fn = pcall(function() return fm[name] end)
    return ok and callable(fn) and fn or nil
end

-- A field of Ferryman's frozen table, read under pcall; nil where it is no function.
function F.field(fm, name)
    local ok, fn = pcall(function() return fm[name] end)
    return ok and callable(fn) and fn or nil
end

-- Ferryman's five calls, read once at PLAYER_LOGIN; nil unless all five are functions. Its
-- trip calls, Go and Trip, are read beside them and kept where they are functions: without
-- them no Directions press is offered.
function F.ferryman()
    local fm = F.satellite()
    if fm == nil then return nil end
    local ok, side, stop, loop, source, arrow = pcall(function()
        return fm.Side, fm.SideStop, fm.SideLoop, fm.SideSource, fm.SideArrow
    end)
    if not (ok and callable(side) and callable(stop) and callable(loop) and callable(source)
        and callable(arrow)) then
        return nil
    end
    local go, trip, halt = F.field(fm, "Go"), F.field(fm, "Trip"), F.field(fm, "Stop")
    if go == nil or trip == nil or halt == nil then go, trip, halt = nil, nil, nil end
    return { side = side, stop = stop, loop = loop, source = source, arrow = arrow, go = go,
        trip = trip, halt = halt }
end

-- The trip the ride's Directions press handed Ferryman, ended with the ride: Ferryman stops
-- it only where it is still that source's.
function F.endTrip(R)
    if R ~= nil and R.tripOpen and S.fm.halt ~= nil then
        R.tripOpen = false
        local ok, taken = pcall(S.fm.halt, SOURCE)
        if ok and plain(taken) == true then F.halting() end
    end
end

-- Ferryman applies the last trip call of a frame alone, so a trip asked for in the frame of a
-- stop takes the stop's place: a stop it took stands as waiting until a timer of the frame
-- after, which runs past Ferryman's own.
function F.halting()
    local after = member("C_Timer", "After")
    if S.halting or after == nil then return end
    S.halting = true
    if not pcall(after, 0, F.halted) then S.halting = false end
end

function F.halted() S.halting = false end

--- Whether a trip stop this file handed Ferryman waits for its next frame: a trip asked for
--- now would take its place, so a press that stopped one asks for the next a frame later.
function BBB:FarmTripStopWaits() return S.halting == true end

-- The frame lets go of every event it may hear.
F.HEARD = { "PLAYER_LOGIN", "PLAYER_LEAVING_WORLD", "PLAYER_ENTERING_WORLD", "LOADING_SCREEN_DISABLED",
    "LOADING_SCREEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST" }
function F.deafen()
    local frame = S.frame
    if frame == nil then return end
    for _, event in ipairs(F.HEARD) do pcall(frame.UnregisterEvent, frame, event) end
    pcall(frame.SetScript, frame, "OnEvent", nil)
    S.frame = nil
end

-- Whether a trip Ferryman gives back may still be judged: it reads and stops trips and none
-- has been judged.
function F.judging()
    return not S.resumeJudged and F.tripCall("Trip") ~= nil and F.tripCall("Stop") ~= nil
end

-- Past PLAYER_LOGIN the frame hears the loading screen where the routes are offered or a trip
-- given back may still be judged, and nothing otherwise. A screen's start is heard only where
-- its end is.
function F.hear(offered)
    local frame = S.frame
    if frame == nil then return end
    pcall(frame.UnregisterEvent, frame, "PLAYER_LOGIN")
    if not (offered or F.judging()) then
        F.deafen()
        return
    end
    pcall(frame.RegisterEvent, frame, "PLAYER_LEAVING_WORLD")
    pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
    if pcall(frame.RegisterEvent, frame, "LOADING_SCREEN_DISABLED") then
        pcall(frame.RegisterEvent, frame, "LOADING_SCREEN_ENABLED")
    end
end

-- The walking digest the installed Ferryman states for `landmass` through WalkingDigest, or nil
-- where it states none: no such call, a raise, or an answer that is no digest.
function F.walkingDigest(landmass)
    local fm = F.satellite()
    local fn = fm and F.field(fm, "WalkingDigest")
    if fn == nil then return nil end
    local ok, digest = pcall(fn, landmass)
    digest = ok and plain(digest) or nil
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.hex) or not docs.hex(digest, 64) then return nil end
    return digest
end

-- The routes in use: the data file's, or the copy the desktop app delivered where it stands in
-- the file's place, held to Ferryman's walking digest and less the off list's routes
-- (FarmDocuments.lua; `draws`: Ferryman has the calls a route needs). Where that reader is
-- absent the file's as before; where it fails, none.
function F.inUse(data, draws)
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.routesInUse) then return data end
    local ok, chosen = pcall(docs.routesInUse, data, F.walkingDigest, draws)
    if not ok then return nil end
    return chosen
end

-- Ferryman keeps a trip given less than half an hour before a reload and restores it once the
-- loading screen ends. The first trip it reports after login is judged once: one of the routes'
-- own source is stopped, since a ride never outlives a reload, and one of the farms' source
-- where Farms is off, the farm off list takes the page down, or no farm in use stands at its
-- place (BBB:FarmAt). A trip the core hands Ferryman itself ends the judging first. While the
-- character is dead Ferryman sets a trip it gives back aside for the run to the body, so the
-- judge waits until it is alive again.
function F.resumed()
    if S.resumeJudged then return end
    if F.dead() then
        F.awaitAlive()
        return
    end
    local read, stop = F.tripCall("Trip"), F.tripCall("Stop")
    if read == nil or stop == nil then return end
    local okTrip, trip = pcall(read)
    trip = okTrip and plain(trip) or nil
    if type(trip) ~= "table" then return end
    local ok, source, uiMap, x, y = pcall(function() return trip.source, trip.uiMapID, trip.x, trip.y end)
    source = ok and plain(source) or nil
    -- The run to the body Ferryman set a kept trip aside for: the kept one comes back once alive.
    if source == "corpse" then return end
    S.resumeJudged = true
    if source == SOURCE then
        pcall(stop, SOURCE)
    elseif source == FARM then
        -- Asked of the yields only where Farms is on: FarmAt opens the document in use.
        local okAt, at = false, false
        if not F.farmsOff() then okAt, at = pcall(BBB.FarmAt, BBB, plain(uiMap), plain(x), plain(y)) end
        if not (okAt and at == true) then pcall(stop, FARM) end
    end
end

-- Whether the character is dead or a ghost, by the client's plain answer.
function F.dead()
    local dead = global("UnitIsDeadOrGhost")
    return dead ~= nil and plain(BBB.ClientCall(dead, "player")) == true
end

-- The frame hears the character come alive again, for the judge.
function F.awaitAlive()
    local frame = S.frame
    if frame == nil then return end
    pcall(frame.RegisterEvent, frame, "PLAYER_ALIVE")
    pcall(frame.RegisterEvent, frame, "PLAYER_UNGHOST")
end

-- Heard through Ferryman's OnChange where it has one, looked at once at login, and again at each
-- loading screen's end and once alive, where Ferryman gives a trip back without telling.
function F.watchResume()
    local onChange = F.tripCall("OnChange")
    if onChange ~= nil then pcall(onChange, F.resumed) end
    F.resumed()
end

function F.login()
    if S.loggedIn then return end
    S.loggedIn = true
    local data = rawget(BBB, "_farmRouteData")
    BBB._farmRouteData = nil
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "forever" then
        -- The page's own test (Farms.lua's BBB:FarmsOffered): none on the Hardcore ruleset, the
        -- off list's page none either; a delivered document is settled and let go all the same.
        local okHere, here = pcall(BBB.FarmsOffered, BBB)
        here = okHere and here == true
        local calls = here and F.ferryman() or nil
        local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
        local chosen = F.inUse(data, calls ~= nil)
        if here and not (okWithheld and withheld == true) then
            if type(chosen) == "table" and chosen.lazy == true then
                S.zones = F.lazy(chosen)
            else
                S.zones = F.check(chosen)
            end
            S.fm = S.zones and calls or nil
            S.offered = S.fm ~= nil
        end
        F.watchResume()
    end
    F.hear(S.offered)
    if not S.offered then return end
    for _, fn in ipairs(S.listeners) do pcall(fn, "offered") end
end

-- The page's own test (Farms.lua's BBB:FarmsOffered) as it answers now: a Hardcore reading after
-- login takes the routes down.
function F.here()
    local ok, here = pcall(BBB.FarmsOffered, BBB)
    return ok and here == true
end

-- Whether Farms is switched off (Farms.lua's BBB:FarmsOn), the farm off list takes the page
-- down (BBB:FarmsWithheld) or the page's own test answers no: nothing rides then.
function F.farmsOff()
    if not F.here() then return true end
    local ok, on = pcall(BBB.FarmsOn, BBB)
    if ok and on == false then return true end
    local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
    return okWithheld and withheld == true
end

-- Whether the client names Ferryman's folder as an add-on switched off.
function F.switchedOff()
    local info = member("C_AddOns", "GetAddOnInfo") or global("GetAddOnInfo")
    if info == nil then return false end
    local ok, name, _, _, _, reason = pcall(info, C.FOLDER)
    return ok and plain(name) ~= nil and plain(reason) == "DISABLED"
end

--- Why routes are held back from the page, where some are: "missing" (no Ferryman), "off"
--- (Ferryman switched off in the AddOns list), "old" (a Ferryman without the route calls),
--- "walking" (one that walks other data than they were made on) or "data" (a delivery gone
--- stale, or no off list delivered beside it); nil otherwise.
function BBB:FarmRouteWithheld()
    if not F.here() then return nil end
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.routesWithheld) then return nil end
    local ok, word = pcall(docs.routesWithheld)
    if not ok then return nil end
    if word == "ferryman" then
        if F.satellite() ~= nil then return "old" end
        return F.switchedOff() and "off" or "missing"
    end
    if word == "walking" then return "walking" end
    if word == "stale" or word == "no-off-list" then return "data" end
    return nil
end

--- Whether the farm routes are offered here: WoW Forever off its Hardcore ruleset as it reads
--- now, a route in the data and, at PLAYER_LOGIN, a Ferryman with the five calls.
function BBB:FarmRouteOffered() return S.offered == true and F.here() end

--- `fn(what)` hears "offered" once at PLAYER_LOGIN (at once where that has passed),
--- "ride" whenever a route starts, switches or stops, and "waiting" whenever the word
--- BBB:FarmRouteWaiting answers changes.
function BBB:FarmRouteListen(fn)
    if not callable(fn) then return false end
    S.listeners[#S.listeners + 1] = fn
    if BBB:FarmRouteOffered() then pcall(fn, "offered") end
    return true
end

function F.notify(what)
    for _, fn in ipairs(S.listeners) do pcall(fn, what or "ride") end
end

-- ── What the section reads ──────────────────────────────────────────────────

--- The zone the section shows: the ridden route's while one is ridden, else the player's own
--- where it has routes, else the last ridden, else the data's lowest map id; nil while
--- nothing is offered.
function BBB:FarmRouteZone()
    if not BBB:FarmRouteOffered() then return nil end
    if S.ride ~= nil then return S.ride.route.uiMap end
    local best = plain(BBB.ClientCall(member("C_Map", "GetBestMapForUnit"), "player"))
    if type(best) == "number" and S.zones[best] then return best end
    if S.last and S.zones[S.last] then return S.last end
    local least
    for uiMap in pairs(S.zones) do
        if least == nil or uiMap < least then least = uiMap end
    end
    return least
end

--- Every zone with routes, by map id in ascending order; an empty list while nothing is
--- offered.
function BBB:FarmRouteZones()
    local out = {}
    if not BBB:FarmRouteOffered() then return out end
    for uiMap in pairs(S.zones) do out[#out + 1] = uiMap end
    table.sort(out)
    return out
end

--- The routes of `uiMap` in the data's order, each { id, lap, spots, ores, yield, items,
--- places }: its spot count, the item ids of its ores, its modelled units an hour by item,
--- those items in ascending order and its spots as map fractions, x1, y1, x2, y2 and on, its
--- ores and places read off the route's spots only when first asked. Read only; nil for a zone
--- with none.
function BBB:FarmRoutes(uiMap)
    local zone = BBB:FarmRouteOffered() and S.zones[uiMap] or nil
    if zone == nil then return nil end
    F.ranked(zone)
    if S.zones == nil or S.zones[uiMap] == nil then return nil end
    local out = {}
    for i, r in ipairs(zone.routes) do
        out[i] = setmetatable({ id = r.id, lap = r.lap, spots = r.count, yield = r.yield, items = r.items },
            F.spotsField(r))
    end
    return out
end

-- The ride's state for the suites, a copy; nil while none rides. Its arc runs in the
-- trail's order whichever way the player rides.
function BBB._farmRouteState()
    local R = S.ride
    if R == nil then return nil end
    return { mode = R.mode, arc = R.a and R.dir * R.a, dir = R.dir, fails = R.fails, wait = R.wait,
        backoff = R.fails >= C.FAILS, looped = R.looped == true }
end

--- The route ridden now, as its uiMap and id; nil while none is.
function BBB:FarmRouteRiding()
    local R = S.ride
    if R == nil then return nil end
    return R.route.uiMap, R.route.id
end

--- Why the route ridden leads nowhere now: nil while the arrow leads along the loop, or
--- back to it with a side trail standing, or none rides; else "far" (the arrow points at
--- the loop and no side trail leads), "away" (far, and the route's loop not on the world
--- map), "trip" (far, and a trip the Directions press handed Ferryman leads there),
--- "position", "dead", "taxi", "instance", "held" (another addon holds the arrow, or
--- the side trail off the loop, where the arrow still points at the rejoin point), "refused"
--- (the tries for a way back back off), "clock" or "timer" (the game stopped giving one; a
--- clock that stands still or goes back gives none).
function BBB:FarmRouteWaiting()
    local R = S.ride
    return R and R.said or nil
end

-- ── The follower ────────────────────────────────────────────────────────────

local function fm(name, ...)
    local fn = S.fm and S.fm[name]
    if fn == nil then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c
end

-- The map's rectangle in world yards, kept once read: UnitPosition's first return runs
-- north and its second west, while map fractions run east and south.
function F.rect(uiMap)
    local held = S.rects[uiMap]
    if held ~= nil then return held end
    local get, vector = member("C_Map", "GetWorldPosFromMapPos"), global("CreateVector2D")
    if not (get and vector) then return nil end
    local okA, mA, a = BBB.ClientCallAll(get, uiMap, BBB.ClientCall(vector, 0, 0))
    local okB, mB, b = BBB.ClientCallAll(get, uiMap, BBB.ClientCall(vector, 1, 1))
    mA, mB, a, b = okA and plain(mA), okB and plain(mB), plain(a), plain(b)
    local top, left = type(a) == "table" and number(a.x), type(a) == "table" and number(a.y)
    local bottom, right = type(b) == "table" and number(b.x), type(b) == "table" and number(b.y)
    if not (type(mA) == "number" and mA == mB and type(top) == "number" and type(left) == "number"
        and type(bottom) == "number" and type(right) == "number" and top ~= bottom
        and left ~= right) then
        return nil
    end
    held = { m = mA, top = top, left = left, bottom = bottom, right = right,
        w = math.abs(left - right), h = math.abs(top - bottom) }
    S.rects[uiMap] = held
    return held
end

-- The way's length to the start of stretch `u`: trail point `u` to the next, laps counted
-- on, so the way has an arc for every lap ridden.
local function arcOf(g, n, u)
    return g.cum[(u - 1) % n + 1] + floor((u - 1) / n) * g.len
end

-- A closed trail of `n` points in yards: each stretch's length and the way's to each point.
function F.lay(X, Y, n, w, h)
    local cum, seg = { 0 }, {}
    for i = 1, n do
        local j = i % n + 1
        seg[i] = sqrt((X[j] - X[i]) ^ 2 + (Y[j] - Y[i]) ^ 2)
        if i < n then cum[i + 1] = cum[i] + seg[i] end
    end
    local len = cum[n] + seg[n]
    return { X = X, Y = Y, cum = cum, seg = seg, len = len > 0 and len or 1, w = w, h = h }
end

-- The route's trail in yards on its map, and the same loop the other way round from the
-- same first point (`back`), in which arc `a` is `-a` and stretch `u` is `1 - u`.
function F.geometry(r, rect)
    if r.geo ~= nil then return r.geo end
    local n, trail = r.n, r.trail
    local X, Y = {}, {}
    for i = 1, n do
        X[i], Y[i] = trail[2 * i - 1] / 10000 * rect.w, trail[2 * i] / 10000 * rect.h
    end
    r.geo = F.lay(X, Y, n, rect.w, rect.h)
    local BX, BY = { X[1] }, { Y[1] }
    for k = 2, n do BX[k], BY[k] = X[n - k + 2], Y[n - k + 2] end
    r.back = { n = n, geo = F.lay(BX, BY, n, rect.w, rect.h) }
    return r.geo
end

-- The player's nearest place on stretch `u`, no farther back than arc `lo` nor on than
-- `hi`: its yards squared, its arc, and where on the stretch it lies (-1 its start, 1 its
-- end, 0 between them, 2 where the stretch is a point there). An end of the whole stretch
-- answers as the trail point itself, so the two stretches that meet there agree exactly.
local function nearOn(g, n, u, px, py, lo, hi)
    local i = (u - 1) % n + 1
    local j = i % n + 1
    local lap = floor((u - 1) / n) * g.len
    local a0, len = g.cum[i] + lap, g.seg[i]
    local a1 = j == 1 and lap + g.len or g.cum[j] + lap
    local ax, ay, bx, by = g.X[i], g.Y[i], g.X[j], g.Y[j]
    local t, least, most, at = 0, 0, 1, 0
    if len > 0 then
        t = ((px - ax) * (bx - ax) + (py - ay) * (by - ay)) / (len * len)
        if lo > a0 then least = (lo - a0) / len end
        if hi < a1 then most = (hi - a0) / len end
    end
    if len <= 0 or least >= most then
        t, at = least, 2
    elseif t <= least then
        t, at = least, -1
    elseif t >= most then
        t, at = most, 1
    end
    if t <= 0 then return (ax - px) ^ 2 + (ay - py) ^ 2, a0, at end
    if t >= 1 then return (bx - px) ^ 2 + (by - py) ^ 2, a1, at end
    local x, y = ax + t * (bx - ax), ay + t * (by - ay)
    return (x - px) ^ 2 + (y - py) ^ 2, a0 + t * len, at
end

-- The point at arc `a` of stretch `u`.
function F.at(g, n, u, a)
    local i = (u - 1) % n + 1
    local j = i % n + 1
    local len = g.seg[i]
    local t = len > 0 and (a - arcOf(g, n, u)) / len or 0
    return g.X[i] + t * (g.X[j] - g.X[i]), g.Y[i] + t * (g.Y[j] - g.Y[i])
end

-- The yards from the player to the loop's nearest stretch, and that nearest place.
function F.offLoop(r, px, py)
    local g, n, least, lu, la = r.geo, r.n, huge, 1, 0
    for u = 1, n do
        local d, a = nearOn(g, n, u, px, py, -huge, huge)
        if d < least then least, lu, la = d, u, a end
    end
    return sqrt(least), F.at(g, n, lu, la)
end

-- The player's place on the way between arcs `lo` and `hi` (a lap at most), sought from
-- stretch `u`: its yards, its arc and its stretch. The way comes nearest the player once on
-- each pass by them: inside a stretch, at a point both its stretches are nearest at, or at
-- an end of what is sought; a pass is known by its arc, never by a fraction of a yard
-- between two of them. Two passes with the way never MARGIN farther from the player
-- between them than at the farther of the two are one, the nearer: a kink is no pass of
-- its own. Of the passes within MARGIN of the nearest (an out-and-back's two ways over one
-- ground), the first at or on from arc `from` is the place, else the last before it.
function F.seek(r, u, lo, hi, px, py, from)
    local g, n = r.geo, r.n
    while arcOf(g, n, u) > lo do u = u - 1 end
    while arcOf(g, n, u + 1) < lo do u = u + 1 end
    local leastD, leastA, leastU = huge, lo, u
    for v = u, u + n do
        if v > u and arcOf(g, n, v) >= hi then break end
        local d, a = nearOn(g, n, v, px, py, lo, hi)
        if d < leastD then leastD, leastA, leastU = d, a, v end
    end
    local tie = (sqrt(leastD) + C.MARGIN) ^ 2
    local bestD, bestA, bestU
    -- The pass being weighed and the farthest the way has gone from the player since it;
    -- the end of the stretch before, a pass if the next stretch is nearest there too.
    local keptD, keptA, keptU, peak
    local heldD, heldA, heldU, first = nil, nil, nil, true
    for v = u, u + n + 1 do
        local over = v > u + n or (v > u and arcOf(g, n, v) >= hi)
        local passD, passA, passU
        if over then
            passD, passA, passU = heldD, heldA, heldU
        else
            local d, a, at = nearOn(g, n, v, px, py, lo, hi)
            if at ~= 2 then
                if at == -1 and heldD ~= nil then
                    passD, passA, passU = heldD, heldA, heldU
                elseif at == 0 or (at == -1 and first) then
                    passD, passA, passU = d, a, v
                end
                heldD, first = nil, false
                if at == 1 then heldD, heldA, heldU = d, a, v end
            end
        end
        if passD ~= nil then
            if keptD == nil then
                keptD, keptA, keptU, peak = passD, passA, passU, passD
            elseif peak >= (sqrt(keptD > passD and keptD or passD) + C.MARGIN) ^ 2 then
                if keptD <= tie then
                    bestD, bestA, bestU = keptD, keptA, keptU
                    if bestA >= from then return sqrt(bestD), bestA, bestU end
                end
                keptD, keptA, keptU, peak = passD, passA, passU, passD
            elseif passD < keptD then
                keptD, keptA, keptU, peak = passD, passA, passU, passD
            end
        end
        if over then break end
        if keptD ~= nil and arcOf(g, n, v + 1) <= hi then
            local j = v % n + 1
            local e = (g.X[j] - px) ^ 2 + (g.Y[j] - py) ^ 2
            if e > peak then peak = e end
        end
    end
    if keptD ~= nil and keptD <= tie then bestD, bestA, bestU = keptD, keptA, keptU end
    if bestD == nil then bestD, bestA, bestU = leastD, leastA, leastU end
    return sqrt(bestD), bestA, bestU
end

-- Whether stretch (sx, sy) heads back against (hx, hy): their angle wider than a right
-- angle by more than the grid of the data's points can make a right angle.
function F.back(sx, sy, hx, hy)
    return sx * hx + sy * hy < -C.BACK * sqrt((sx * sx + sy * sy) * (hx * hx + hy * hy))
end

-- The way's next turn back on itself past stretch `u`, more than `pass` yards on from arc
-- `a` and short of arc `hi`: the start of the first stretch heading back (F.back) against
-- `u`'s or the stretch before it, or nil. One within `pass` is passed: the way is measured
-- from it on.
function F.turn(way, u, a, hi, pass)
    local g, n = way.geo, way.n
    local i = (u - 1) % n + 1
    local j = i % n + 1
    local hx, hy = g.X[j] - g.X[i], g.Y[j] - g.Y[i]
    local lx, ly = hx, hy
    for v = u + 1, u + n do
        local at = arcOf(g, n, v)
        if at > hi then return nil end
        local k = (v - 1) % n + 1
        local l = k % n + 1
        local sx, sy = g.X[l] - g.X[k], g.Y[l] - g.Y[k]
        if sx ~= 0 or sy ~= 0 then
            if F.back(sx, sy, hx, hy) or F.back(sx, sy, lx, ly) then
                if at > a + pass then return at end
                hx, hy = sx, sy
            end
            lx, ly = sx, sy
        end
    end
    return nil
end

-- The place found over a whole lap of the way ridden: on a new ride from the route's first
-- stop, the first pass of that lap (R.a0, the ride's start); else within half a lap either way
-- of where it was, the first pass on from BEHIND yards back of it, or the last before.
function F.place(R, px, py)
    local way, _ = R.way
    local len = way.geo.len
    if R.a == nil then
        R.u = R.route.stops[1]
        R.a = R.route.geo.cum[R.u]
        _, R.a, R.u = F.seek(way, R.u, R.a, R.a + len, px, py, R.a)
        R.a0 = R.a
    else
        _, R.a, R.u = F.seek(way, R.u, R.a - len / 2, R.a + len / 2, px, py, R.a - C.BEHIND)
        R.a0 = nil
    end
    R.top, R.aimArc = R.a, nil
end

-- The player's way of travel, from the last place STEP yards back of where they stand: an
-- out-and-back's two ways over one ground are told apart by it, and a few yards' stepping
-- about changes nothing.
function F.travel(R, px, py)
    if R.ox == nil then
        R.ox, R.oy = px, py
        return
    end
    local dx, dy = px - R.ox, py - R.oy
    local l = sqrt(dx * dx + dy * dy)
    if l >= C.STEP then R.hx, R.hy, R.ox, R.oy = dx / l, dy / l, px, py end
end

-- The cosine between the player's way of travel and stretch `u` of the way ridden; 0 while
-- either has none.
function F.along(R, u)
    local g, n = R.way.geo, R.way.n
    local i = (u - 1) % n + 1
    local len = g.seg[i]
    if R.hx == nil or len <= 0 then return 0 end
    local j = i % n + 1
    return ((g.X[j] - g.X[i]) * R.hx + (g.Y[j] - g.Y[i]) * R.hy) / len
end

-- Within half a lap either way of the place, the nearest pass whose stretch runs with the
-- player's way of travel, lies within `most` yards and beside the way ridden, within SIDE of
-- the place's own point: its arc and stretch, or nil.
function F.agree(R, px, py, most)
    local way = R.way
    local g, n, len = way.geo, way.n, way.geo.len
    local lo, hi = R.a - len / 2, R.a + len / 2
    local qx, qy = F.at(g, n, R.u, R.a)
    local u = R.u
    while arcOf(g, n, u) > lo do u = u - 1 end
    local bestD, bestA, bestU = most * most, nil, nil
    for v = u, u + n do
        if v > u and arcOf(g, n, v) >= hi then break end
        if F.along(R, v) > C.AGREE then
            local d, a = nearOn(g, n, v, px, py, lo, hi)
            if d < bestD then
                local x, y = F.at(g, n, v, a)
                if (x - qx) ^ 2 + (y - qy) ^ 2 <= C.SIDE * C.SIDE then bestD, bestA, bestU = d, a, v end
            end
        end
    end
    return bestA, bestU
end

-- On the loop the place is sought BEHIND yards back and AHEAD on from where it was, past
-- the way's next turn back on itself (F.turn) more than ARRIVE yards on only where that is
-- MARGIN yards nearer than any place short of it, and within half a lap either way once
-- another part of the way is LOST yards nearer than the place found (a bend cut across, a
-- spur skipped). Where the place found runs against the player's way of travel and a pass
-- that runs with it lies no more than SIDE yards farther and within SIDE of the place, that
-- pass is the place: a spur the
-- player turns back on, short of its end or at it, is ridden back on its way back. The
-- farthest the place reached counts from a place found anew or so taken. A place found anew
-- against the way of travel with no such pass, within AHEAD of the ride's start and before any
-- turn about, is the other way round (R.against): two ways over one ground at a ride's start
-- part there.
function F.follow(R, px, py, d)
    local way, a = R.way, R.a
    local hi = a + C.AHEAD
    local T = F.turn(way, R.u, a, hi, C.ARRIVE)
    local nd, na, nu = F.seek(way, R.u, a - C.BEHIND, T or hi, px, py, a)
    if T ~= nil then
        local pd, pa, pu = F.seek(way, R.u, T, hi, px, py, a)
        if pd + C.MARGIN < nd then nd, na, nu = pd, pa, pu end
    end
    local top = na > R.top and na or R.top
    local anew = nd > d + C.LOST
    if anew then
        local len = way.geo.len
        nd, na, nu = F.seek(way, R.u, a - len / 2, a + len / 2, px, py, a - C.BEHIND)
        top = na
    end
    if F.along(R, nu) < -C.AGREE then
        local sa, su = F.agree(R, px, py, nd + C.SIDE)
        if sa ~= nil then
            na, nu, top = sa, su, sa
        elseif anew and R.a0 ~= nil and math.abs(na - R.a0) <= C.AHEAD then
            R.against = true
        end
    end
    R.a, R.u, R.top = na, nu, top
end

-- TURN yards back from the farthest the place reached with no pass running the player's way
-- having taken it, or a place found anew against it (F.follow), the player rides the other way
-- round: the way is turned about.
function F.about(R)
    local against = R.against
    R.against = nil
    if R.top - R.a < C.TURN and not against then return end
    R.dir = -R.dir
    R.way = R.dir == 1 and R.route or R.route.back
    R.a, R.u = -R.a, 1 - R.u
    R.top, R.aimArc, R.a0 = R.a, nil, nil
end

-- Yards squared from point (mx, my) to the line from (x0, y0) to (x1, y1).
function F.gap(mx, my, x0, y0, x1, y1)
    local dx, dy = x1 - x0, y1 - y0
    local l = dx * dx + dy * dy
    local t = l > 0 and ((mx - x0) * dx + (my - y0) * dy) / l or 0
    t = t < 0 and 0 or t > 1 and 1 or t
    return (x0 + t * dx - mx) ^ 2 + (y0 + t * dy - my) ^ 2
end

-- Whether every point of the way the aim has passed (S.mid, `count` of them) lies within
-- WIDE yards of the line from (x0, y0) to (x, y).
function F.sees(g, count, x0, y0, x, y)
    local mid, wide = S.mid, C.WIDE * C.WIDE
    for m = 1, count do
        local k = mid[m]
        if F.gap(g.X[k], g.Y[k], x0, y0, x, y) > wide then return false end
    end
    return true
end

-- Where the arrow leads on the loop: LEAD yards on along the way from the place, short of
-- the way's next turn back on itself until the place is at it, at the farthest point of the
-- way the line from the place reaches with every point of the way between within WIDE yards
-- of it, and its arc. So it leads round a gentle bend, stops just past a sharp one until the
-- player is at it, never points across a hairpin's gap, and never back down the way being
-- ridden.
function F.aim(R)
    local way, a, u = R.way, R.a, R.u
    local g, n = way.geo, way.n
    local want = F.turn(way, u, a, a + C.LEAD, C.PASS) or a + C.LEAD
    local x0, y0 = F.at(g, n, u, a)
    local ax, ay, at, count, v = x0, y0, a, 0, u
    while true do
        local e = arcOf(g, n, v + 1)
        local tx, ty, to
        if e >= want then
            tx, ty = F.at(g, n, v, want)
            to = want
        else
            local k = v % n + 1
            tx, ty, to = g.X[k], g.Y[k], e
        end
        if not F.sees(g, count, x0, y0, tx, ty) then
            -- The farthest point of this stretch the line still reaches.
            local lo, hi = 0, 1
            for _ = 1, 12 do
                local s = (lo + hi) / 2
                if F.sees(g, count, x0, y0, ax + s * (tx - ax), ay + s * (ty - ay)) then lo = s else hi = s end
            end
            return ax + lo * (tx - ax), ay + lo * (ty - ay), at + lo * (to - at)
        end
        ax, ay, at = tx, ty, to
        if e >= want or count >= C.VERTS then return ax, ay, at end
        count = count + 1
        S.mid[count] = v % n + 1
        v = v + 1
    end
end

-- Whether the line from the place to (x, y) at arc `arc` passes every point of the way between
-- within WIDE yards, as F.aim's lines do.
function F.clear(R, x, y, arc)
    local g, n, u = R.way.geo, R.way.n, R.u
    local x0, y0 = F.at(g, n, u, R.a)
    local wide = C.WIDE * C.WIDE
    for v = u + 1, u + C.VERTS do
        if arcOf(g, n, v) >= arc then return true end
        local k = (v - 1) % n + 1
        if F.gap(g.X[k], g.Y[k], x0, y0, x, y) > wide then return false end
    end
    return true
end

-- The arrow on the loop: F.aim's, or the last aim where that lies further on and still ahead
-- within LEAD, so the arrow never steps back along the way while the player rides on; but
-- never one past a turn of the way back on itself (F.turn) out of sight of the place (F.clear),
-- so it is never pointed at across a hairpin's gap.
function F.ahead(R)
    local x, y, arc = F.aim(R)
    local held = R.aimArc
    if held ~= nil and arc < held and held > R.a and held <= R.a + C.LEAD
        and (F.turn(R.way, R.u, R.a, held, C.PASS) == nil or F.clear(R, R.aimX, R.aimY, held)) then
        return R.aimX, R.aimY
    end
    R.aimX, R.aimY, R.aimArc = x, y, arc
    return x, y
end

-- The rejoin point: the place just found, written as the data writes a point, and how far
-- the player stood from it.
function F.hold(R, px, py)
    local g = R.way.geo
    local x, y = F.at(g, R.way.n, R.u, R.a)
    R.jx, R.jy = floor(x / g.w * 10000 + 0.5) / 10000, floor(y / g.h * 10000 + 0.5) / 10000
    R.jpx, R.jpy, R.jd = x, y, sqrt((x - px) ^ 2 + (y - py) ^ 2)
end

-- The player on the map by UnitPosition; nil where it gives nothing usable (exactly 0, 0
-- included), and "far" on another landmass.
function F.unitPlace(rect)
    local pos = global("UnitPosition")
    if pos == nil then return nil end
    local ok, north, west, _, m = BBB.ClientCallAll(pos, "player")
    if not ok then return nil end
    north, west, m = number(north), number(west), number(m)
    if not (north and west and m) or (north == 0 and west == 0) then return nil end
    if m ~= rect.m then return nil, "far" end
    return (rect.left - west) / (rect.left - rect.right) * rect.w,
        (rect.top - north) / (rect.top - rect.bottom) * rect.h
end

-- The player on the map by the map's own read; no answer there is a player off that map,
-- and exactly 0, 0 or a place MAPS maps' breadth off it is no position. The house predicate
-- comes first, since even a raw comparison may raise on a secret.
function F.mapPlace(uiMap, rect)
    local ok, at = BBB.ClientCallAll(member("C_Map", "GetPlayerMapPosition"), uiMap, "player")
    if not ok then return nil, "position" end
    local held = plain(at)
    if held == nil then return nil, type(at) == "nil" and "far" or "position" end
    local x = type(held) == "table" and number(held.x) or nil
    local y = type(held) == "table" and number(held.y) or nil
    if not (x and y) or (x == 0 and y == 0) or x < -C.MAPS or x > 1 + C.MAPS or y < -C.MAPS
        or y > 1 + C.MAPS then
        return nil, "position"
    end
    return x * rect.w, y * rect.h
end

-- The player's place on the route's map in yards from its top left corner and its yards
-- from the loop, or nil and the word the follower waits under. Where UnitPosition leaves the
-- player far, the map's own read is asked too and places them where it finds them within
-- JOIN of the loop. A read that places the player, on any landmass, ends a loading screen
-- whose end went unheard once SCREEN seconds have passed since PLAYER_ENTERING_WORLD; till
-- one does there is no position.
function F.position(R)
    if S.loading then
        local t = S.entered and now()
        if not (t and t - S.entered >= C.SCREEN) then return nil, "position" end
    end
    local dead, taxi = global("UnitIsDeadOrGhost"), global("UnitOnTaxi")
    if dead and plain(BBB.ClientCall(dead, "player")) == true then return nil, "dead" end
    if taxi and plain(BBB.ClientCall(taxi, "player")) == true then return nil, "taxi" end
    local inside = global("IsInInstance")
    if inside and plain(BBB.ClientCall(inside)) == true then return nil, "instance" end
    local r = R.route
    local rect = F.rect(r.uiMap)
    if rect == nil or rect.m ~= r.landmass then return nil, "position" end
    F.geometry(r, rect)
    local px, py = F.unitPlace(rect)
    local placed = px ~= nil or py ~= nil
    local d, nx, ny
    if px ~= nil then d, nx, ny = F.offLoop(r, px, py) end
    if d == nil or d > C.JOIN then
        local mx, my = F.mapPlace(r.uiMap, rect)
        local md, mnx, mny
        if mx ~= nil then md, mnx, mny = F.offLoop(r, mx, my) end
        if md ~= nil and (md <= C.JOIN or not placed) then
            px, py, d, nx, ny = mx, my, md, mnx, mny
        elseif not placed then
            px, py = mx, my
        end
    end
    if px ~= nil or placed then
        S.loading, S.screen, S.entered = false, false, nil
    elseif S.loading then
        return nil, "position"
    end
    return px, py, d, nx, ny
end

-- The loop Ferryman draws, in map fractions: one table a route, so the same table is the
-- same call, until Ferryman refuses it.
function F.fractions(r)
    if r.fractions == nil then
        local out = {}
        for i = 1, 2 * r.n do out[i] = r.trail[i] / 10000 end
        r.fractions = out
    end
    return r.fractions
end

function F.draw(R, t)
    local r = R.route
    R.loopAt = t
    R.drawn = plain((fm("loop", r.uiMap, F.fractions(r), SOURCE))) == true
    if not R.drawn then R.loopFails, r.fractions = R.loopFails + 1, nil end
end

-- The loop is handed over at the ride and, until SideSource names who holds one (another
-- source's is not fought), again a RETRY apart, a BACKOFF apart after FAILS refusals or
-- takes that never stood. `holder` is who SideSource names for the loop: the route's loop
-- counts as drawn from a call Ferryman took until SideSource names another holder or, a
-- RETRY on or once one stood, none. Ferryman applies a call a frame later, and the first look of a ride may
-- come before that frame, so what it names then is no verdict, a switch's old loop still
-- standing included; nor, for a RETRY after a call it took, is another holder.
function F.loop(R, t, holder)
    if R.looks == 1 then return end
    if R.drawn and not R.looped and holder ~= SOURCE and t - R.loopAt < C.RETRY then return end
    if holder ~= nil or R.looped then R.drawn = holder == SOURCE end
    if R.looped then return end
    if holder ~= nil then
        R.looped = true
        return
    end
    if R.drawn then R.drawn, R.loopFails = false, R.loopFails + 1 end
    if t - R.loopAt >= (R.loopFails >= C.FAILS and C.BACKOFF or C.RETRY) then F.draw(R, t) end
end

-- Ferryman's side trail, under the way's own source, to the point at map fractions `x`, `y`
-- (`wx`, `wy` in yards). A new point is asked at most once a RETRY, after a stop of the
-- way's own, so only that point can stand. The same point is asked whether it stands only
-- while SideSource names the way's source (a call Ferryman never took queues again and
-- answers true); it has stood once it answers so a SETTLE on, since a walk still sought
-- stands too. One that ended is a fail once, asked again a RETRY on, or a BACKOFF on after
-- FAILS; nothing while another source holds the side trail, whose taking is no fail.
-- `holder` is who SideSource names.
function F.lead(R, x, y, wx, wy, t, holder)
    if holder ~= nil and holder ~= C.WAY then
        R.wait, R.asked = "held", false
        return
    end
    local uiMap = R.route.uiMap
    if x ~= R.x or y ~= R.y then
        if R.tried ~= nil and t - R.tried < C.RETRY then return end
        R.fails = 0
    elseif holder == C.WAY and fm("side", uiMap, x, y, C.WAY) == true then
        if t - R.tried >= C.SETTLE then R.fails = 0 end
        return
    else
        if R.asked then R.asked, R.fails = false, R.fails + 1 end
        if t - R.tried < (R.fails >= C.FAILS and C.BACKOFF or C.RETRY) then return end
    end
    R.x, R.y, R.wx, R.wy, R.tried, R.asked = x, y, wx, wy, t, true
    fm("stop", C.WAY)
    fm("side", uiMap, x, y, C.WAY)
end

-- Back on the loop or far from it, the way's side trail, asked or still named, is stopped.
function F.leave(R, holder)
    if R.x == nil and holder ~= C.WAY then return end
    fm("stop", C.WAY)
    R.x, R.y, R.asked, R.fails = nil, nil, false, 0
end

-- Nothing of the arrow is held to stand, so the next one is sent at once.
function F.forget(R) R.sx, R.missed = nil, false end

-- The arrow at `x`, `y` yards on the route's map, written as the data writes a point: sent
-- where none was since it went, once its aim moved NUDGE at most once an EVERY, and a RETRY
-- on while the last was refused or, by `stands` (SideSource names the source's arrow), the
-- one sent does not stand. R.mine holds whether one of the source's may stand: from an
-- answer of true or SideSource naming it until it is taken away.
function F.point(R, t, stands, x, y)
    if R.sx ~= nil then
        if R.missed or not stands then
            if t - R.sentAt < C.RETRY then return end
        elseif t - R.sentAt < C.EVERY or (R.sx - x) ^ 2 + (R.sy - y) ^ 2 < C.NUDGE * C.NUDGE then
            return
        end
    end
    local g = R.route.geo
    R.sx, R.sy, R.sentAt = x, y, t
    R.missed = fm("arrow", R.route.uiMap, floor(x / g.w * 10000 + 0.5) / 10000,
        floor(y / g.h * 10000 + 0.5) / 10000, SOURCE) ~= true
    if not R.missed then R.mine = true end
end

-- The source's arrow taken away where one of its may stand, so none points while the
-- follower waits; once, since nothing is sent while it waits. It comes back with the place.
function F.unarrow(R)
    if R.mine then fm("arrow", nil, nil, nil, SOURCE) end
    R.mine = false
    F.forget(R)
end

-- Nothing is called while the follower waits but, where `drop`, the arrow taken away; its
-- place and the player's way of travel are found anew after.
function F.wait(R, word, drop)
    R.fresh, R.wait, R.asked, R.ox, R.hx, R.hy = true, word, false, nil, nil, nil
    if drop then F.unarrow(R) end
    return C.WAIT
end

-- Each instant held past the clock is taken as now, so no wait outlasts a jump back.
function F.rebase(R, t)
    if R.tried ~= nil and R.tried > t then R.tried = t end
    if R.sentAt ~= nil and R.sentAt > t then R.sentAt = t end
    if R.loopAt > t then R.loopAt = t end
    if R.tripAt ~= nil and R.tripAt > t then R.tripAt = t end
    if S.entered ~= nil and S.entered > t then S.entered = t end
end

-- Where the place is to be found on this look: new, or after a wait, by the whole lap; and
-- whether the player is on the loop or off it, with the rejoin point held off it.
function F.mode(R, px, py, d)
    local r = R.route
    if R.a == nil or R.fresh then
        R.fresh = false
        F.place(R, px, py)
        R.mode = d > r.off and "off" or "loop"
        if R.mode == "off" then F.hold(R, px, py) end
    elseif R.mode == "loop" then
        if d > r.off then
            R.mode = "off"
            F.place(R, px, py)
            F.hold(R, px, py)
        end
    else
        local away = sqrt((R.jpx - px) ^ 2 + (R.jpy - py) ^ 2)
        if d <= r.on or away <= C.ARRIVE then
            R.mode = "loop"
            F.place(R, px, py)
        elseif away > R.jd + C.STRAY then
            F.place(R, px, py)
            F.hold(R, px, py)
        end
    end
end

-- One tick; answers the seconds to the next. Far, the arrow points at the loop's nearest
-- place; on the loop it leads along it; off it, the side trail and the arrow lead to one
-- point: the one the side trail standing was asked for, or the rejoin point. Far or on the
-- loop no side trail of the route's stands. While another source holds the arrow no arrow is
-- sent, the side trail still asked off the loop, and while it holds the side trail off the
-- loop no side trail is asked.
function F.step(R)
    R.looks = R.looks + 1
    local t = now()
    if t == nil then return F.wait(R, "clock", true) end
    F.rebase(R, t)
    if R.clock ~= nil and t <= R.clock then
        R.still = R.still + 1
    else
        R.still = 0
    end
    R.clock = t
    if R.still >= C.STUCK then return F.wait(R, "clock", true) end
    local px, py, d, nx, ny = F.position(R)
    if px == nil and py ~= "far" then
        -- A flight or a loading screen on the way the route's own trip leads is that trip.
        if (py == "taxi" or py == "position") and F.tripOn(R, t) then return F.wait(R, "trip", true) end
        -- A trip over while the place is not read (a death, an instance, a loading screen) is
        -- over all the same: a ride it began ends with it.
        if R.tripOpen and not F.tripOn(R, t) then
            F.tripLeads(R, t)
            if S.ride ~= R then return C.WAIT end
        end
        return F.wait(R, py or "position", true)
    end
    -- Within reach of the loop the follower leads: the route's trip there ends, and nothing
    -- else is asked in the look that ends it.
    if d ~= nil and d <= C.JOIN and R.tripOpen then
        R.haltAt, R.led = t, nil
        F.endTrip(R)
        F.wait(R, "trip", false)
        return C.TICK
    end
    local side, loop, arrow = fm("source")
    F.loop(R, t, loop)
    local held, stands = arrow ~= nil and arrow ~= SOURCE, arrow == SOURCE
    R.mine = stands
    if side ~= nil and side ~= C.WAY then R.asked = false end
    if held then F.forget(R) end
    if px == nil or d > C.JOIN then
        F.leave(R, side)
        F.wait(R, R.drawn and "far" or "away", px == nil)
        if px ~= nil then
            if held then
                R.wait = "held"
            else
                F.point(R, t, stands, nx, ny)
            end
        end
        if F.tripLeads(R, t) then R.wait = "trip" end
        return C.WAIT
    end
    R.wait = nil
    F.travel(R, px, py)
    F.mode(R, px, py, d)
    if R.mode == "loop" then
        F.follow(R, px, py, d)
        F.about(R)
        F.leave(R, side)
        if held then
            R.wait = "held"
        else
            F.point(R, t, stands, F.ahead(R))
        end
    else
        F.lead(R, R.jx, R.jy, R.jpx, R.jpy, t, side)
        if held then
            R.wait = "held"
        else
            local ours = R.x ~= nil and (side == C.WAY or R.tried == t)
            F.point(R, t, stands, ours and R.wx or R.jpx, ours and R.wy or R.jpy)
        end
    end
    return C.TICK
end

-- The state of the trip this ride's Directions press asked for, while Ferryman's trip is
-- that one (the route's source, to this route's map); nil otherwise. A trip from another
-- route or an earlier session is not this ride's.
function F.tripState(R)
    if S.fm.trip == nil or R.tripAt == nil then return nil end
    local trip = plain((fm("trip")))
    if type(trip) ~= "table" then return nil end
    local ok, source, state, uiMap = pcall(function() return trip.source, trip.state, trip.uiMapID end)
    if not ok or plain(source) ~= SOURCE or plain(uiMap) ~= R.route.uiMap then return nil end
    R.tripSeen = true
    return plain(state)
end

-- Whether this ride's trip leads now: walking, waiting or riding, or asked for under SETTLE
-- seconds ago and not yet reported, since Ferryman applies a call a frame later. Once it is
-- over (gone, another's, failed or dead), the source is stopped once: Ferryman answers the
-- same Go again as the trip it had, so the next press would ask for nothing.
function F.tripLeads(R, t)
    local state = F.tripState(R)
    if state == nil and R.tripOpen and not R.tripSeen and t - R.tripAt < C.SETTLE then return true end
    if R.tripOpen and (state == nil or C.OVER[state]) then
        R.haltAt = t
        F.endTrip(R)
        -- A ride that began as its trip ends with it, short of the loop.
        if R.led then
            F.halt(R)
            S.ended = { uiMap = R.route.uiMap, id = R.route.id, failed = state == "failed" }
            F.notify()
            return false
        end
    end
    return C.LEADS[state] == true
end

-- Whether this ride's trip is under way in any state but over, for a flight or a loading
-- screen on its way.
function F.tripOn(R, t)
    if not R.tripOpen then return false end
    local state = F.tripState(R)
    if state == nil then return not R.tripSeen and t - R.tripAt < C.SETTLE end
    return not C.OVER[state]
end

-- The point a Directions trip goes to, as map fractions on the route's map: the loop's
-- nearest place where the player has one on its landmass, with the yards to it, else the
-- route's first stop.
function F.toward(R)
    local r = R.route
    local rect = F.rect(r.uiMap)
    if rect ~= nil and rect.m == r.landmass then
        F.geometry(r, rect)
        local px, py = F.unitPlace(rect)
        if type(px) ~= "number" then px, py = F.mapPlace(r.uiMap, rect) end
        if type(px) == "number" and type(py) == "number" then
            local d, x, y = F.offLoop(r, px, py)
            return floor(x / rect.w * 10000 + 0.5) / 10000, floor(y / rect.h * 10000 + 0.5) / 10000, d
        end
    end
    local k = r.stops[1]
    return r.trail[2 * k - 1] / 10000, r.trail[2 * k] / 10000
end

function F.cancel(handle) handle:Cancel() end

-- Whatever timer stands is cancelled, and one the client cannot cancel finds its turn gone.
function F.disarm()
    local handle = S.timer
    S.timer, S.turn = nil, S.turn + 1
    if handle ~= nil then pcall(F.cancel, handle) end
end

function F.timers()
    return member("C_Timer", "NewTimer") ~= nil or member("C_Timer", "After") ~= nil
end

-- One timer at most: a new one is armed in the next turn and only once it stands is the
-- old one cancelled, so a timer the game refuses leaves the old one as it was. A handle is
-- a table or userdata; anything else armed nothing. Answers whether the new one stands.
function F.arm(delay)
    local turn = S.turn + 1
    local function fire()
        if turn == S.turn then F.tick() end
    end
    local newTimer = member("C_Timer", "NewTimer")
    if newTimer then
        local ok, handle = pcall(newTimer, delay, fire)
        local kind = ok and type(handle)
        if kind == "table" or kind == "userdata" then
            F.disarm()
            S.timer = handle
            return true
        end
    end
    local after = member("C_Timer", "After")
    if after and pcall(after, delay, fire) then
        F.disarm()
        return true
    end
    return false
end

function F.word(R)
    if R.wait ~= nil then return R.wait end
    if R.fails >= C.FAILS then return "refused" end
    return nil
end

function F.tick()
    S.timer = nil
    local R = S.ride
    if R == nil then return end
    local ok, delay = pcall(F.step, R)
    if not ok then delay = C.WAIT end
    if S.ride ~= R then return end
    if not F.arm(delay) then
        R.wait = "timer"
        F.unarrow(R)
        F.leave(R)
    end
    local word = F.word(R)
    if word ~= R.said then
        R.said = word
        F.notify("waiting")
    end
end

--- Ride route `id` of `uiMap`: Ferryman draws its loop and its arrow leads round it; a
--- route already ridden is let go first. Answers whether it rides; where it does not, nothing
--- starts or changes and false comes with why: "gone" (no such route is offered, or its line
--- failed when read here), "timer" or "clock" (the game gives none).
function BBB:FarmRouteRide(uiMap, id)
    if not S.offered or F.farmsOff() then return false, "gone" end
    local zone, route = S.zones[uiMap], nil
    for _, r in ipairs(zone and zone.routes or {}) do
        if r.id == id then route = r end
    end
    if route == nil then return false, "gone" end
    if not F.timers() then return false, "timer" end
    local t = now()
    if t == nil then return false, "clock" end
    -- A delivered route's line is read whole here, once; one that fails is gone from the list.
    if not F.heavy(route) then return false, "gone" end
    if not F.arm(0) then return false, "timer" end
    if S.ride ~= nil then
        fm("stop", C.WAY)
        fm("stop", SOURCE, true)
        F.endTrip(S.ride)
    end
    local R = { route = route, way = route, dir = 1, fails = 0, loopFails = 0, still = 0, looks = 0 }
    S.ride, S.last, S.ended = R, uiMap, nil
    F.draw(R, t)
    F.notify()
    return true
end

--- Whether a trip to route `id` of `uiMap` is offered: Ferryman taking trips, the route
--- offered, and, where it is ridden, its loop far (BBB:FarmRouteWaiting "far" or "away").
function BBB:FarmRouteDirectionsOffered(uiMap, id)
    if not (BBB:FarmRouteOffered() and S.fm.go ~= nil) then return false end
    local R = S.ride
    if R ~= nil and R.route.uiMap == uiMap and R.route.id == id then return C.DIRECTED[R.said] == true end
    return F.find(uiMap, id) ~= nil
end

-- Route `id` of zone `uiMap` as offered, or nil.
function F.find(uiMap, id)
    local zone = BBB:FarmRouteOffered() and S.zones[uiMap] or nil
    for _, r in ipairs(zone and zone.routes or {}) do
        if r.id == id then return r end
    end
    return nil
end

-- The trip to ride `R`'s loop, handed to Ferryman: nil where the player stands within reach
-- of the loop already, else whether Ferryman took it.
function F.direct(R, title)
    local t = now()
    local ok, x, y, d = pcall(F.toward, R)
    if not (ok and type(x) == "number" and type(y) == "number" and t) then return false end
    if type(d) == "number" and d <= C.JOIN then return nil end
    -- Ferryman applies the last call of a frame alone: no Go in the frame of the stop.
    if R.haltAt == t then return false end
    title = plain(title)
    S.resumeJudged = true
    local called, taken = pcall(S.fm.go, R.route.uiMap, x, y, type(title) == "string" and title or nil,
        SOURCE)
    if not (called and plain(taken) == true) then return false end
    R.tripAt, R.tripOpen, R.tripSeen, R.wait, R.said = t, true, false, "trip", "trip"
    F.notify("waiting")
    return true
end

--- Only from the player's press: hand Ferryman a trip titled `title` to route `id` of zone
--- `uiMap`, at its loop's nearest place to the player, or its first stop where the player
--- has no place on its landmass; the route is ridden first where another or none is (as
--- Ride does), so the follower leads once the trip ends at its loop, and a ride this call
--- began ends with its trip where the trip ends short of the loop (BBB:FarmRouteEnded).
--- Answers nil, and asks Ferryman nothing, where no trip is offered or the player already
--- stands within reach of the loop (the ride then leads), true where Ferryman took the trip,
--- and false with why where it did not: "gone", "timer" or "clock" (the ride refused, as Ride's),
--- or "trip" (Ferryman refused the trip; a ride this call began is let go).
function BBB:FarmRouteDirectionsTo(uiMap, id, title)
    if not self:FarmRouteDirectionsOffered(uiMap, id) then return nil end
    local R = S.ride
    local began = not (R ~= nil and R.route.uiMap == uiMap and R.route.id == id)
    if began then
        local ok, why = self:FarmRouteRide(uiMap, id)
        if not ok then return false, why end
        R = S.ride
    end
    local taken = F.direct(R, title)
    if taken == false then
        if began and S.ride == R then
            F.halt(R)
            F.notify()
        end
        return false, "trip"
    end
    if taken and began then R.led = true end
    return taken
end

-- The ride's timer, side trail, arrow, loop and trip let go, with no word to the listeners.
function F.halt(R)
    S.ride = nil
    F.disarm()
    fm("stop", C.WAY)
    fm("stop", SOURCE, true)
    F.endTrip(R)
end

--- Stop the route ridden: its timer, its side trail, its arrow and its loop go. Answers
--- whether one was ridden.
function BBB:FarmRouteStop()
    local R = S.ride
    S.ended = nil
    if R == nil then return false end
    F.halt(R)
    F.notify()
    return true
end

--- The route whose own trip, handed over by Ride from far, ended short of its loop and so
--- ended the ride, as its uiMap and id, and true where Ferryman said the trip failed; nil once
--- a ride starts or stops, or the page lets it go (BBB:FarmRouteForgetEnded).
function BBB:FarmRouteEnded()
    local ended = S.ended
    if ended == nil then return nil end
    return ended.uiMap, ended.id, ended.failed == true
end

function BBB:FarmRouteForgetEnded() S.ended = nil end

-- ── A trip to a farm ────────────────────────────────────────────────────────

-- Ferryman's trip call as it stands now, read at the call and never kept: its table is
-- frozen, so a field it lacks may raise.
function F.go()
    local sat = F.satellite()
    if sat == nil then return nil end
    local ok, fn = pcall(function() return sat.Go end)
    return ok and callable(fn) and fn or nil
end

local function fraction(v) return type(v) == "number" and v >= 0 and v <= 1 end

--- Whether Ferryman takes a trip from the core now, read at the call and apart from the
--- routes' offer: none while Farms is off or the farm off list takes the page down.
function BBB:FarmTripOffered() return F.go() ~= nil and not F.farmsOff() end

--- Zone `uiMap`'s map across and down in yards, or nil where the client does not place it.
function BBB:FarmMapYards(uiMap)
    if not whole(uiMap, 1, C.MAP_MAX) then return nil end
    local rect = F.rect(uiMap)
    if rect == nil then return nil end
    return rect.w, rect.h
end

--- Yards from the player to the place at map fractions `x`, `y` of zone `uiMap`, or nil
--- where no place of the player's is read on that map's landmass.
function BBB:FarmPlaceYards(uiMap, x, y)
    if not (whole(uiMap, 1, C.MAP_MAX) and fraction(x) and fraction(y)) then return nil end
    local rect = F.rect(uiMap)
    if rect == nil then return nil end
    local px, py = F.unitPlace(rect)
    if type(px) ~= "number" then px, py = F.mapPlace(uiMap, rect) end
    if type(px) ~= "number" or type(py) ~= "number" then return nil end
    local dx, dy = px - x * rect.w, py - y * rect.h
    return sqrt(dx * dx + dy * dy)
end

--- Only from the player's press: hand Ferryman a trip to the place at map fractions `x`,
--- `y` of zone `uiMap`, titled `title` (none where it is empty or longer than TITLE),
--- under the farms' own source (BBB.FARM_TRIP_SOURCE). Answers true where Ferryman took it,
--- false where it refused it or the place is none, nil where it offers no trip (Farms off or
--- the page taken down among them).
function BBB:FarmTripTo(uiMap, x, y, title)
    local go = F.go()
    if go == nil or F.farmsOff() then return nil end
    uiMap, x, y, title = plain(uiMap), plain(x), plain(y), plain(title)
    if not (whole(uiMap, 1, C.MAP_MAX) and fraction(x) and fraction(y)) then return false end
    if type(title) ~= "string" or #title > C.TITLE then title = nil end
    if title ~= nil and callable(BBB.SafeEcho) then title = BBB.SafeEcho(title, C.TITLE) end
    if title == "" then title = nil end
    S.resumeJudged = true
    local ok, taken = pcall(go, uiMap, x, y, title, FARM)
    return ok and plain(taken) == true
end

-- One of Ferryman's trip calls as it stands now, read at the call; nil where it is none.
function F.tripCall(name)
    local sat = F.satellite()
    if sat == nil then return nil end
    local ok, fn = pcall(function() return sat[name] end)
    return ok and callable(fn) and fn or nil
end

--- The trip Ferryman holds while it is a farm's (BBB:FarmTripTo's source): its state word
--- (as Ferryman's Trip answers it: "walking", "waiting", "riding", "planning", "failed",
--- "dead" and the like), its zone and its place as map fractions; nil where it holds none,
--- holds another source's, or offers no trip read. Every answer through BBB.PlainValue: a
--- secret is no trip.
function BBB:FarmTripState()
    local read = F.tripCall("Trip")
    if read == nil then return nil end
    local called, trip = pcall(read)
    trip = called and plain(trip) or nil
    if type(trip) ~= "table" then return nil end
    local ok, source, state, uiMap, x, y = pcall(function()
        return trip.source, trip.state, trip.uiMapID, trip.x, trip.y
    end)
    if not ok or plain(source) ~= FARM then return nil end
    state = plain(state)
    if type(state) ~= "string" or state == "" then return nil end
    uiMap = plain(uiMap)
    x, y = plain(x), plain(y)
    return state, whole(uiMap, 1, C.MAP_MAX) and uiMap or nil, fraction(x) and x or nil, fraction(y) and y or nil
end

-- The source of the trip Ferryman holds now, or nil.
function F.tripSource()
    local read = F.tripCall("Trip")
    if read == nil then return nil end
    local called, trip = pcall(read)
    trip = called and plain(trip) or nil
    if type(trip) ~= "table" then return nil end
    local ok, source = pcall(function() return trip.source end)
    return ok and plain(source) or nil
end

--- Whether a state word BBB:FarmTripState answers is a trip over: failed, dead or idle.
function BBB:FarmTripOver(state)
    state = plain(state)
    return type(state) == "string" and C.OVER[state] == true
end

--- Only from the player's Stop: end the farms' trip. Answers whether Ferryman took the stop.
function BBB:FarmTripStop()
    local stop = F.tripCall("Stop")
    if stop == nil then return false end
    local ok, taken = pcall(stop, FARM)
    local took = ok and plain(taken) == true
    if took then F.halting() end
    return took
end

--- The typed command past its bare form: "stop" ends what the Farm routes page runs, as its
--- own Stop does (BBB:FarmsStop: the route ridden or a farm's trip), and answers the line to
--- say by what it stopped; anything else answers nil, which is no command.
function BBB:FarmRouteCommand(arg)
    if arg ~= "stop" then return nil end
    local what
    if callable(self.FarmsStop) then
        local ok, stopped = pcall(self.FarmsStop, self)
        what = ok and stopped or nil
    elseif self:FarmRouteStop() then
        what = "ride"
    end
    -- A trip of the core's sources Ferryman holds with nothing here holding it (one it
    -- restored after a reload) is stopped too: the source its trip read names, since Ferryman
    -- applies the last call of a frame alone; with no read, the farms' now and the routes' a
    -- frame later. Only a stop Ferryman took is said.
    local stop = F.tripCall("Stop")
    if what == nil and stop ~= nil then
        local source = F.tripSource()
        local first = (source == FARM or source == SOURCE) and source
            or (source == nil and F.tripCall("Trip") == nil and FARM) or nil
        if first ~= nil then
            local ok, taken = pcall(stop, first)
            if ok and plain(taken) == true then what = "trip" end
        end
        local after = member("C_Timer", "After")
        if first == FARM and source == nil and after ~= nil then
            pcall(after, 0, function() pcall(stop, SOURCE) end)
        end
    end
    if what == "ride" then return BBB.LocaleLabel("CMD_ROUTE_STOPPED", "Farm route stopped.") end
    if what == "trip" then return BBB.LocaleLabel("CMD_ROUTE_TRIP_STOPPED", "Trip stopped.") end
    return BBB.LocaleLabel("CMD_ROUTE_IDLE", "No farm route or trip is running.")
end

-- Farms switched off, or the page's own test answering no at a ruleset reset, stops what the
-- core started with Ferryman: the route ridden, with its trip, and a farm's trip.
function F.stopAll()
    BBB:FarmRouteStop()
    if BBB:FarmTripState() ~= nil then BBB:FarmTripStop() end
end
if callable(BBB.OnPreferenceChanged) then
    BBB:OnPreferenceChanged(function(id)
        if id == "farms" and F.farmsOff() then F.stopAll() end
    end)
end
if callable(BBB.FarmsListen) then
    BBB:FarmsListen(function(reason)
        if reason == "ruleset" and not F.here() then F.stopAll() end
    end)
end

-- The loading screen is up from PLAYER_LEAVING_WORLD or its own start to its own end;
-- PLAYER_ENTERING_WORLD ends it where no screen was heard to start, and otherwise starts
-- the count to SCREEN (an unread clock counting as long past).
function F.event(_, event)
    local settled = S.screenEnded
    if event == "PLAYER_LOGIN" then
        F.login()
    elseif event == "PLAYER_LEAVING_WORLD" then
        S.loading, S.entered = true, nil
    elseif event == "LOADING_SCREEN_ENABLED" then
        S.loading, S.screen, S.entered = true, true, nil
    elseif event == "LOADING_SCREEN_DISABLED" then
        S.loading, S.screen, S.entered, S.screenEnded = false, false, nil, true
    elseif event == "PLAYER_ENTERING_WORLD" then
        if S.screen then S.entered = now() or -huge else S.loading, S.screenEnded = false, true end
    elseif event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
        if F.dead() then return end
        pcall(S.frame.UnregisterEvent, S.frame, "PLAYER_ALIVE")
        pcall(S.frame.UnregisterEvent, S.frame, "PLAYER_UNGHOST")
    end
    -- A loading screen's end or the character alive again: a trip given back may stand now.
    if F.LOOK[event] then
        F.resumed()
        -- Ferryman gives a kept trip back at a login's or reload's first screen end alone, and a
        -- trip it set aside for the run to the body once alive: at a screen's end after that
        -- first one, with the character alive and no trip of Ferryman's standing, nothing is
        -- left to judge.
        if event == "LOADING_SCREEN_DISABLED" and settled and not F.dead() and F.tripSource() == nil then
            S.resumeJudged = true
        end
        if not (S.offered or F.judging()) then F.deafen() end
    end
end
F.LOOK = { PLAYER_ENTERING_WORLD = true, LOADING_SCREEN_DISABLED = true, PLAYER_ALIVE = true,
    PLAYER_UNGHOST = true }

do
    local create = global("CreateFrame")
    local ok, frame = false, nil
    if create then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        S.frame = frame
        frame:SetScript("OnEvent", F.event)
        pcall(frame.RegisterEvent, frame, "PLAYER_LOGIN")
    end
end
