-- FerrymanLink.lua — WoW Forever: where to learn a recipe or a rank or buy an item, and the way there.
-- Whoever one of the player's characters met (WhoSells.lua) comes first, then the shared list
-- (SharedPeople.lua), whose people have no name until the client gives one (CreatureNames.lua). For a
-- trainer who only might teach it Ferryman is asked too: the travel planner addon built beside this one,
-- named here through the global table it publishes, whose calls may be missing or answer nothing whole.
-- From the player's click a trip goes to Ferryman, else the game's own map pin is set, else its marks of
-- trainers go on the minimap. Nothing here runs at load or on an event.
local _, BBB = ...

local label = BBB.LocaleLabel

-- The name Ferryman tells this addon's trips by.
local SOURCE = "bbb"
-- `OVER`: the one state Ferryman still reports for a trip that is over. `PLAYERS`: sources of a
-- trip the player started, which no addon may replace.
local OVER = { failed = true }
local PLAYERS = { hand = true, pin = true, restore = true, corpse = true }
local NAME_BYTES = 120
local ID_MAX = 2 ^ 31
-- More kinds of minimap mark than any client has.
local TRACKING_MAX = 200
-- The skill lines Ferryman's `Trainer` answers.
local TRAINER_LINES = {
    [129] = true, [164] = true, [165] = true, [171] = true, [182] = true, [185] = true,
    [186] = true, [197] = true, [202] = true, [333] = true, [356] = true, [393] = true,
}

local function callable(value) return type(value) == "function" end

local function index(t, key) return t[key] end

-- Ferryman's table is a frozen proxy: index it under `pcall`, since a field it lacks may raise, and
-- never read it raw.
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

-- Another addon's words with escapes removed and trimmed first, so that text which would draw as
-- nothing counts as nothing.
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

-- A plain copy, since Ferryman's table is frozen and shared between answers. A guard's point has
-- the name "" and no creature; without a zone either, it says nothing of where.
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

-- `key` is the leveling book's line id or the client's name for that line.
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

local function skillLineOf(key) return bookLineOf(key, TRAINER_LINES) end

local function clientCall(space, name)
    local ns = BBB.PlainValue(rawget(_G, space))
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(index, ns, name)
    if ok and callable(fn) then return fn end
    return nil
end

-- The map the player stands on, or nil.
local function playerMap()
    local best = clientCall("C_Map", "GetBestMapForUnit")
    if best == nil then return nil end
    local ok, map = pcall(best, "player")
    return ok and id(BBB.PlainValue(map)) or nil
end

local function playerSpot()
    local position = clientCall("C_Map", "GetPlayerMapPosition")
    local map = position ~= nil and playerMap() or nil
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

-- Somebody of the shared list (SharedPeople.lua) as a place, `shared`: by a name held already, else ""
-- and said by his zone until the client names him (BBB:HoldPlace); nil with neither.
local function listedPlace(who)
    if type(who) ~= "table" then return nil end
    local name, zone = said(who.name) or said(ask(BBB.CreatureName, who.npcID)) or "", zoneOf(who.uiMapID)
    if name == "" and zone == nil then return nil end
    return { name = name, uiMapID = who.uiMapID, x = who.x, y = who.y, zone = zone, yards = yardsOf(who.yards),
        npcID = who.npcID, shared = true }
end

local function ferrymansTrainer(professionKey)
    local trainer, line = ferryman("Trainer"), skillLineOf(professionKey)
    if trainer == nil or line == nil then return nil end
    local ok, answer = pcall(trainer, line)
    return ok and placeOf(answer) or nil
end

local function trainerMet(place) return place.npcID ~= nil and ask(BBB.PersonMetAt, "t", place.npcID) ~= nil end

-- Ferryman's trainer `place` or the shared list's `other`, whoever is nearer.
local function nearerOf(place, other)
    if place == nil or other == nil then return place or other end
    if place.npcID == other.npcID or other.yards == nil then return place end
    return place.yards ~= nil and place.yards <= other.yards and place or other
end

-- The same of Ferryman's nearest trainer of the profession and the list's `listed`. Ferryman knows the
-- trainers of the account's own play too, so where one of them was `asked` about something and did not list
-- it, the list's goes first.
local function nearestTrainer(professionKey, listed, asked)
    local place, other = ferrymansTrainer(professionKey), listedPlace(listed)
    if asked and place ~= nil and other ~= nil and place.npcID ~= other.npcID and trainerMet(place) then return other end
    return nearerOf(place, other)
