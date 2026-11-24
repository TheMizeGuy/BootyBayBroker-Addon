-- FerrymanLink.lua — WoW Forever: the one file that names Ferryman, the travel planner addon
-- built beside this one, through the global table it publishes. It answers where the
-- nearest trainer of a profession stands and hands a trip there to Ferryman from the
-- player's click. Ferryman absent, not ready, or answering nothing whole, every call here
-- answers nil and the surfaces that ask draw nothing of it. Nothing here runs at load, on
-- an event or on a timer.
local _, BBB = ...

local label = BBB.LocaleLabel

-- Ferryman tells the trips it is handed apart by this.
local SOURCE = "bbb"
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

-- The client's skill line of a profession as the core keys it (the leveling book's own line
-- id, or the client's name for that line, as the Recipes tab keys it), where it is one of the
-- lines Ferryman's Trainer answers.
local function skillLineOf(key)
    local lines = ask(BBB.LevelingBookLines)
    if type(lines) ~= "table" then return nil end
    local named = type(key) == "string" and key ~= ""
    for _, line in ipairs(lines) do
        if TRAINER_LINES[line] and (line == key
            or (named and ask(BBB.LevelingLineName, line) == key)) then
            return line
        end
    end
    return nil
end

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

--- Hand a trip to `place` (a TrainerPlace answer) to Ferryman, titled `title` (none for an
--- empty one, as a guard's point has). Only from the player's click. Answers true where Ferryman took it, false where it refused or
--- failed, nil where it offers no trip.
function BBB:TravelTo(place, title)
    local go = ferryman("Go")
    if go == nil then return nil end
    place = placeOf(place)
    if place == nil then return false end
    local ok, taken = pcall(go, place.uiMapID, place.x, place.y, said(title), SOURCE)
    return ok and BBB.PlainValue(taken) == true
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
        text = text .. " · " .. BBB.FormatLabel("TRAVEL_YARDS", "%s yd", grouped(math.floor(yards + 0.5)))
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
