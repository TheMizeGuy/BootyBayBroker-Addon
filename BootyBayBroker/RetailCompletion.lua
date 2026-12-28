-- A clear needs the current instance's own counter and every fight observed from a fresh entry.
local _, BBB = ...
local Completion = {}
BBB.RetailCompletion = Completion

local plain, call, callAll = BBB.PlainValue, BBB.ClientCall, BBB.ClientCallAll
local frame, generation, floor, entering, run
local MAX_INTEGER, MAX_ID = 9007199254740991, 2147483647
local EVENTS = {
    "PLAYER_LEAVING_WORLD", "PLAYER_ENTERING_WORLD", "PLAYER_LOGOUT", "PLAYER_DIFFICULTY_CHANGED",
    "GROUP_JOINED", "GROUP_LEFT", "GROUP_ROSTER_UPDATE", "INSTANCE_GROUP_SIZE_CHANGED",
    "INSTANCE_LOCK_START", "INSTANCE_LOCK_STOP", "INSTANCE_LOCK_WARNING",
    "LEGACY_LOOT_RULES_CHANGED", "UNIT_CONNECTION", "ENCOUNTER_START", "ENCOUNTER_END",
}

local function forget()
    entering, run = nil, nil
end

local function allowed()
    local check = BBB.RetailSightingsArmed
    return floor ~= nil and (check == nil or plain(call(check, BBB)) == true)
end

local function number(value, maximum)
    value = plain(value)
    if type(value) == "number" and value >= 1 and value <= maximum and value == math.floor(value) then
        return value
    end
end

local function now()
    return number(call(rawget(_G, "GetServerTime")), MAX_INTEGER)
end

local function solo()
    return plain(call(rawget(_G, "GetNumGroupMembers"))) == 0
end

local function instance()
    local ok, inside, kind = callAll(rawget(_G, "IsInInstance"))
    kind = plain(kind)
    if not ok or plain(inside) ~= true or (kind ~= "raid" and kind ~= "party") or not solo() then return end
    local loot = plain(rawget(_G, "C_Loot"))
    if type(loot) ~= "table" or plain(call(loot.IsLegacyLootModeEnabled)) ~= true then return end
    local read, _, zone, difficulty, _, _, _, _, map, size = callAll(rawget(_G, "GetInstanceInfo"))
    size = plain(size)
    if not read or plain(zone) ~= kind or (size ~= 0 and size ~= 1) then return end
    map, difficulty = number(map, MAX_ID), number(difficulty, MAX_ID)
    if map and difficulty then return kind, map, difficulty end
end

-- The encounter journal alone cannot show that this copy was fresh or all its bosses died here.
local function progress(done)
    local ok, timer, extending, total, completed = callAll(rawget(_G, "GetInstanceLockTimeRemaining"))
    total = number(total, 64)
    if not ok or plain(timer) ~= 0 or plain(extending) ~= false or not total or total < 2
        or plain(completed) ~= done then return end
    local count = 0
    local encounter = rawget(_G, "GetInstanceLockTimeRemainingEncounter")
    for i = 1, total do
        local read, _, _, killed, ineligible = callAll(encounter, i)
        killed = plain(killed)
        if not read or type(killed) ~= "boolean" or (not killed and plain(ineligible) ~= false) then return end
        if killed then count = count + 1 end
    end
    if count == done then return total end
end

local function begin()
    local at = now()
    if not at or at <= floor then return end
    local kind, map, difficulty = instance()
    if not kind then return end
    local total = progress(0)
    if total then
        run = { kind = kind, map = map, difficulty = difficulty, start = at, last = at,
            total = total, done = 0, victories = {}, sources = {} }
    end
end

local function current()
    local kind, map, difficulty = instance()
    local at = now()
    if kind ~= run.kind or map ~= run.map or difficulty ~= run.difficulty or not at or at < run.last then
        return
    end
    run.last = at
    return at
end

-- Area loot cannot distinguish a terminal boss from another corpse with the same creature id.
local function bosses(units, last)
    units = plain(units)
    if type(units) ~= "table" then return end
    local id
    for index, unit in pairs(units) do
        unit = plain(unit)
        if not number(index, 64) or type(unit) ~= "table" then return end
        id = number(unit.creatureID, MAX_ID)
        if not id then return end
        if last and (plain(index) ~= 1 or run.sources[id] or plain(unit.remainingHealthPercent) ~= 0) then
            return
        end
        run.sources[id] = true
    end
    return id