end

-- Whom to try before `certain`, whom the list says teaches it but on another map than the player's: the nearest
-- trainer of the profession on the player's own of whom nothing is known, neither by a meeting nor by a lesson
-- of the list, unless `certain` is no farther. A guard's point has no creature to meet, so it would never go.
local function untriedHere(professionKey, line, certain)
    local map = playerMap()
    if map == nil or certain.uiMapID == map then return nil end
    local place = ferrymansTrainer(professionKey)
    if place ~= nil and (place.uiMapID ~= map or place.npcID == nil or trainerMet(place)
        or ask(BBB.SharedTeaches, place.npcID) == true) then
        place = nil
    end
    place = nearerOf(place, listedPlace(ask(BBB.SharedTrainerUntried, line, map)))
    if place ~= nil and place.yards ~= nil and certain.yards ~= nil and certain.yards <= place.yards then return nil end
    return place
end

--- The nearest trainer of a profession this character's faction can use, or nil. The lookup may be
--- slow, so ask only for what is selected.
function BBB:TrainerPlace(professionKey)
    return nearestTrainer(professionKey, ask(BBB.SharedTrainer, bookLineOf(professionKey)), false)
end

-- Takes a spell id or a recipe key ("s:<id>").
local function spellOf(service)
    if type(service) == "string" then service = tonumber(service:match("^s:(%d+)$")) end
    return id(service)
end

-- Whom to send the player to of the people met (LevelingTrainersFor's or SellersMet's answer, the
-- newest first): the nearest on the player's own map, else the one met last, one met where the client
-- gave no place only where there is no other. A copy in a place's shape, and the entry it is of.
local function seenPlace(seen)
    if seen[1] == nil then return nil end
    local map, px, py = playerSpot()
    local best, bestYards, bestGap, unplaced = nil, nil, nil, nil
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
        elseif x == nil and unplaced == nil and type(entry) == "table" and said(entry.name) ~= nil then
            unplaced = entry
        end
    end
    best = best or unplaced
    if best == nil then return nil end
    return { name = said(best.name), uiMapID = best.uiMapID, x = best.x, y = best.y,
        zone = zoneOf(best.uiMapID), yards = bestYards, npcID = id(best.npcID) }, best
end

--- Where to learn a recipe or a rank of a profession: `{ name, uiMapID, x, y, zone?, yards?,
--- npcID?, shared?, teaches }`, a copy of plain values. `teaches` is true for a trainer one of the
--- player's characters saw list it (the nearest on the player's own map, else the one seen last), then
--- for the nearest the shared list says teaches it; false for the nearest of the profession. One of whom
--- nothing is known yet, on the player's own map, goes before one of the list's who stands farther off on
--- another. `service` is the recipe's spell id or key ("s:<id>"), `rankAt` the skill the rank's training
--- passes; with neither the answer is TrainerPlace's. Ask only for what is selected.
function BBB:LearnPlace(professionKey, service, rankAt)
    local spell, rank = spellOf(service), id(rankAt)
    local asked = spell ~= nil or rank ~= nil
    local line = asked and bookLineOf(professionKey) or nil
    local seen = line ~= nil and ask(BBB.LevelingTrainersFor, line, spell, rank) or nil
    local place = type(seen) == "table" and seenPlace(seen) or nil
    if place ~= nil then
        place.teaches = true
        return place
    end
    if not asked then return self:TrainerPlace(professionKey) end
    local listed = ask(BBB.SharedTrainer, line, spell, rank)
    local certain = type(listed) == "table" and listed.teaches and listedPlace(listed) or nil
    if certain ~= nil then
        place = untriedHere(professionKey, line, certain)
    else
        place = nearestTrainer(professionKey, listed, true)
    end
    if place == nil then place = certain end
    if place ~= nil then place.teaches = place == certain end
    return place
end

