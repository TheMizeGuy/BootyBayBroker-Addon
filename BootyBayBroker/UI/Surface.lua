-- What the Shopping, Auctioning and Cancel scan surfaces share. They bind these names off
-- `UI.Surface` at load, so this file loads before them.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- ── Client and shell reads ──────────────────────────────────────────────────

-- false where the method is missing or raises, true for a nil answer, else the answer.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- nil where the function is missing or raises, else its first three answers.
local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third
end

-- Only the view on screen is painted and arms its press: `UI.ConfirmButton` refuses a task another
-- live button holds.
local function viewIsVisible(view)
    local container = view.container
    if type(container) ~= "table" then return true end
    if type(container.IsVisible) == "function" then
        local ok, shown = pcall(container.IsVisible, container)
        if ok then return shown and true or false end
    end
    if type(container.IsShown) == "function" then
        local ok, shown = pcall(container.IsShown, container)
        if ok then return shown and true or false end
    end
    return true
end

-- A press waiting on the game must not be re-armed, disarmed, hidden or replaced: its observation
-- window turns the attempt into an outcome.
local function inFlight(press)
    local phase = call(press, "Phase")
    return phase == "pending" or phase == "blizzard_confirm"
end

-- One of a lane's calls, from the press that makes it. An error in it goes on the list `/bbb errors`
-- opens. `calls()` answers what moves once the game has the lane's call: where that moved, only the
-- answer is lost, and the press waits for what the lane sees.
local function send(calls, method, ...)
    local before = calls()
    local ran, ok, reason, detail = pcall(BBB[method], BBB, ...)
    if ran then return ok, reason, detail end
    if type(BBB.NoteFault) == "function" then BBB.NoteFault("event", ok, "press") end
    return calls() ~= before
end

-- ── The plan's tasks this character may work ────────────────────────────────

-- Must ask the same `MatchesWorkflowScope` as the lanes, so a surface shows exactly the rows its
-- lane works. An unknown scope is refused.
local function inScope(task, kind)
    if type(task) ~= "table" or task.kind ~= kind then return false end
    if ask("MatchesWorkflowScope", task.scopeKind, task.scopeValue,
        task.scopeGameVersion) ~= true then
        return false
    end
    if task.assignedCharacter ~= nil then
        local name = ask("GetPlayerName")
        if type(name) ~= "string" or name ~= task.assignedCharacter then return false end
    end
    return true
end

local function byDisplayOrder(a, b)
    if a.displayOrder ~= b.displayOrder then
        return (a.displayOrder or 0) < (b.displayOrder or 0)
    end
    return tostring(a.taskUid) < tostring(b.taskUid)
end

-- Nothing announces a replaced plan, so each watch compares its last sighting. The status and the
-- account generation count too: an expired plan keeps its sequence, and another sign-in's plan can
-- carry the same number. Answers whether the plan moved, the sequence before, and whether the
-- sequence itself moved.
local function planWatch()
    local seenKey, seenSequence = nil, nil
    return function()
        local state = ask("WorkflowPlanState")
        local sequence, status, generation = nil, nil, nil
        if type(state) == "table" then
            sequence, status, generation = state.planSequence, state.status, state.accountGeneration
        end
        local key = tostring(status) .. ":" .. tostring(sequence) .. ":" .. tostring(generation)
        if key == seenKey then return false end
        local previous = seenSequence
        seenKey, seenSequence = key, sequence
        return true, previous, sequence ~= previous
    end
end

-- Read once per plan, so that a refresh sorts nothing. `BBB:WorkflowTasks()` hands out the plan's own
-- list and records: read them, never write to them. Answers a reader (every task of the kind, then
-- those in scope in display order) and a check to run on every refresh, true when the plan moved.
local function planTasks(kind)
    local all, scoped = nil, nil
    local moved = planWatch()
    local function read()
        if all ~= nil then return all, scoped end
        local every, mine = {}, {}
        local tasks = ask("WorkflowTasks")
        if type(tasks) == "table" then
            for _, task in ipairs(tasks) do
                if type(task) == "table" and task.kind == kind then
                    every[#every + 1] = task
                    if inScope(task, kind) then mine[#mine + 1] = task end
                end
            end
            table.sort(mine, byDisplayOrder)
        end
        all, scoped = every, mine
        return all, scoped
    end
    local function notePlanSequence()
        if not moved() then return false end
        all, scoped = nil, nil
        return true
    end
    return read, notePlanSequence
end

-- ── The refresh economy ─────────────────────────────────────────────────────

-- One repaint on the next frame per burst of events, or at once where the client has no timer.
-- Answers the scheduler and the repaint itself.
local function refreshScheduler(refresh)
    local armed = false
    local function now()
        armed = false
        return refresh()
    end
    local function schedule()
        if armed then return true end
        local timer = _G.C_Timer
        if type(timer) ~= "table" or type(timer.After) ~= "function" then
            now()
            return true
        end
        if not pcall(timer.After, 0, now) then
            now()
            return true
        end
        armed = true
        return true
    end
    return schedule, now
end

UI.Surface = {
    call = call, ask = ask, themeRow = UI.Theme.row, themeSpace = UI.Theme.space,
    viewIsVisible = viewIsVisible, inFlight = inFlight, send = send,
    inScope = inScope, byDisplayOrder = byDisplayOrder,
    planWatch = planWatch, planTasks = planTasks,
    refreshScheduler = refreshScheduler,
}
