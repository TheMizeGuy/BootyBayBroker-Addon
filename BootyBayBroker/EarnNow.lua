-- EarnNow.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): what the character playing
-- can earn now, for the Dashboard's To do card (UI/DashboardTodo.lua): what its bags bring at the
-- auction house, its best craft and the best farm that fits it. Each is its own page's answer and
-- they are never set against each other. The card asks for a read each time it comes up; the read
-- takes a few milliseconds a frame, and its answers stand for the session until the next one is
-- whole or a price behind them may no longer be shown. This file reads no price.

local _, BBB = ...

-- MS: the most of a frame one turn takes; WORK: the units it does instead where the client's own
-- clock stands still or is missing.
local N = { MS = 4, WORK = 60, PARTS = { "bags", "craft", "farm" } }

local function callable(value) return type(value) == "function" end

local function clock()
    local read = rawget(_G, "debugprofilestop")
    if not callable(read) then return nil end
    local ok, ms = pcall(read)
    ms = ok and BBB.PlainValue(ms) or nil
    return type(ms) == "number" and ms == ms and ms or nil
end

-- Whether this frame's turn of `job` is spent. Another addon may start the shared clock again, so one
-- that went back ends the turn.
function N.spent(job)
    local now = job.t0 ~= nil and clock() or nil
    if now ~= nil and now ~= job.t0 then return now < job.t0 or now - job.t0 >= N.MS end
    return job.work >= N.WORK
end

-- One unit of a part's work, called by the part itself: its coroutine waits for the next frame here.
function N.turn()
    local job = N.job
    job.work = job.work + 1
    if N.spent(job) then coroutine.yield() end
end

function N.bags()
    return callable(BBB.BagsForAuction) and BBB:BagsForAuction(N.turn) or nil
end

function N.craft()
    return callable(BBB.CraftOverviewFirst) and BBB:CraftOverviewFirst(N.turn) or nil
end

-- The farm page ranks in turns of its own, each a frame's. None is ranked with farms off in Settings.
function N.farm()
    if not callable(BBB.FarmsPageOffered) or not callable(BBB.FarmsFirstJob)
        or not BBB:FarmsPageOffered() or not BBB:FarmsOn() then
        return nil
    end
    coroutine.yield()
    local job = BBB:FarmsFirstJob()
    while true do
        local state, out = BBB:FarmsJobTurn(job)
        if state == "done" then return out.row ~= nil and out or nil end
        if state ~= "more" then return nil end
        coroutine.yield()
    end
end

-- Whether any price may be shown now, and when the first of the open sources ends (nil for none).
local function open()
    if not BBB.IN_GAME_PRICE_DELIVERY_ENABLED or not callable(BBB.PriceSurfaceExpiresAt) then return false end
    local ok, ends, _, any = pcall(BBB.PriceSurfaceExpiresAt, BBB)
    return ok and any == true, ok and tonumber(ends) or nil
end

local function over(ends)
    if ends == nil then return false end
    local ok, now = pcall(BBB.ServerNow, BBB)
    return not ok or type(now) ~= "number" or now >= ends
end

function N.finish(job)
    N.job = nil
    local priced, ends = open()
    -- A source that closed under the read may be behind any part of it.
    if priced and not over(job.ends) then N.answers, N.ends = job.answers, ends or job.ends end
    if job.done ~= nil then job.done() end
end

function N.arm(job)
    return BBB.ClientAfter(0, function()
        if N.job == job then N.step(job) end
    end)
end

-- One frame's turn. A part that raises is said to the client's error handler and has no answer; it
-- costs the others nothing. With no timer to wait on, the read goes on to its end at once.
function N.step(job)
    repeat
        job.t0, job.work = clock(), 0
        repeat
            local part = N.PARTS[job.at]
            if part == nil then return N.finish(job) end
            job.co = job.co or coroutine.create(N[part])
            local ok, answer = coroutine.resume(job.co)
            local waits = ok and coroutine.status(job.co) ~= "dead"
            if not waits then
                if not ok then BBB.ClientFault(answer) end
                job.answers[part] = ok and answer or false
                job.co, job.at = nil, job.at + 1
            end
        until waits or N.spent(job)
    until N.arm(job)
end

--- What the last read answered: `{ bags, craft, farm }`, each as its page gives it
--- (BBB:BagsForAuction, BBB:CraftOverviewFirst, the farm job's `{ row, stamp }`) or false for none; nil
--- before the first read and once a price behind them may no longer be shown. Then whether a read is
--- on its way.
function BBB:EarnNow()
    if N.answers ~= nil and (not open() or over(N.ends)) then N.answers, N.ends = nil, nil end
    return N.answers, N.job ~= nil
end

--- Start a read, or take over the one on its way: `done()` runs once, after its last part. With
--- `again` false only where nothing is held or a price source moved since. Answers whether one is on
--- its way: never in a fight, nor while nothing may be priced.
function BBB:EarnNowRead(done, again)
    if N.job ~= nil and not N.moved then
        N.job.done = done
        return true
    end
    local held = self:EarnNow()
    if again == false and held ~= nil and not N.moved then return false end
    local priced, ends = open()
    if not priced or BBB.ClientInCombat() then return false end
    N.moved = nil
    N.job = { answers = {}, at = 1, ends = ends, done = done }
    local job = N.job
    if not N.arm(job) then N.step(job) end
    return N.job ~= nil
end

--- The read on its way is dropped: the card went out of sight. What was held stands.
function BBB:EarnNowStop()
    N.job = nil
end

for _, listen in ipairs({ "RegisterPriceSourcesListener", "RegisterScanSnapshotListener" }) do
    if callable(BBB[listen]) then pcall(BBB[listen], BBB, function() N.moved = true end) end
end