--- Where a merchant sells `itemId`, as LearnPlace answers a place, with `sells` true and `few` where he
--- keeps only so many. Of those the player's characters met, the nearest on the player's own map, else
--- the one met last, with `at` when that was and `favor` where Merchant's Favor is what he asks; else the
--- nearest of the shared list, of whom no price and no day is known; else one who had none left when he
--- was met (`gone`, said in his price's place). With `forGold`, as beside a merchant's price in gold, only
--- one who asks nothing else. nil where nobody is known, which costs a hover that asks it of every row
--- nothing. It asks Ferryman nothing.
function BBB:SellerPlace(itemId, forGold)
    local sellers = ask(BBB.SellersMet, itemId)
    if type(sellers) ~= "table" then return nil end
    local place, who, out = nil, nil, nil
    if sellers[1] ~= nil then
        local stocked = {}
        out = {}
        for _, seller in ipairs(sellers) do
            local copper, _, _, gone = BBB.SellerOffer(seller, itemId)
            local list = gone and out or stocked
            if copper ~= nil or not forGold then list[#list + 1] = seller end
        end
        place, who = seenPlace(stocked)
    end
    if place == nil then
        local listed = ask(BBB.SharedSeller, itemId, forGold)
        place = listedPlace(listed)
        if place ~= nil then
            place.sells, place.few = true, listed.few or nil
            return place
        end
        if out ~= nil then place, who = seenPlace(out) end
    end
    if place ~= nil then
        local _, favor, few, gone = BBB.SellerOffer(who, itemId)
        place.sells, place.at, place.favor, place.few, place.gone = true, who.at, not gone and favor or nil, few, gone
    else
        local listed = ask(BBB.SharedSellerOut, itemId, forGold)
        place = listedPlace(listed)
        if place == nil then return nil end
        place.sells, place.at, place.gone = true, listed.at, true
    end
    if place.gone then place.asks = label("TRAVEL_SOLD_OUT", "sold out") end
    return place
end

--- Whether SellerPlace would name anybody, whatever he asks, for a list that asks it of every row.
function BBB:SellerKnown(itemId)
    local met = ask(BBB.SellersMet, itemId)
    return type(met) == "table" and met[1] ~= nil or ask(BBB.SharedSells, itemId) == true
end

--- Whether LearnPlace can name a place for a recipe or a rank, asking Ferryman nothing: a
--- trainer one of the player's characters saw list it or one of the shared list (then `true, true`),
--- or a Ferryman whose Trainer answers the profession's line. A list of steps may ask it of every row;
--- LearnPlace itself, of what is selected or pressed.
function BBB:LearnPlaceOffered(professionKey, service, rankAt)
    local spell, rank = spellOf(service), id(rankAt)
    local line = (spell ~= nil or rank ~= nil) and bookLineOf(professionKey) or nil
    local seen = line ~= nil and ask(BBB.LevelingTrainersFor, line, spell, rank) or nil
    for _, entry in ipairs(type(seen) == "table" and seen or {}) do
        if type(entry) == "table" and fraction(entry.x) ~= nil and fraction(entry.y) ~= nil
            and said(entry.name) ~= nil and id(entry.uiMapID) ~= nil then
            return true, true
        end
    end
    if line ~= nil and ask(BBB.SharedTrains, line, spell, rank) == true then return true, true end
    return ferryman("Trainer") ~= nil and skillLineOf(professionKey) ~= nil
end

-- `last` is the trip Ferryman last took and `at` its frame; `later` is a trip waiting for the frame
-- after a stop.
local trips = { last = nil, at = nil, later = nil }

-- `GetTime` answers the same value all through a frame.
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

-- Ferryman applies only the last trip call of a frame, so a `Go` sent before its stop is applied
-- would replace the stop and, as the same trip again, start nothing.
local function handLater()
    local call, go = trips.later, ferryman("Go")
    trips.later = nil
    if call ~= nil and go ~= nil then hand(go, call) end
end

-- The client runs two zero-delay timers in no promised order, so this may run before Ferryman's
-- own: wait one frame more.
local function waitForStop()
    local after = clientCall("C_Timer", "After")
    if after == nil or not pcall(after, 0, handLater) then handLater() end
end

-- Until this addon stops its trip, Ferryman takes the same `Go` again for the old one. So a press
-- that repeats a finished trip stops first and hands the trip over two frames later. Never in the
-- frame of our own `Go`, nor over a trip the player started, whose `Go` Ferryman refuses.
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

--- Call only from the player's click. True where Ferryman took the trip or a repeat of it waits for
--- its stop, false where it was refused, nil where Ferryman takes no trips.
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


--- Apart from `Trainer`: a Ferryman may name a place and still take no trip.
function BBB:TravelOffered()
    return ferryman("Go") ~= nil
end

--- `form` 1 gives name, zone and distance, 2 drops the zone, 3 gives the name alone. A place with
--- no name is said by its zone, which is never dropped; before a merchant's stands that one sells it, in
--- the last form his trade alone.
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
    if place.teaches == true then
        text = BBB.FormatLabel("TRAVEL_TEACHES", "Teaches it: %s", text)
    elseif place.teaches == false then
        text = BBB.FormatLabel("TRAVEL_NEAREST", "Might teach it: %s", text)
    elseif place.sells and name ~= nil then
        text = BBB.FormatLabel("TRAVEL_SELLS", "Sold by %s", text)
    elseif place.sells then
        local lead = form <= 2 and BBB.UI.OpenOnCapital(label("TOOLTIP_MERCHANT", "a merchant sells it"))
            or label("VENDOR_COL_MERCHANT", "Merchant")
        text = lead .. BBB.JoinSeparator() .. text
    end
    return text
end

--- The same line in every form a surface may fall back to where its room runs short, the longest first
--- and at the last who or where alone. A merchant's carries `place.asks`, his price in the surface's own
--- words where nothing beside it says it, and at its longest that he had only a few and how long ago he
--- was met; `dated` where the cost over it is his price, with its age. With no place, whom to ask for a
--- trainer.
function BBB:PlaceForms(place, dated)
    if place == nil then
        return { label("TRAVEL_ASK", "Ask a city guard for a trainer"), label("TRAVEL_ASK_SHORT", "Ask a city guard") }
    end
    local whole, forms = self:PlaceWhereText(place, 1), {}
    if whole == nil then return forms end
    if not place.sells then
        for form = 1, 3 do forms[form] = self:PlaceWhereText(place, form) end
        forms[4] = said(place.name) or said(place.zone)
        return forms
    end
    local function with(text, more)
        return more ~= nil and text .. BBB.JoinSeparator() .. more or text
    end
    local name = said(place.name)
    local near = { sells = true, name = name, zone = place.zone }
    forms[1] = with(with(with(whole, place.asks), place.few and label("TRAVEL_FEW", "limited stock") or nil),
        (not dated or place.gone) and self:AgeSinceText(place.at) or nil)
    forms[2] = with(whole, place.asks)
    forms[3] = with(self:PlaceWhereText(near, 1), place.asks)
    forms[4] = with(self:PlaceWhereText(near, 3), place.asks)
    if name ~= nil then forms[5] = with(name, place.asks) end
    return forms
end

-- ── The game's own marks of trainers on the minimap ─────────────────────────

-- The one book line a class trainer teaches, whom the game marks apart from a profession's.
local POISONS_LINE = 40

-- Where each kind of mark stood last in the client's list, looked at first.
local markedAt = {}

-- Whether the list's entry `at` is the kind of mark `wanted`.
local function marksAt(filterOf, at, wanted)
    local ok, filter = pcall(filterOf, at)
    filter = ok and BBB.PlainValue(filter) or nil
    return type(filter) == "table" and field(filter, "filterID") == wanted
end

-- The list's entry that marks the profession's trainers, as its index and whether it is on; nil on a
-- client with none, and where the game's rules switch such marks off.
local function trainerMarks(professionKey)
    local enum = BBB.PlainValue(rawget(_G, "Enum"))
    local filters = type(enum) == "table" and field(enum, "MinimapTrackingFilter") or nil
    local wanted = type(filters) == "table" and field(filters,
        bookLineOf(professionKey) == POISONS_LINE and "TrainerClass" or "TrainerProfession") or nil
    local count, filterOf = clientCall("C_Minimap", "GetNumTrackingTypes"), clientCall("C_Minimap", "GetTrackingFilter")
    local isOff = clientCall("C_Minimap", "IsFilteredOut")
    if wanted == nil or count == nil or filterOf == nil or isOff == nil
        or clientCall("C_Minimap", "SetTracking") == nil then
        return nil
    end
    local rules = field(enum, "GameRule")
    local rule = type(rules) == "table" and field(rules, "IngameTrackingDisabled") or nil
    local active = clientCall("C_GameRules", "IsGameRuleActive")
    if rule ~= nil and active ~= nil then
        local ok, barred = pcall(active, rule)
        if not ok or BBB.PlainValue(barred) ~= false then return nil end
    end
    local at = markedAt[wanted]
    if at == nil or not marksAt(filterOf, at, wanted) then
        at = nil
        local okCount, n = pcall(count)
        n = okCount and id(BBB.PlainValue(n)) or 0
        for entry = 1, math.min(n, TRACKING_MAX) do
            if marksAt(filterOf, entry, wanted) then at = entry break end
        end
        markedAt[wanted] = at
    end
    if at == nil then return nil end
    local ok, off = pcall(isOff, wanted)
    off = BBB.PlainValue(off)
    if not ok or type(off) ~= "boolean" then return nil end
    return at, not off
end

--- Mark the profession's trainers on the minimap, one of the game's own minimap settings, only from
--- the player's click. Answers whether the game took it.
function BBB:MarkTrainers(professionKey)
    local at = trainerMarks(professionKey)
    local set = clientCall("C_Minimap", "SetTracking")
    return at ~= nil and set ~= nil and (pcall(set, at, true))
end

-- ── What a press can do ─────────────────────────────────────────────────────

local WAYS = {
    trip = { key = "TRAVEL_GO", fallback = "Directions" },
    pin = { key = "TRAVEL_PIN", fallback = "Map pin" },
    marks = { key = "TRAVEL_MARKS", fallback = "Show trainers" },
}

--- A press's caption for a way (WayThere's word), as the key and the English it takes.
function BBB.WayCaption(way)
    local caption = WAYS[way] or WAYS.trip
    return caption.key, caption.fallback
end

--- What a way's press says on its hover, where its caption leaves something out; else nil.
function BBB.WayHint(way)
    if way ~= "marks" then return nil end
    return label("TRAVEL_MARKS_HINT", "Show trainers on the minimap")
end

--- What a press can do about `place`, LearnPlace's or SellerPlace's answer: "trip" where Ferryman takes
--- one there, else "pin"; with no place, "marks" where the game can mark `professionKey`'s trainers on
--- the minimap and does not yet. nil where nothing can be done, as with neither, and for a merchant met
--- where the client gave no place.
function BBB:WayThere(place, professionKey)
    if place == nil and professionKey == nil or type(place) == "table" and place.x == nil then return nil end
    if place == nil then
        local at, on = trainerMarks(professionKey)
        return at ~= nil and not on and "marks" or nil
    end
    if self:TravelOffered() then return "trip" end
    return self:PinOffered() and "pin" or nil
end

-- The name of somebody of the shared list, asked of the client: at once where it has it, else `onArrive`
-- runs once it does.
local function askName(place, onArrive)
    if place ~= nil and place.shared and place.name == "" then
        place.name = said(BBB:CreatureName(place.npcID, onArrive)) or ""
    end
end

--- Put LearnPlace's or SellerPlace's answer in a surface's holder: `place`, `travel` (WayThere's word) and
--- `met`, the count of people met it was looked up at (BBB:PeopleMetSerial). Where the client names
--- somebody of the shared list only later, the place is looked up again and `held.repaint` runs, unless
--- the line says what a press did.
function BBB:HoldPlace(held, place, professionKey)
    held.place = type(place) == "table" and place or nil
    held.travel, held.met, held.marked = self:WayThere(held.place, professionKey), ask(self.PeopleMetSerial), nil
    held.heard = held.heard or function()
        local now = held.place
        if now == nil or not now.shared or now.name ~= "" or held.refused ~= nil or held.told ~= nil
            or self:CreatureName(now.npcID) == nil then
            return
        end
        held.met = nil
        if callable(held.repaint) then pcall(held.repaint) end
    end
    askName(held.place, held.heard)
