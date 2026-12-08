-- FerrymanLink.lua — WoW Forever: where to learn a recipe or a rank, and the way there. A
-- trainer this character saw list it (LevelingObserve.lua keeps where each one stands)
-- comes first; else Ferryman, the travel planner addon built beside this one, named here
-- through the global table it publishes, answers the nearest trainer of the profession.
-- From the player's click a trip goes to Ferryman where it takes one, else the game's own
-- map pin is set. Ferryman absent, not ready, or answering nothing whole, its calls here
-- answer nil. Nothing here runs at load or on an event, and on a timer only a click's trip,
-- handed over two frames after this addon's stop of the one it repeats.
local _, BBB = ...

local label = BBB.LocaleLabel

-- Ferryman tells the trips it is handed apart by this.
local SOURCE = "bbb"
-- The one state of a trip Ferryman still reports once it is over (a trip that ended reports
-- none, and one waiting on a death goes on once the player is alive), and the sources of a trip
-- the player started, which no addon's Go replaces.
local OVER = { failed = true }
local PLAYERS = { hand = true, pin = true, restore = true, corpse = true }
-- A name or zone longer than this is not one.
local NAME_BYTES = 120
local ID_MAX = 2 ^ 31
-- The skill lines Ferryman's Trainer answers; it answers nil for any other.
local TRAINER_LINES = {
    [129] = true, [164] = true, [165] = true, [171] = true, [182] = true, [185] = true,
    [186] = true, [197] = true, [202] = true, [333] = true, [356] = true, [393] = true,
}

local function callable(value) return type(value) == "function" end

local function index(t, key) return t[key] end

-- One function of Ferryman's table, tested for at the call and each on its own: its table is
-- a frozen proxy, so it is indexed (a field it lacks may raise), never read raw.
local function ferryman(name)
    local api = BBB.PlainValue(rawget(_G, "Ferryman"))
    if type(api) ~= "table" then return nil end
    local ok, fn = pcall(index, api, name)
    if ok and callable(fn) then return fn end
    return nil
end

local function field(t, key)
    local ok, value = pcall(index, t, key)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

local function fraction(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value > 1 then return nil end
    return value
end

local function words(value)
    if type(value) ~= "string" or value == "" or #value > NAME_BYTES then return nil end
    return value
end

-- Another addon's words as the line draws them, escapes taken out and the ends trimmed: nil
-- where nothing is left, so emptiness is never judged on what the line will not show.
local function said(value)
    value = words(value)
    if value == nil then return nil end
    if callable(BBB.SafeEcho) then value = BBB.SafeEcho(value, NAME_BYTES) end
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    if value == "" then return nil end
    return value
end

local function id(value)
    if type(value) ~= "number" or value ~= value or value < 1 or value >= ID_MAX
        or value % 1 ~= 0 then
        return nil
    end
    return value
end

local function yardsOf(value)
    if type(value) ~= "number" or value ~= value or value < 0 or value >= ID_MAX then return nil end
    return value
end

-- A place as plain values, copied out of Ferryman's frozen table (the same table for the
-- same question nearby, so it is only ever read): nil short of a name, a map and two
-- fractions. A guard's point has the name "" and no creature; with no zone either it says
-- nothing of where, and is none.
local function placeOf(answer)
    if type(BBB.PlainValue(answer)) ~= "table" then return nil end
    local name, map = field(answer, "name"), id(field(answer, "uiMapID"))
    local x, y = fraction(field(answer, "x")), fraction(field(answer, "y"))
    if type(name) ~= "string" or #name > NAME_BYTES or map == nil or x == nil or y == nil then
        return nil
    end
    name = said(name) or ""
    local zone = said(field(answer, "zone"))
    if name == "" and zone == nil then return nil end
    return { name = name, uiMapID = map, x = x, y = y, zone = zone,
        yards = yardsOf(field(answer, "yards")), npcID = id(field(answer, "npcID")) }
end

