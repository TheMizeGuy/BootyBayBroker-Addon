-- WoW Forever's farm routes: which are offered, and the follower that leads a ride. Ferryman draws
-- the loop and the arrow; this file only tells it where, moves and clicks nothing, and starts a
-- trip only from the player's press. Every call to Ferryman is feature-tested and in a pcall.
local _, BBB = ...

local sqrt, floor, huge = math.sqrt, math.floor, math.huge
local type, rawget, pcall, ipairs, pairs = type, rawget, pcall, ipairs, pairs

-- The way back to the loop goes under its own source (`C.WAY`): Ferryman does not draw a side trail
-- of the loop's source on the minimap.
local SOURCE = "bbb-route"
-- A farm's trip has its own source, so the page can tell which trip is its own.
local FARM = "bbb-farm"
-- Yards and seconds; BACK and AGREE are cosines. The place on the loop is sought from BEHIND yards
-- back to AHEAD on, and within half a lap once another part is LOST yards nearer. TURN yards
-- backwards means the player rides the other way round. The arrow aims up to LEAD yards on, with no
-- part of the way there more than WIDE yards off its line, and moves after NUDGE yards, at most
-- once an EVERY. A refused call is repeated a RETRY later, after FAILS in a row a BACKOFF later.
local C = {
    ARRIVE = 15, JOIN = 280, OFF = 120, ON = 40, OFF_LEAST = 20, STRAY = 30,
    BEHIND = 20, AHEAD = 80, MARGIN = 5, LOST = 25, TURN = 40, LEAD = 50, NUDGE = 4,
    PASS = 1, BACK = 0.2, STEP = 5, AGREE = 0.5, SIDE = 12, WIDE = 5, VERTS = 64,
    TICK = 0.5, EVERY = 0.5, WAIT = 2, RETRY = 2, SETTLE = 5, BACKOFF = 10, FAILS = 3,
    SCREEN = 30, STUCK = 4, MAPS = 10, TITLE = 120, MAP_MAX = 2 ^ 31 - 1,
    FORMAT = 1, POINTS_MAX = 2000, IDS = { tight = 1, medium = 2, wide = 3 },
    LENT = { Marks = true, MarksStop = true }, WAY = "bbb-route-way", FOLDER = "BootyBayBrokerFerryman",
    LEADS = { walking = true, waiting = true, riding = true, aside = true }, OVER = { failed = true, idle = true },
    ASIDE = { corpse = true, hand = true }, DIRECTED = { far = true, away = true },
}
BBB.FARM_ROUTE_SOURCE, BBB.FARM_ROUTE_WAY_SOURCE, BBB.FARM_TRIP_SOURCE = SOURCE, C.WAY, FARM

-- `turn` disowns a timer the client cannot cancel. `mid`: the trail points the arrow's line has
-- passed. `ended`: the route whose own trip ended short of it. `ours`: the source of our trip that
-- Ferryman leads or may keep (F.keep).
local S = { zones = nil, offered = false, loggedIn = false, listeners = {}, ride = nil,
    loading = false, screen = false, entered = nil, rects = {}, timer = nil,
    turn = 0, frame = nil, mid = {}, ended = nil, ours = nil }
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

local function finite(v)
    return type(v) == "number" and v > -huge and v < huge and v or nil
end

local function now()
    local clock = global("GetTime")
    return finite(clock and plain(BBB.ClientCall(clock)) or nil)
end

local function number(v) return finite(plain(v)) end

-- ── The data's format ───────────────────────────────────────────────────────

-- `t` is an array of exactly `n` values: no hole and no other key.
local function only(t, n)
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n
end

-- A spot names at least one of the data's `nOres` ores.
function F.spot(raw, nOres)
    if type(raw) ~= "table" then return nil end
    local x, y = raw.x or raw[1], raw.y or raw[2]
    if not (whole(x, 0, 10000) and whole(y, 0, 10000)) or type(raw.kinds) ~= "table" then return nil end
    local n = 0
    for i, k in ipairs(raw.kinds) do
        if not whole(k, 1, nOres) then return nil end
        n = i
    end
    if n == 0 or not only(raw.kinds, n) then return nil end
    return { x = x, y = y }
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

-- The yards from the loop at which the player counts as off it, and as back on it.
function F.reach(clearance)
    local off = math.max(math.min(C.OFF, clearance - 10), C.OFF_LEAST)
    return off, math.min(C.ON, off / 2)
end