end

--- Who sells `itemId` and where, for a hover, which has no press: SellerPlace's line at its longest, or
--- nil. `onArrive`, one function a surface, runs once the client names a merchant said by his zone here.
--- With `elsewhere` nil for the one whose window is open; `forGold` as in SellerPlace.
function BBB:SellerLine(itemId, onArrive, elsewhere, forGold)
    local place = self:SellerPlace(itemId, forGold)
    if place == nil or (elsewhere and place.npcID ~= nil and place.npcID == (BBB.WindowNpc())) then return nil end
    askName(place, onArrive)
    return self:PlaceForms(place)[1]
end

--- The same for beside a price in gold that somebody else asked: a merchant of the shared list who takes
--- nothing but gold.
function BBB:SellerListed(itemId, onArrive)
    local listed = ask(BBB.SharedSeller, itemId, true)
    local place = listedPlace(listed)
    if place == nil then return nil end
    place.sells, place.few = true, listed.few or nil
    askName(place, onArrive)
    return self:PlaceForms(place)[1]
end

--- Whether a holder's answer has to be looked up again, since somebody was met. Else, with nobody known, its
--- press follows the marks of `professionKey`'s trainers, which the game's own menu switches too: seen on
--- and then off again, they are offered again, and `told`, what the press had said of them, goes.
function BBB:HeldPlaceOld(held, professionKey)
    if held.met ~= ask(self.PeopleMetSerial) then return true end
    if held.place == nil and professionKey ~= nil then
        local way = self:WayThere(nil, professionKey)
        if held.told == nil or (way ~= nil and held.marked) then held.travel, held.told = way, nil end
        held.marked = way == nil
    end
    return false