end

local function encounter(event, at, id, _, difficulty, size, success, units)
    id = number(id, MAX_ID)
    if not id or run.finish or run.victories[id] or plain(difficulty) ~= run.difficulty or plain(size) ~= 1 then
        return forget()
    end
    if event == "ENCOUNTER_START" then
        local locks = plain(rawget(_G, "C_RaidLocks"))
        if run.fighting or progress(run.done) ~= run.total or type(locks) ~= "table"
            or plain(call(locks.IsEncounterComplete, run.map, id, run.difficulty)) ~= false then
            return forget()
        end
        run.fighting = id
        return
    end
    if id ~= run.fighting then return forget() end
    run.fighting = nil
    success = plain(success)
    if success == 0 then return end
    if success ~= 1 then return forget() end
    run.victories[id], run.done = true, run.done + 1
    local source = bosses(units, run.done == run.total)
    if not source then return forget() end
    if run.done == run.total then
        if at <= run.start or at - run.start > 86400 then return forget() end
        run.source, run.finish = source, at
    end
end

local function observe(event, a, b, ...)
    if not allowed() then return forget() end
    if event == "PLAYER_LEAVING_WORLD" then
        forget()
        local ok, inside, kind = callAll(rawget(_G, "IsInInstance"))
        entering = ok and plain(inside) == false and plain(kind) == "none" and solo()
    elseif event == "PLAYER_ENTERING_WORLD" then
        local outside = entering
        forget()
        if outside and plain(a) == false and plain(b) == false then begin() end
    elseif event == "GROUP_ROSTER_UPDATE" or event == "INSTANCE_GROUP_SIZE_CHANGED" then
        if (entering and not solo()) or (run and not current()) then forget() end
    elseif event == "LEGACY_LOOT_RULES_CHANGED" then
        if plain(a) ~= true then forget() end
    elseif event == "UNIT_CONNECTION" then
        if not plain(a) or plain(a) == "player" then forget() end
    elseif event == "ENCOUNTER_START" or event == "ENCOUNTER_END" then
        if not run then return forget() end
        local at = current()
        if not at then return forget() end
        encounter(event, at, a, b, ...)
    else
        forget()
    end
end

local function dispatch(_, event, ...)
    if not pcall(observe, event, ...) then forget() end
end

local function listen()
    if not frame then
        frame = plain(call(rawget(_G, "CreateFrame"), "Frame"))
        if not frame then return end
        frame:SetScript("OnEvent", dispatch)
    end
    for _, event in ipairs(EVENTS) do
        frame:RegisterEvent(event)
        if plain(frame:IsEventRegistered(event)) ~= true then return end
    end
    return true
end

function Completion.sync(armed, nextGeneration, nextFloor)
    nextGeneration = number(nextGeneration, MAX_INTEGER)
    nextFloor = number(nextFloor, MAX_INTEGER)
    if plain(armed) ~= true or not nextGeneration or not nextFloor then
        forget()
        generation, floor = nil, nil
        if frame then call(frame.UnregisterAllEvents, frame) end
    elseif generation ~= nextGeneration or floor ~= nextFloor then
        forget()
        if floor or call(listen) then
            generation, floor = nextGeneration, nextFloor
        elseif frame then
            call(frame.UnregisterAllEvents, frame)
        end
    end
end

-- Other creatures can share the window. Only the matching source consumes the proof.
local function claim(source, map, difficulty, at)
    if not run then return end
    if not allowed() then return forget() end
    local timestamp = current()
    if not timestamp or (run.finish and timestamp - run.finish > 120) then return forget() end
    if not run.finish or run.source ~= plain(source) or run.map ~= plain(map)
        or run.difficulty ~= plain(difficulty) then return end
    at = number(at, MAX_INTEGER)
    if not at or at < run.finish or at > timestamp then return end
    local finished = run
    forget()
    -- The farm reader subtracts the duration from this loot row's timestamp to recover entry.
    if progress(finished.done) == finished.total then return number(at - finished.start, 86400) end
end

function Completion.claim(...)
    local ok, seconds = pcall(claim, ...)
    if not ok then forget() return nil end
    return seconds
end