-- nil for a route that breaks the format; it is then not offered.
function F.route(raw, nOres)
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
        spots[i] = F.spot(s, nOres)
        if spots[i] == nil then return nil end
    end
    if #spots == 0 or not only(raw.spots, #spots) then return nil end
    local at, stops = F.indices(raw.at, n, #spots), F.indices(raw.stops, n, 2)
    if at == nil or #at ~= #spots or stops == nil then return nil end
    local yield, items = F.yield(raw.yield)
    if yield == nil then return nil end
    local off, on = F.reach(clearance)
    return { id = raw.id, lap = lap, clearance = clearance, spots = spots, count = #spots, trail = trail, n = n,
        at = at, stops = stops, yield = yield, items = items, off = off, on = on }
end

-- Zones by uiMap, or nil when nothing can be offered.
function F.check(data)
    if type(data) ~= "table" or data.format ~= C.FORMAT or type(data.ores) ~= "table"
        or type(data.zones) ~= "table" then
        return nil
    end
    local nOres = 0
    for i, id in ipairs(data.ores) do
        if not whole(id, 1, 2 ^ 31 - 1) then return nil end
        nOres = i
    end
    if not only(data.ores, nOres) then return nil end
    local zones, any = {}, false
    for uiMap, raw in pairs(data.zones) do
        if whole(uiMap, 1, 2 ^ 31 - 1) and type(raw) == "table" and whole(raw.landmass, 0, 2 ^ 31 - 1)
            and type(raw.routes) == "table" then
            local zone, ids = { uiMap = uiMap, landmass = raw.landmass, routes = {} }, {}
            for _, r in ipairs(raw.routes) do
                local route = F.route(r, nOres)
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

-- A delivered route is only the place of its line in the document. `F.small` reads the fields the list
-- ranks by, as its zone is listed, and `F.heavy` the whole line, as the route is ridden or its places are
-- asked for. A line that cannot be read drops its route alone.
F.WHOLE = { "lap", "clearance", "count", "yield", "items", "off", "on", "spots", "trail", "n", "at", "stops" }

function F.lazy(data)
    local zones, any = {}, false
    for uiMap, raw in pairs(data.zones) do
        if #raw.routes > 0 then
            local zone = { uiMap = uiMap, landmass = raw.landmass, routes = {} }
            for i, line in ipairs(raw.routes) do
                zone.routes[i] = { id = line.id, uiMap = uiMap, landmass = raw.landmass,
                    src = data.text, from = line.from, to = line.to }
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

-- Reads the ranked fields once. false: the line failed and the route is dropped.
function F.small(r)
    if r.dead then return false end
    if r.count ~= nil or r.src == nil then return true end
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
    r.lap, r.clearance, r.count, r.yield, r.items = tonumber(small.lap), small.clearance, small.count, yield, items
    r.off, r.on = F.reach(small.clearance)
    return true
end

-- Reads the whole line once, under the same checks as the data file (`F.route`). false: the route
-- is dropped.
function F.heavy(r)
    if r.dead then return false end
    if r.trail ~= nil or r.src == nil then return true end
    if not F.small(r) then return false end
    local docs, ok, raw = F.docs(), false, nil
    if docs ~= nil then ok, raw = pcall(docs.routeLine, r.src, r.from, r.to) end
    local route
    if ok and type(raw) == "table" then
        -- `F.route` wants kinds as indexes into a rising ore list; the document has item ids.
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
            trail = raw.trail, at = raw.at, stops = raw.stops, yield = yield }, #ores)
    end
    if route == nil or route.id ~= r.id then
        F.drop(r)
        return false
    end
    for _, k in ipairs(F.WHOLE) do r[k] = route[k] end
    return true
end

-- Takes a route whose line failed out of its zone, and withdraws the offer when no zone is left.
-- Counted for `/bbb status`.
function F.drop(r)
    if r.dead then return end
    r.dead = true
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

-- Reads the ranked fields of every route in the zone. From a copy, because a failed route removes
-- itself from the list.
function F.ranked(zone)
    local list = {}
    for i, r in ipairs(zone.routes) do list[i] = r end
    for _, r in ipairs(list) do F.small(r) end
end

-- x1, y1, x2, y2 and on, as map fractions.
function F.places(r)
    if r.places ~= nil then return r.places end
    if not F.heavy(r) then return {} end
    local held = {}
    for k, spot in ipairs(r.spots) do
        held[2 * k - 1], held[2 * k] = spot.x / 10000, spot.y / 10000
    end
    r.places = held
    return held
end

-- Lets a route in the list read its places only when they are asked for.
function F.placesField(r)
    if r.placesMeta == nil then
        r.placesMeta = { __index = function(t, k)
            if k ~= "places" then return nil end
            local v = F.places(r)
            rawset(t, k, v)
            return v
        end }
    end
    return r.placesMeta
end

-- ── The offer ───────────────────────────────────────────────────────────────

function F.satellite()
    local fm = rawget(_G, "Ferryman")
    return type(fm) == "table" and fm or nil
end

--- Lends ChestMarks.lua the two mark calls named in `C.LENT`, and no other. The caller uses pcall.
function BBB._satelliteCall(name)
    local fm = F.satellite()
    if fm == nil or not C.LENT[name] then return nil end
    local ok, fn = pcall(function() return fm[name] end)
    return ok and callable(fn) and fn or nil
end