local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if ok then return value end
    return nil
end

-- The book line of a profession as the core keys it (the leveling book's own line id, or
-- the client's name for that line, as the Recipes tab keys it), among `only` where given.
local function bookLineOf(key, only)
    local lines = ask(BBB.LevelingBookLines)
    if type(lines) ~= "table" then return nil end
    local named = type(key) == "string" and key ~= ""
    for _, line in ipairs(lines) do
        if (only == nil or only[line]) and (line == key
            or (named and ask(BBB.LevelingLineName, line) == key)) then
            return line
        end
    end
    return nil
end

-- The client's skill line of a profession, where it is one of the lines Ferryman's Trainer
-- answers.
local function skillLineOf(key) return bookLineOf(key, TRAINER_LINES) end

--- Where the nearest trainer of a profession this character's faction can use stands, from
--- where the player stands: `{ name, uiMapID, x, y, zone?, yards?, npcID? }` (a copy, plain
--- values; `name` "" and no `npcID` for a guard's point), or nil. Nothing found answers no
--- value at all, which reads as nil. `professionKey` is the leveling book's line id or the client's name for
--- that line. Ask only for what is selected: the lookup is Ferryman's and may be slow.
function BBB:TrainerPlace(professionKey)
    local trainer = ferryman("Trainer")
    if trainer == nil then return nil end
    local line = skillLineOf(professionKey)
    if line == nil then return nil end
    local ok, answer = pcall(trainer, line)
    if not ok then return nil end
    return placeOf(answer)
end

-- A client table's function, tested for at the call: nil where the client has none.
local function clientCall(space, name)
    local ns = BBB.PlainValue(rawget(_G, space))
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(index, ns, name)
    if ok and callable(fn) then return fn end
    return nil
end

-- Where the player stands: the map and the place on it, or nil.
local function playerSpot()
    local best, position = clientCall("C_Map", "GetBestMapForUnit"),
        clientCall("C_Map", "GetPlayerMapPosition")
    if best == nil or position == nil then return nil end
    local ok, map = pcall(best, "player")
    map = ok and id(BBB.PlainValue(map)) or nil
    if map == nil then return nil end
    local okPosition, vector = pcall(position, map, "player")
    vector = okPosition and BBB.PlainValue(vector) or nil
    if type(vector) ~= "table" then return nil end
    local okXY, x, y = pcall(function() return vector:GetXY() end)
    if not okXY then return nil end
    x, y = fraction(BBB.PlainValue(x)), fraction(BBB.PlainValue(y))
    if x == nil or y == nil then return nil end
    return map, x, y
end

-- The yards between two places on one map, from the map's own size; nil where the client
-- gives none.
local function yardsOn(map, ax, ay, bx, by)
    local size = clientCall("C_Map", "GetMapWorldSize")
    if size == nil then return nil end
    local ok, width, height = pcall(size, map)
    if not ok then return nil end
    width, height = yardsOf(BBB.PlainValue(width)), yardsOf(BBB.PlainValue(height))
    if width == nil or height == nil or width == 0 or height == 0 then return nil end
    local dx, dy = (ax - bx) * width, (ay - by) * height
    return math.sqrt(dx * dx + dy * dy)
end

local function zoneOf(map)
    local info = clientCall("C_Map", "GetMapInfo")
    if info == nil then return nil end
    local ok, answer = pcall(info, map)
    answer = ok and BBB.PlainValue(answer) or nil
    if type(answer) ~= "table" then return nil end
    return said(field(answer, "name"))
end

-- A recipe as the surfaces name it: its spell id, or its key ("s:<id>").
local function spellOf(service)
    if type(service) == "string" then service = tonumber(service:match("^s:(%d+)$")) end
    return id(service)
end

-- The trainer to send the player to among those seen to teach it (LevelingTrainersFor's
-- answer, the newest first): the nearest on the player's own map, else the one seen most
-- recently. A copy in a place's shape, `teaches` true.
local function seenPlace(seen)
    local map, px, py = playerSpot()
    local best, bestYards, bestGap = nil, nil, nil
    for _, entry in ipairs(seen) do
        local x = type(entry) == "table" and fraction(entry.x) or nil
        local y = x ~= nil and fraction(entry.y) or nil
        if y ~= nil and said(entry.name) ~= nil and id(entry.uiMapID) ~= nil
            and (best == nil or map ~= nil) then
            local here = map ~= nil and entry.uiMapID == map
            local yards = here and yardsOn(map, px, py, x, y) or nil
            local gap = here and (yards or ((px - x) ^ 2 + (py - y) ^ 2)) or nil
            if best == nil or (gap ~= nil and (bestGap == nil or gap < bestGap)) then
                best, bestYards, bestGap = entry, yards, gap
            end
        end
    end
    if best == nil then return nil end
    return { name = said(best.name), uiMapID = best.uiMapID, x = best.x, y = best.y,
        zone = zoneOf(best.uiMapID), yards = bestYards, npcID = id(best.npcID), teaches = true }
end

--- Where to learn a recipe or a rank of a profession: `{ name, uiMapID, x, y, zone?, yards?,
--- npcID?, teaches }`, a copy of plain values. A trainer this character saw list it comes
--- first (`teaches` true): the nearest on the player's own map, else the one seen most
--- recently. Else Ferryman's nearest trainer of the profession, as TrainerPlace answers,
--- `teaches` false: not checked for this recipe or rank. `service` is the recipe's spell id
--- or key ("s:<id>"), `rankAt` the skill the rank's training passes; with neither, the
--- answer is TrainerPlace's as it is. Ask only for what is selected.
function BBB:LearnPlace(professionKey, service, rankAt)
    local spell, rank = spellOf(service), id(rankAt)
    local asked = spell ~= nil or rank ~= nil
    local line = asked and bookLineOf(professionKey) or nil
    local seen = line ~= nil and ask(BBB.LevelingTrainersFor, line, spell, rank) or nil
    local place = type(seen) == "table" and seenPlace(seen) or nil
    if place ~= nil then return place end
    place = self:TrainerPlace(professionKey)
    if place ~= nil and asked then place.teaches = false end
    return place
end

--- Whether LearnPlace can name a place for a recipe or a rank, asking Ferryman nothing: a
--- trainer this character saw list it, or a Ferryman whose Trainer answers the profession's
--- line. A list of steps may ask it of every row; LearnPlace itself, of what is selected or pressed.
function BBB:LearnPlaceOffered(professionKey, service, rankAt)
    local spell, rank = spellOf(service), id(rankAt)
    local line = (spell ~= nil or rank ~= nil) and bookLineOf(professionKey) or nil
    local seen = line ~= nil and ask(BBB.LevelingTrainersFor, line, spell, rank) or nil
    for _, entry in ipairs(type(seen) == "table" and seen or {}) do
        if type(entry) == "table" and fraction(entry.x) ~= nil and fraction(entry.y) ~= nil
            and said(entry.name) ~= nil and id(entry.uiMapID) ~= nil then
            return true
        end
    end
    return ferryman("Trainer") ~= nil and skillLineOf(professionKey) ~= nil
end

-- The last trip Ferryman answered true for and the frame it was handed in, and the Go that
-- waits for the frame after this addon's stop.
local trips = { last = nil, at = nil, later = nil }

-- The frame's clock, the same all through a frame; nil where the client gives none.
local function frameTime()
    local clock = BBB.PlainValue(rawget(_G, "GetTime"))
    if not callable(clock) then return nil end
    local ok, t = pcall(clock)
    t = ok and BBB.PlainValue(t) or nil
    if type(t) ~= "number" then return nil end
    return t
end

local function sameCall(a, b)
    return a ~= nil and a.map == b.map and a.x == b.x and a.y == b.y and a.title == b.title
end

local function hand(go, call)
    local ok, taken = pcall(go, call.map, call.x, call.y, call.title, SOURCE)
    taken = ok and BBB.PlainValue(taken) == true
    if taken then trips.last, trips.at = call, frameTime() end
    return taken
end

-- Ferryman applies the last trip call of a frame alone, on a zero-delay timer of its own, so a
-- Go sent before its stop is applied would take the stop's place and, as the same call again,
-- start nothing.
local function handLater()
    local call, go = trips.later, ferryman("Go")
    trips.later = nil
    if call ~= nil and go ~= nil then hand(go, call) end
end

-- The client runs two zero-delay timers in no promised order, so the frame after the stop may
-- run this before Ferryman's own: the Go waits one frame more.
local function waitForStop()
    local after = clientCall("C_Timer", "After")
    if after == nil or not pcall(after, 0, handLater) then handLater() end
end

-- Ferryman answers a source's same Go as the trip it had until that source stops, so a press
-- that repeats this addon's last trip once it is over (arrived, ended by the player, failed or
-- another addon's in its place) stops the source and hands `call` over two frames later.
-- Never in the frame of this addon's own Go, nor over a trip the player started, whose Go is
-- refused.
local function restart(call)
    if not sameCall(trips.last, call) then return false end
    local now = frameTime()
    if now == nil or now == trips.at then return false end
    local read, stop, after = ferryman("Trip"), ferryman("Stop"), clientCall("C_Timer", "After")
    if read == nil or stop == nil or after == nil then return false end
    local ok, trip = pcall(read)
    trip = ok and BBB.PlainValue(trip) or nil
    if type(trip) == "table" then
        local from = field(trip, "source")
        if PLAYERS[from] or (from == SOURCE and not OVER[field(trip, "state")]) then return false end
    end
    local okStop, stopped = pcall(stop, SOURCE)
    if not (okStop and BBB.PlainValue(stopped) == true) then return false end
    trips.later = call
    if pcall(after, 0, waitForStop) then return true end
    trips.later = nil
    return false
end

--- Hand a trip to `place` (a TrainerPlace answer) to Ferryman, titled `title` (none for an
--- empty one, as a guard's point has). Only from the player's click. Answers true where Ferryman took it, false where it refused or
--- failed, nil where it offers no trip. The same trip again once the one it started is over is
--- handed over two frames after this addon's stop of it, and answered true.
function BBB:TravelTo(place, title)
    local go = ferryman("Go")
    if go == nil then return nil end
    place = placeOf(place)
    if place == nil then return false end
    local call = { map = place.uiMapID, x = place.x, y = place.y, title = said(title) }
    if trips.later ~= nil then
        trips.later = call
        return true
    end
    if restart(call) then return true end
    return hand(go, call)
end

local function grouped(n)
    local text = ("%.0f"):format(n)
    if callable(BBB.GroupDigits) then return BBB.GroupDigits(text) end
    return text
end


--- Whether Ferryman takes a trip from this addon now: its Go, read at the call and apart from
--- Trainer, since a Ferryman may answer where and take no trip.
function BBB:TravelOffered()
    return ferryman("Go") ~= nil
end

--- The line that says where `place` is, in `form` 1 (its name, its zone and its distance in
--- whole yards, each where it has one), 2 (no zone) or 3 (the name alone). A guard's point,
--- with no name, is said by its zone: its distance gives way, never the zone. nil for a place
--- with neither: a distance alone says nothing of where.
function BBB:PlaceWhereText(place, form)
    if type(place) ~= "table" then return nil end
    local name, zone = said(place.name), said(place.zone)
    if name == nil and zone == nil then return nil end
    form = tonumber(form) or 1
    local text = name or zone
    if name ~= nil and zone ~= nil and form <= 1 then
        text = BBB.FormatLabel("TRAVEL_WHERE", "%s, %s", text, zone)
    end
    local yards = yardsOf(place.yards)
    if yards ~= nil and form <= (name ~= nil and 2 or 1) then
        text = text .. BBB.JoinSeparator() .. BBB.FormatLabel("TRAVEL_YARDS", "%s yd",
            grouped(math.floor(yards + 0.5)))
    end
    -- Whether a trainer seen to teach it stands there, or only the profession's nearest one.
    if place.teaches == true then
        text = BBB.FormatLabel("TRAVEL_TEACHES", "Teaches it: %s", text)
    elseif place.teaches == false then
        text = BBB.FormatLabel("TRAVEL_NEAREST", "Nearest trainer, not checked: %s", text)
    end
    return text
end

-- The travel planner's own switch, as Ferryman answers it: a plain true or false, else nil.
local function planner()
    local read = ferryman("Planner")
    if read == nil or ferryman("SetPlanner") == nil then return nil end
    local ok, on = pcall(read)
    if not ok then return nil end
    on = BBB.PlainValue(on)
    if type(on) ~= "boolean" then return nil end
    return on
end

--- Whether the Settings page mirrors the travel planner's own switch here: WoW Forever, and
--- a Ferryman whose Planner and SetPlanner both answer, Planner with true or false.
function BBB:TravelPlannerOffered()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever" and planner() ~= nil
end

--- The travel planner's switch as Ferryman holds it, or nil where it answers none. Nothing
--- of it is kept here.
function BBB:TravelPlanner() return planner() end

--- Hand the travel planner's switch to Ferryman, which keeps it. Answers whether Ferryman
--- took it and now answers `on`.
function BBB:SetTravelPlanner(on)
    local set = ferryman("SetPlanner")
    if set == nil or planner() == nil or type(on) ~= "boolean" then return false end
    if not pcall(set, on) then return false end
    return planner() == on
end

--- The one clause a press says where Ferryman refused its trip.
function BBB:TravelRefusedText()
    return label("TRAVEL_REFUSED", "Ferryman refused the trip")
end

--- Whether this client can set the game's own map pin from here: C_Map's user waypoint and
--- the point it takes.
function BBB:PinOffered()
    return clientCall("C_Map", "SetUserWaypoint") ~= nil
        and clientCall("UiMapPoint", "CreateFromCoordinates") ~= nil
end

--- Set the game's own map pin on `place` and have the game track it, only from the player's
--- click. It takes the place of the pin the map holds, as the game's own pin does; nothing
--- here clears one. Answers true where it was set, false where the client set none on that
--- map, nil where this client sets no pin.
function BBB:PinPlace(place)
    local set = clientCall("C_Map", "SetUserWaypoint")
    local point = clientCall("UiMapPoint", "CreateFromCoordinates")
    if set == nil or point == nil then return nil end
    place = placeOf(place)
    if place == nil then return false end
    local can = clientCall("C_Map", "CanSetUserWaypointOnMap")
    if can ~= nil then
        local ok, yes = pcall(can, place.uiMapID)
        if not ok or BBB.PlainValue(yes) ~= true then return false end
    end
    local ok, made = pcall(point, place.uiMapID, place.x, place.y)
    made = ok and BBB.PlainValue(made) or nil
    if made == nil or not pcall(set, made) then return false end
    local track = clientCall("C_SuperTrack", "SetSuperTrackedUserWaypoint")
    if track ~= nil then pcall(track, true) end
    return true
end

--- The clause a press says where the client set no pin on that map, with where the place
--- is on the map's own grid instead: its zone, where it has one, and its coordinates.
function BBB:PinRefusedText(place)
    if type(place) ~= "table" then return nil end
    local x, y = fraction(place.x), fraction(place.y)
    if x == nil or y == nil then return nil end
    local spot = ("%.1f, %.1f"):format(x * 100, y * 100)
    local zone = said(place.zone)
    if zone ~= nil then spot = zone .. " " .. spot end
    return BBB.FormatLabel("TRAVEL_PIN_REFUSED", "No map pin here: %s", spot)
end
