-- CreatureNames.lua — WoW Forever only: what the client calls a creature, by its number, in the
-- player's language. The Farm routes page (FarmsView.lua) asks for the creatures of a kill area and
-- FerrymanLink.lua for a trainer or merchant of the shared list, both of which the delivered
-- documents know by number alone. The name is read off the tooltip data the client gives for a
-- creature link made up here: it carries no realm and no spawn, so it stands for no creature in the
-- world and nothing is read about one. Names are kept in session memory alone, and nothing runs at
-- load, at login or on an event; a timer only asks again for a name not sent yet.
local _, BBB = ...

-- Off, no creature is asked for and a kill area goes by its zone and its main drop.
if BBB.CREATURE_NAMES_ENABLED == nil then BBB.CREATURE_NAMES_ENABLED = true end

-- A name the client does not hold it has to fetch, so a miss is asked for again AGAIN[1] seconds
-- after it and AGAIN[2] after that, and then rests REST seconds. Where none of MUTE creatures was
-- named the whole client rests as long, since a slow moment looks the same; the second time it
-- answers no such link, and is asked no more this session.
local C = { ID_MAX = 2 ^ 31 - 1, NAME_BYTES = 80, AGAIN = { 0.5, 1.5 }, REST = 60, MUTE = 12, RESTS = 2,
    LINK = "unit:Creature-0-0-0-0-%.0f-0000000000" }

-- The names held, by creature; who waits for each one asked for (a set of functions); when one
-- was given up; how many were while none was named, how often that came to MUTE and when last; the
-- creatures one frame asked for, which are asked for again together.
local S = { names = {}, waiting = {}, missed = {}, misses = 0, rests = 0, rested = nil, any = false, batch = nil }

local function callable(v) return type(v) == "function" end

local function index(t, key) return t[key] end

local function field(t, key)
    if type(t) ~= "table" then return nil end
    local ok, value = pcall(index, t, key)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

local function clock()
    local now = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetTime")))
    return type(now) == "number" and now == now and now or nil
end

-- The client's call, or nil where it has none or none may be made.
local function lookup()
    if BBB.CREATURE_NAMES_ENABLED ~= true then return nil end
    local get = field(BBB.PlainValue(rawget(_G, "C_TooltipInfo")), "GetHyperlink")
    return callable(get) and get or nil
end

-- The word the client gives a unit it cannot name is no name.
local function unknown(text)
    return text == "Unknown" or text == BBB.PlainValue(rawget(_G, "UNKNOWNOBJECT"))
        or text == BBB.PlainValue(rawget(_G, "UNKNOWN"))
end

-- The first line of a creature's tooltip is its name.
local function read(id)
    local data = BBB.PlainValue(BBB.ClientCall(lookup(), C.LINK:format(id)))
    local text = field(field(field(data, "lines"), 1), "leftText")
    if type(text) ~= "string" then return nil end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    text = BBB.SafeEcho(text, C.NAME_BYTES):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" or unknown(text) then return nil end
    return text
end

local function keep(id, name)
    S.names[id], S.missed[id], S.any = name, nil, true
end

local function giveUp(ids)
    local now = clock()
    for id in pairs(ids) do
        S.waiting[id], S.missed[id] = nil, now or 0
        S.misses = S.misses + 1
    end
    if not S.any and S.misses >= C.MUTE then
        S.misses, S.rests, S.rested = 0, S.rests + 1, now
    end
end

-- Whether the client is left alone now: it has named no creature yet and rests, or has rested enough.
local function quiet()
    if S.any or S.rests == 0 then return false end
    local now = clock()
    return S.rests >= C.RESTS or now == nil or S.rested == nil or now - S.rested < C.REST
end

-- The creatures of `batch` still unnamed asked for again, those who wait told once each.
local function look(batch, try)
    if S.batch == batch then S.batch = nil end
    local told = {}
    for id in pairs(batch.ids) do
        local name = read(id)
        if name ~= nil then
            keep(id, name)
            for fn in pairs(S.waiting[id] or {}) do told[fn] = true end
            S.waiting[id], batch.ids[id] = nil, nil
        end
    end
    if next(batch.ids) ~= nil then
        local again = C.AGAIN[try + 1]
        if again == nil or not BBB.ClientAfter(again, function() look(batch, try + 1) end) then
            giveUp(batch.ids)
        end
    end
    for fn in pairs(told) do pcall(fn) end
end

local function wait(id, onArrive)
    if S.waiting[id] == nil then
        local now, batch = clock(), S.batch
        if batch == nil or now == nil or batch.at ~= now then
            batch = { at = now, ids = {} }
            if not BBB.ClientAfter(C.AGAIN[1], function() look(batch, 1) end) then
                return giveUp({ [id] = true })
            end
            S.batch = batch
        end
        S.waiting[id], batch.ids[id] = {}, true
    end
    S.waiting[id][onArrive] = true
end

--- What the client calls creature `id` in the player's language, or nil where it has not said.
--- With `onArrive` a miss is asked of the client, at once and twice more, and `onArrive()` runs
--- once the name comes; without it only a name already held is answered and nothing is asked.
--- `onArrive` should be one stable function per surface: it keys who waits, so a repaint asking
--- again adds nothing.
function BBB:CreatureName(id, onArrive)
    id = BBB.PlainValue(id)
    if type(id) ~= "number" or id < 1 or id > C.ID_MAX or id % 1 ~= 0 then return nil end
    local name = S.names[id]
    if name ~= nil or not callable(onArrive) then return name end
    if S.waiting[id] == nil then
        if lookup() == nil or quiet() then return nil end
        local now, since = clock(), S.missed[id]
        if since ~= nil and (now == nil or now - since < C.REST) then return nil end
        name = read(id)
        if name ~= nil then
            keep(id, name)
            return name
        end
    end
    wait(id, onArrive)
    return nil
end