-- Ferryman's table is frozen, so reading a field it lacks may raise.
function F.field(fm, name)
    local ok, fn = pcall(function() return fm[name] end)
    return ok and callable(fn) and fn or nil
end

-- nil unless all five route calls are there. The three trip calls are kept only together; without
-- them no trip to a loop is offered.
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

-- Ferryman stops the trip only while it is still this source's.
function F.endTrip(R)
    if R ~= nil and R.tripOpen and S.fm.halt ~= nil then
        R.tripOpen = false
        local ok, taken = pcall(S.fm.halt, SOURCE)
        if ok and plain(taken) == true then F.halting(SOURCE) end
    end
end

-- A Stop of `source` was taken. Ferryman applies only the last trip call of a frame, so a trip asked
-- for in the frame of a stop would replace the stop. The timer of the next frame clears the flag, after
-- Ferryman's own has run.
function F.halting(source)
    if S.ours == source then S.ours = nil end
    local after = member("C_Timer", "After")
    if S.halting or after == nil then return end
    S.halting = true
    if not pcall(after, 0, F.halted) then S.halting = false end
end

function F.halted() S.halting = false end

--- While true, ask for a new trip a frame later, or it replaces the stop.
function BBB:FarmTripStopWaits() return S.halting == true end

F.HEARD = { "PLAYER_LOGIN", "PLAYER_LEAVING_WORLD", "PLAYER_ENTERING_WORLD", "LOADING_SCREEN_DISABLED",
    "LOADING_SCREEN_ENABLED", "PLAYER_ALIVE", "PLAYER_UNGHOST" }
function F.deafen()
    local frame = S.frame
    if frame == nil then return end
    for _, event in ipairs(F.HEARD) do pcall(frame.UnregisterEvent, frame, event) end
    pcall(frame.SetScript, frame, "OnEvent", nil)
    S.frame = nil
end

-- Whether a trip that Ferryman restored after a reload can still be judged (`F.resumed`).
function F.judging()
    return not S.resumeJudged and F.tripCall("Trip") ~= nil and F.tripCall("Stop") ~= nil
end

-- After login only the loading screen is heard, and only while it matters. A screen's start is
-- registered only where its end is, or a loading state would never end.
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

-- The digest of the walking data Ferryman uses on `landmass`, or nil. Routes are only right on the
-- data they were made on.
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

-- The data file's routes, or the delivered copy where `FarmDocuments.lua` prefers it. Without that
-- reader the file's own; if it fails, none.
function F.inUse(data, draws)
    local docs = rawget(BBB, "FarmDocuments")
    if type(docs) ~= "table" or not callable(docs.routesInUse) then return data end
    local ok, chosen = pcall(docs.routesInUse, data, F.walkingDigest, draws)
    if not ok then return nil end
    return chosen
end

-- Ferryman restores a trip less than half an hour old after a reload. The first one seen after
-- login is judged once. A route's trip is stopped, because a ride never outlives a reload; a farm's
-- trip is stopped if Farms is off or no farm in use stands at its place. While the character is
-- dead Ferryman sets the trip aside, so the judge waits.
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
    -- Ferryman's run to the body; the trip it set aside comes back once the character lives.
    if source == "corpse" then return end
    S.resumeJudged = true
    if source == SOURCE then
        pcall(stop, SOURCE)
    elseif source == FARM then
        -- Not asked while Farms is off, because `FarmAt` opens the document.
        local okAt, at = false, false
        if not F.farmsOff() then okAt, at = pcall(BBB.FarmAt, BBB, plain(uiMap), plain(x), plain(y)) end
        if not (okAt and at == true) then pcall(stop, FARM) end
    end
end

function F.dead()
    local dead = global("UnitIsDeadOrGhost")
    return dead ~= nil and plain(BBB.ClientCall(dead, "player")) == true
end

function F.awaitAlive()
    local frame = S.frame
    if frame == nil then return end
    pcall(frame.RegisterEvent, frame, "PLAYER_ALIVE")
    pcall(frame.RegisterEvent, frame, "PLAYER_UNGHOST")
end

-- Which trip of ours goes on, asked as Ferryman tells of a change. It keeps one for after the run to the
-- character's body ("corpse") and for after a flight master the player goes to first ("hand"), and then
-- gives it back. It calls a trip that the player set by hand in its place "hand" too, so that one counts
-- as kept until the other is over.
function F.keep()
    local source = F.tripSource()
    if source == FARM or source == SOURCE then
        S.ours = source
    elseif not C.ASIDE[source] then
        S.ours = nil
    end
end

function F.tripChanged()
    F.keep()
    F.resumed()
end

-- Looked at directly too, because Ferryman does not report a trip that it restores.
function F.watchResume()
    local onChange = F.tripCall("OnChange")
    if onChange ~= nil then pcall(onChange, F.tripChanged) end
    F.resumed()
end

