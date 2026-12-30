-- A clear needs a fresh solo entry and every required fight observed without interruption.
local _, BBB = ...
local Completion = {}
BBB.RetailCompletion = Completion

local plain, call, callAll = BBB.PlainValue, BBB.ClientCall, BBB.ClientCallAll
local frame, generation, floor, entering, run, onBoundary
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

local function notifyBoundary()
    if onBoundary then call(onBoundary) end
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
    local read, _, zone, difficulty, _, maxPlayers, _, _, map, size = callAll(rawget(_G, "GetInstanceInfo"))
    size = plain(size)
    if not read or plain(zone) ~= kind or (size ~= 0 and size ~= 1) then return end
    map, difficulty = number(map, MAX_ID), number(difficulty, MAX_ID)
    maxPlayers = number(maxPlayers, 40)
    if map and difficulty and maxPlayers then return kind, map, difficulty, maxPlayers end
end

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

local function noLockout()
    local ok, timer, extending, total, completed = callAll(rawget(_G, "GetInstanceLockTimeRemaining"))
    return ok and plain(timer) == 0 and plain(extending) == false
        and plain(total) == 0 and plain(completed) == 0
end

local function requiredFor(map)
    local byMap = plain(BBB.RetailDungeonEncounters)
    if type(byMap) ~= "table" then return end
    local entry = plain(byMap[map])
    if type(entry) ~= "table" then return end
    local set, count, isSet = {}, 0, nil
    for key, value in pairs(entry) do
        value = plain(value)
        local id
        if value == true then
            if isSet == false then return end
            isSet, id = true, number(key, MAX_ID)
        else
            if isSet == true or not number(key, 64) then return end
            isSet, id = false, number(value, MAX_ID)
        end
        if not id or set[id] or count >= 64 then return end
        set[id], count = true, count + 1
    end
    if count >= 2 then return set, count end
end

local function begin()
    local at = now()
    if not at or at <= floor then return end
    local kind, map, difficulty, maxPlayers = instance()
    if not kind then return end
    local total = progress(0)
    if total then
        run = { mode = "lockout", kind = kind, map = map, difficulty = difficulty,
            maxPlayers = maxPlayers, start = at, last = at, total = total, done = 0,
            active = {}, victories = {}, sources = {} }
        notifyBoundary()
        return
    end
    if kind == "party" and difficulty == 1 and noLockout() then
        local required, count = requiredFor(map)
        if required then
            run = { mode = "encounters", kind = kind, map = map, difficulty = difficulty,
                maxPlayers = maxPlayers, start = at, last = at, total = count, done = 0,
                required = required, active = {}, victories = {}, sources = {} }
            notifyBoundary()
        end
    end
end

local function current()
    local kind, map, difficulty, maxPlayers = instance()
    local at = now()
    if kind ~= run.kind or map ~= run.map or difficulty ~= run.difficulty
        or maxPlayers ~= run.maxPlayers or not at or at < run.last then
        return
    end
    run.last = at
    return at
end

local function validGroupSize(size)
    size = number(size, 40)
    if not size then return false end
    if size == 1 or size == run.maxPlayers then return true end
    return run.kind == "raid" and size == 10 and run.maxPlayers == 30
end

-- Area loot cannot distinguish a terminal boss from another corpse with the same creature id.
local function bosses(units, last)
    units = plain(units)
    if type(units) ~= "table" then return end
    local terminal = last and {} or nil
    local count = 0
    for index, unit in pairs(units) do
        unit = plain(unit)
        if not number(index, 64) or type(unit) ~= "table" then return end
        local id = number(unit.creatureID, MAX_ID)
        if not id then return end
        if last then
            if run.sources[id] or terminal[id] or plain(unit.remainingHealthPercent) ~= 0 then
                return
            end
            terminal[id] = true
        end
        run.sources[id] = true
        count = count + 1
    end
    if count == 0 then return end
    return terminal or true
end