end

--- Do what a press said it would (`way`, WayThere's word), only from the player's click. Answers the way
--- it stands for now, the clause it leaves in the place's stead or nil, and true where that is a refusal.
function BBB:TakeWay(way, place, professionKey)
    if way == "marks" then
        if self:MarkTrainers(professionKey) then
            return nil, label("TRAVEL_MARKED", "Trainers near you now show on the minimap")
        end
        return nil
    end
    local now = self:WayThere(place, professionKey)
    if place == nil then return now end
    if way == "trip" and now == "trip" then
        local taken = self:TravelTo(place, place.name)
        -- nil: no trip offered after all, which is no refusal.
        if taken == nil then return self:PinOffered() and "pin" or nil end
        if taken == false then return now, self:TravelRefusedText(), true end
    elseif way == "pin" then
        local pinned = self:PinPlace(place)
        if pinned == nil then return nil end
        if pinned == false then return now, self:PinRefusedText(place), true end
    end
    return now
end

local function planner()
    local read = ferryman("Planner")
    if read == nil or ferryman("SetPlanner") == nil then return nil end
    local ok, on = pcall(read)
    if not ok then return nil end
    on = BBB.PlainValue(on)
    if type(on) ~= "boolean" then return nil end
    return on
end

function BBB:TravelPlannerOffered()
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and version == "forever" and planner() ~= nil
end

function BBB:TravelPlanner() return planner() end

--- Ferryman keeps the switch. Answers whether it now reads `on`.
function BBB:SetTravelPlanner(on)
    local set = ferryman("SetPlanner")
    if set == nil or planner() == nil or type(on) ~= "boolean" then return false end
    if not pcall(set, on) then return false end
    return planner() == on
end

function BBB:TravelRefusedText()
    return label("TRAVEL_REFUSED", "Ferryman refused the trip")
end

function BBB:PinOffered()
    return clientCall("C_Map", "SetUserWaypoint") ~= nil
        and clientCall("UiMapPoint", "CreateFromCoordinates") ~= nil
end

-- Whether the game's own map is on screen.
local function mapShown()
    local map = BBB.PlainValue(rawget(_G, "WorldMapFrame"))
    if type(map) ~= "table" then return false end
    local found, isShown = pcall(index, map, "IsShown")
    if not found or not callable(isShown) then return false end
    local ok, shown = pcall(isShown, map)
    return ok and BBB.PlainValue(shown) == true
end

-- The game's map turned to `map` by the call the client keeps for addons: the game opens it itself,
-- so its frame carries nothing of ours, and it opens none in a fight. Answers whether it is up.
local function openMap(map)
    local open = clientCall("C_Map", "OpenWorldMap")
    if open == nil or BBB.ClientInCombat() then return false end
    return pcall(open, map) and mapShown()
end

--- Set the game's own map pin on `place` and have the game track it, only from the player's
--- click. It takes the place of the pin the map holds, as the game's own pin does; nothing
--- here clears one. Answers true where it was set, false where the client set none on that
--- map, nil where this client sets no pin. The game marks a tracked pin over the world only while
--- it is in range, and no call says how far that is: `show` true opens the game's map on any but the
--- player's own map, and a second answer says whether the pin is on that map or on the one opened.
function BBB:PinPlace(place, show)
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
    if made == nil then return false end
    -- The call answers whether it set the pin.
    local called, was = pcall(set, made)
    if not called or BBB.PlainValue(was) ~= true then return false end
    local track = clientCall("C_SuperTrack", "SetSuperTrackedUserWaypoint")
    if track ~= nil then pcall(track, true) end
    if show ~= true then return true end
    return true, playerMap() == place.uiMapID or openMap(place.uiMapID)
end

function BBB:PinRefusedText(place)
    if type(place) ~= "table" then return nil end
    local x, y = fraction(place.x), fraction(place.y)
    if x == nil or y == nil then return nil end
    local spot = ("%.1f, %.1f"):format(x * 100, y * 100)
    local zone = said(place.zone)
    if zone ~= nil then spot = zone .. " " .. spot end
    return BBB.FormatLabel("TRAVEL_PIN_REFUSED", "No map pin here: %s", spot)
end