function F.login()
    if S.loggedIn then return end
    S.loggedIn = true
    local data = rawget(BBB, "_farmRouteData")
    BBB._farmRouteData = nil
    local ok, version = pcall(BBB.GetGameVersion, BBB)
    if ok and version == "forever" then
        -- The page's own test: false on the Hardcore ruleset. `F.inUse` runs even then, so that a
        -- delivered document is settled and freed.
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

-- Asked again after login, because the Hardcore ruleset may be read only later.
function F.here()
    local ok, here = pcall(BBB.FarmsOffered, BBB)
    return ok and here == true
end

-- Nothing rides while Farms is switched off, withheld by the off list, or not offered here.
function F.farmsOff()
    if not F.here() then return true end
    local ok, on = pcall(BBB.FarmsOn, BBB)
    if ok and on == false then return true end
    local okWithheld, withheld = pcall(BBB.FarmsWithheld, BBB)
    return okWithheld and withheld == true
end

function F.switchedOff()
    local info = member("C_AddOns", "GetAddOnInfo") or global("GetAddOnInfo")
    if info == nil then return false end
    local ok, name, _, _, _, reason = pcall(info, C.FOLDER)
    return ok and plain(name) ~= nil and plain(reason) == "DISABLED"
end

--- Why routes are missing from the page: "missing" (no Ferryman), "off" (switched off in the AddOns
--- list), "old" (no route calls), "walking" (its walking data is not the one the routes were made
--- on), "data" (a stale delivery, or one without its off list), or nil.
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

function BBB:FarmRouteOffered() return S.offered == true and F.here() end

--- `fn(what)` hears "offered" once (at once if login has passed), "ride" when a ride starts,
--- changes or stops, "waiting" when `BBB:FarmRouteWaiting` changes, and "routes" when a delivered
--- route is dropped.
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