local function encounter(event, at, id, _, difficulty, size, success, units)
    id = number(id, MAX_ID)
    if not id or run.finish or plain(difficulty) ~= run.difficulty or not validGroupSize(size) then
        return forget()
    end
    if run.mode == "encounters" and not run.required[id] then
        if event == "ENCOUNTER_END" and plain(success) == 1 then
            local list = plain(units)
            if type(list) == "table" then
                for _, unit in pairs(list) do
                    unit = plain(unit)
                    if type(unit) == "table" then
                        local sourceId = number(unit.creatureID, MAX_ID)
                        if sourceId then run.sources[sourceId] = true end
                    end
                end
            end
        end
        return
    end
    if run.victories[id] then return forget() end
    if event == "ENCOUNTER_START" then
        local locks = plain(rawget(_G, "C_RaidLocks"))
        local ready = run.mode == "lockout" and progress(run.done) == run.total
            or (run.mode == "encounters" and noLockout())
        if run.active[id] or not ready or type(locks) ~= "table"
            or plain(call(locks.IsEncounterComplete, run.map, id, run.difficulty)) ~= false then
            return forget()
        end
        run.active[id] = true
        return
    end
    if not run.active[id] then return forget() end
    run.active[id] = nil
    success = plain(success)
    if success == 0 then return end
    if success ~= 1 then return forget() end
    run.victories[id], run.done = true, run.done + 1
    local terminal = bosses(units, run.done == run.total)
    if not terminal then return forget() end
    if run.done == run.total then
        if next(run.active) ~= nil or at <= run.start or at - run.start > 86400 then return forget() end
        run.terminalSources, run.finish = terminal, at
    end
end

local function observe(event, a, b, ...)
    if not allowed() then return forget() end
    if event == "PLAYER_LEAVING_WORLD" then
        local hadRun = run ~= nil
        forget()
        local ok, inside, kind = callAll(rawget(_G, "IsInInstance"))
        kind = plain(kind)
        local inInstance = ok and plain(inside) == true and (kind == "party" or kind == "raid")
        if hadRun or inInstance then notifyBoundary() end
        entering = ok and plain(inside) == false and kind == "none" and solo()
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

function Completion.sync(armed, nextGeneration, nextFloor, nextOnBoundary)
    nextGeneration = number(nextGeneration, MAX_INTEGER)
    nextFloor = number(nextFloor, MAX_INTEGER)
    if plain(armed) ~= true or not nextGeneration or not nextFloor then
        forget()
        generation, floor, onBoundary = nil, nil, nil
        if frame then call(frame.UnregisterAllEvents, frame) end
    else
        if nextOnBoundary ~= nil then
            onBoundary = type(nextOnBoundary) == "function" and nextOnBoundary or nil
        end
        if generation ~= nextGeneration or floor ~= nextFloor then
            forget()
            if floor or call(listen) then
                generation, floor = nextGeneration, nextFloor
            else
                onBoundary = nil
                if frame then call(frame.UnregisterAllEvents, frame) end
            end
        end
    end
end

local function matches(source, map, difficulty)
    source = number(source, MAX_ID)
    if not source or not run or not run.finish or not run.terminalSources then return false end
    return run.terminalSources[source] == true
        and run.map == plain(map) and run.difficulty == plain(difficulty)
end

function Completion.matches(...)
    local ok, hit = pcall(matches, ...)
    return ok and hit == true
end

-- Other creatures can share the window. Only the matching source consumes the proof.
local function claim(source, map, difficulty, at)
    if not run then return end
    if not allowed() then return forget() end
    local timestamp = current()
    if not timestamp or (run.finish and timestamp - run.finish > 120) then return forget() end
    source = number(source, MAX_ID)
    if not source or not run.finish or not run.terminalSources
        or run.terminalSources[source] ~= true or run.map ~= plain(map)
        or run.difficulty ~= plain(difficulty) then return end
    at = number(at, MAX_INTEGER)
    if not at or at < run.finish or at > timestamp then return end
    local finished = run
    forget()
    -- The farm reader subtracts the duration from this loot row's timestamp to recover entry.
    local complete = finished.mode == "lockout" and progress(finished.done) == finished.total
        or (finished.mode == "encounters" and noLockout() and finished.done == finished.total)
    if complete then return number(at - finished.start, 86400) end
end

function Completion.claim(...)
    local ok, seconds = pcall(claim, ...)
    if not ok then forget() return nil end
    return seconds
end
