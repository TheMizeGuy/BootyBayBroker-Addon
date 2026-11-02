-- UI/Surface.lua — the scaffold the three task surfaces share (UI/Shopping.lua,
-- UI/Auctioning.lua, UI/CancelScan.lua): which of the resident plan's tasks this
-- character may work, one kind's tasks memoized per plan, the watch on the plan's
-- sequence behind that memo, one repaint per frame for a burst of events, and the
-- pcall'd client and shell reads they each make. It builds no frame, writes no text and
-- reads no price: each surface keeps its own rendering under
-- docs/workflow-plans-design.md section 4.2. Loaded right before the first of them,
-- which bind these names off `UI.Surface` at load.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- ── Client and shell reads, each feature-detected and pcall'd ───────────────

-- One optional method call: false where the object has no such method or the call
-- raises, true for a nil answer, else the answer.
local function call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- One of the addon's own functions by name, looked up at call time: nil where it is
-- missing or raises, else its first three answers.
local function ask(name, a, b, c)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value, second, third = pcall(fn, BBB, a, b, c)
    if not ok then return nil end
    return value, second, third
end

local function themeRow(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.row) ~= "function" then return fallback end
    local ok, value = pcall(t.row, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

local function themeSpace(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.space) ~= "function" then return fallback end
    local ok, value = pcall(t.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

-- Is this view the one the player is looking at? Only that one is painted and arms its
-- press: UI.ConfirmButton refuses a task another live button holds.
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

-- Is this press waiting on the game? Such a press is never re-armed, disarmed, hidden
-- or replaced: its observation window is what turns the attempt into an outcome, and
-- the player has to be able to watch it do so.
local function inFlight(press)
    local phase = call(press, "Phase")
    return phase == "pending" or phase == "blizzard_confirm"
end

-- ── The plan's tasks this character may work ────────────────────────────────

-- Whether this character may work `task` as a task of `kind` (revalidation checks 3
-- and 3b at render), FAILING CLOSED on an unknown scope vocabulary. Read by
-- WorkflowPlan.lua's `MatchesWorkflowScope`, the predicate the choke's gate 4 and each
-- lane's own revalidation ask, so a surface presents exactly the rows its lane works: a
-- realm-faction key in its three readings (market key, data key, a spaced realm's
-- display spelling), a character key, a game version.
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

-- The plan's own display order, the task uid breaking a tie.
local function byDisplayOrder(a, b)
    if a.displayOrder ~= b.displayOrder then
        return (a.displayOrder or 0) < (b.displayOrder or 0)
    end
    return tostring(a.taskUid) < tostring(b.taskUid)
end

-- Plan replacement, watched rather than heard: nothing publishes a "plan replaced"
-- edge. Each watch keeps its own last sighting of the resident plan and answers whether
-- it moved since, with the sequence it replaced and whether the sequence itself moved.
-- A sighting is the sequence, the plan's status AND its account generation: a plan that
-- expires stays resident under its sequence while the choke answers no task of it, and
-- another sign-in's list can land under the same sequence number.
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

-- One kind's plan tasks, memoized per PLAN rather than per call: `BBB:WorkflowTasks()`
-- hands out a fresh deep copy per call, so the list is read once per plan and dropped
-- when the plan moves (planWatch). Answers the read (every task of the kind, then the
-- ones in scope in display order) and the note a surface takes of the plan on every
-- refresh, true when it moved.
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

-- ONE REPAINT PER FRAME for a burst: an event asks for one on the next frame however
-- many arrive, and a client that publishes no timer, or refuses one, repaints at once
-- rather than going quiet. Answers the scheduler and the repaint it runs, which a
-- surface may also run at once.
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
    call = call, ask = ask, themeRow = themeRow, themeSpace = themeSpace,
    viewIsVisible = viewIsVisible, inFlight = inFlight,
    inScope = inScope, byDisplayOrder = byDisplayOrder,
    planWatch = planWatch, planTasks = planTasks,
    refreshScheduler = refreshScheduler,
}