function BBB:FarmRouteZones()
    local out = {}
    if not BBB:FarmRouteOffered() then return out end
    for uiMap in pairs(S.zones) do out[#out + 1] = uiMap end
    table.sort(out)
    return out
end

--- Read only. `yield` is modelled units an hour by item id, `spots` a count, `lap` seconds. `places`
--- (map fractions, x1, y1 and on) are read when first asked.
function BBB:FarmRoutes(uiMap)
    local zone = BBB:FarmRouteOffered() and S.zones[uiMap] or nil
    if zone == nil then return nil end
    F.ranked(zone)
    if S.zones == nil or S.zones[uiMap] == nil then return nil end
    local out = {}
    for i, r in ipairs(zone.routes) do
        out[i] = setmetatable({ id = r.id, lap = r.lap, spots = r.count, yield = r.yield, items = r.items },
            F.placesField(r))
    end
    return out
end

-- For the test suites. `arc` runs in the trail's order whichever way the player rides.
function BBB._farmRouteState()
    local R = S.ride
    if R == nil then return nil end
    return { mode = R.mode, arc = R.a and R.dir * R.a, dir = R.dir, fails = R.fails, wait = R.wait,
        backoff = R.fails >= C.FAILS, looped = R.looped == true }
end

function BBB:FarmRouteRiding()
    local R = S.ride
    if R == nil then return nil end
    return R.route.uiMap, R.route.id
end

--- Why the ride does not lead now, or nil while it does:
--- - "far": the arrow points at the loop from a distance; "away": far, and the loop is not drawn;
---   "trip": a trip leads there.
--- - "held": another addon holds the arrow or the side trail; "refused": tries for a way back are
---   backing off.
--- - "clock" and "timer": the game gives none; "position", "dead", "taxi" and "instance".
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

-- World x runs north and y west, while map fractions run east and south.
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

-- Arc: yards along the way to the start of stretch `u` (point `u` to the next). Laps count on, so
-- arcs grow past the loop's length.
local function arcOf(g, n, u)
    return g.cum[(u - 1) % n + 1] + floor((u - 1) / n) * g.len
end

-- `cum`: yards to each point; `seg`: the length of each stretch.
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

-- `back` is the same loop ridden the other way from the same first point: arc `a` becomes `-a`,
-- stretch `u` becomes `1 - u`.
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

-- The nearest place on stretch `u` between arcs `lo` and `hi`: yards squared, arc, and where it
-- lies (-1 start, 0 inside, 1 end, 2 the stretch is a point there). An end answers the trail point
-- itself, so the two stretches that meet there agree exactly.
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

function F.at(g, n, u, a)
    local i = (u - 1) % n + 1
    local j = i % n + 1
    local len = g.seg[i]
    local t = len > 0 and (a - arcOf(g, n, u)) / len or 0
    return g.X[i] + t * (g.X[j] - g.X[i]), g.Y[i] + t * (g.Y[j] - g.Y[i])
end

-- Yards to the loop, then the nearest place on it.
function F.offLoop(r, px, py)
    local g, n, least, lu, la = r.geo, r.n, huge, 1, 0
    for u = 1, n do
        local d, a = nearOn(g, n, u, px, py, -huge, huge)
        if d < least then least, lu, la = d, u, a end
    end
    return sqrt(least), F.at(g, n, lu, la)
end

-- The player's place on the way between arcs `lo` and `hi`: yards, arc, stretch. Where the way
-- passes the player more than once within MARGIN of the nearest (out and back over the same
-- ground), the first pass at or after arc `from` wins, else the last before it. Two passes with no
-- point MARGIN farther off between them are one: a kink, not a second pass.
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
    -- `kept` is the pass being weighed and `peak` the farthest the way has gone from the player
    -- since. `held` is the end of the last stretch, a pass if the next stretch is nearest there
    -- too.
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

-- Wider than a right angle by BACK, since the data's grid can bend a true right angle slightly.
function F.back(sx, sy, hx, hy)
    return sx * hx + sy * hy < -C.BACK * sqrt((sx * sx + sy * sy) * (hx * hx + hy * hy))
end

-- The arc of the next turn back on itself, between `pass` yards past `a` and `hi`, or nil. A turn
-- within `pass` counts as passed.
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

-- Finds the place over a whole lap: for a new ride from the route's first stop, else around where
-- it was.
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

-- Direction of travel over the last STEP yards. It tells an out-and-back's two ways apart, and a
-- few steps to the side do not change it.
function F.travel(R, px, py)
    if R.ox == nil then
        R.ox, R.oy = px, py
        return
    end
    local dx, dy = px - R.ox, py - R.oy
    local l = sqrt(dx * dx + dy * dy)
    if l >= C.STEP then R.hx, R.hy, R.ox, R.oy = dx / l, dy / l, px, py end
end

-- Cosine between the player's direction and stretch `u`; 0 where either has none.
function F.along(R, u)
    local g, n = R.way.geo, R.way.n
    local i = (u - 1) % n + 1
    local len = g.seg[i]
    if R.hx == nil or len <= 0 then return 0 end
    local j = i % n + 1
    return ((g.X[j] - g.X[i]) * R.hx + (g.Y[j] - g.Y[i]) * R.hy) / len
end

-- The nearest pass that runs with the player, within `most` yards of them and within SIDE of the
-- present place, or nil.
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

-- A place past the next turn back counts only if it is MARGIN nearer, so a hairpin is not skipped.
-- A place that runs against the player gives way to the pass beside it that runs with them, so
-- turning back early on a spur is followed. At a ride's start with no such pass, the player is
-- riding the other way round (`R.against`).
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

-- Turns the way round after TURN yards backwards, or at once when `F.follow` found the player
-- riding against it.
function F.about(R)
    local against = R.against
    R.against = nil
    if R.top - R.a < C.TURN and not against then return end
    R.dir = -R.dir
    R.way = R.dir == 1 and R.route or R.route.back
    R.a, R.u = -R.a, 1 - R.u
    R.top, R.aimArc, R.a0 = R.a, nil, nil
end

-- Yards squared from (mx, my) to that line segment.
function F.gap(mx, my, x0, y0, x1, y1)
    local dx, dy = x1 - x0, y1 - y0
    local l = dx * dx + dy * dy
    local t = l > 0 and ((mx - x0) * dx + (my - y0) * dy) / l or 0
    t = t < 0 and 0 or t > 1 and 1 or t
    return (x0 + t * dx - mx) ^ 2 + (y0 + t * dy - my) ^ 2
end

-- Whether each trail point passed so far lies within WIDE yards of the line.
function F.sees(g, count, x0, y0, x, y)
    local mid, wide = S.mid, C.WIDE * C.WIDE
    for m = 1, count do
        local k = mid[m]
        if F.gap(g.X[k], g.Y[k], x0, y0, x, y) > wide then return false end
    end
    return true
end

-- Where the arrow points: up to LEAD yards on, but only as far as a straight line stays within WIDE
-- yards of the way, and not past a turn back until the player is at it. So it never points across a
-- bend or a hairpin's gap.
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
            -- The farthest point of this stretch that the line still reaches.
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

-- The test of `F.aim`, for an aim that is already held.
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

-- Keeps the last aim while it is farther on, so the arrow never steps back; drops it when it lies
-- out of sight past a turn back.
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

-- Holds the place just found as the rejoin point, rounded as the data writes a point, and how far
-- the player stood from it (`jd`).
function F.hold(R, px, py)
    local g = R.way.geo
    local x, y = F.at(g, R.way.n, R.u, R.a)
    R.jx, R.jy = floor(x / g.w * 10000 + 0.5) / 10000, floor(y / g.h * 10000 + 0.5) / 10000
    R.jpx, R.jpy, R.jd = x, y, sqrt((x - px) ^ 2 + (y - py) ^ 2)
end

-- `UnitPosition` answers exactly 0, 0 when it has no position. "far": on another landmass.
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

-- No answer means the player is off that map. The type is tested before any comparison, because
-- even a comparison may raise on a secret.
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

-- Yards on the route's map and yards from the loop, or nil and the word to wait under. Where
-- `UnitPosition` puts the player far away, the map's own position is asked too. A loading screen
-- whose end was never heard ends at the first position read SCREEN seconds after
-- PLAYER_ENTERING_WORLD.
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

-- One table for each route, because Ferryman treats the same table as the same call. Dropped after
-- a refusal, so that the next try is a new call.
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

-- Draws the loop again until Ferryman names a holder for it; another addon's loop is left alone.
-- Ferryman applies a call a frame later, so the first look, and for RETRY seconds any other holder,
-- proves nothing.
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

-- The side trail back to the loop, to one point at a time. The old one is stopped first, so only
-- the new can stand. Ask about the same point only while Ferryman names our source, because a call
-- it never took would queue again and answer true. A walk still being sought also answers true, so
-- it counts only after SETTLE seconds.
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

-- Stops the side trail, also one that Ferryman still names from before.
function F.leave(R, holder)
    if R.x == nil and holder ~= C.WAY then return end
    fm("stop", C.WAY)
    R.x, R.y, R.asked, R.fails = nil, nil, false, 0
end

-- The next arrow is then sent at once.
function F.forget(R) R.sx, R.missed = nil, false end

-- Sends the arrow when there is none, when its aim moved NUDGE yards, or again after a refusal.
-- `stands`: Ferryman says ours is up. `R.mine`: one of ours may be up and must be taken away.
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

-- So that no arrow points while the follower waits.
function F.unarrow(R)
    if R.mine then fm("arrow", nil, nil, nil, SOURCE) end
    R.mine = false
    F.forget(R)
end

-- Forgets the place and the direction, which are found anew after the wait. `drop` also takes the
-- arrow away.
function F.wait(R, word, drop)
    R.fresh, R.wait, R.asked, R.ox, R.hx, R.hy = true, word, false, nil, nil, nil
    if drop then F.unarrow(R) end
    return C.WAIT
end

-- A clock that jumped back would otherwise make every wait outlast the jump.
function F.rebase(R, t)
    if R.tried ~= nil and R.tried > t then R.tried = t end
    if R.sentAt ~= nil and R.sentAt > t then R.sentAt = t end
    if R.loopAt > t then R.loopAt = t end
    if R.tripAt ~= nil and R.tripAt > t then R.tripAt = t end
    if S.entered ~= nil and S.entered > t then S.entered = t end
end

-- Finds the place anew after a wait, switches between on and off the loop, and keeps one rejoin
-- point until the player has strayed from it.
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

-- One look; answers the seconds to the next. Far: the arrow points at the loop. On the loop: it
-- leads along it. Off it: the arrow and the side trail lead to one rejoin point. What another
-- source holds is left alone.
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
        -- A flight or a loading screen can be part of the trip to the loop.
        if (py == "taxi" or py == "position") and F.tripOn(R, t) then return F.wait(R, "trip", true) end
        -- The trip can end while no position is read (in an instance, say), and a ride it began then
        -- ends too.
        if R.tripOpen and not F.tripOn(R, t) then
            F.tripLeads(R, t)
            if S.ride ~= R then return C.WAIT end
        end
        return F.wait(R, py or "position", true)
    end
    -- The loop is near, so the trip ends. Ask nothing more in this look: Ferryman would drop the
    -- stop.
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

-- nil for a trip of another route or an earlier session, and "aside" while Ferryman may keep this one
-- (F.keep): a Stop would then take it out for good.
function F.tripState(R)
    if S.fm.trip == nil or R.tripAt == nil then return nil end
    local trip = plain((fm("trip")))
    if type(trip) ~= "table" then return nil end
    local ok, source, state, uiMap = pcall(function() return trip.source, trip.state, trip.uiMapID end)
    source = ok and plain(source) or nil
    if R.tripOpen and S.ours == SOURCE and C.ASIDE[source] then return "aside" end
    if source ~= SOURCE or plain(uiMap) ~= R.route.uiMap then return nil end
    R.tripSeen = true
    return plain(state)
end

-- Ferryman applies a call a frame later, so an unreported trip still counts for SETTLE seconds. A
-- finished trip is stopped once, because Ferryman takes the same Go again for the trip it had and
-- would start nothing.
function F.tripLeads(R, t)
    local state = F.tripState(R)
    if state == nil and R.tripOpen and not R.tripSeen and t - R.tripAt < C.SETTLE then return true end
    if R.tripOpen and (state == nil or C.OVER[state]) then
        R.haltAt = t
        F.endTrip(R)
        -- A ride that a trip began ends with that trip.
        if R.led then
            F.halt(R)
            S.ended = { uiMap = R.route.uiMap, id = R.route.id, failed = state == "failed" }
            F.notify()
            return false
        end
    end
    return C.LEADS[state] == true
end

function F.tripOn(R, t)
    if not R.tripOpen then return false end
    local state = F.tripState(R)
    if state == nil then return not R.tripSeen and t - R.tripAt < C.SETTLE end
    return not C.OVER[state]
end

-- The loop's nearest place and the yards to it, or the route's first stop where the player has no
-- position on that landmass.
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

-- A timer the client cannot cancel finds that its turn has passed.
function F.disarm()
    local handle = S.timer
    S.timer, S.turn = nil, S.turn + 1
    if handle ~= nil then pcall(F.cancel, handle) end
end

function F.timers()
    return member("C_Timer", "NewTimer") ~= nil or member("C_Timer", "After") ~= nil
end

-- Cancels the old timer only once the new one stands, so a refused timer leaves the ride as it was.
-- false: the game gave none.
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

--- Replaces a ride under way. false comes with "gone" (not offered, or its line failed), "timer" or
--- "clock" (the game gives none), and then nothing has changed.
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
    -- A delivered route's line is read whole here for the first time.
    if not F.heavy(route) then return false, "gone" end
    if not F.arm(0) then return false, "timer" end
    if S.ride ~= nil then
        fm("stop", C.WAY)
        fm("stop", SOURCE, true)
        F.endTrip(S.ride)
    end
    local R = { route = route, way = route, dir = 1, fails = 0, loopFails = 0, still = 0, looks = 0 }
    S.ride, S.ended = R, nil
    F.draw(R, t)
    F.notify()
    return true
end

--- For a route already ridden, only while its loop is far.
function BBB:FarmRouteDirectionsOffered(uiMap, id)
    if not (BBB:FarmRouteOffered() and S.fm.go ~= nil) then return false end
    local R = S.ride
    if R ~= nil and R.route.uiMap == uiMap and R.route.id == id then return C.DIRECTED[R.said] == true end
    return F.find(uiMap, id) ~= nil
end

function F.find(uiMap, id)
    local zone = BBB:FarmRouteOffered() and S.zones[uiMap] or nil
    for _, r in ipairs(zone and zone.routes or {}) do
        if r.id == id then return r end
    end
    return nil
end

-- nil: the player is already near the loop. Else whether Ferryman took the trip.
function F.direct(R, title)
    local t = now()
    local ok, x, y, d = pcall(F.toward, R)
    if not (ok and type(x) == "number" and type(y) == "number" and t) then return false end
    if type(d) == "number" and d <= C.JOIN then return nil end
    -- Ferryman applies only the last call of a frame, so a trip now would replace the stop.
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

--- Call only from the player's press. Rides the route first if it is not ridden; a ride begun here
--- ends if its trip ends short of the loop. Answers nil where nothing is offered or the player is
--- already near, true where Ferryman took the trip, or false with "gone", "timer", "clock" or
--- "trip" (Ferryman refused), and then the route ridden before rides on.
function BBB:FarmRouteDirectionsTo(uiMap, id, title)
    if not self:FarmRouteDirectionsOffered(uiMap, id) then return nil end
    local was = S.ride
    local R = was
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
            if was == nil or not self:FarmRouteRide(was.route.uiMap, was.route.id) then
                F.notify()
            else
                -- What kept it from leading before is no news, which would take the refusal off the page.
                S.ride.said = was.said
            end
        end
        return false, "trip"
    end
    if taken and began then R.led = true end
    return taken
end

-- Does not tell the listeners.
function F.halt(R)
    S.ride = nil
    F.disarm()
    fm("stop", C.WAY)
    fm("stop", SOURCE, true)
    F.endTrip(R)
end

--- Answers whether a route was ridden.
function BBB:FarmRouteStop()
    local R = S.ride
    S.ended = nil
    if R == nil then return false end
    F.halt(R)
    F.notify()
    return true
end

--- The route whose trip ended short of its loop: uiMap, id and whether the trip failed. nil once a
--- ride starts or stops.
function BBB:FarmRouteEnded()
    local ended = S.ended
    if ended == nil then return nil end
    return ended.uiMap, ended.id, ended.failed == true
end

function BBB:FarmRouteForgetEnded() S.ended = nil end

-- ── A trip to a farm ────────────────────────────────────────────────────────

-- Ferryman's table is frozen, so reading a field it lacks may raise.
function F.go()
    local sat = F.satellite()
    if sat == nil then return nil end
    local ok, fn = pcall(function() return sat.Go end)
    return ok and callable(fn) and fn or nil
end

local function fraction(v) return type(v) == "number" and v >= 0 and v <= 1 end

--- Apart from the routes' offer: a farm's trip needs only Ferryman's `Go`.
function BBB:FarmTripOffered() return F.go() ~= nil and not F.farmsOff() end

--- Yards across and down, or nil where the client does not place the map.
function BBB:FarmMapYards(uiMap)
    if not whole(uiMap, 1, C.MAP_MAX) then return nil end
    local rect = F.rect(uiMap)
    if rect == nil then return nil end
    return rect.w, rect.h
end

-- Whether the game says the player is in the open world: an instance is a landmass of its own.
function F.outdoors()
    local inside = global("IsInInstance")
    return inside ~= nil and plain(BBB.ClientCall(inside)) == false
end

--- Yards from the player to the place at map fractions `x`, `y` of zone `uiMap`, or nil
--- where no place of the player's is read on that map's landmass: then "far" after it where the
--- game places the player in the open world on another one.
function BBB:FarmPlaceYards(uiMap, x, y)
    if not (whole(uiMap, 1, C.MAP_MAX) and fraction(x) and fraction(y)) then return nil end
    local rect = F.rect(uiMap)
    if rect == nil then return nil end
    local px, py = F.unitPlace(rect)
    local away = px == nil and py == "far"
    if type(px) ~= "number" then px, py = F.mapPlace(uiMap, rect) end
    if type(px) ~= "number" or type(py) ~= "number" then
        if away and F.outdoors() then return nil, "far" end
        return nil
    end
    local dx, dy = px - x * rect.w, py - y * rect.h
    return sqrt(dx * dx + dy * dy)
end

--- Call only from the player's press. `x` and `y` are map fractions. true: Ferryman took it; false:
--- refused, or no such place; nil: no trip is offered.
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

function F.tripCall(name)
    local sat = F.satellite()
    if sat == nil then return nil end
    local ok, fn = pcall(function() return sat[name] end)
    return ok and callable(fn) and fn or nil
end

--- A farm's trip only: Ferryman's state word ("walking", "waiting", "riding", "planning", "failed",
--- "dead"), uiMap, x and y as map fractions; nil for none, and "aside" alone while it may keep one for
--- after what it leads to now (F.keep).
function BBB:FarmTripState()
    local read = F.tripCall("Trip")
    if read == nil then return nil end
    local called, trip = pcall(read)
    trip = called and plain(trip) or nil
    if type(trip) ~= "table" then return nil end
    local ok, source, state, uiMap, x, y = pcall(function()
        return trip.source, trip.state, trip.uiMapID, trip.x, trip.y
    end)
    source = ok and plain(source) or nil
    if S.ours == FARM and C.ASIDE[source] then return "aside" end
    if source ~= FARM then return nil end
    state = plain(state)
    if type(state) ~= "string" or state == "" then return nil end
    uiMap = plain(uiMap)
    x, y = plain(x), plain(y)
    return state, whole(uiMap, 1, C.MAP_MAX) and uiMap or nil, fraction(x) and x or nil, fraction(y) and y or nil
end

function F.tripSource()
    local read = F.tripCall("Trip")
    if read == nil then return nil end
    local called, trip = pcall(read)
    trip = called and plain(trip) or nil
    if type(trip) ~= "table" then return nil end
    local ok, source = pcall(function() return trip.source end)
    return ok and plain(source) or nil
end

function BBB:FarmTripOver(state)
    state = plain(state)
    return type(state) == "string" and C.OVER[state] == true
end

--- Call only from the player's Stop. Answers whether Ferryman took it.
function BBB:FarmTripStop()
    local stop = F.tripCall("Stop")
    if stop == nil then return false end
    local ok, taken = pcall(stop, FARM)
    local took = ok and plain(taken) == true
    if took then F.halting(FARM) end
    return took
end

--- `/bbb route stop`: answers the line to print, or nil for any other word.
function BBB:FarmRouteCommand(arg)
    if arg ~= "stop" then return nil end
    local done, stopped = pcall(self.FarmsStop, self)
    local what = done and stopped or nil
    -- Also a trip that Ferryman restored after a reload and no ride here holds. Stop the source it
    -- names: only the last call of a frame counts, so without that answer the two sources are
    -- stopped a frame apart.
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

-- `fn` two frames later, past a Stop that waits for its frame: the client runs two zero-delay timers in
-- no promised order.
function F.later(fn)
    local after = member("C_Timer", "After")
    if not (after ~= nil and pcall(after, 0, function()
        if not pcall(after, 0, fn) then fn() end
    end)) then
        fn()
    end
end

-- Everything this file started with Ferryman, and a farm's trip that is over with it: the same one asked
-- for again would be taken for it, and start nothing.
function F.stopAll()
    BBB:FarmRouteStop()
    local function farm() BBB:FarmTripStop() end
    if S.halting then F.later(farm) else farm() end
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

-- A loading screen lasts from PLAYER_LEAVING_WORLD or its own start to its own end.
-- PLAYER_ENTERING_WORLD ends it only if no start was heard; otherwise it starts the count to
-- SCREEN.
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
    -- Ferryman may have given a trip back by now.
    if F.LOOK[event] then
        F.resumed()
        -- Ferryman restores a trip only at the first screen's end, or once the character is alive
        -- again. After a later screen, alive and with no trip, there is nothing left to judge.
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
