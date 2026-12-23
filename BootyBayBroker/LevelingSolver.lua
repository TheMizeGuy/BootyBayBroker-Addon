-- LevelingSolver.lua — the arithmetic of the profession leveling route: from a skill to a
-- target, which recipe to craft at each skill point so the route's objective is the
-- lowest, with the expected spread of its cost. Pure: everything it knows arrives in one
-- instance table and everything it answers is one route table; no game call, no stored
-- state, no price reader. It never raises on bad input: what it cannot use it names in
-- `dropped`.
--
-- The model (one skill point at a time, crafts per point 1/chance, convex item costs over
-- buy, sell, held stock and its own price, fees and one-offs paid once) and the answer's
-- shape are the solver specification's; addon/tests/tools/leveling_reference holds an
-- independent reference that the suite holds this file to.
--
-- The objective is the expected net cost (the money: spend plus fees less what leftovers
-- recoup), plus every craft's `effort` (a recipe's own price for one craft, side crafts
-- included), plus the surplus: what a vendor pays for a point's product beyond everything
-- that went into it, for the units still left at the end. What went into a product is what
-- its point was charged and the cost of the made units it drew, which they carry from the
-- points that made them. So a product pays for what it took to make, through every earlier
-- point that fed it, and no more, and a craft that comes out ahead is never worth making for
-- its own sake. An instance's `keep` is the share of the surplus that still counts (the
-- objective adds the rest of it): at none, recipes whose products pay for themselves tie
-- at their effort; a small share tells them apart by what they pay back. Every choice is
-- made by the objective; every money figure the route reports (net, spend, fees, recoup,
-- the steps' costs, the spread) is the money's.
--
-- How a route is found: the walk (`walk`; `measure` where the search asks only what it comes
-- to) is the judge of every candidate, in skill order with made units first, then held
-- units, then the acquisition rule (`newSourcing`).
-- Candidates come from a surrogate where each item has one internal price: an exact
-- dynamic programme over spans (each span paying its fee) whose recipes are then reused
-- fee-free, a local search over which fee recipes and one-offs are open (drop, add,
-- swap), a price coupling for held stock and for items the route both makes and uses,
-- which on short routes takes turns with the open search, and a final local search judged
-- by the walk itself (boundaries, span recipes, single points, a maker opened for one
-- point; on short routes also relocations of held-stock points and compound steps over the
-- open state). A second search, inside a share of the first's work, starts again from routes
-- that bring a maker and a recipe using its product in together, which no single change does.
-- On short routes a last pass gives runs of points across steps to one recipe.
-- An instance with few enough assignments has every one walked instead.
--
-- A side craft gives points (spec § 19): every cast at s, a maker's on the way included, gives
-- a point with its own chance there, so a point's crafts n solve p * n + (its side casts'
-- chances) = 1, the made and held units drawn first giving none, and the acquisition weighs
-- a maker's points at the point value of the point's recipe (`pointValue`). A cooldown
-- recipe (`cooldown`) is never a point's recipe or a maker; one "ready" may be cast once
-- before the first point where that walk's objective is below the route's (`cooldownOf`).
-- Given `instance.tidy` (shares of the objective per change, per change removing a tentative
-- recipe, and in all), a last phase trades those few copper for fewer steps: it merges a
-- step into a neighbour, splits it between both, or rejoins two uses of one recipe, each
-- change judged by the walk, and reports `route.tidied`. Without it the route is the
-- best found, unchanged.
--
-- A solve can be paused: `instance.tick(work)` is called at safe points, never more than
-- TICK_WORK plus one walk apart, and the caller may yield a coroutine inside it; all
-- state lives in the solve's own tables, so solves interleaved that way do not touch each
-- other. `instance.workCap` (else WORK_CAP) stops the search; the best route found by then
-- is answered, walked exactly, with `route.capped`. The tidy pass and the answer's own walks
-- come after it, inside their own caps.
local _, BBB = ...

local floor, abs, sqrt, huge, log = math.floor, math.abs, math.sqrt, math.huge, math.log
local sort, concat = table.sort, table.concat
local type, pairs, ipairs, tostring = type, pairs, ipairs, tostring

local MAX_MAKER_DEPTH = 4
local MAKER_BUDGET = 200000
-- More skill points than any profession has: beyond it the instance is not one.
local MAX_POINTS = 1000
local Z90 = 1.2815515655446004
local REL = 1e-9
local ROUND_NUDGE = 1e-12
-- Work caps, counted in recipe-at-skill evaluations: each bounds one phase so the whole
-- solve stays bounded on the largest profession.
local LS_ROUNDS = 400
local COUPLING_SWEEPS = 2
-- Rounds of the open search and the coupling taking turns once a coupled price has moved.
local SETTLE_ROUNDS = 4
local BISECTIONS = 12
local POLISH_SWEEPS = 4
local POLISH_WORK = 1500000
-- How far above "no gain" the order-free estimate of a move touching held, made or
-- maker-sourced items may be and the walk still judge it, as a share of the route's
-- objective.
local SCREEN_SLACK = 0.002
-- Up to this many points the final search walks every single-point move and every
-- exchange of two points instead of screening them.
local FINE_POINTS = 48
-- The compound steps on such routes: rounds, single-point sweeps after each step, and
-- their work cap.
local KICK_ROUNDS = 4
local KICK_SWEEPS = 3
local KICK_WORK = 60000
-- The windows pass on such routes: its rounds, and its work cap, the walk-judged search it
-- runs after each round's change included.
local WINDOW_ROUNDS, WINDOW_WORK = 8, 60000
-- Up to this many walked points, every assignment is walked and the best is the route. It
-- covers every golden case the reference answers by walking every assignment, so on those
-- the two agree by construction, not by the search's reach.
local EXACT_WORK = 120000
-- The spread's runs, and their cap in walked points.
local SPREAD_RUNS = 2048
local SPREAD_WORK = 60000
local SEED_MODULUS = 2147483647
-- The tidy pass's walks: it adds at most this many times the route's points to the work.
local TIDY_WALKS = 1000
-- How far the tidy pass moves a boundary to rebalance held stock after removing a step.
local TIDY_SHIFT = 2
-- How many steps either side of a removed step its paired change may touch.
local TIDY_REACH = 4
-- Work between two calls of `instance.tick`, past which the next safe point calls it.
local TICK_WORK = 500
-- The search's work when the instance names no cap of its own.
local WORK_CAP = 2500000
-- Points between the saved states of a walk that the search's candidates resume from.
local CHECKPOINT = 16
-- The second search's work: this share of what the first search spent and the answer's spread
-- runs will, at most SECOND_WORK; half of it at most on the price probes and three quarters on
-- them and the pairs. Prices a probe tries for each item.
local SECOND_SHARE = 0.85
local SECOND_WORK = 150000
local PROBE_STEPS = 5

-- ── Small helpers ───────────────────────────────────────────────────────────

-- A number that is neither infinite nor none: one of those less itself is none.
local function isNum(x)
    return type(x) == "number" and x - x == 0
end

local function isInt(x)
    return type(x) == "number" and x % 1 == 0
end

local function tolOf(a, b)
    local m = abs(a)
    local n = abs(b)
    if n > m then m = n end
    if m < 1 then m = 1 end
    return REL * m
end

-- Comparisons that treat values a rounding error apart as equal, so a tie the exact
-- arithmetic would call a tie breaks by the stated rule rather than by noise.
local function lessThan(a, b)
    return a < b - tolOf(a, b)
end

local function lessEq(a, b)
    return a <= b + tolOf(a, b)
end

-- Half up, once, on the copper totals; the nudge keeps a sum that should land on an exact
-- half from falling a rounding error short of it.
local function roundCopper(x)
    local m = abs(x)
    if m < 1 then m = 1 end
    return floor(x + 0.5 + ROUND_NUDGE * m)
end

local function ceilOf(x)
    local f = floor(x)
    if f < x then return f + 1 end
    return f
end

local function keyLess(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta == "number" end
    return a < b
end

local function idLess(a, b)
    local ta, tb = type(a), type(b)
    if ta == "number" and tb == "number" then return a < b end
    if ta ~= tb then return ta == "number" end
    return tostring(a) < tostring(b)
end

-- A safe point: the caller's tick, once TICK_WORK has passed since the last, counting with
-- `work` what it leaves out (walks that fail, the sourcing's lookups, candidates' keys). Never
-- called from a sort comparator, so the caller may yield inside it.
local function pace(P)
    local tick = P.tick
    if tick and P.work + P.lost >= P.nextTick then
        P.nextTick = P.work + P.lost + TICK_WORK
        tick(P.work)
    end
end

-- Whether the search has reached its cap; once it has, every phase returns what it holds.
local function stopped(P)
    if P.work >= P.cap then
        P.capped = true
        return true
    end
    return false
end

-- The search's own work budgets count a walk resumed from a saved state as the whole walk
-- it stands for, so resuming changes which candidates are tried by nothing.
local function searchWork(P)
    return P.work + P.skipped - P.extra
end

-- ── The chance of a point from one craft ───────────────────────────────────

local function chance(s, yellow, grey, boost)
    if not isNum(s) or not isNum(yellow) or not isNum(grey) then return 0 end
    if not isNum(boost) or boost < 0 then boost = 0 end
    if grey <= 0 or s >= grey then return 0 end
    if s < yellow then return 1 end
    local p = (grey - s) / (grey - yellow) + boost
    if p > 1 then return 1 end
    return p
end

-- The same for a recipe `prepare` has read.
local function chanceAt(rec, s, boost)
    local yellow, grey = rec.yellow, rec.grey
    if grey <= 0 or s >= grey then return 0 end
    if s < yellow then return 1 end
    local p = (grey - s) / (grey - yellow) + boost
    if p > 1 then return 1 end
    return p
end

-- A usable recipe's crafts at each point of its window, worked out when first asked for: one route's walk
-- reads few recipes'.
local function craftsOf(P, rec)
    local inv = rec.inv
    if not inv then
        inv = {}
        for s = rec.lo, rec.hi - 1 do inv[s - rec.lo + 1] = 1 / chanceAt(rec, s, P.boost) end
        rec.inv = inv
    end
    return inv
end

-- ── 2.1 Windows: normalise the instance ────────────────────────────────────

local KNOWN_FIELDS = {
    id = true, yellow = true, grey = true, from = true, fee = true, needs = true,
    reagents = true, output = true, effort = true, bars = true, cooldown = true,
}
-- Newton's steps a point's crafts may take, and how near its point they stop.
local NEWTON_STEPS, NEWTON_TOL = 16, 1e-12
-- Rounds of the point value's iteration.
local VALUE_ROUNDS = 8

local NONE = {}

local function pairOf(g)
    if type(g) ~= "table" then return nil end
    local item, qty = g[1], g[2]
    if item == nil then item, qty = g.item, g.qty end
    if not (isInt(item) and item > 0 and isNum(qty) and qty >= 1) then return nil end
    return item, qty
end

-- One recipe as the solver reads it, or nil when a number in it cannot be used.
local function readRecipe(raw, idCount, oneOffs)
    local id = raw.id
    if idCount[id] ~= 1 then return nil end
    local yellow, grey, from = raw.yellow, raw.grey, raw.from
    if not (isInt(yellow) and isInt(grey) and isInt(from)) then return nil end
    if yellow < 0 or grey < 0 or from < 0 or yellow > grey then return nil end
    local fee = raw.fee
    if fee == nil then fee = 0 end
    if not isNum(fee) or fee < 0 then return nil end
    local effort = raw.effort
    if effort == nil then effort = 0 end
    if not isNum(effort) or effort < 0 then return nil end
    local needs = NONE
    if raw.needs ~= nil then
        if type(raw.needs) ~= "table" then return nil end
        needs = {}
        local seen = {}
        for _, key in ipairs(raw.needs) do
            if oneOffs[key] == nil then return nil end
            if not seen[key] then
                seen[key] = true
                needs[#needs + 1] = key
            end
        end
        sort(needs, keyLess)
    end
    local reagents = {}
    if raw.reagents ~= nil then
        if type(raw.reagents) ~= "table" then return nil end
        -- By item, one entry each: a recipe's few reagents go in place as they are read.
        local count = 0
        for _, g in ipairs(raw.reagents) do
            local item, qty = pairOf(g)
            if not item then return nil end
            local at = count
            while at > 0 and reagents[at].item > item do at = at - 1 end
            if at > 0 and reagents[at].item == item then
                reagents[at].qty = reagents[at].qty + qty
            else
                for i = count, at + 1, -1 do reagents[i + 1] = reagents[i] end
                reagents[at + 1] = { item = item, qty = qty }
                count = count + 1
            end
        end
    end
    local output
    if raw.output ~= nil then
        local item, qty = pairOf(raw.output)
        if not item then return nil end
        output = { item = item, qty = qty }
    end
    -- Skills where the recipe may not serve a point, as ranges from one skill up to, not
    -- including, another; it still makes its product for other points there.
    local bars
    if raw.bars ~= nil then
        if type(raw.bars) ~= "table" then return nil end
        bars = {}
        for _, b in ipairs(raw.bars) do
            local a, z = type(b) == "table" and b[1] or nil, type(b) == "table" and b[2] or nil
            if not (isInt(a) and isInt(z)) or a >= z then return nil end
            bars[#bars + 1] = { a, z }
        end
    end
    -- A cooldown recipe: "ready" may be cast once at the skill, any other value never.
    local cooldown = raw.cooldown
    if cooldown ~= nil and type(cooldown) ~= "string" then return nil end
    -- The fields `prepare` fills are named here, so the table is made once at its full size.
    local rec = {
        id = id, yellow = yellow, grey = grey, from = from, fee = fee, effort = effort, needs = needs,
        reagents = reagents, output = output, raw = raw,
        index = 0, vend = 0, lo = 0, hi = 0, klo = 0, khi = 0, ui = 0, usable = false, pointy = false,
    }
    if bars then rec.bars = bars end
    if cooldown then rec.cooldown = cooldown end
    return rec
end

-- Whether some maker on a chain from `item` (at most four makers deep) can give a point at a
-- skill from `lo` up to, not including, `hi`: one learned there and below its grey there.
local function pointMakers(P, item, path, depth, lo, hi)
    if depth >= MAX_MAKER_DEPTH then return false end
    local makers = P.makersOf[item]
    if not makers then return false end
    for i = 1, #makers do
        local m = makers[i]
        if not path[m] then
            if m.grey > lo and m.from < hi then return true end
            path[m] = true
            local found = false
            for j = 1, #m.reagents do
                if pointMakers(P, m.reagents[j].item, path, depth + 1, lo, hi) then
                    found = true
                    break
                end
            end
            path[m] = nil
            if found then return true end
        end
    end
    return false
end

-- Whether an item has some source along a chain of makers `path` (a set, the point
-- recipe included) that is `depth` makers deep: bought, held, or made.
local function sourceable(P, item, path, depth)
    local it = P.items[item]
    if it and (it.buy or it.have > 0) then return true end
    if depth >= MAX_MAKER_DEPTH then return false end
    local makers = P.makersOf[item]
    if not makers then return false end
    for i = 1, #makers do
        local m = makers[i]
        if not path[m] then
            path[m] = true
            local ok = true
            for j = 1, #m.reagents do
                if not sourceable(P, m.reagents[j].item, path, depth + 1) then
                    ok = false
                    break
                end
            end
            path[m] = nil
            if ok then return true end
        end
    end
    return false
end

local function prepare(instance)
    if type(instance) ~= "table" then return nil, "instance" end
    local skill, target = instance.skill, instance.target
    if not isInt(skill) or skill < 0 then return nil, "skill" end
    if not isInt(target) then return nil, "target" end
    if target < skill then target = skill end
    if target - skill > MAX_POINTS then return nil, "target" end
    local boost = instance.boost
    if not isNum(boost) or boost < 0 then boost = 0 end
    -- The share of the surplus that still counts for the route.
    local keep = instance.keep
    if type(keep) ~= "number" or keep ~= keep or keep < 0 then
        keep = 0
    elseif keep > 1 then
        keep = 1
    end
    local cap = instance.workCap
    if not (isNum(cap) and cap > 0) then cap = WORK_CAP end
    local P = {
        skill = skill, target = target, boost = boost, keep = keep, lose = 1 - keep,
        N = target - skill, work = 0, skipped = 0, lost = 0, extra = 0,
        items = {}, oneOffs = {}, recipes = {}, byId = {}, makersOf = {}, dropped = {},
        consumers = {}, producers = {}, cap = cap, nextTick = TICK_WORK, searchEnd = huge,
        tick = type(instance.tick) == "function" and instance.tick or nil,
    }
    if type(instance.items) == "table" then
        for id, raw in pairs(instance.items) do
            if isInt(id) and id > 0 and type(raw) == "table" then
                local buy = raw.buy
                if not (isNum(buy) and buy >= 0) then buy = nil end
                local sell = raw.sell
                if not (isNum(sell) and sell >= 0) then sell = 0 end
                local have = raw.have
                if not (isNum(have) and have > 0) then have = 0 end
                if buy and sell > buy then sell = buy end
                local own = raw.own
                if not (isNum(own) and own >= 0) then own = sell end
                if own < sell then own = sell end
                if buy and own > buy then own = buy end
                -- Units the bags hold toward the route's own purchases (the page's `kept`): they
                -- stand in for purchases alone, never for a making.
                local kept = raw.kept
                if not (isNum(kept) and kept > 0) then kept = 0 end
                P.items[id] = { buy = buy, sell = sell, have = have, own = own, kept = kept }
            end
        end
    end
    if type(instance.oneOffs) == "table" then
        for key, raw in pairs(instance.oneOffs) do
            local okKey = type(key) == "string" or isNum(key)
            if okKey and type(raw) == "table" and isNum(raw.fee) and raw.fee >= 0 then
                P.oneOffs[key] = { key = key, fee = raw.fee }
            end
        end
    end
    local raws, idCount = {}, {}
    if type(instance.recipes) == "table" then
        for _, raw in ipairs(instance.recipes) do
            if type(raw) == "table" then
                raws[#raws + 1] = raw
                if isNum(raw.id) then idCount[raw.id] = (idCount[raw.id] or 0) + 1 end
            end
        end
    end
    for i = 1, #raws do
        local rec = readRecipe(raws[i], idCount, P.oneOffs)
        if rec then
            P.recipes[#P.recipes + 1] = rec
        else
            P.dropped[#P.dropped + 1] = { recipe = raws[i].id, why = "bad_data" }
        end
    end
    -- By id: the ids sort as numbers, without a call a comparison.
    local ids = {}
    for i = 1, #P.recipes do
        ids[i] = P.recipes[i].id
        P.byId[ids[i]] = P.recipes[i]
    end
    sort(ids)
    local itemSet = {}
    for i = 1, #ids do
        local rec = P.byId[ids[i]]
        P.recipes[i] = rec
        rec.index = i
        for j = 1, #rec.reagents do
            local item = rec.reagents[j].item
            itemSet[item] = true
            local list = P.consumers[item]
            if not list then
                list = {}
                P.consumers[item] = list
            end
            list[#list + 1] = rec
        end
        if rec.output then
            local item = rec.output.item
            local it = P.items[item]
            -- What a vendor pays for one craft's product.
            if it then rec.vend = rec.output.qty * it.sell end
            itemSet[item] = true
        end
        if rec.output and rec.cooldown == nil then
            local item = rec.output.item
            local list = P.makersOf[item]
            if not list then
                list = {}
                P.makersOf[item] = list
            end
            list[#list + 1] = rec
            P.producers[item] = list
        end
    end
    local heldItems, keptItems = {}, {}
    for id, it in pairs(P.items) do
        itemSet[id] = true
        if it.have > 0 then heldItems[#heldItems + 1] = id end
        if it.kept > 0 then keptItems[#keptItems + 1] = id end
    end
    sort(heldItems)
    sort(keptItems)
    P.heldItems, P.keptItems = heldItems, keptItems
    local order = {}
    for id in pairs(itemSet) do order[#order + 1] = id end
    sort(order)
    P.itemOrder = order
    -- Each recipe's window and the points it can serve.
    local usable = {}
    for i = 1, #P.recipes do
        local rec = P.recipes[i]
        P.lost = P.lost + #rec.reagents
        pace(P)
        rec.lo = rec.from > skill and rec.from or skill
        rec.hi = rec.grey < target and rec.grey or target
        -- The window's barred points, by their place in it; a window barred throughout serves none.
        local barred, nBarred = nil, 0
        for _, b in ipairs(rec.bars or NONE) do
            for s = b[1] > rec.lo and b[1] or rec.lo, (b[2] < rec.hi and b[2] or rec.hi) - 1 do
                barred = barred or {}
                if not barred[s - rec.lo + 1] then barred[s - rec.lo + 1], nBarred = true, nBarred + 1 end
            end
        end
        if barred then rec.barred, P.barred = barred, true end
        local serves = rec.cooldown == nil and rec.grey > 0 and rec.lo < rec.hi and nBarred < rec.hi - rec.lo
        local missing
        for j = 1, #rec.reagents do
            local item = rec.reagents[j].item
            local it = P.items[item]
            if not (it and (it.buy or it.have > 0)) and not sourceable(P, item, { [rec] = true }, 0) then
                missing = item
                break
            end
        end
        if rec.cooldown ~= nil then
            -- Cast once at the skill or never; it serves no point and makes for none.
            if rec.cooldown == "ready" and not missing and rec.from <= skill and skill < rec.grey
                and skill < target and not (barred and barred[1] and rec.lo == skill) then
                rec.p0 = chanceAt(rec, skill, boost)
                P.castable = P.castable or {}
                P.castable[#P.castable + 1] = rec
            end
        elseif missing then
            P.dropped[#P.dropped + 1] = { recipe = rec.id, why = "no_price", item = missing }
        elseif serves then
            rec.usable = true
            rec.klo = rec.lo - skill + 1
            rec.khi = rec.hi - skill
            usable[#usable + 1] = rec
            rec.ui = #usable
        else
            local out = rec.output and P.consumers[rec.output.item]
            local needed = false
            if out then
                for j = 1, #out do
                    if out[j] ~= rec then
                        needed = true
                        break
                    end
                end
            end
            if not needed then P.dropped[#P.dropped + 1] = { recipe = rec.id, why = "never_usable" } end
        end
    end
    P.usable = usable
    -- Where no maker can give a point over the skills a recipe is cast at, its points are
    -- walked as they always were: no point value, no probe.
    for i = 1, #P.recipes do
        local rec = P.recipes[i]
        local pointy = false
        local lo, hi = rec.lo or skill, rec.hi or target
        if rec.cooldown ~= nil then lo, hi = skill, skill + 1 end
        if (rec.usable or rec.p0) and lo < hi then
            for j = 1, #rec.reagents do
                local item = rec.reagents[j].item
                if P.makersOf[item] and pointMakers(P, item, { [rec] = true }, 0, lo, hi) then
                    pointy = true
                    break
                end
            end
        end
        rec.pointy = pointy
        if pointy and rec.usable then P.pointy = true end
    end
    local makerList = {}
    for i = 1, #P.recipes do
        local rec = P.recipes[i]
        if rec.output and P.consumers[rec.output.item] then
            makerList[#makerList + 1] = rec
            rec.feeds = true
        end
    end
    P.makerList, P.rules, P.ruleCount = makerList, {}, 0
    -- Items only ever bought (nothing makes them and the bags have none, kept ones included): the
    -- walk charges them as `take` would, without asking where a unit comes from.
    -- A cooldown recipe's product is made though nothing else makes it: never plain.
    local outputs = {}
    for i = 1, #P.recipes do
        local out = P.recipes[i].output
        if out then outputs[out.item] = true end
    end
    local plain = {}
    for id, it in pairs(P.items) do
        if it.buy and it.have == 0 and it.kept == 0 and not P.makersOf[id] and not outputs[id] then
            plain[id] = it.buy
        end
    end
    P.plain = plain
    sort(P.dropped, function(a, b) return idLess(a.recipe, b.recipe) end)
    return P
end

-- The recipes that may serve each point, by id: what the search chooses from. A walk of a given route
-- never asks.
local function optionsOf(P)
    local options, count = {}, {}
    for k = 1, P.N do options[k], count[k] = {}, 0 end
    for i = 1, #P.usable do
        local rec = P.usable[i]
        for k = rec.klo, rec.khi do
            local n = count[k] + 1
            options[k][n], count[k] = rec, n
        end
    end
    P.options = options
end

-- ── 2.2 Acquisition: buy, or make through a maker ─────────────────────────
-- A unit no made or held stock covers comes from the cheaper of buying and the cheapest
-- open maker (the static unit cost: reagents at their own acquisition and the maker's
-- effort, stock ignored); with no buy price and no open maker, the cheapest closed maker,
-- whose fee and one-offs are then paid. Ties go to buying, then to the lower recipe id.
-- `isOpen(m)` says whether a maker's fee and one-offs are already paid. The rule answers
-- the kind, the unit cost, the maker, the money in that unit cost (it less the effort), and
-- the money of a unit the maker it would choose makes, whichever kind it answers.

local function inPath(path, m)
    for i = 1, #path do
        if path[i] == m then return true end
    end
    return false
end

local function pathKey(path)
    local key = ""
    for i = 1, #path do key = key .. path[i].index .. "," end
    return key
end

local function newSourcing(P, isOpen, pointless)
    local memo = {}
    -- A guard against a pathological web of makers, far past any profession's: once spent,
    -- this rule considers no more makers and the work stays bounded.
    local spent = 0
    local boost = P.boost
    -- With no recipe a maker could give a point to, the rule is the one before points.
    local anyPoints = P.pointy or P.castable ~= nil
    -- One acquisition at point value `lam`: buying, or the open maker of the least value (its
    -- unit cost less lam times the points one unit of it gives), else the closed one; `cache`
    -- is the one for that value. Answers kind, unit, maker, money, made, pts, value. A round of
    -- the point value (`round`) is bounded by its own chain and spends none of the guard, so
    -- every walk of one rule sees the same makers.
    local choose
    choose = function(item, s, path, lam, cache, round)
        local it = P.items[item]
        local buy = it and it.buy
        local makers = P.makersOf[item]
        if not makers then
            if buy then return "buy", buy, nil, buy, nil, 0, buy end
            return nil
        end
        local byItem = cache[item]
        if not byItem then
            byItem = {}
            cache[item] = byItem
        end
        local slot = byItem[s]
        if not slot then
            slot = {}
            byItem[s] = slot
        end
        local key = #path == 1 and path[1].index or pathKey(path)
        local hit = slot[key]
        if hit then
            if not hit[1] then return nil end
            return hit[1], hit[2], hit[3], hit[4], hit[5], hit[6], hit[7]
        end
        local open, openVal, openUnit, openMoney, openPts
        local closed, closedVal, closedUnit, closedMoney, closedPts
        if #path - 1 < MAX_MAKER_DEPTH and (round or spent < MAKER_BUDGET) then
            for i = 1, #makers do
                local m = makers[i]
                if m.from <= s and not inPath(path, m) then
                    if not round then spent = spent + 1 end
                    P.lost = P.lost + #m.reagents
                    pace(P)
                    path[#path + 1] = m
                    local sum, paid, pts, ok = 0, 0, 0, true
                    for j = 1, #m.reagents do
                        local g = m.reagents[j]
                        local kind, unit, _, money, _, gp = choose(g.item, s, path, lam, cache, round)
                        if not kind then
                            ok = false
                            break
                        end
                        sum = sum + g.qty * unit
                        paid = paid + g.qty * money
                        pts = pts + g.qty * gp
                    end
                    path[#path] = nil
                    if ok then
                        local q = m.output.qty
                        local unit = (sum + m.effort) / q
                        local mPts = pts
                        if anyPoints and m.grey > s then mPts = mPts + chanceAt(m, s, boost) end
                        if mPts ~= 0 then mPts = mPts / q end
                        local val = unit
                        if lam ~= 0 then val = unit - lam * mPts end
                        if isOpen(m) then
                            if not open or lessThan(val, openVal) then
                                open, openVal, openUnit, openMoney, openPts = m, val, unit, paid / q, mPts
                            end
                        elseif not closed or lessThan(val, closedVal) then
                            closed, closedVal, closedUnit, closedMoney, closedPts = m, val, unit, paid / q, mPts
                        end
                    end
                end
            end
        end
        local kind, unit, maker, money, pts, val = false, nil, nil, nil, 0, nil
        if buy and (not open or lessEq(buy, openVal)) then
            kind, unit, money, val = "buy", buy, buy, buy
        elseif open then
            kind, unit, maker, money, pts, val = "make", openUnit, open, openMoney, openPts, openVal
        elseif closed then
            kind, unit, maker, money, pts, val = "make", closedUnit, closed, closedMoney, closedPts, closedVal
        end
        local made = openMoney or closedMoney
        slot[key] = { kind, unit, maker, money, made, pts, val }
        if not kind then return nil end
        return kind, unit, maker, money, made, pts, val
    end
    -- The point value of a point's recipe at s: from 0, the cost per point of one craft at the
    -- values the last round chose (its effort and reagents, less what a vendor pays for its
    -- product), until it stops falling, never below 0.
    local values = {}
    local function pointValue(rec, s)
        -- A cooldown recipe's one cast: its points past the first serve only the points after it.
        if pointless or not rec or not rec.pointy or (rec.cooldown ~= nil and P.N <= 1) then return 0 end
        local byRec = values[rec]
        if not byRec then
            byRec = {}
            values[rec] = byRec
        end
        local lam = byRec[s]
        if lam then return lam end
        lam = 0
        local path = { rec }
        for round = 1, VALUE_ROUNDS do
            local scratch = {}
            local cost, pts, ok = rec.effort - rec.vend, chanceAt(rec, s, boost), true
            for j = 1, #rec.reagents do
                local g = rec.reagents[j]
                local it = P.items[g.item]
                if it and it.have > 0 then
                    -- What the bags hold goes first: at what using it gives up, with no point.
                    cost = cost + g.qty * it.own
                else
                    local kind, unit, _, _, _, gp = choose(g.item, s, path, lam, scratch, true)
                    if not kind then
                        ok = false
                        break
                    end
                    cost = cost + g.qty * unit
                    pts = pts + g.qty * gp
                end
            end
            if not ok or pts <= 0 then break end
            local nextLam = cost / pts
            if nextLam < 0 then nextLam = 0 end
            if round > 1 and not lessThan(nextLam, lam) then break end
            lam = nextLam
        end
        byRec[s] = lam
        return lam
    end
    local decide = function(item, s, path)
        local lam = pointValue(path[1], s)
        return choose(item, s, path, lam, memo)
    end
    return decide
end

-- The walk's open makers: used for points (the fee is paid anyway), or free of fee with
-- every one-off free or paid by the point recipes.
local function routeOpen(P, assign, cd)
    local used, paid = {}, {}
    for k = 1, P.N do
        local rec = assign[k]
        if rec and not used[rec] then
            used[rec] = true
            for j = 1, #rec.needs do paid[rec.needs[j]] = true end
        end
    end
    if cd then
        for j = 1, #cd.needs do paid[cd.needs[j]] = true end
    end
    return function(m)
        if used[m] then return true end
        if m.fee ~= 0 then return false end
        for j = 1, #m.needs do
            local key = m.needs[j]
            if not paid[key] and P.oneOffs[key].fee ~= 0 then return false end
        end
        return true
    end
end

-- The makers a walk's assignment opens: those with a fee, or a one-off that has one. The others are open
-- on any walk.
local function askedOpen(P)
    local ask = P.ask
    if ask then return ask end
    ask = {}
    for i = 1, #P.makerList do
        local m = P.makerList[i]
        local free = m.fee == 0
        for j = 1, #m.needs do free = free and P.oneOffs[m.needs[j]].fee == 0 end
        if not free then ask[#ask + 1] = m end
    end
    P.ask = ask
    return ask
end

-- The walk's acquisition rule depends on the assignment only through which makers are
-- open, so walks that agree on that share one rule, its memo and what `newPass` keeps by it.
local function ruleOf(P, assign, cd)
    local ask, key, isOpen = askedOpen(P), "", nil
    if #ask > 0 then
        isOpen = routeOpen(P, assign, cd)
        local flags = {}
        for i = 1, #ask do flags[i] = isOpen(ask[i]) and "1" or "0" end
        key = concat(flags)
    end
    local rule = P.rules[key]
    if not rule then
        if P.ruleCount >= 16 then P.rules, P.ruleCount = {}, 0 end
        rule = { key = key, decide = newSourcing(P, isOpen or routeOpen(P, assign, cd)) }
        P.rules[key] = rule
        P.ruleCount = P.ruleCount + 1
    end
    return rule
end

-- ── 2.7 Evaluation: the walk, in skill order ───────────────────────────────

local function statOf(W, item)
    local st = W.stats[item]
    if not st then
        st = { consumed = 0, made = 0, fromStock = 0, bought = 0, spent = 0, variance = 0, boughtVar = 0 }
        W.stats[item] = st
    end
    return st
end

-- A recipe's first use, for a point or as a maker: its fee and the one-offs it needs, each paid once.
local function useRecipe(W, rec, s)
    if not W.firstUse[rec] then
        W.firstUse[rec] = s
        W.fees = W.fees + rec.fee
        if W.detail then W.useOrder[#W.useOrder + 1] = rec end
        local oneOffs = W.P.oneOffs
        for j = 1, #rec.needs do
            local key = rec.needs[j]
            if not W.oneOffUse[key] then
                W.oneOffUse[key] = s
                if W.detail then W.oneOffOrder[#W.oneOffOrder + 1] = key end
                W.fees = W.fees + oneOffs[key].fee
            end
        end
    end
end

-- The units a point's crafts draw from outside the route's own making, per craft: what is
-- bought, or drawn from held stock, at the margin of each draw. A made unit drawn from the
-- route's stock adds none; a side-crafted one carries its share down to its maker's reagents.
local function addMargin(W, item, q)
    local coef = W.coef
    local c = coef[item]
    if c == nil then
        W.coefItems[#W.coefItems + 1] = item
        c = 0
    end
    coef[item] = c + q
end

-- Made units are drawn oldest first, so what is left at the end, and recouped, is the
-- latest made: each point keeps what its own leftover units recoup.
local function drawMade(W, item, u)
    local queue = W.queue[item]
    if not queue then return end
    local i = queue.head
    while u > 0 and i <= queue.last do
        local e = queue[i]
        if e[2] > u then
            e[2] = e[2] - u
            u = 0
        else
            u = u - e[2]
            e[2] = 0
            i = i + 1
        end
    end
    queue.head = i
end

-- What a point did for an item, for the page's whole casts: the units it drew from stock,
-- bought, or made, by maker id.
local function noteAcq(W, item, kind, u, maker)
    local acq = W.pointAcq[W.cur]
    if not acq then
        acq = {}
        W.pointAcq[W.cur] = acq
    end
    local a = acq[item]
    if not a then
        a = { stock = 0, buy = 0, make = 0 }
        acq[item] = a
    end
    a[kind] = a[kind] + u
    if maker then
        a.makers = a.makers or {}
        a.makers[maker] = (a.makers[maker] or 0) + u
    end
end

local take
take = function(W, item, d, s, path, q)
    local st = W.detail and statOf(W, item)
    if st then st.consumed = st.consumed + d end
    local made = W.made
    local m = made[item]
    if m and m > 0 then
        local u = m < d and m or d
        made[item] = m - u
        -- The made stock is one pool: a unit that leaves takes its share of the stock's cost
        -- to the point drawing it, and its share of the surplus with it.
        local stays = (m - u) / m
        local cost = W.cost[item]
        if cost then
            W.carried = W.carried + cost * (u / m)
            W.cost[item] = cost * stays
        end
        local over = W.surplus[item]
        if over then W.surplus[item] = over * stays end
        if st then
            drawMade(W, item, u)
            noteAcq(W, item, "stock", u)
        end
        d = d - u
        if d == 0 then return true end
    end
    -- Held units go first, as the route spends the bags first: a unit held gives no point.
    local held = W.held
    local h = held[item]
    if h and h > 0 then
        local u = h < d and h or d
        held[item] = h - u
        local c = u * W.P.items[item].own
        W.spend = W.spend + c
        W.charge = W.charge + c
        if st then
            st.fromStock = st.fromStock + u
            st.spent = st.spent + c
            noteAcq(W, item, "stock", u)
        end
        d = d - u
        if d == 0 then
            if st then addMargin(W, item, q) end
            return true
        end
    end
    local kind, unit, maker, money = W.decide(item, s, path)
    if not kind then
        W.failItem = item
        return false
    end
    if kind == "buy" then
        -- Units kept for the route's purchases stand in for them first, at what using one gives up,
        -- as a held unit; written as the point's purchase, so the page's play takes them where the
        -- walk bought, as it takes the mail.
        local kp = W.kept[item]
        local fromKept = 0
        if kp and kp > 0 then
            fromKept = kp < d and kp or d
            W.kept[item] = kp - fromKept
            local c = fromKept * W.P.items[item].own
            W.spend = W.spend + c
            W.charge = W.charge + c
            if st then
                st.fromStock = st.fromStock + fromKept
                st.fromKept = (st.fromKept or 0) + fromKept
                st.spent = st.spent + c
                noteAcq(W, item, "buy", fromKept)
            end
            d = d - fromKept
        end
        if d > 0 or fromKept == 0 then
            local c = d * unit
            W.spend = W.spend + c
            W.charge = W.charge + c
            if st then
                st.bought = st.bought + d
                st.spent = st.spent + c
                st.lastUnit = unit
                addMargin(W, item, q)
                noteAcq(W, item, "buy", d)
            end
            return true
        end
        if st then
            st.lastUnit = unit
            addMargin(W, item, q)
        end
        return true
    end
    local n = d / maker.output.qty
    useRecipe(W, maker, s)
    W.sideCrafts = W.sideCrafts + n
    -- Only a cooldown cast's own side casts are counted here; a point's are solved for.
    if W.cd and maker.grey > s then W.sidePoints = W.sidePoints + n * chanceAt(maker, s, W.P.boost) end
    W.effort = W.effort + n * maker.effort
    if st then
        W.curEffort = W.curEffort + n * maker.effort
        st.made = st.made + d
        st.lastUnit = money
        noteAcq(W, item, "make", d, maker.id)
        local key = maker.index .. ":" .. item
        local mk = W.makes[key]
        if not mk then
            mk = { recipe = maker, item = item, crafts = 0, atSkill = s }
            W.makes[key] = mk
            W.makeOrder[#W.makeOrder + 1] = mk
        end
        mk.crafts = mk.crafts + n
    end
    path[#path + 1] = maker
    local ok = true
    for j = 1, #maker.reagents do
        local g = maker.reagents[j]
        if not take(W, g.item, g.qty * n, s, path, st and q * g.qty / maker.output.qty) then
            ok = false
            break
        end
    end
    path[#path] = nil
    if ok and st then
        -- After the makers of its own reagents: the order to make them in.
        local list = W.pointMakes[W.cur]
        if not list then
            list = {}
            W.pointMakes[W.cur] = list
        end
        list[#list + 1] = { maker, item, n }
    end
    return ok
end

-- What d units (dd per craft of the point) would give in side points, and their slope (added
-- to W.slope), as `take` would source them, the stock this probe drew aside (`W.usedM`,
-- `W.usedH`); a draw from stock sets `W.kinked`.
local sideProbe
sideProbe = function(W, item, d, dd, s, path)
    -- An item nothing makes gives no point whichever way it comes.
    if not W.P.makersOf[item] then return 0 end
    local kind, _, maker, _, _, pts = W.decide(item, s, path)
    local gives = kind == "make" and pts > 0
    -- The stock this probe drew, made first and then held, kept only once a draw is made. A
    -- draw the stock covers keeps its slope aside: where a later draw of the item runs past the
    -- stock, less of the first would have left more for it, so the slope is the later one's.
    local usedM, usedH = W.usedM, W.usedH
    local m = (W.made[item] or 0) - (usedM and usedM[item] or 0)
    local h = (W.held[item] or 0) - (usedH and usedH[item] or 0)
    if m < 0 then m = 0 end
    if h < 0 then h = 0 end
    if m > 0 or h > 0 then
        if gives then W.kinked = true end
        usedM, usedH = usedM or {}, usedH or {}
        W.usedM, W.usedH = usedM, usedH
        local absorbed = W.absorbed or {}
        W.absorbed = absorbed
        if d <= m + h then
            local fromMade = d < m and d or m
            usedM[item] = (usedM[item] or 0) + fromMade
            usedH[item] = (usedH[item] or 0) + (d - fromMade)
            absorbed[item] = (absorbed[item] or 0) + dd
            return 0
        end
        usedM[item] = (usedM[item] or 0) + m
        usedH[item] = (usedH[item] or 0) + h
        d = d - m - h
        dd = dd + (absorbed[item] or 0)
        absorbed[item] = 0
    end
    if not gives then return 0 end
    local qo = maker.output.qty
    local n, dn = d / qo, dd / qo
    local p = chanceAt(maker, s, W.P.boost)
    local got = n * p
    W.slope = W.slope + dn * p
    path[#path + 1] = maker
    for j = 1, #maker.reagents do
        local g = maker.reagents[j]
        got = got + sideProbe(W, g.item, g.qty * n, g.qty * dn, s, path)
    end
    path[#path] = nil
    return got
end

-- The expected crafts of a point's recipe at s for `t` of its point: n with
-- p * n + side(n) = t, by Newton's steps down from t / p on the slope below each step; and
-- whether that is not the plain t / p. With no stock drawn on the way the side points are
-- linear in n and one step lands.
-- The side points n crafts of a point's recipe at s would give, from the walk's stock.
local function sidePoints(W, rec, s, n)
    W.usedM, W.usedH, W.absorbed, W.slope, W.kinked = nil, nil, nil, 0, false
    local side, path = 0, { rec }
    for j = 1, #rec.reagents do
        local g = rec.reagents[j]
        side = side + sideProbe(W, g.item, g.qty * n, g.qty, s, path)
    end
    W.P.lost = W.P.lost + #rec.reagents
    return side
end

local function solveCrafts(W, rec, s, inv, t)
    if t == 1 and not rec.pointy then return inv, false end
    local p = chanceAt(rec, s, W.P.boost)
    local n = t == 1 and inv or t / p
    if not rec.pointy or t == 0 then return n, false end
    for iter = 1, NEWTON_STEPS do
        local side = sidePoints(W, rec, s, n)
        if iter == 1 and side == 0 then return n, false end
        local diff = p * n + side - t
        if abs(diff) <= NEWTON_TOL then break end
        n = n - diff / (p + W.slope)
        if n < 0 then n = 0 end
        if not W.kinked then break end
    end
    return n, true
end

-- Whether the walk only ever buys a recipe's reagents: nothing makes one and none is in the bags.
local function onlyBought(P, rec)
    local bought = rec.bought
    if bought == nil then
        bought = true
        for j = 1, #rec.reagents do
            if not P.plain[rec.reagents[j].item] then bought = false end
        end
        rec.bought = bought
    end
    return bought
end

-- A point's product, or the cast's, into the made stock: `units` of it, from k, that cost the point `cost`.
local function stockProduct(P, W, rec, k, units, crafts, cost)
    local item = rec.output.item
    W.made[item] = (W.made[item] or 0) + units
    -- Its units carry their cost on only where a recipe can draw them.
    if P.consumers[item] then W.cost[item] = (W.cost[item] or 0) + cost end
    local over = rec.vend * crafts - cost
    if over > 0 then W.surplus[item] = (W.surplus[item] or 0) + over end
    if W.detail then
        local st = W.stats[item] or statOf(W, item)
        st.made = st.made + units
        local queue = W.queue[item]
        if not queue then
            queue = { head = 1, last = 0 }
            W.queue[item] = queue
        end
        queue.last = queue.last + 1
        queue[queue.last] = { k, units }
    end
end

-- Walks an assignment (assign[k] is the recipe for point skill + k - 1, or false for a gap) with the
-- expected crafts per point, after the cooldown recipe `cd`'s cast where one is given. Returns the walk
-- state, or nil, "infeasible", detail. Given `detail` it keeps the record `finish` reads. The search's
-- walks are `measure`'s, which is this arithmetic without the record.
--
-- Beside the money (`net`) it keeps the two other terms of the objective (`obj`): the effort
-- of every craft, and per made item the surplus its points put in, each what a vendor would
-- pay for the point's units beyond the point's cost. A point's cost is what it was charged
-- and what the made units it drew cost the points that made them: a made stock carries its
-- cost with its units, so a chain of recipes is paid for by its last product as a whole.
local function walk(P, assign, detail, cd)
    pace(P)
    local W = {
        P = P, spend = 0, fees = 0, effort = 0, charge = 0, carried = 0, pointCrafts = 0, sideCrafts = 0, points = 0,
        sidePoints = 0, curEffort = 0, cur = 0, detail = detail, decide = ruleOf(P, assign, cd).decide, cd = cd,
        made = {}, held = {}, kept = {}, firstUse = {}, oneOffUse = {}, cost = {}, surplus = {},
    }
    for i = 1, #P.heldItems do
        local id = P.heldItems[i]
        W.held[id] = P.items[id].have
    end
    for i = 1, #P.keptItems do
        local id = P.keptItems[i]
        W.kept[id] = P.items[id].kept
    end
    if detail then
        W.useOrder, W.oneOffOrder, W.stats, W.makes, W.makeOrder = {}, {}, {}, {}, {}
        W.pointCharge, W.pointRecoup, W.pointMakes, W.queue, W.pointAcq = {}, {}, {}, {}, {}
        W.coef, W.coefItems, W.pointEffort, W.pointX, W.pointT = {}, {}, {}, {}, {}
    end
    local skill, plain, stats, firstUse = P.skill, P.plain, W.stats, W.firstUse
    local pointX, pointAcq, pointCharge, pointEffort = W.pointX, W.pointAcq, W.pointCharge, W.pointEffort
    local path = {}
    local walked, points, pointCrafts, carry = 0, 0, 0, 0
    -- The cooldown recipe's one cast, before the first point: its chance and its side casts'
    -- go towards that point, and its product into the made stock as a point's does.
    if cd then
        useRecipe(W, cd, skill)
        pointCrafts = 1
        W.effort = W.effort + cd.effort
        W.curEffort = cd.effort
        path[1] = cd
        for j = 1, #cd.reagents do
            local g = cd.reagents[j]
            if not take(W, g.item, g.qty, skill, path, g.qty) then
                return nil, "infeasible", { recipe = cd.id, skill = skill, item = W.failItem, why = "no_source" }
            end
        end
        if cd.output then stockProduct(P, W, cd, 0, cd.output.qty, 1, W.charge + W.carried) end
        if detail then
            pointCharge[0], pointEffort[0] = W.charge, W.curEffort
            W.coef, W.coefItems = {}, {}
        end
        -- The cast's points serve the points from the first on, a whole one at a time.
        carry = cd.p0 + W.sidePoints
    end
    local last, crafts, off, bought
    for k = 1, P.N do
        local rec = assign[k]
        local t = 1
        if carry > 0 then
            if carry >= 1 then
                t, carry = 0, carry - 1
            else
                t, carry = 1 - carry, 0
            end
            if detail then W.pointT[k] = t end
            if t == 0 then
                points = points + 1
                rec = nil
            elseif not rec then
                return nil, "infeasible", { recipe = cd.id, skill = skill, why = "cooldown" }
            end
        end
        if rec then
            if rec ~= last then
                last, crafts, off = rec, craftsOf(P, rec), rec.klo - 1
                bought = detail and onlyBought(P, rec)
            end
            local s, x = skill + k - 1, k - off
            local inv = crafts[x]
            if not inv or inv == huge or (rec.barred and rec.barred[x]) then
                P.lost = P.lost + walked
                return nil, "infeasible", { recipe = rec.id, skill = s, why = "never_usable" }
            end
            -- A point no side cast or cast shares is walked as it always was.
            local scaled, p = false, nil
            if rec.pointy or t ~= 1 then
                inv, scaled = solveCrafts(W, rec, s, inv, t)
                scaled = scaled or t ~= 1
                p = scaled and chanceAt(rec, s, P.boost) or nil
            end
            walked, points = walked + 1, points + 1
            if not firstUse[rec] then useRecipe(W, rec, s) end
            pointCrafts = pointCrafts + inv
            local reagents, effort, charge = rec.reagents, inv * rec.effort, 0
            W.effort = W.effort + effort
            -- The spread of the point's crafts: its draw's, scaled with them.
            local spread = detail and (scaled and inv * inv * (1 - p) or inv * inv - inv)
            if bought then
                -- As `take` buys, without asking where a unit comes from.
                local spend = W.spend
                local acq = #reagents > 0 and {} or nil
                for j = 1, #reagents do
                    local g = reagents[j]
                    local item, d = g.item, g.qty * inv
                    local unit, st = plain[item], stats[item] or statOf(W, item)
                    local c, v = d * unit, g.qty * g.qty * spread
                    spend, charge = spend + c, charge + c
                    st.consumed, st.bought, st.spent, st.lastUnit = st.consumed + d, st.bought + d, st.spent + c, unit
                    st.variance, st.boughtVar = st.variance + v, st.boughtVar + v
                    acq[item] = { stock = 0, buy = d, make = 0 }
                end
                W.spend, pointAcq[k] = spend, acq
                if rec.output then stockProduct(P, W, rec, k, rec.output.qty * inv, inv, charge) end
            else
                W.charge, W.carried, W.curEffort, W.cur = 0, 0, effort, k
                path[1] = rec
                for j = 1, #reagents do
                    local g = reagents[j]
                    local unit = not detail and plain[g.item]
                    if unit then
                        local c = g.qty * inv * unit
                        W.spend = W.spend + c
                        W.charge = W.charge + c
                    elseif not take(W, g.item, g.qty * inv, s, path, g.qty) then
                        P.lost = P.lost + walked
                        pace(P)
                        return nil, "infeasible", { recipe = rec.id, skill = s, item = W.failItem, why = "no_source" }
                    end
                    if detail then
                        local st = stats[g.item]
                        st.variance = st.variance + g.qty * g.qty * spread
                    end
                end
                charge, effort = W.charge, W.curEffort
                -- The point's cost: what it was charged and what the made units it drew
                -- brought with them.
                if rec.output then stockProduct(P, W, rec, k, rec.output.qty * inv, inv, charge + W.carried) end
                if detail then
                    local coef, items = W.coef, W.coefItems
                    for i = #items, 1, -1 do
                        local item = items[i]
                        local c, st = coef[item], stats[item]
                        st.boughtVar = st.boughtVar + c * c * spread
                        coef[item], items[i] = nil, nil
                    end
                end
            end
            if detail then pointX[k], pointCharge[k], pointEffort[k] = inv, charge, effort end
        end
    end
    P.work = P.work + walked
    W.points, W.pointCrafts = points, pointCrafts
    local recoup, surplus = 0, 0
    local order = P.itemOrder
    for i = 1, #order do
        local item = order[i]
        local m = W.made[item]
        if m and m > 0 then
            local it = P.items[item]
            if it then
                recoup = recoup + m * it.sell
                local over = W.surplus[item]
                if over then surplus = surplus + over end
                local queue = detail and W.queue[item]
                if queue then
                    for q = queue.head, queue.last do
                        local e = queue[q]
                        if e[2] > 0 then W.pointRecoup[e[1]] = (W.pointRecoup[e[1]] or 0) + e[2] * it.sell end
                    end
                end
            end
        end
    end
    W.recoup = recoup
    W.net = W.spend + W.fees - recoup
    W.left = surplus
    W.obj = W.net + W.effort + P.lose * surplus
    pace(P)
    return W
end

-- ── The walk without its record ─────────────────────────────────────────────
-- The search asks a walk for its objective and its points alone. `measure` answers them by the sums
-- `walk` makes, in the same order, so to the same bit: units in stock stand in slots, what a point
-- adds while nothing it could draw is in stock is worked out once (its row), and a walk near an
-- earlier one starts from a state that one saved.

-- The slots a recipe's points could draw from, their reagents' makers' reagents among them; false
-- where there are none. A point's own reagent that is only ever bought draws nothing.
local function reachOf(P, rec)
    local list, seen, visited, level = {}, {}, { [rec] = true }, { rec }
    for depth = 0, MAX_MAKER_DEPTH do
        local below = {}
        for i = 1, #level do
            local parts = level[i].reagents
            for j = 1, #parts do
                local g, makers = parts[j], P.makersOf[parts[j].item]
                if g.slot and not seen[g.slot] and (depth > 0 or not g.unit) then
                    seen[g.slot] = true
                    list[#list + 1] = g.slot
                end
                for m = 1, makers and #makers or 0 do
                    if not visited[makers[m]] then
                        visited[makers[m]] = true
                        below[#below + 1] = makers[m]
                    end
                end
            end
        end
        level = below
    end
    return #list > 0 and list or false
end

-- An item a walk can have in stock takes a slot, in item order: a product of a recipe that may serve a
-- point, or what the bags hold. Each reagent learns its slot, its price where the walk only ever buys
-- it (`unit`), its price at all (`buy`) and whether something makes it (`made`).
local function slotsOf(P)
    local items, live, slot = P.items, {}, {}
    for i = 1, #P.usable do
        local out = P.usable[i].output
        if out then live[out.item] = true end
    end
    for i = 1, #P.heldItems do live[P.heldItems[i]] = true end
    for i = 1, #P.keptItems do live[P.keptItems[i]] = true end
    local S = { count = 0, sell = {}, own = {}, have = {}, kept = {}, heldAt = {}, keptAt = {} }
    for i = 1, #P.itemOrder do
        local item = P.itemOrder[i]
        if live[item] then
            local it, n = items[item], S.count + 1
            S.count, slot[item] = n, n
            S.sell[n], S.own[n] = it and it.sell or false, it and it.own or 0
            S.have[n], S.kept[n] = it and it.have or 0, it and it.kept or 0
            if S.have[n] > 0 then S.heldAt[#S.heldAt + 1] = n end
            if S.kept[n] > 0 then S.keptAt[#S.keptAt + 1] = n end
        end
    end
    for i = 1, #P.recipes do
        local rec = P.recipes[i]
        rec.slot, rec.sourced = rec.output and slot[rec.output.item] or false, false
        for j = 1, #rec.reagents do
            local g = rec.reagents[j]
            local it = items[g.item]
            g.slot, g.unit, g.buy = slot[g.item] or false, P.plain[g.item] or false, it and it.buy or false
            g.made = P.makersOf[g.item] ~= nil
            if g.made then rec.sourced = true end
        end
    end
    for i = 1, #P.usable do P.usable[i].reach = reachOf(P, P.usable[i]) end
    P.stock = S
    return S
end

-- The state of the walks one rule makes, and the functions that move it (`rule.run` and the two after).
local function newPass(P, rule)
    local S = P.stock or slotsOf(P)
    local decide, N, boost, lose, oneOffs = rule.decide, P.N, P.boost, P.lose, P.oneOffs
    local sell, own, have, keep, heldAt, keptAt = S.sell, S.own, S.have, S.kept, S.heldAt, S.keptAt
    -- By slot: the units made and in stock, held and kept, the cost the made ones carry and their surplus.
    local made, held, kept, cost, surplus = {}, {}, {}, {}, {}
    -- By slot, what a probe for side points has set aside of the stock; its slope, and whether stock bent it.
    local asideM, asideH, absorbed, probed, probedN, slope, kinked = {}, {}, {}, {}, 0, 0, false
    for o = 1, S.count do
        made[o], held[o], kept[o], cost[o], surplus[o] = 0, have[o], keep[o], false, false
        asideM[o], asideH[o], absorbed[o] = 0, 0, 0
    end
    local spend, fees, effort, charge, carried = 0, 0, 0, 0, 0
    local used, usedList, usedN, paid, paidList, paidN = {}, {}, 0, {}, {}, 0
    -- The slots of the products made so far, in order; the probes' lookups, which `P.lost` counts too.
    local outs, isOut, outN, asked = {}, {}, 0, 0

    local function use(rec)
        used[rec] = true
        usedN = usedN + 1
        usedList[usedN] = rec
        fees = fees + rec.fee
        for j = 1, #rec.needs do
            local key = rec.needs[j]
            if not paid[key] then
                paid[key] = true
                paidN = paidN + 1
                paidList[paidN] = key
                fees = fees + oneOffs[key].fee
            end
        end
    end

    local function touch(o)
        isOut[o] = true
        local i = outN
        while i > 0 and outs[i] > o do
            outs[i + 1] = outs[i]
            i = i - 1
        end
        outs[i + 1] = o
        outN = outN + 1
    end

    -- A reagent something makes, on one path of makers at one skill: how a unit comes, asked once.
    local function nodesFor(parts, path, s)
        local nodes = {}
        for j = 1, #parts do nodes[j] = parts[j].made and { item = parts[j].item, path = path, s = s } or false end
        return nodes
    end

    local function resolve(node)
        local kind, unit, maker, _, _, pts = decide(node.item, node.s, node.path)
        node.kind, node.unit = kind or false, unit
        if kind == "make" then
            local path = {}
            for i = 1, #node.path do path[i] = node.path[i] end
            path[#path + 1] = maker
            node.maker, node.yield, node.pts, node.p = maker, maker.output.qty, pts, chanceAt(maker, node.s, boost)
            node.nodes = nodesFor(maker.reagents, path, node.s)
        end
        return node.kind
    end

    local nodesOf = {}
    local function nodesAt(rec, x)
        local at = nodesOf[rec]
        if not at then
            at = { path = { rec } }
            nodesOf[rec] = at
        end
        if not at[x] then at[x] = nodesFor(rec.reagents, at.path, rec.lo + x - 1) end
        return at[x]
    end

    -- `sideProbe` over the slots.
    local probe
    probe = function(g, node, d, dd)
        local kind = node.kind
        if kind == nil then kind = resolve(node) end
        local gives = kind == "make" and node.pts > 0
        local o = g.slot
        if o then
            local m, h = made[o] - asideM[o], held[o] - asideH[o]
            if m < 0 then m = 0 end
            if h < 0 then h = 0 end
            if m > 0 or h > 0 then
                if gives then kinked = true end
                probedN = probedN + 1
                probed[probedN] = o
                if d <= m + h then
                    local fromMade = d < m and d or m
                    asideM[o], asideH[o] = asideM[o] + fromMade, asideH[o] + (d - fromMade)
                    absorbed[o] = absorbed[o] + dd
                    return 0
                end
                asideM[o], asideH[o] = asideM[o] + m, asideH[o] + h
                d = d - m - h
                dd = dd + absorbed[o]
                absorbed[o] = 0
            end
        end
        if not gives then return 0 end
        local n, dn = d / node.yield, dd / node.yield
        local got = n * node.p
        slope = slope + dn * node.p
        local parts, nodes = node.maker.reagents, node.nodes
        for j = 1, #parts do
            if nodes[j] then got = got + probe(parts[j], nodes[j], parts[j].qty * n, parts[j].qty * dn) end
        end
        return got
    end

    -- `solveCrafts` for a whole point.
    local function crafts(rec, x, nodes)
        local parts, n, p = rec.reagents, craftsOf(P, rec)[x], chanceAt(rec, rec.lo + x - 1, boost)
        for iter = 1, NEWTON_STEPS do
            for i = 1, probedN do
                local o = probed[i]
                asideM[o], asideH[o], absorbed[o] = 0, 0, 0
            end
            probedN, slope, kinked = 0, 0, false
            local side = 0
            for j = 1, #parts do
                if nodes[j] then side = side + probe(parts[j], nodes[j], parts[j].qty * n, parts[j].qty) end
            end
            P.lost, asked = P.lost + #parts, asked + #parts
            if iter == 1 and side == 0 then return n end
            local diff = p * n + side - 1
            if abs(diff) <= NEWTON_TOL then break end
            n = n - diff / (p + slope)
            if n < 0 then n = 0 end
            if not kinked then break end
        end
        return n
    end

    -- `take` over the slots: `node` stands for a reagent something makes.
    local draw
    draw = function(g, node, d)
        local o = g.slot
        if o then
            local m = made[o]
            if m > 0 then
                local u = m < d and m or d
                made[o] = m - u
                local stays = (m - u) / m
                local c = cost[o]
                if c then
                    carried = carried + c * (u / m)
                    cost[o] = c * stays
                end
                local over = surplus[o]
                if over then surplus[o] = over * stays end
                d = d - u
                if d == 0 then return true end
            end
            local h = held[o]
            if h > 0 then
                local u = h < d and h or d
                held[o] = h - u
                local c = u * own[o]
                spend, charge = spend + c, charge + c
                d = d - u
                if d == 0 then return true end
            end
        end
        local unit, kind = g.buy, "buy"
        if node then
            kind = node.kind
            if kind == nil then kind = resolve(node) end
            unit = node.unit
        end
        if not kind or not unit then return false end
        if kind == "buy" then
            if o and kept[o] > 0 then
                local u = kept[o] < d and kept[o] or d
                kept[o] = kept[o] - u
                local c = u * own[o]
                spend, charge = spend + c, charge + c
                d = d - u
                if d == 0 then return true end
            end
            local c = d * unit
            spend, charge = spend + c, charge + c
            return true
        end
        local maker, n = node.maker, d / node.yield
        if not used[maker] then use(maker) end
        effort = effort + n * maker.effort
        local parts, nodes = maker.reagents, node.nodes
        for j = 1, #parts do
            if not draw(parts[j], nodes[j], parts[j].qty * n) then return false end
        end
        return true
    end

    -- One point of `n` crafts from the stock as it stands; false where a reagent has no source.
    local function point(rec, nodes, n)
        if not used[rec] then use(rec) end
        charge, carried = 0, 0
        effort = effort + n * rec.effort
        local parts = rec.reagents
        for j = 1, #parts do
            local g = parts[j]
            if g.unit then
                local c = g.qty * n * g.unit
                spend, charge = spend + c, charge + c
            elseif not draw(g, nodes and nodes[j], g.qty * n) then
                return false
            end
        end
        local o = rec.slot
        if o then
            made[o] = made[o] + rec.output.qty * n
            local c = charge + carried
            if rec.feeds then cost[o] = (cost[o] or 0) + c end
            local over = rec.vend * n - c
            if over > 0 then surplus[o] = (surplus[o] or 0) + over end
        end
        return true
    end

    -- `draw` with nothing in stock, each cost and each maker's effort written to the row in the order drawn.
    local flat
    flat = function(row, g, node, d)
        local unit, kind = g.buy, "buy"
        if node then
            kind = node.kind
            if kind == nil then kind = resolve(node) end
            unit = node.unit
        end
        if not kind or not unit then return false end
        if kind == "buy" then
            local n = row[5] + 1
            row[5], row[n] = n, d * unit
            return true
        end
        local maker, n = node.maker, d / node.yield
        if not row.makers then row.makers, row.efforts = {}, {} end
        row.makers[#row.makers + 1] = maker
        row.efforts[#row.makers] = n * maker.effort
        local parts, nodes = maker.reagents, node.nodes
        for j = 1, #parts do
            if not flat(row, parts[j], nodes[j], parts[j].qty * n) then return false end
        end
        return true
    end

    -- What a recipe's point at x of its window adds while nothing it could draw is in stock: { effort, units
    -- made, charge, surplus or false, the place of the last cost, the costs in order }, with the makers it
    -- casts. Nil where it has no source, and nil, true where the recipe may not serve the point.
    local function rowFor(rec, x)
        local n = craftsOf(P, rec)[x]
        if not n or n == huge or rec.barred and rec.barred[x] then return nil, true end
        local nodes, before = rec.sourced and nodesAt(rec, x), asked
        if rec.pointy then n = crafts(rec, x, nodes) end
        local lookups = asked - before
        local row = { n * rec.effort, 0, 0, false, 5, 0, 0, 0 }
        local parts = rec.reagents
        for j = 1, #parts do
            local g = parts[j]
            if g.unit then
                local at = row[5] + 1
                row[5], row[at] = at, g.qty * n * g.unit
            elseif not flat(row, g, nodes and nodes[j], g.qty * n) then
                return nil
            end
        end
        local sum = 0
        for i = 6, row[5] do sum = sum + row[i] end
        row[3] = sum
        if rec.output then
            row[2] = rec.output.qty * n
            local over = rec.vend * n - sum
            if over > 0 then row[4] = over end
        end
        -- Counted again at every visit, this one included.
        if lookups > 0 then
            row.asked = lookups
            P.lost, asked = P.lost - lookups, before
        end
        return row
    end

    local sourcedRows = {}
    local function rowsOf(rec)
        local rows
        if rec.sourced then rows = sourcedRows[rec] else rows = rec.rows end
        if not rows then
            rows = {}
            for x = 1, rec.khi - rec.klo + 1 do rows[x] = false end
            if rec.sourced then sourcedRows[rec] = rows else rec.rows = rows end
        end
        return rows
    end

    -- What the makers a row casts add to the effort, each learned at its first use.
    local function chain(row, ef)
        local makers = row.makers
        for i = 1, makers and #makers or 0 do
            if not used[makers[i]] then use(makers[i]) end
            ef = ef + row.efforts[i]
        end
        if row.asked then P.lost, asked = P.lost + row.asked, asked + row.asked end
        return ef
    end

    -- One point of a recipe at x of its window; false, and whether the recipe may not serve it.
    local function place(rec, x)
        local reach = rec.reach
        for i = 1, reach and #reach or 0 do
            local o = reach[i]
            if made[o] > 0 or held[o] > 0 or kept[o] > 0 then
                local n = craftsOf(P, rec)[x]
                if not n or n == huge or rec.barred and rec.barred[x] then return false, true end
                local nodes = rec.sourced and nodesAt(rec, x)
                if rec.pointy then n = crafts(rec, x, nodes) end
                return point(rec, nodes, n)
            end
        end
        local rows = rowsOf(rec)
        local row = rows[x]
        if not row then
            local never
            row, never = rowFor(rec, x)
            if not row then return false, never end
            rows[x] = row
        end
        if not used[rec] then use(rec) end
        effort = effort + row[1]
        for i = 6, row[5] do spend = spend + row[i] end
        local o = rec.slot
        if o then
            made[o] = made[o] + row[2]
            if rec.feeds then cost[o] = (cost[o] or 0) + row[3] end
            if row[4] then surplus[o] = (surplus[o] or 0) + row[4] end
        end
        if rec.sourced then effort = chain(row, effort) end
        return true
    end

    -- The state at the start of a walk, or the one `save` wrote.
    local function reset(snap)
        for i = 1, usedN do used[usedList[i]] = nil end
        for i = 1, paidN do paid[paidList[i]] = nil end
        for i = 1, outN do
            local o = outs[i]
            made[o], cost[o], surplus[o], isOut[o] = 0, false, false, nil
        end
        if not snap then
            spend, fees, effort, usedN, paidN, outN = 0, 0, 0, 0, 0, 0
            for i = 1, #heldAt do held[heldAt[i]] = have[heldAt[i]] end
            for i = 1, #keptAt do kept[keptAt[i]] = keep[keptAt[i]] end
            return
        end
        local n = 8
        spend, fees, effort, usedN, paidN, outN = snap[3], snap[4], snap[5], snap[6], snap[7], snap[8]
        for i = 1, usedN do
            local rec = snap[n + i]
            used[rec], usedList[i] = true, rec
        end
        n = n + usedN
        for i = 1, paidN do
            local key = snap[n + i]
            paid[key], paidList[i] = true, key
        end
        n = n + paidN
        for i = 1, outN do
            local o = snap[n + 1]
            outs[i], isOut[o], made[o], cost[o], surplus[o] = o, true, snap[n + 2], snap[n + 3], snap[n + 4]
            n = n + 4
        end
        for i = 1, #heldAt do held[heldAt[i]] = snap[n + i] end
        n = n + #heldAt
        for i = 1, #keptAt do kept[keptAt[i]] = snap[n + i] end
    end

    local function save(k, points)
        local snap, n = { k, points, spend, fees, effort, usedN, paidN, outN }, 8
        for i = 1, usedN do snap[n + i] = usedList[i] end
        n = n + usedN
        for i = 1, paidN do snap[n + i] = paidList[i] end
        n = n + paidN
        for i = 1, outN do
            local o = outs[i]
            snap[n + 1], snap[n + 2], snap[n + 3], snap[n + 4] = o, made[o], cost[o], surplus[o]
            n = n + 4
        end
        for i = 1, #heldAt do snap[n + i] = held[heldAt[i]] end
        n = n + #heldAt
        for i = 1, #keptAt do snap[n + i] = kept[keptAt[i]] end
        return snap
    end

    -- The walk's objective and its money, from what is left in stock.
    local function close()
        local recoup, left = 0, 0
        for i = 1, outN do
            local o = outs[i]
            local m = made[o]
            if m > 0 and sell[o] then
                recoup = recoup + m * sell[o]
                if surplus[o] then left = left + surplus[o] end
            end
        end
        local net = spend + fees - recoup
        return net + effort + lose * left, net
    end

    -- A walk that found no source for the point after its first `walked`, or a recipe that may not serve it.
    local function lost(walked, never)
        P.lost = P.lost + walked
        if not never then
            P.lost = P.lost + 1
            pace(P)
        end
        return nil
    end

    -- Walks an assignment from its start or from `snap`: its objective and points, or nil.
    rule.run = function(assign, snap, saves)
        reset(snap)
        local from, before = 1, 0
        if snap then from, before = snap[1] + 1, snap[2] end
        local walked, sp, ef = 0, spend, effort
        -- The last point's recipe, and its product's stock while the walk stays on it.
        local last, rows, off, reach, o, feeds, sourced
        local mo, co, so = 0, false, false
        for k = from, N do
            local rec = assign[k]
            if rec then
                if rec ~= last then
                    if o then made[o], cost[o], surplus[o] = mo, co, so end
                    last, off, reach, o = rec, rec.klo - 1, rec.reach, rec.slot
                    if o and not isOut[o] then touch(o) end
                    if reach then
                        o = false
                    else
                        if not used[rec] then use(rec) end
                        rows, feeds, sourced = rowsOf(rec), rec.feeds, rec.sourced
                        if o then mo, co, so = made[o], cost[o], surplus[o] end
                    end
                end
                if reach then
                    spend, effort = sp, ef
                    local ok, never = place(rec, k - off)
                    if not ok then return lost(walked, never) end
                    sp, ef = spend, effort
                else
                    local row = rows[k - off]
                    if not row then
                        local never
                        row, never = rowFor(rec, k - off)
                        if not row then return lost(walked, never) end
                        rows[k - off] = row
                    end
                    ef = ef + row[1]
                    for i = 6, row[5] do sp = sp + row[i] end
                    if o then
                        mo = mo + row[2]
                        if feeds then co = (co or 0) + row[3] end
                        if row[4] then so = (so or 0) + row[4] end
                    end
                    if sourced then ef = chain(row, ef) end
                end
                walked = walked + 1
            end
            if saves and k % CHECKPOINT == 0 then
                spend, effort = sp, ef
                if o then made[o], cost[o], surplus[o] = mo, co, so end
                saves[k] = save(k, before + walked)
            end
        end
        spend, effort = sp, ef
        if o then made[o], cost[o], surplus[o] = mo, co, so end
        P.work = P.work + walked
        P.skipped = P.skipped + before
        local obj = close()
        pace(P)
        return obj, before + walked
    end

    -- The money of a run of an assignment that takes `draws[k]` crafts at each point, or nil.
    rule.draws = function(assign, draws)
        reset()
        local walked = 0
        for k = 1, N do
            local rec = assign[k]
            if rec then
                if rec.slot and not isOut[rec.slot] then touch(rec.slot) end
                if not point(rec, rec.sourced and nodesAt(rec, k - rec.klo + 1), draws[k]) then return lost(walked) end
                walked = walked + 1
            end
        end
        P.work = P.work + walked
        local _, net = close()
        pace(P)
        return net
    end

    -- For the walk of every assignment, one after another: the state before each point stands, so a walk
    -- starts at `from`, the first point that changed since this rule's last. `marks` holds eight figures a
    -- point, `saved` six for each slot its recipe could touch.
    local marks, saved, savedN, depth, short, never = {}, {}, 0, 0, false, false
    rule.next = function(assign, from)
        if from <= depth then
            local m = from * 8 - 8
            for i = savedN, marks[m + 1] + 1, -6 do
                local o = saved[i]
                made[o], held[o], kept[o], cost[o], surplus[o] = saved[i - 5], saved[i - 4], saved[i - 3], saved[i - 2], saved[i - 1]
            end
            for i = marks[m + 2] + 1, usedN do used[usedList[i]] = nil end
            for i = marks[m + 3] + 1, paidN do paid[paidList[i]] = nil end
            savedN, usedN, paidN, spend = marks[m + 1], marks[m + 2], marks[m + 3], marks[m + 4]
            fees, effort, asked, depth, short = marks[m + 5], marks[m + 6], marks[m + 7], from - 1, false
        elseif depth == 0 then
            for o = 1, S.count do touch(o) end
            asked = 0
        end
        P.lost = P.lost + asked
        local points = depth > 0 and marks[depth * 8] or 0
        if short then return lost(points, never) end
        for k = depth + 1, N do
            local rec = assign[k]
            local m = k * 8 - 8
            marks[m + 1], marks[m + 2], marks[m + 3], marks[m + 4] = savedN, usedN, paidN, spend
            marks[m + 5], marks[m + 6], marks[m + 7] = fees, effort, asked
            depth = k
            if rec then
                local reach = rec.reach
                for i = reach and #reach or 0, 0, -1 do
                    local o = i > 0 and reach[i] or i == 0 and rec.slot
                    if o then
                        saved[savedN + 1], saved[savedN + 2], saved[savedN + 3] = made[o], held[o], kept[o]
                        saved[savedN + 4], saved[savedN + 5], saved[savedN + 6] = cost[o], surplus[o], o
                        savedN = savedN + 6
                    end
                end
                local ok
                ok, never = place(rec, k - rec.klo + 1)
                if not ok then
                    short, marks[m + 8] = true, points
                    return lost(points, never)
                end
                points = points + 1
            end
            marks[m + 8] = points
        end
        P.work = P.work + points
        local obj = close()
        pace(P)
        return obj, points
    end
    return rule
end

-- The objective and the points of an assignment, with the expected crafts per point, or nil where it cannot
-- be walked; and the rule it was walked by. Given `base` (an earlier walk's saved states) and `x0` (the
-- first point where `assign` differs from the assignment it walked), it resumes from the last saved state
-- before x0 when the two source alike: the same arithmetic in the same order, so the same answer. Given
-- `saves`, it keeps its own. `sameOpen` says the two are known to source alike.
local function measure(P, assign, base, x0, saves, sameOpen)
    pace(P)
    local rule = sameOpen and base.rule or ruleOf(P, assign)
    local snap = base and x0 and x0 > CHECKPOINT and base.rule.key == rule.key
        and base.saves[floor((x0 - 1) / CHECKPOINT) * CHECKPOINT] or nil
    if snap and saves then
        for c = CHECKPOINT, snap[1], CHECKPOINT do saves[c] = base.saves[c] end
    end
    local run = rule.run or newPass(P, rule).run
    local obj, points = run(assign, snap, saves)
    return obj, points, rule
end

-- An assignment walked with its states saved, for the candidates near it to resume from.
-- This walk is bookkeeping: the search's budgets leave it out. Given the base `assign` was
-- found near (`prev`, first differing at `x0`), it resumes from that one's states.
local function resumable(P, assign, prev, x0)
    local saves = {}
    local before = P.work + P.skipped
    local obj, _, rule = measure(P, assign, prev, x0, saves)
    P.extra = P.extra + (P.work + P.skipped - before)
    if not obj then return nil end
    local count = {}
    for k = 1, P.N do
        local rec = assign[k]
        if rec then count[rec] = (count[rec] or 0) + 1 end
    end
    return { assign = assign, rule = rule, saves = saves, count = count }
end

-- Whether `changes` ({ point, old recipe, new recipe } over the base's assignment) leave
-- the set of recipes it uses as it was, and so the makers the walk counts open.
local function sameUse(base, changes)
    local delta = {}
    for i = 1, #changes do
        local c = changes[i]
        if c[2] then delta[c[2]] = (delta[c[2]] or 0) - 1 end
        if c[3] then delta[c[3]] = (delta[c[3]] or 0) + 1 end
    end
    local count = base.count
    for rec, d in pairs(delta) do
        local was = count[rec] or 0
        if (was > 0) ~= (was + d > 0) then return false end
    end
    return true
end

-- The first point where two assignments differ, or nil.
local function firstDiff(a, b, N)
    for k = 1, N do
        if a[k] ~= b[k] then return k end
    end
    return nil
end

-- ── 2.3 Internal prices and the surrogate costs ────────────────────────────
-- Each recipe's cost at a point is (reagents at their internal prices minus the output at
-- its credit, plus what the objective adds to the money) / chance. An internal price is
-- the item's acquisition at that skill until the price coupling (2.6) sets one price for
-- the item; a credit is the sell price until then. What the objective adds (`over`) is the
-- recipe's effort and, where the surrogate has the product vendored, the share that does
-- not count of the vendor value the point's own charge does not cover: beside each
-- internal price stands how much of it the walk would charge the point (a maker's effort
-- is no charge, nor is a unit of the route's own making).

local function surrogateOpen(P)
    return function(m)
        if P.openSet[m] then return true end
        if m.fee ~= 0 then return false end
        for j = 1, #m.needs do
            local key = m.needs[j]
            if not P.paidSet[key] and P.oneOffs[key].fee ~= 0 then return false end
        end
        return true
    end
end

local function refreshSourcing(P)
    P.decide = newSourcing(P, surrogateOpen(P), P.noSide)
end

-- The internal price of a reagent for recipe rec at skill s and how much of it is charged,
-- or nil when nothing supplies it there (a held-only item past its stock is dear, not
-- absent).
local function priceFor(P, item, s, rec)
    local fixed = P.price[item]
    if fixed then return fixed, P.charged[item], 0 end
    local kind, unit, _, money, _, pts = P.decide(item, s, { rec })
    if kind then return unit, money, pts end
    local it = P.items[item]
    if it and it.have > 0 then return P.bigPrice, P.bigPrice, 0 end
    return nil
end

local function computeCosts(P, rec)
    local cost, over, xeff = rec.cost, rec.over, rec.xeff
    if not cost then
        cost, over = {}, {}
        rec.cost, rec.over = cost, over
    end
    -- Each point's crafts with the side casts its reagents' acquisition gives points by.
    if not xeff then
        xeff = {}
        rec.xeff = xeff
    end
    -- The product at its credit; `vend` where that credit is the vendor's, and so floored.
    local credit, vend = 0, nil
    local out = rec.output
    if out then
        local it = P.items[out.item]
        local sell = it and it.sell or 0
        local c = P.credit[out.item]
        credit = out.qty * (c or sell)
        if not c or lessEq(c, sell) then vend = rec.vend end
    end
    local inv, effort, lose, barred = craftsOf(P, rec), rec.effort, P.lose, rec.barred
    for s = rec.lo, rec.hi - 1 do
        local x = s - rec.lo + 1
        local c, charge, pts, ok = 0, 0, 0, not (barred and barred[x])
        for j = 1, ok and #rec.reagents or 0 do
            local g = rec.reagents[j]
            local pr, charged, gp = priceFor(P, g.item, s, rec)
            if not pr then
                ok = false
                break
            end
            c = c + g.qty * pr
            charge = charge + g.qty * charged
            pts = pts + g.qty * gp
        end
        local xe = inv[x]
        if ok and pts > 0 and not P.noSide then xe = 1 / (chanceAt(rec, s, P.boost) + pts) end
        xeff[x] = xe
        if ok then
            local extra = effort
            if vend and vend > charge then extra = extra + lose * (vend - charge) end
            cost[x] = (c - credit + extra) * xe
            over[x] = extra * xe
        else
            cost[x], over[x] = huge, 0
        end
        P.lost = P.lost + #rec.reagents
        pace(P)
    end
    P.work = P.work + (rec.hi - rec.lo)
end

local function oneOffKeys(P)
    local keys = {}
    for key in pairs(P.oneOffs) do keys[#keys + 1] = key end
    sort(keys, keyLess)
    return keys
end

local function computeAllCosts(P)
    local usable = P.usable
    for i = 1, #usable do
        computeCosts(P, usable[i])
        pace(P)
    end
    -- A relative big-M: more than any assignment's surrogate cost, so covering a point
    -- always beats leaving it uncovered, whatever the scale of the prices.
    local total = 1
    for k = 1, P.N do
        local opts = P.options[k]
        local worst = 0
        for j = 1, #opts do
            local c = opts[j].cost[k - opts[j].klo + 1]
            if c ~= huge and abs(c) > worst then worst = abs(c) end
        end
        total = total + worst
    end
    for i = 1, #P.recipes do total = total + P.recipes[i].fee end
    local keys = oneOffKeys(P)
    for i = 1, #keys do total = total + P.oneOffs[keys[i]].fee end
    P.big = 4 * total
end

-- ── 2.4 Which recipes to open ──────────────────────────────────────────────

-- The exact cheapest partition of the points into spans, each span one recipe paying
-- `feeOf(rec)` (the fee and unpaid one-offs as the caller counts them) per span.
local function spanProgramme(P, feeOf)
    local N = P.N
    local best = { [0] = 0 }
    local pickR, pickA = {}, {}
    local runMin, runArg, pre = {}, {}, {}
    local options = P.options
    local big = P.big
    local work = 0
    for k = 1, N do
        P.work = P.work + work
        work = 0
        pace(P)
        local opts = options[k]
        local bk, br, ba = huge, false, k - 1
        for j = 1, #opts do
            local rec = opts[j]
            local ui = rec.ui
            local f = feeOf(rec)
            local c = rec.cost[k - rec.klo + 1]
            work = work + 1
            if k == rec.klo then
                runMin[ui], pre[ui] = nil, 0
            end
            if not f or c == huge then
                runMin[ui], pre[ui] = nil, 0
            else
                local start = best[k - 1] - pre[ui]
                if runMin[ui] == nil or start < runMin[ui] then
                    runMin[ui], runArg[ui] = start, k - 1
                end
                pre[ui] = pre[ui] + c
                local cand = runMin[ui] + pre[ui] + f
                if cand < bk then bk, br, ba = cand, rec, runArg[ui] end
            end
        end
        if br then
            best[k], pickR[k], pickA[k] = bk, br, ba
        elseif #opts == 0 then
            best[k], pickR[k] = best[k - 1], false
        else
            best[k], pickR[k] = best[k - 1] + big, false
        end
    end
    P.work = P.work + work
    local assign = {}
    local k = N
    while k >= 1 do
        local rec = pickR[k]
        if rec then
            local a = pickA[k]
            for x = a + 1, k do assign[x] = rec end
            k = a
        else
            assign[k] = false
            k = k - 1
        end
    end
    return assign
end

-- The surrogate total of an assignment: per-point costs, each fee and one-off once.
local function surrogateTotal(P, assign)
    local total, seen, paid = 0, {}, {}
    for k = 1, P.N do
        local rec = assign[k]
        if rec then
            total = total + rec.cost[k - rec.klo + 1]
            if not seen[rec] then
                seen[rec] = true
                total = total + rec.fee
                for j = 1, #rec.needs do
                    local key = rec.needs[j]
                    if not paid[key] then
                        paid[key] = true
                        total = total + P.oneOffs[key].fee
                    end
                end
            end
        elseif #P.options[k] > 0 then
            total = total + P.big
        end
    end
    P.work = P.work + P.N
    return total
end

-- The span programme, then again with every recipe and one-off it used counted as paid,
-- until that stops lowering the surrogate total.
local function spanStart(P)
    local paidRec, paidKey = {}, {}
    local oneOffs = P.oneOffs
    local function feeOf(rec)
        local f = paidRec[rec] and 0 or rec.fee
        for j = 1, #rec.needs do
            local key = rec.needs[j]
            if not paidKey[key] then f = f + oneOffs[key].fee end
        end
        return f
    end
    local bestAssign, bestTotal
    for _ = 1, 4 do
        if bestAssign and stopped(P) then break end
        local assign = spanProgramme(P, feeOf)
        local total = surrogateTotal(P, assign)
        if bestTotal and not lessThan(total, bestTotal) then break end
        bestAssign, bestTotal = assign, total
        for k = 1, P.N do
            local rec = assign[k]
            if rec then
                paidRec[rec] = true
                for j = 1, #rec.needs do paidKey[rec.needs[j]] = true end
            end
        end
    end
    return bestAssign
end

-- The open state (fee recipes paid for, one-offs paid) and each point's best and second
-- best among the recipes it makes available.
local function newState(P, assign)
    local st = { open = {}, paid = {}, best1 = {}, arg1 = {}, best2 = {} }
    for k = 1, P.N do
        local rec = assign[k]
        if rec then
            if rec.fee ~= 0 then st.open[rec] = true end
            for j = 1, #rec.needs do st.paid[rec.needs[j]] = true end
        end
    end
    return st
end

local function needsPaid(P, st, rec)
    local needs = rec.needs
    for j = 1, #needs do
        if not st.paid[needs[j]] and P.oneOffs[needs[j]].fee ~= 0 then return false end
    end
    return true
end

local function available(P, st, rec)
    if rec.fee ~= 0 and not st.open[rec] then return false end
    return needsPaid(P, st, rec)
end

local function bestAt(P, st, k)
    local opts = P.options[k]
    local b1, a1, b2 = huge, false, huge
    for j = 1, #opts do
        local rec = opts[j]
        if available(P, st, rec) then
            local c = rec.cost[k - rec.klo + 1]
            if c < b1 then
                b2 = b1
                b1, a1 = c, rec
            elseif c < b2 then
                b2 = c
            end
        end
    end
    P.work = P.work + #opts
    if b1 == huge and #opts > 0 then b1 = P.big end
    if b2 == huge then b2 = P.big end
    st.best1[k], st.arg1[k], st.best2[k] = b1, a1, b2
end

local function refreshBest(P, st, lo, hi)
    for k = lo or 1, hi or P.N do
        bestAt(P, st, k)
        pace(P)
    end
end

local function stateAssign(P, st)
    local assign = {}
    for k = 1, P.N do assign[k] = st.arg1[k] or false end
    return assign
end

-- Local search over the open state: close one fee recipe, open one, swap one for another
-- whose window overlaps, open or close one one-off. Best move per round; swaps only when
-- no single move improves.
local function openSearch(P, st)
    local usable = P.usable
    local keys = oneOffKeys(P)
    local oneOffs = P.oneOffs
    for _ = 1, LS_ROUNDS do
        if stopped(P) then return end
        local bestDelta, bestMove = 0, nil
        local function consider(delta, move)
            if delta < bestDelta - tolOf(delta, bestDelta) then bestDelta, bestMove = delta, move end
        end
        for i = 1, #usable do
            pace(P)
            local rec = usable[i]
            if rec.fee ~= 0 then
                local cost, lo = rec.cost, rec.klo
                if st.open[rec] then
                    local d = -rec.fee
                    for k = rec.klo, rec.khi do
                        if st.arg1[k] == rec then d = d + st.best2[k] - st.best1[k] end
                    end
                    P.work = P.work + (rec.khi - rec.klo + 1)
                    consider(d, { close = rec })
                else
                    local d = rec.fee
                    local extra = {}
                    for j = 1, #rec.needs do
                        local key = rec.needs[j]
                        if not st.paid[key] and oneOffs[key].fee ~= 0 then
                            d = d + oneOffs[key].fee
                            extra[#extra + 1] = key
                        end
                    end
                    for k = rec.klo, rec.khi do
                        local c = cost[k - lo + 1]
                        local b = st.best1[k]
                        if c < b then d = d - (b - c) end
                    end
                    P.work = P.work + (rec.khi - rec.klo + 1)
                    consider(d, { open = rec, keys = extra })
                end
            end
        end
        for ki = 1, #keys do
            local key = keys[ki]
            local fee = oneOffs[key].fee
            if fee ~= 0 then
                if st.paid[key] then
                    -- Close it: every recipe needing it goes, and so do their fees.
                    local d = -fee
                    local closing = {}
                    for i = 1, #usable do
                        local rec = usable[i]
                        local needs = false
                        for j = 1, #rec.needs do
                            if rec.needs[j] == key then needs = true end
                        end
                        if needs then
                            closing[rec] = true
                            if st.open[rec] then d = d - rec.fee end
                        end
                    end
                    for k = 1, P.N do
                        pace(P)
                        local a = st.arg1[k]
                        if a and closing[a] then
                            local opts = P.options[k]
                            local nb = huge
                            for j = 1, #opts do
                                local rec = opts[j]
                                if not closing[rec] and available(P, st, rec) then
                                    local c = rec.cost[k - rec.klo + 1]
                                    if c < nb then nb = c end
                                end
                            end
                            P.work = P.work + #opts
                            if nb == huge then nb = P.big end
                            d = d + nb - st.best1[k]
                        end
                    end
                    consider(d, { closeKey = key })
                else
                    -- Open it, with every recipe it alone was holding back.
                    local d = fee
                    st.paid[key] = true
                    for k = 1, P.N do
                        pace(P)
                        local opts = P.options[k]
                        local nb = st.best1[k]
                        for j = 1, #opts do
                            local rec = opts[j]
                            if available(P, st, rec) then
                                local c = rec.cost[k - rec.klo + 1]
                                if c < nb then nb = c end
                            end
                        end
                        P.work = P.work + #opts
                        d = d + nb - st.best1[k]
                    end
                    st.paid[key] = nil
                    consider(d, { openKey = key })
                end
            end
        end
        if not bestMove then
            -- Swaps: close a, open b, over the points either serves.
            for i = 1, #usable do
                pace(P)
                local a = usable[i]
                if a.fee ~= 0 and st.open[a] then
                    for j = 1, #usable do
                        local b = usable[j]
                        if b.fee ~= 0 and not st.open[b] and b.klo <= a.khi and a.klo <= b.khi
                            and needsPaid(P, st, b) then
                            local d = b.fee - a.fee
                            local lo = a.klo < b.klo and a.klo or b.klo
                            local hi = a.khi > b.khi and a.khi or b.khi
                            for k = lo, hi do
                                local cb = huge
                                if k >= b.klo and k <= b.khi then cb = b.cost[k - b.klo + 1] end
                                local old = st.best1[k]
                                local new
                                if st.arg1[k] == a then
                                    new = st.best2[k]
                                else
                                    new = old
                                end
                                if cb < new then new = cb end
                                d = d + new - old
                            end
                            P.work = P.work + (hi - lo + 1)
                            pace(P)
                            if d < -tolOf(d, 0) then
                                bestMove = { close = a, open = b }
                                bestDelta = d
                                break
                            end
                        end
                    end
                    if bestMove then break end
                end
            end
        end
        if not bestMove then break end
        local lo, hi = P.N + 1, 0
        local function touch(rec)
            if rec.klo < lo then lo = rec.klo end
            if rec.khi > hi then hi = rec.khi end
        end
        if bestMove.close then
            st.open[bestMove.close] = nil
            touch(bestMove.close)
        end
        if bestMove.open then
            st.open[bestMove.open] = true
            touch(bestMove.open)
            if bestMove.keys then
                for j = 1, #bestMove.keys do st.paid[bestMove.keys[j]] = true end
                if #bestMove.keys > 0 then lo, hi = 1, P.N end
            end
        end
        if bestMove.closeKey then
            st.paid[bestMove.closeKey] = nil
            for i = 1, #usable do
                local rec = usable[i]
                for j = 1, #rec.needs do
                    if rec.needs[j] == bestMove.closeKey then st.open[rec] = nil end
                end
            end
            lo, hi = 1, P.N
        end
        if bestMove.openKey then
            st.paid[bestMove.openKey] = true
            lo, hi = 1, P.N
        end
        if hi >= lo then refreshBest(P, st, lo, hi) end
    end
end

-- Steps 2.4 and 2.5 together: the span programme's route, its open state searched, and
-- the assignment that state gives (each point its cheapest available recipe).
local function openAndAssign(P)
    local start = spanStart(P)
    local st = newState(P, start)
    refreshBest(P, st)
    openSearch(P, st)
    return stateAssign(P, st), st, start
end

-- ── 2.6 Coupling: held stock and items the route both makes and uses ───────

local function demandOf(P, assign, item)
    local n = 0
    for k = 1, P.N do
        local rec = assign[k]
        if rec then
            local inv = (rec.xeff or rec.inv)[k - rec.klo + 1]
            local reagents = rec.reagents
            for j = 1, #reagents do
                if reagents[j].item == item then n = n + reagents[j].qty * inv end
            end
            if rec.output and rec.output.item == item then n = n - rec.output.qty * inv end
        end
    end
    P.work = P.work + P.N
    pace(P)
    return n
end

-- The prices consistent with net demand n of an item: sell for a surplus, own while held
-- stock lasts, the acquisition past it, and anything between at a boundary.
local function consistentRange(P, item, n)
    local it = P.items[item]
    local sell = it and it.sell or 0
    local have = it and it.have or 0
    local own = it and it.own or sell
    local kind, unit = P.decide(item, P.target - 1, {})
    local acq = kind and unit or P.bigPrice
    local eps = 1e-9 * (have > 1 and have or 1)
    if n < -eps then return sell, sell end
    if n <= eps then
        if have > 0 then return sell, own end
        return sell, acq
    end
    if have > 0 and n < have - eps then return own, own end
    if have > 0 and n <= have + eps then return own, acq end
    return acq, acq
end

local function coupledItems(P)
    local list = {}
    for i = 1, #P.itemOrder do
        local item = P.itemOrder[i]
        local users = P.consumers[item]
        local usedBy = false
        if users then
            for j = 1, #users do
                if users[j].usable then
                    usedBy = true
                    break
                end
            end
        end
        if usedBy then
            local it = P.items[item]
            local held = it and it.have > 0
            local madeHere = false
            local makers = P.producers[item]
            if makers then
                for j = 1, #makers do
                    if makers[j].usable then
                        madeHere = true
                        break
                    end
                end
            end
            if held or madeHere then list[#list + 1] = item end
            if madeHere then P.madeHere[item] = true end
        end
    end
    return list
end

-- Each point's best after the costs of the recipes in `changed` moved (`old` holds their
-- cost arrays from before), as bestAt finds it: the cheapest available recipe, the first in
-- the point's order among equals, and the cheapest other. Worked out from the old answer
-- where that settles it (no changed recipe other than the old best was at the old second
-- best, and the new best is below it), else by bestAt over every recipe at the point.
local function updateBest(P, st, changed, old)
    local isChanged = {}
    for i = 1, #changed do isChanged[changed[i]] = true end
    local big = P.big
    local best1, arg1, best2 = st.best1, st.arg1, st.best2
    -- Per point touched: the cheapest known recipe and its cost, the second cheapest known
    -- cost, and whether the old second best still bounds the recipes not looked at.
    local m1, r1, m2, unsafe, touched = {}, {}, {}, {}, {}
    for i = 1, #changed do
        local rec = changed[i]
        if available(P, st, rec) then
            local cost, was = rec.cost, old[rec]
            for k = rec.klo, rec.khi do
                local x = k - rec.klo + 1
                local a1 = arg1[k]
                if not m1[k] then
                    touched[#touched + 1] = k
                    m1[k], m2[k] = huge, huge
                    if a1 and not isChanged[a1] then m1[k], r1[k] = best1[k], a1 end
                end
                local rest = best2[k] == big and huge or best2[k]
                if rec ~= a1 and was[x] <= rest then unsafe[k] = true end
                local c, b = cost[x], m1[k]
                local r = r1[k]
                if c < b or (c == b and r and rec.ui < r.ui) then
                    m2[k] = b
                    m1[k], r1[k] = c, rec
                elseif c < m2[k] then
                    m2[k] = c
                end
            end
            P.work = P.work + (rec.khi - rec.klo + 1)
        end
        pace(P)
    end
    sort(touched)
    for i = 1, #touched do
        local k = touched[i]
        local rest = best2[k] == big and huge or best2[k]
        if arg1[k] and not unsafe[k] and m1[k] < rest then
            local second = m2[k]
            if rest < second then second = rest end
            if second == huge then second = big end
            best1[k], arg1[k], best2[k] = m1[k], r1[k], second
        else
            bestAt(P, st, k)
        end
        pace(P)
    end
end

-- What a coupled price puts into the cost of the point that uses the item, against which the
-- point's surplus is floored: while the price is the vendor's for an item the route makes, the
-- unit comes from its own stock and carries what its maker paid for it (the walk charges none
-- of it, but counts it in the point's cost); the money of the acquisition once the price is the
-- acquisition's; else all of it.
local function chargedOf(P, item, price)
    local it = P.items[item]
    local kind, unit, _, money, made = P.decide(item, P.target - 1, {})
    if P.madeHere[item] and lessEq(price, it and it.sell or 0) then return made or 0 end
    if kind and not lessThan(price, unit) then return money end
    return price
end

-- An item's internal price, its credit and the share of it charged set (nil: the
-- acquisition's), and the costs of the recipes using or making it and each point's best
-- worked out again.
local function priceItem(P, st, item, price, credit, charged)
    P.price[item], P.credit[item], P.charged[item] = price, credit, charged
    local changed, old = {}, {}
    local function redo(list)
        if not list then return end
        for j = 1, #list do
            local rec = list[j]
            if rec.usable then
                if not old[rec] then
                    old[rec] = rec.cost
                    rec.cost = nil
                    changed[#changed + 1] = rec
                end
                computeCosts(P, rec)
                pace(P)
            end
        end
    end
    redo(P.consumers[item])
    redo(P.producers[item])
    if #changed > 0 then updateBest(P, st, changed, old) end
end

local function setItemPrice(P, st, item, price)
    priceItem(P, st, item, price, price, chargedOf(P, item, price))
end

-- ── 2.8 Spread and 2.9 runner-up ───────────────────────────────────────────

-- What one more unit of an item is worth, in money, at the end of the walk: what a leftover
-- would have recouped, else what the last acquisition cost, else what a held unit is charged.
local function marginalValue(P, W, item)
    local it = P.items[item]
    local sell = it and it.sell or 0
    local left = W.made[item]
    if left and left > 0 then return sell end
    local st = W.stats[item]
    if st and st.lastUnit then return st.lastUnit end
    if it and it.have > 0 then return it.own end
    return sell
end

-- What one craft of a recipe costs in money at that margin, its product taken off; nil where nothing
-- supplies it. A reagent the walk used, or one nothing makes, is worth the same at every skill: `margins`
-- keeps the figure of a recipe with no other. Asking for a pointy recipe's looks its point value up, which
-- counts as work at every skill.
local function unitAtMargin(P, W, rec, s)
    local known = W.margins[rec]
    if known ~= nil then return known or nil end
    local c, same = 0, true
    for j = 1, #rec.reagents do
        local g = rec.reagents[j]
        local v
        if W.stats[g.item] then
            v = marginalValue(P, W, g.item)
        else
            local kind, _, _, money = W.decide(g.item, s, { rec })
            same = same and not rec.pointy and not P.makersOf[g.item]
            if not kind then
                if same then W.margins[rec] = false end
                return nil
            end
            v = money
        end
        c = c + g.qty * v
    end
    if rec.output then c = c - rec.output.qty * marginalValue(P, W, rec.output.item) end
    if same then W.margins[rec] = c end
    return c
end

-- Whether a maker on a chain from a recipe's reagents casts at s with a chance short of sure:
-- then its side casts' luck spreads the route's cost.
local luckyMakers
luckyMakers = function(P, rec, s, path, depth)
    if depth >= MAX_MAKER_DEPTH then return false end
    for j = 1, #rec.reagents do
        local makers = P.makersOf[rec.reagents[j].item]
        for i = 1, makers and #makers or 0 do
            local m = makers[i]
            if not path[m] and m.from <= s then
                local p = chanceAt(m, s, P.boost)
                if p > 0 and p < 1 then return true end
                path[m] = true
                local found = luckyMakers(P, m, s, path, depth + 1)
                path[m] = nil
                if found then return true end
            end
        end
    end
    return false
end

-- The spread's runs of a route whose side casts or cast share its points, each played as a player plays
-- it: a cast at a whole skill at a time, each with its own chance there. Before each craft its materials
-- come from what was made, then the bags, then the route's own acquisition (bought, or made by its maker
-- cast by cast); the skill moves at once, and a craft the skill has passed out of its step waits, its
-- materials kept. A cooldown cast is cast once, first. Answers the function that makes a run: its net
-- (spend, fees, less what a vendor pays for what is left), or nil where a material has no source. A run
-- counts as the walk of the route's points it stands for.
local function playedRuns(P, assign, cd, state)
    local decide, items, boost = ruleOf(P, assign, cd).decide, P.items, P.boost
    local skill0, target = P.skill, P.target
    local skill, spend, made
    local held, kept = {}, {}
    -- A cast on one path of makers: its chance by skill, and for each reagent how a missing unit comes by
    -- skill, a price or its maker's cast, each worked out when first asked for.
    local function castOf(rec, above)
        local path = {}
        for i = 1, above and #above.path or 0 do path[i] = above.path[i] end
        path[#path + 1] = rec
        local cast = { rec = rec, path = path, chance = {}, yield = rec.output and rec.output.qty, gives = rec.grey > 0 }
        for j = 1, #rec.reagents do
            local g = rec.reagents[j]
            local it = items[g.item]
            cast[j] = { item = g.item, qty = g.qty, own = it and it.own, cast = cast, price = {}, maker = {} }
        end
        return cast
    end
    local function roll(cast)
        if not cast.gives then return end
        state = state * 16807 % SEED_MODULUS
        local p = cast.chance[skill]
        if not p then
            p = chanceAt(cast.rec, skill, boost)
            cast.chance[skill] = p
        end
        if state / SEED_MODULUS < p then skill = skill + 1 end
    end
    local used, learned, count, keys = {}, {}, 0, nil
    local function use(rec)
        if used[rec] then return end
        used[rec] = true
        count = count + 1
        learned[count] = rec
        for j = 1, #rec.needs do
            keys = keys or {}
            keys[rec.needs[j]] = true
        end
    end
    local gather
    gather = function(part)
        local item, qty = part.item, part.qty
        local need = qty
        local m = made[item]
        if m and m > 0 then
            local u = m < need and m or need
            made[item], need = m - u, need - u
        end
        local h = held[item]
        if h and h > 0 and need > 0 then
            local u = h < need and h or need
            held[item], need = h - u, need - u
            spend = spend + u * part.own
        end
        if need > REL then
            local price, maker = part.price[skill], part.maker[skill]
            if not price and not maker then
                local kind, unit, by = decide(item, skill, part.cast.path)
                if not kind then return false end
                if kind == "buy" then
                    price = unit
                    part.price[skill] = unit
                else
                    -- One cast for the maker whatever the skill.
                    maker = part[by] or castOf(by, part.cast)
                    part[by], part.maker[skill] = maker, maker
                end
            end
            if price then
                -- Units kept for the route's purchases stand in for them first, as in `take`.
                local k = kept[item]
                if k and k > 0 then
                    local u = k < need and k or need
                    kept[item], need = k - u, need - u
                    spend = spend + u * part.own
                end
                spend = spend + need * price
            else
                local have = qty - need
                while have < qty - REL do
                    for j = 1, #maker do
                        if not gather(maker[j]) then return false end
                    end
                    use(maker.rec)
                    roll(maker)
                    have = have + maker.yield
                end
                if have > qty then made[item] = (made[item] or 0) + have - qty end
            end
        end
        return true
    end
    -- One craft of the cooldown's recipe or, `onRoute`, of the point the skill stands at.
    local function craft(cast, onRoute)
        for j = 1, #cast do
            if not gather(cast[j]) then return false end
        end
        if onRoute and (skill >= target or assign[skill - skill0 + 1] ~= cast.rec) then
            local hands = {}
            for j = 1, #cast do hands[cast[j].item] = cast[j].qty end
            for item, n in pairs(hands) do made[item] = (made[item] or 0) + n end
            return true
        end
        use(cast.rec)
        roll(cast)
        local out = cast.rec.output
        if out then made[out.item] = (made[out.item] or 0) + out.qty end
        return true
    end
    local casts = {}
    local function playRoute()
        skill, spend, made = skill0, 0, {}
        for i = 1, #P.heldItems do held[P.heldItems[i]] = items[P.heldItems[i]].have end
        for i = 1, #P.keptItems do kept[P.keptItems[i]] = items[P.keptItems[i]].kept end
        for i = 1, count do used[learned[i]] = nil end
        count, keys = 0, nil
        if cd then
            casts[cd] = casts[cd] or castOf(cd)
            if not craft(casts[cd]) then return nil end
        end
        local guard = 0
        while skill < target do
            guard = guard + 1
            if guard > MAX_POINTS * 1000 then return nil end
            local rec = assign[skill - skill0 + 1]
            if not rec then
                skill = skill + 1
            else
                local cast = casts[rec]
                if not cast then
                    cast = castOf(rec)
                    casts[rec] = cast
                end
                if not craft(cast, true) then return nil end
            end
        end
        local fees, recoup = 0, 0
        for i = 1, count do fees = fees + learned[i].fee end
        for key in pairs(keys or NONE) do fees = fees + P.oneOffs[key].fee end
        for item, n in pairs(made) do
            local it = items[item]
            if it and n > 0 then recoup = recoup + n * it.sell end
        end
        return spend + fees - recoup
    end
    return function()
        local net = playRoute()
        P.work = P.work + P.N
        pace(P)
        return net
    end
end

-- What each point's crafts are drawn by: the logarithm of a miss, false where the point is sure, nil at a gap.
local function missLogs(P, assign)
    local logs = {}
    for k = 1, P.N do
        local rec = assign[k]
        if rec then
            local p = 1 / craftsOf(P, rec)[k - rec.klo + 1]
            logs[k] = p < 1 and log(1 - p) or false
        end
    end
    return logs
end

-- The spread's runs where every figure is whole and nothing on the route has a maker: sums of whole
-- numbers come out the same in any order, so a run needs its extra crafts and what they draw, not a
-- walk of its points. Answers the function that makes a run, or nil where a figure is not whole or a
-- run could pass what a number holds exactly.
local function wholeRuns(P, assign, fees, state)
    if fees % 1 ~= 0 then return nil end
    local logs = missLogs(P, assign)
    -- By random point: its logarithm, the last state that takes a second craft, and a craft's money but
    -- for what the bags hold. By item held: its units, prices, what a run draws, and each point's units.
    local count, lq, once, each = 0, {}, {}, {}
    local stock, byItem, scarce = {}, {}, false
    local base, bound, points = fees, fees, 0
    for k = 1, P.N do
        local rec = assign[k]
        if rec then
            points = points + 1
            local money, moved, most = 0, 0, 1
            local miss = logs[k]
            if miss then
                if miss >= 0 then return nil end
                most = 1 + floor(log(1 / SEED_MODULUS) / miss)
                count = count + 1
                local last = SEED_MODULUS - floor(SEED_MODULUS / craftsOf(P, rec)[k - rec.klo + 1])
                while floor(log((last + 1) / SEED_MODULUS) / miss) >= 1 do last = last + 1 end
                while last > 0 and floor(log(last / SEED_MODULUS) / miss) < 1 do last = last - 1 end
                lq[count], once[count] = miss, last
            end
            for j = 1, #rec.reagents do
                local item, qty = rec.reagents[j].item, rec.reagents[j].qty
                local it, unit = P.items[item], P.plain[item]
                if P.makersOf[item] or qty % 1 ~= 0 or it.buy and it.buy % 1 ~= 0 then return nil end
                if unit then
                    money, moved = money + qty * unit, moved + qty * unit
                else
                    if it.have % 1 ~= 0 or it.own % 1 ~= 0 or it.kept % 1 ~= 0 then return nil end
                    local st = byItem[item]
                    if not st then
                        st = { it = it, first = 0, used = 0, at = {}, extra = {} }
                        byItem[item], stock[#stock + 1] = st, st
                        scarce = scarce or not it.buy
                    end
                    st.first, st.at[k] = st.first + qty, qty
                    if miss then st.extra[count] = qty end
                    moved = moved + qty * (it.buy and it.buy > it.own and it.buy or it.own)
                end
            end
            local it = rec.output and P.items[rec.output.item]
            if it then
                local back = rec.output.qty * it.sell
                if rec.output.qty % 1 ~= 0 or it.sell % 1 ~= 0 then return nil end
                money, moved = money - back, moved + back
            end
            base, bound = base + money, bound + most * moved
            if miss then each[count] = money end
        end
    end
    if bound >= 4503599627370496 then return nil end
    local held, more = #stock, {}
    for h = 1, held do
        for i = 1, count do stock[h].extra[i] = stock[h].extra[i] or 0 end
    end
    -- The points a run served before an item only held ran out, the one it ran out at among them.
    local function servedShort()
        local served, i = 0, 0
        for h = 1, held do stock[h].used = 0 end
        for k = 1, P.N do
            if assign[k] then
                served = served + 1
                local n = 1
                if logs[k] then
                    i = i + 1
                    n = 1 + more[i]
                end
                for h = 1, held do
                    local st = stock[h]
                    st.used = st.used + (st.at[k] or 0) * n
                    if not st.it.buy and st.used > st.it.have then return served end
                end
            end
        end
        return served
    end
    return function()
        local net = base
        for h = 1, held do stock[h].used = stock[h].first end
        for i = 1, count do
            state = state * 16807 % SEED_MODULUS
            local n = 0
            if state <= once[i] then
                n = floor(log(state / SEED_MODULUS) / lq[i])
                net = net + n * each[i]
                for h = 1, held do stock[h].used = stock[h].used + n * stock[h].extra[i] end
            end
            if scarce then more[i] = n end
        end
        for h = 1, held do
            local it, fromBags = stock[h].it, stock[h].used
            local rest = fromBags - it.have
            if rest > 0 then
                if not it.buy then
                    P.lost = P.lost + servedShort()
                    pace(P)
                    return nil
                end
                local kept = it.kept < rest and it.kept or rest
                fromBags = it.have + kept
                net = net + (rest - kept) * it.buy
            end
            net = net + fromBags * it.own
        end
        P.work = P.work + points
        pace(P)
        return net
    end
end

-- The spread's runs by the walk, each point taking the crafts its chance drew.
local function walkedRuns(P, assign, state)
    local logs, draws, rule = missLogs(P, assign), {}, ruleOf(P, assign)
    local run = rule.draws or newPass(P, rule).draws
    return function()
        for k = 1, P.N do
            local miss = logs[k]
            draws[k] = miss == nil and 0 or 1
            if miss then
                state = state * 16807 % SEED_MODULUS
                draws[k] = 1 + floor(log(state / SEED_MODULUS) / miss)
            end
        end
        return run(assign, draws)
    end
end

-- The 90th percentile and the mean of the route's cost when each point takes the craft
-- count chance gives it: followed SPREAD_RUNS times on a seeded generator, every run costing
-- what the walk of its crafts does. Where held stock or made units bind, the cost bends at the stock and the
-- Cornish-Fisher figure of the expected counts' spread misses that bend; the runs do not.
-- The Cornish-Fisher figure stands where the runs cannot be afforded.
local function spreadOf(P, assign, W, variance, k3, quick)
    local net, cd = W.net, W.cd
    local cornish = net
    if variance > 0 then
        local sd = sqrt(variance)
        cornish = net + sd * (Z90 + (Z90 * Z90 - 1) * k3 / (6 * sd * sd * sd))
        if cornish < net then cornish = net end
    end
    if quick then return cornish, net, 0 end
    local N = P.N
    local runs = SPREAD_RUNS
    if N > 0 and runs * N > SPREAD_WORK then runs = floor(SPREAD_WORK / N) end
    -- A route whose crafts are random somewhere is followed, though its counts' spread at the
    -- margin cancels: a maker it also steps on can price that margin at nothing.
    local random, cast = variance > 0, false
    for k = 1, N do
        local rec = assign[k]
        if not random and rec and craftsOf(P, rec)[k - rec.klo + 1] > 1 then random = true end
        -- Its side casts' luck, or a cast's, is drawn craft by craft in the runs.
        if rec and rec.pointy then
            cast = true
            if not random and luckyMakers(P, rec, P.skill + k - 1, { [rec] = true }, 0) then random = true end
        end
    end
    if cd then random, cast = random or cd.p0 < 1, true end
    if not random or runs < 64 then return cornish, net, 0 end
    -- Side casts or a cast share points: such a route is played craft by craft, counted as the walk of its
    -- points it stands for. A run that outlasts an item only held, never bought or made, cannot finish:
    -- it counts as dearer than any that can, and towards the shortfall.
    local state = 1 + (P.skill * 7919 + P.target * 104729 + N * 31) % (SEED_MODULUS - 1)
    local run
    if cast then
        run = playedRuns(P, assign, cd, state)
    else
        pace(P)
        run = wholeRuns(P, assign, W.fees, state) or walkedRuns(P, assign, state)
    end
    local totals, sum, short, top = {}, 0, 0, net
    for r = 1, runs do
        local runNet = run()
        if runNet then
            totals[r] = runNet
            sum = sum + runNet
            if runNet > top then top = runNet end
        else
            totals[r] = huge
            short = short + 1
        end
    end
    sort(totals)
    local mean = short < runs and sum / (runs - short) or net
    -- A tenth of the runs or more cannot finish: no figure is one nine runs in ten stay under.
    if short * 10 >= runs then return nil, mean, short / runs end
    local p90 = totals[ceilOf(0.9 * runs)]
    if p90 == huge then p90 = top end
    if p90 < net then p90 = net end
    return p90, mean, short / runs
end

-- ── Answer ─────────────────────────────────────────────────────────────────

local function copyOpaque(dst, raw)
    if type(raw) ~= "table" then return dst end
    for key, value in pairs(raw) do
        if not KNOWN_FIELDS[key] and dst[key] == nil then dst[key] = value end
    end
    return dst
end

local function emptyTotals()
    return {
        spend = 0, fees = 0, recoup = 0, net = 0, effort = 0, surplus = 0, objective = 0, crafts = 0, points = 0,
        variance = 0, p90 = 0, mean = 0, shortfall = 0,
    }
end

local function emptyRoute(instance, P, why)
    local skill = type(instance) == "table" and instance.skill or nil
    local target = type(instance) == "table" and instance.target or nil
    local route = {
        skill = skill, target = target, reached = P and P.target or skill, steps = {}, learn = {},
        oneOffs = {}, items = {}, makes = {}, totals = emptyTotals(), dropped = P and P.dropped or {},
        work = P and P.work or 0,
    }
    if why then route.invalid = why end
    return route
end

-- A recipe's crafts for a point at s as its sourcing alone would give them, the side casts
-- its reagents are made by counted, stock aside: the runner-up's measure.
local function staticCrafts(W, rec, s)
    local p = chanceAt(rec, s, W.P.boost)
    if not rec.pointy then return 1 / p end
    local pts = p
    for j = 1, #rec.reagents do
        local kind, _, _, _, _, gp = W.decide(rec.reagents[j].item, s, { rec })
        if kind then pts = pts + rec.reagents[j].qty * gp end
    end
    return 1 / pts
end

-- Whether a recipe may not serve some point from k to j (places in the route).
local function barredIn(rec, k, j)
    local barred = rec.barred
    if not barred then return false end
    for x = k, j do
        if barred[x - rec.klo + 1] then return true end
    end
    return false
end

local function finish(P, assign, W, quick)
    local skill, N = P.skill, P.N
    local route = {
        skill = skill, target = P.target, reached = P.target, steps = {}, learn = {}, oneOffs = {},
        items = {}, makes = {}, dropped = P.dropped,
    }
    -- Spread: each point's craft cost at the margin, geometric craft counts.
    local variance, k3 = 0, 0
    local margin = {}
    W.margins = {}
    for k = 1, N do
        local rec = assign[k]
        local n = W.pointX[k]
        if rec and n then
            local s = skill + k - 1
            local inv = craftsOf(P, rec)[s - rec.lo + 1]
            local c = unitAtMargin(P, W, rec, s) or 0
            margin[k] = c * n
            local c2 = c * c
            if n == inv then
                variance = variance + c2 * (inv * inv - inv)
                k3 = k3 + c2 * c * (2 * inv * inv * inv - 3 * inv * inv + inv)
            else
                -- Crafts scaled from the step recipe's draw: its cumulants scaled with them.
                local p = chanceAt(rec, s, P.boost)
                variance = variance + c2 * n * n * (1 - p)
                k3 = k3 + c2 * c * n * n * n * (1 - p) * (2 - p)
            end
        end
    end
    if P.capped then route.capped = true end
    local net = W.net
    local cd = W.cd
    local p90, mean, shortfall = spreadOf(P, assign, W, variance, k3, quick)
    -- Steps: adjacent points with one recipe merged; gaps as their own steps. A step's cost
    -- is what its crafts and side crafts spend less what its own leftover units recoup; its
    -- effort is theirs too.
    local open = routeOpen(P, assign, cd)
    local raw = {}
    local k = 1
    -- The cooldown cast, a step of one craft at the skill: the first point's rest, where any
    -- is left, goes to the next step's crafts, which name the points after it.
    if cd then
        local makes
        for e, entry in ipairs(W.pointMakes[0] or {}) do
            makes = makes or {}
            makes[e] = { recipe = entry[1].id, item = entry[2], crafts = entry[3] }
        end
        local step = {
            recipe = cd.id, from = skill, to = skill + 1, points = 1, crafts = 1, effort = W.pointEffort[0] or 0,
            marginal = 0, makes = makes, chanceFrom = cd.p0, chanceTo = cd.p0, cooldown = true,
            craftVar = 0, sided = true, byPoint = { { skill = skill, crafts = 1, acq = W.pointAcq[0] } },
        }
        raw[#raw + 1] = { step, (W.pointCharge[0] or 0) - (W.pointRecoup[0] or 0) }
        route.steps[1] = copyOpaque(step, cd.raw)
        route.cooldown = { recipe = cd.id, chance = cd.p0, rest = assign[1] and true or false }
        if not assign[1] then k = 2 end
    end
    while k <= N do
        pace(P)
        local rec = assign[k]
        local j = k
        while j + 1 <= N and assign[j + 1] == rec do j = j + 1 end
        local from, to = skill + k - 1, skill + j
        local points = j - k + 1
        if cd and k == 1 then from, points = skill + 1, points - 1 end
        if rec then
            local crafts, own, marginal, effort = 0, 0, 0, 0
            local craftVar, sided = 0, false
            local makes, makeAt = nil, nil
            -- What each point did, for the page's whole casts.
            local byPoint = {}
            for x = k, j do
                local xn = W.pointX[x] or 0
                byPoint[#byPoint + 1] = { skill = skill + x - 1, crafts = xn, acq = W.pointAcq[x] }
                local inv = craftsOf(P, rec)[x - rec.klo + 1]
                crafts = crafts + xn
                -- The spread of the point's crafts: its draw's, scaled with them.
                if xn == inv then
                    craftVar = craftVar + inv * inv - inv
                else
                    sided = true
                    craftVar = craftVar + xn * xn * (1 - chanceAt(rec, skill + x - 1, P.boost))
                end
                own = own + (W.pointCharge[x] or 0) - (W.pointRecoup[x] or 0)
                effort = effort + (W.pointEffort[x] or 0)
                marginal = marginal + (margin[x] or 0)
                local list = W.pointMakes[x]
                if list then
                    makes, makeAt = makes or {}, makeAt or {}
                    for e = 1, #list do
                        local m, item, n = list[e][1], list[e][2], list[e][3]
                        local key = m.index .. ":" .. item
                        local at = makeAt[key]
                        if at then
                            at.crafts = at.crafts + n
                        else
                            at = { recipe = m.id, item = item, crafts = n }
                            makeAt[key] = at
                            makes[#makes + 1] = at
                        end
                    end
                end
            end
            local step = {
                recipe = rec.id, from = from, to = to, points = points, crafts = crafts, effort = effort,
                craftVar = craftVar, sided = sided or nil, byPoint = byPoint,
                marginal = roundCopper(marginal), makes = makes,
                chanceFrom = chanceAt(rec, from, P.boost),
                chanceTo = chanceAt(rec, to - 1, P.boost),
            }
            raw[#raw + 1] = { step, own }
            -- 2.9: the other recipe already paid for that serves the whole span at the lowest
            -- objective at the margin (a craft's money, of which only the kept share counts
            -- where it comes out ahead, plus its effort); what it reports is its money there.
            local bestAlt, bestObj, bestCost, bestCrafts
            for o = 1, #P.usable do
                local alt = P.usable[o]
                if alt.klo <= k and alt.khi >= j and alt ~= rec and open(alt) and not barredIn(alt, k, j) then
                    local sum, obj, n = 0, 0, 0
                    for x = k, j do
                        local c = unitAtMargin(P, W, alt, skill + x - 1)
                        if not c then
                            sum = nil
                            break
                        end
                        -- A point a cast took in part counts its rest alone.
                        local inv = staticCrafts(W, alt, skill + x - 1) * (W.pointT[x] or 1)
                        sum = sum + c * inv
                        obj = obj + ((c > 0 and c or P.keep * c) + alt.effort) * inv
                        n = n + inv
                    end
                    P.work = P.work + (j - k + 1)
                    pace(P)
                    if sum and (not bestObj or lessThan(obj, bestObj)) then
                        bestAlt, bestObj, bestCost, bestCrafts = alt, obj, sum, n
                    end
                end
            end
            if bestAlt then
                step.runnerUp = { recipe = bestAlt.id, cost = roundCopper(bestCost), crafts = bestCrafts }
            end
            route.steps[#route.steps + 1] = copyOpaque(step, rec.raw)
        else
            route.steps[#route.steps + 1] = { gap = true, from = from, to = to }
            if route.reached == P.target then route.reached = from end
        end
        k = j + 1
    end
    for i = 1, #W.useOrder do
        local rec = W.useOrder[i]
        if rec.fee > 0 then
            route.learn[#route.learn + 1] = copyOpaque({ recipe = rec.id, fee = rec.fee, atSkill = W.firstUse[rec] }, rec.raw)
        end
    end
    for i = 1, #W.oneOffOrder do
        local key = W.oneOffOrder[i]
        route.oneOffs[#route.oneOffs + 1] = { key = key, fee = P.oneOffs[key].fee, atSkill = W.oneOffUse[key] }
    end
    for i = 1, #W.makeOrder do
        local mk = W.makeOrder[i]
        route.makes[i] = { recipe = mk.recipe.id, item = mk.item, crafts = mk.crafts, atSkill = mk.atSkill }
    end
    for item, st in pairs(W.stats) do
        local left = W.made[item] or 0
        if left < 0 then left = 0 end
        local it = P.items[item]
        route.items[item] = {
            consumed = st.consumed, made = st.made, fromStock = st.fromStock, bought = st.bought,
            spent = roundCopper(st.spent), leftover = left,
            recoup = roundCopper(left * (it and it.sell or 0)), variance = st.variance, boughtVar = st.boughtVar,
            fromKept = st.fromKept,
        }
    end
    local spend, fees = roundCopper(W.spend), roundCopper(W.fees)
    local netC = roundCopper(net)
    -- Whole copper per step, the rounding left over on the last, so the steps and the fees
    -- add up to the net exactly.
    local placed = 0
    for i = 1, #raw - 1 do
        local c = roundCopper(raw[i][2])
        raw[i][1].cost = c
        placed = placed + c
    end
    if #raw > 0 then raw[#raw][1].cost = netC - fees - placed end
    route.totals = {
        spend = spend, fees = fees, recoup = spend + fees - netC, net = netC,
        effort = roundCopper(W.effort), surplus = roundCopper(W.left), objective = roundCopper(W.obj),
        crafts = W.pointCrafts + W.sideCrafts, points = W.points, variance = variance,
        p90 = p90 and roundCopper(p90), mean = roundCopper(mean), shortfall = shortfall,
    }
    route.work = P.work
    return route
end

-- ── Candidates and the final local search ──────────────────────────────────

local function assignKey(assign, N)
    local parts = {}
    for k = 1, N do parts[k] = assign[k] and assign[k].index or 0 end
    return concat(parts, ",")
end

local function newPool(P)
    return { P = P, seen = {}, best = nil, bestObj = nil, bestPoints = -1 }
end

-- Judges one candidate by the walk and keeps the best: the most points served first (a
-- point is left a gap only when no feasible route serves it), then the lowest objective;
-- ties keep the earlier.
local function offer(pool, assign)
    local P = pool.P
    local key = assignKey(assign, P.N)
    P.lost = P.lost + P.N
    pace(P)
    local seen = pool.seen[key]
    if seen ~= nil then return seen or nil end
    local obj, points = measure(P, assign)
    -- An objective past what a number holds compares with nothing: such a walk is no route.
    if not isNum(obj) then obj = nil end
    pool.seen[key] = obj or false
    if obj then
        local better = not pool.bestObj or points > pool.bestPoints
            or (points == pool.bestPoints and lessThan(obj, pool.bestObj))
        if better then
            local copy = {}
            for k = 1, P.N do copy[k] = assign[k] end
            pool.best, pool.bestObj, pool.bestPoints = copy, obj, points
        end
    end
    return obj
end

local function runsOf(assign, N)
    local runs = {}
    local k = 1
    while k <= N do
        local j = k
        while j + 1 <= N and assign[j + 1] == assign[k] do j = j + 1 end
        runs[#runs + 1] = { a = k, b = j, rec = assign[k] }
        k = j + 1
    end
    return runs
end

local function serves(rec, k)
    return rec.usable and k >= rec.klo and k <= rec.khi and rec.cost[k - rec.klo + 1] ~= huge
end

-- The order-free estimate that screens single-point moves and exchanges before the walk
-- judges them: each item's net demand at its convex cost (a surplus at sell, held units at
-- own, the rest at the acquisition), each fee and one-off once, and for each point what
-- the surrogate says the objective adds to the money there (`over`).
local function screenAdd(sc, rec, k, sign)
    local inv = (rec.xeff or rec.inv)[k - rec.klo + 1]
    local net = sc.net
    local reagents = rec.reagents
    for j = 1, #reagents do
        local item = reagents[j].item
        net[item] = (net[item] or 0) + sign * reagents[j].qty * inv
    end
    local out = rec.output
    if out then net[out.item] = (net[out.item] or 0) - sign * out.qty * inv end
    sc.cnt[rec] = (sc.cnt[rec] or 0) + sign
    for j = 1, #rec.needs do
        local key = rec.needs[j]
        sc.keyCnt[key] = (sc.keyCnt[key] or 0) + sign
    end
end

local function newScreen(P, assign)
    local sc = {
        P = P, net = {}, cnt = {}, keyCnt = {}, acq = {}, decide = newSourcing(P, routeOpen(P, assign)),
        before = {}, items = {}, recBefore = {}, recs = {}, keyBefore = {}, keys = {},
    }
    for k = 1, P.N do
        local rec = assign[k]
        if rec then screenAdd(sc, rec, k, 1) end
    end
    P.work = P.work + P.N
    pace(P)
    return sc
end

local function screenItemCost(sc, item, n)
    local it = sc.P.items[item]
    local sell = it and it.sell or 0
    if n <= 0 then return sell * n end
    local have = it and it.have or 0
    local own = it and it.own or 0
    if n <= have then return own * n end
    local acq = sc.acq[item]
    if not acq then
        local kind, unit = sc.decide(item, sc.P.target - 1, {})
        acq = kind and unit or sc.P.bigPrice
        sc.acq[item] = acq
    end
    return own * have + acq * (n - have)
end

-- The change of the estimate if each { k, old, new } in `changes` were made. The scratch
-- tables are the screen's own and are emptied before it returns.
local function screenNote(sc, rec)
    local before, items = sc.before, sc.items
    local net = sc.net
    local reagents = rec.reagents
    for j = 1, #reagents do
        local id = reagents[j].item
        if before[id] == nil then
            before[id] = net[id] or 0
            items[#items + 1] = id
        end
    end
    local out = rec.output
    if out and before[out.item] == nil then
        before[out.item] = net[out.item] or 0
        items[#items + 1] = out.item
    end
    if sc.recBefore[rec] == nil then
        sc.recBefore[rec] = sc.cnt[rec] or 0
        sc.recs[#sc.recs + 1] = rec
    end
    local needs = rec.needs
    for j = 1, #needs do
        local key = needs[j]
        if sc.keyBefore[key] == nil then
            sc.keyBefore[key] = sc.keyCnt[key] or 0
            sc.keys[#sc.keys + 1] = key
        end
    end
end

local function screenDelta(sc, changes)
    local P = sc.P
    for i = 1, #changes do
        screenNote(sc, changes[i][2])
        screenNote(sc, changes[i][3])
    end
    local d = 0
    for i = 1, #changes do
        local c = changes[i]
        local k, old, new = c[1], c[2], c[3]
        screenAdd(sc, old, k, -1)
        screenAdd(sc, new, k, 1)
        d = d + new.over[k - new.klo + 1] - old.over[k - old.klo + 1]
    end
    local before, items = sc.before, sc.items
    for i = #items, 1, -1 do
        local id = items[i]
        d = d + screenItemCost(sc, id, sc.net[id]) - screenItemCost(sc, id, before[id])
        before[id] = nil
        items[i] = nil
    end
    local recBefore, recs = sc.recBefore, sc.recs
    for i = #recs, 1, -1 do
        local rec = recs[i]
        local was, now = recBefore[rec] > 0, (sc.cnt[rec] or 0) > 0
        if was ~= now then d = d + (now and rec.fee or -rec.fee) end
        recBefore[rec] = nil
        recs[i] = nil
    end
    local keyBefore, keys = sc.keyBefore, sc.keys
    for i = #keys, 1, -1 do
        local key = keys[i]
        local was, now = keyBefore[key] > 0, (sc.keyCnt[key] or 0) > 0
        if was ~= now then d = d + (now and P.oneOffs[key].fee or -P.oneOffs[key].fee) end
        keyBefore[key] = nil
        keys[i] = nil
    end
    for i = #changes, 1, -1 do
        local c = changes[i]
        screenAdd(sc, c[3], c[1], -1)
        screenAdd(sc, c[2], c[1], 1)
    end
    P.work = P.work + 2 * #changes
    return d
end

-- Whether a walk's objective and points beat the pool's best.
local function walkBetter(pool, obj, points)
    if not obj then return false end
    return points > pool.bestPoints or (points == pool.bestPoints and lessThan(obj, pool.bestObj))
end

-- First-improvement local search judged by the walk, over the moves a person checking the
-- route by hand would try: close one fee recipe (its points go to their cheapest recipe
-- already paid for), open one (it takes the points where it is cheaper), open a maker the
-- route's recipes consume by giving it one point, move a boundary, give a span another
-- recipe, put two adjacent spans in the other order, re-assign one point, exchange the
-- recipes of two points. A move is a list of { point, old recipe, new recipe }.
local function descend(P, pool)
    local N = P.N
    local startWork = searchWork(P)
    local function budgetLeft()
        pace(P)
        return searchWork(P) - startWork < POLISH_WORK and searchWork(P) < P.searchEnd and not stopped(P)
    end
    local function costAt(rec, x)
        return rec.cost[x - rec.klo + 1]
    end
    if not pool.best then return end
    local sc = newScreen(P, pool.best)
    local base
    -- The walk judges a move unless the order-free estimate rules it out: a move touching
    -- only bought reagents and sold outputs (which the estimate states exactly) that gains
    -- nothing, or one touching held, made or maker-sourced items that the estimate puts
    -- clearly above no gain. `force` sends it to the walk regardless, and so does the second
    -- search (`P.deep`).
    local function try(changes, force)
        pace(P)
        if #changes == 0 then return false end
        if not force and not P.deep then
            local nonlinear = false
            for i = 1, #changes do
                local c = changes[i]
                if c[2].nonlinear or c[3].nonlinear then
                    nonlinear = true
                    break
                end
            end
            local d = screenDelta(sc, changes)
            if not nonlinear and d >= -tolOf(pool.bestObj, 0) then return false end
            if nonlinear and d > SCREEN_SLACK * abs(pool.bestObj) then return false end
        end
        local best = pool.best
        local cand = {}
        for x = 1, N do cand[x] = best[x] end
        local x0 = N
        for i = 1, #changes do
            local x = changes[i][1]
            cand[x] = changes[i][3]
            if x < x0 then x0 = x end
        end
        if not base or base.assign ~= best then base = resumable(P, best) end
        local obj, points = measure(P, cand, base, x0, nil, base and sameUse(base, changes))
        if isNum(obj) and walkBetter(pool, obj, points) then
            pool.best, pool.bestObj, pool.bestPoints = cand, obj, points
            sc = newScreen(P, cand)
            base = resumable(P, cand, base, x0)
            return true
        end
        return false
    end
    -- Small instances try every single point and every exchange of two points by the walk.
    local fine = N <= FINE_POINTS
    for _ = 1, POLISH_SWEEPS do
        local improved = false
        local used, paid
        local function refreshUse()
            used, paid = {}, {}
            for x = 1, N do
                local rec = pool.best[x]
                if rec then
                    used[rec] = true
                    for j = 1, #rec.needs do paid[rec.needs[j]] = true end
                end
            end
        end
        refreshUse()
        local function paidFor(rec)
            if not used[rec] and rec.fee ~= 0 then return false end
            for j = 1, #rec.needs do
                local key = rec.needs[j]
                if not paid[key] and P.oneOffs[key].fee ~= 0 then return false end
            end
            return true
        end
        -- Close one fee recipe.
        for i = 1, #P.usable do
            if not budgetLeft() then return end
            local rec = P.usable[i]
            if rec.fee ~= 0 and used[rec] then
                local changes, ok = {}, true
                for x = rec.klo, rec.khi do
                    if pool.best[x] == rec then
                        local opts = P.options[x]
                        local alt, ac = nil, huge
                        for pass = 1, 2 do
                            for o = 1, #opts do
                                local r2 = opts[o]
                                if r2 ~= rec and (pass == 2 or paidFor(r2)) then
                                    local c = costAt(r2, x)
                                    if c < ac then alt, ac = r2, c end
                                end
                            end
                            if alt then break end
                        end
                        if not alt then
                            ok = false
                            break
                        end
                        changes[#changes + 1] = { x, rec, alt }
                    end
                end
                if ok and try(changes) then
                    improved = true
                    refreshUse()
                end
            end
        end
        -- Open one fee recipe where it is cheaper (with its one-offs, when it needs them).
        for i = 1, #P.usable do
            if not budgetLeft() then return end
            local rec = P.usable[i]
            if rec.fee ~= 0 and not used[rec] then
                local changes = {}
                for x = rec.klo, rec.khi do
                    local cur = pool.best[x]
                    if cur and costAt(rec, x) < costAt(cur, x) then changes[#changes + 1] = { x, cur, rec } end
                end
                P.work = P.work + (rec.khi - rec.klo + 1)
                if try(changes) then
                    improved = true
                    refreshUse()
                end
            end
        end
        -- A maker whose output the route consumes, given the point where it costs least extra.
        for i = 1, #P.usable do
            if not budgetLeft() then return end
            local m = P.usable[i]
            if not used[m] and m.fee > 0 and m.output then
                local consumed = false
                local users = P.consumers[m.output.item]
                if users then
                    for j = 1, #users do
                        if used[users[j]] then
                            consumed = true
                            break
                        end
                    end
                end
                if consumed then
                    local bk, bc = nil, huge
                    for x = m.klo, m.khi do
                        local cur = pool.best[x]
                        if cur then
                            local extra = costAt(m, x) - costAt(cur, x)
                            if extra < bc then bk, bc = x, extra end
                        end
                    end
                    if bk and try({ { bk, pool.best[bk], m } }, true) then
                        improved = true
                        refreshUse()
                    end
                end
            end
        end
        -- Move a boundary, one point at a time while it pays.
        local runs = runsOf(pool.best, N)
        for i = 1, #runs - 1 do
            if not budgetLeft() then return end
            local L, R = runs[i], runs[i + 1]
            if L.rec and R.rec and pool.best[L.b] == L.rec and pool.best[R.a] == R.rec then
                local k = L.b
                while k >= L.a and serves(R.rec, k) and pool.best[k] == L.rec do
                    if not try({ { k, L.rec, R.rec } }) then break end
                    improved = true
                    k = k - 1
                end
                k = R.a
                while k <= R.b and serves(L.rec, k) and pool.best[k] == R.rec do
                    if not try({ { k, R.rec, L.rec } }) then break end
                    improved = true
                    k = k + 1
                end
            end
        end
        -- Give a span another recipe that serves all of it.
        runs = runsOf(pool.best, N)
        for i = 1, #runs do
            if not budgetLeft() then return end
            local run = runs[i]
            if run.rec and pool.best[run.a] == run.rec and pool.best[run.b] == run.rec then
                local opts = P.options[run.a]
                for o = 1, #opts do
                    local alt = opts[o]
                    if alt ~= run.rec and alt.khi >= run.b then
                        local changes = {}
                        for x = run.a, run.b do
                            if not serves(alt, x) then
                                changes = nil
                                break
                            end
                            changes[#changes + 1] = { x, run.rec, alt }
                        end
                        if changes and try(changes) then
                            improved = true
                            break
                        end
                    end
                end
            end
        end
        -- Two adjacent spans in the other order.
        runs = runsOf(pool.best, N)
        for i = 1, #runs - 1 do
            if not budgetLeft() then return end
            local L, R = runs[i], runs[i + 1]
            if L.rec and R.rec and pool.best[L.a] == L.rec and pool.best[R.b] == R.rec then
                local lenR = R.b - R.a + 1
                local changes = {}
                for x = L.a, R.b do
                    local rec = (x < L.a + lenR) and R.rec or L.rec
                    if not serves(rec, x) then
                        changes = nil
                        break
                    end
                    if rec ~= pool.best[x] then changes[#changes + 1] = { x, pool.best[x], rec } end
                end
                if changes and try(changes) then improved = true end
            end
        end
        -- Single points, then exchanges of two points' recipes (on a large instance, only
        -- between points whose recipes touch held, made or maker-sourced items: elsewhere
        -- an exchange gains nothing two single moves would not).
        local gain = -tolOf(pool.bestObj, 0)
        for x = 1, N do
            if not budgetLeft() then return end
            local cur = pool.best[x]
            local opts = P.options[x]
            if not cur then
                -- A gap where no whole route was feasible: what held stock is left may still
                -- serve it, one more point.
                for o = 1, #opts do
                    if serves(opts[o], x) and try({ { x, false, opts[o] } }, true) then
                        improved = true
                        break
                    end
                end
            elseif #opts > 1 then
                local change = { x, cur, cur }
                local changes = { change }
                local alt, d = nil, gain
                local here = costAt(cur, x)
                for o = 1, #opts do
                    local r2 = opts[o]
                    if r2 ~= cur and serves(r2, x) then
                        if fine then
                            if try({ { x, cur, r2 } }, true) then
                                improved = true
                                break
                            end
                        else
                            local dd
                            if cur.nonlinear or r2.nonlinear then
                                change[3] = r2
                                dd = screenDelta(sc, changes)
                            else
                                -- Both price only bought reagents and a sold output, which
                                -- their surrogate costs state exactly (the effort and the
                                -- floor at the point's own charge with them); the screen is
                                -- needed only when a fee or one-off would change hands.
                                dd = costAt(r2, x) - here
                                P.work = P.work + 1
                                if dd < d and (r2.fee ~= 0 or cur.fee ~= 0 or #r2.needs > 0 or #cur.needs > 0) then
                                    change[3] = r2
                                    dd = screenDelta(sc, changes)
                                end
                            end
                            if dd < d then alt, d = r2, dd end
                        end
                    end
                end
                if alt and try({ { x, cur, alt } }, true) then improved = true end
            end
        end
        local pts = {}
        for x = 1, N do
            local rec = pool.best[x]
            if rec and (fine or rec.nonlinear) then pts[#pts + 1] = x end
        end
        for i = 1, #pts - 1 do
            if not budgetLeft() then return end
            for j = i + 1, #pts do
                local x, y = pts[i], pts[j]
                local a, b = pool.best[x], pool.best[y]
                if a and b and a ~= b and serves(b, x) and serves(a, y) then
                    if try({ { x, a, b }, { y, b, a } }, fine) then improved = true end
                end
            end
        end
        if not improved then break end
    end
end

-- The fee recipes and one-offs an assignment pays for, as the walk counts them.
local function usedPaid(assign, N)
    local used, paid = {}, {}
    for x = 1, N do
        local rec = assign[x]
        if rec and not used[rec] then
            used[rec] = true
            for j = 1, #rec.needs do paid[rec.needs[j]] = true end
        end
    end
    return used, paid
end

local function paidUnder(P, used, paid, rec)
    if rec.fee ~= 0 and not used[rec] then return false end
    for j = 1, #rec.needs do
        local key = rec.needs[j]
        if not paid[key] and P.oneOffs[key].fee ~= 0 then return false end
    end
    return true
end

-- An assignment with the open state changed in one compound step: `close` stops paying for
-- a fee recipe and `drop` for a one-off (their points, and those of recipes left without a
-- one-off, go to the cheapest recipe still paid for), `open` pays for a fee recipe and its
-- one-offs, `key` for a one-off; each point then takes a newly paid recipe where the
-- surrogate puts it below the point's own. Nil when a point is left with nowhere to go or
-- nothing changes.
local function kicked(P, base, close, open, key, drop)
    local N = P.N
    local used, paid = usedPaid(base, N)
    local before = {}
    for rec in pairs(used) do before[rec] = true end
    local paidBefore = {}
    for k in pairs(paid) do paidBefore[k] = true end
    if close then
        used[close] = nil
        paid = {}
        for rec in pairs(used) do
            for j = 1, #rec.needs do paid[rec.needs[j]] = true end
        end
    end
    if open then
        used[open] = true
        for j = 1, #open.needs do paid[open.needs[j]] = true end
    end
    if key then paid[key] = true end
    -- A recipe whose reagent nothing supplies but makers needing the dropped one-off would
    -- pay for it again: it goes too.
    local starved = {}
    if drop then
        paid[drop] = nil
        for rec in pairs(used) do
            for j = 1, #rec.needs do
                if rec.needs[j] == drop then used[rec] = nil end
            end
        end
        for i = 1, #P.usable do
            local rec = P.usable[i]
            for j = 1, #rec.reagents do
                local item = rec.reagents[j].item
                local it = P.items[item]
                local makers = P.makersOf[item]
                if makers and not (it and (it.buy or it.have > 0)) then
                    local all = true
                    for g = 1, #makers do
                        local needsDrop = false
                        for n = 1, #makers[g].needs do
                            if makers[g].needs[n] == drop then needsDrop = true end
                        end
                        if not needsDrop then all = false end
                    end
                    if all then starved[rec] = true end
                end
            end
        end
    end
    local cand = {}
    local changed = false
    for x = 1, N do
        pace(P)
        local cur = base[x]
        local opts = P.options[x]
        local forced = not cur or cur == close or starved[cur] or not paidUnder(P, used, paid, cur)
        local pick, pc = false, huge
        if not forced then pick, pc = cur, cur.cost[x - cur.klo + 1] end
        for o = 1, #opts do
            local rec = opts[o]
            if rec ~= cur and rec ~= close and not starved[rec] and paidUnder(P, used, paid, rec)
                and (forced or rec == open or not paidUnder(P, before, paidBefore, rec)) then
                local c = rec.cost[x - rec.klo + 1]
                if c < pc then pick, pc = rec, c end
            end
        end
        P.work = P.work + #opts
        if cur and not pick then return nil end
        cand[x] = pick
        if pick ~= cur then changed = true end
    end
    if not changed then return nil end
    return cand
end

-- A consumer given one point and a maker the points before it that make what that point
-- uses, chosen where the surrogate puts the changes at their least. A made unit is worth
-- what it saves its consumer, which no single change shows.
local function paired(P, base, m, c)
    local item = m.output.item
    local need
    for j = 1, #c.reagents do
        if c.reagents[j].item == item then need = c.reagents[j].qty end
    end
    local function extra(rec, x)
        local cur = base[x]
        if not cur or cur == rec or cur == m or cur == c then return nil end
        local d = rec.cost[x - rec.klo + 1] - cur.cost[x - cur.klo + 1]
        if d == huge or d ~= d then return nil end
        return d
    end
    local best, by, bxs = huge, nil, nil
    for y = c.klo, c.khi do
        local ec = extra(c, y)
        if ec then
            local want = need * (c.xeff or c.inv)[y - c.klo + 1]
            local xs = {}
            for x = m.klo, (m.khi < y - 1 and m.khi or y - 1) do
                local em = extra(m, x)
                if em then xs[#xs + 1] = { x, em } end
            end
            sort(xs, function(u, v)
                if u[2] ~= v[2] then return u[2] < v[2] end
                return u[1] < v[1]
            end)
            local made, sum, picked = 0, ec, {}
            for i = 1, #xs do
                if made >= want then break end
                local x = xs[i][1]
                made = made + m.output.qty * (m.xeff or m.inv)[x - m.klo + 1]
                sum = sum + xs[i][2]
                picked[#picked + 1] = x
            end
            if made >= want - REL * want and sum < best then best, by, bxs = sum, y, picked end
            P.work = P.work + #xs
        end
    end
    if not by then return nil end
    local cand = {}
    for x = 1, P.N do cand[x] = base[x] end
    cand[by] = c
    for i = 1, #bxs do cand[bxs[i]] = m end
    return cand
end

-- Whether a recipe uses an item.
local function consumes(rec, item)
    for j = 1, #rec.reagents do
        if rec.reagents[j].item == item then return true end
    end
    return false
end

-- The runs `user` and the `maker` run right after it in the other order, the maker's points
-- first; nil where a recipe does not serve a point it would take.
local function makerFirst(P, base, user, maker)
    local cand = {}
    for x = 1, P.N do cand[x] = base[x] end
    local split = user.a + maker.b - maker.a + 1
    for x = user.a, maker.b do
        local rec = x < split and maker.rec or user.rec
        if not serves(rec, x) then return nil end
        cand[x] = rec
    end
    return cand
end

-- After a compound step, every point takes the single recipe change the walk prefers; then
-- each point on a recipe sharing a held, made or maker-sourced item may move to another
-- point, the point it leaves taking its best other recipe (stock that runs out at one
-- point is better spent at another).
local function settleKick(P, sub)
    local N = P.N
    local base
    local function over()
        pace(P)
        return searchWork(P) >= P.kickEnd or stopped(P)
    end
    local function try(cand, x0)
        if not base or base.assign ~= sub.best then base = resumable(P, sub.best) end
        local obj, points = measure(P, cand, base, x0)
        if walkBetter(sub, obj, points) then
            sub.best, sub.bestObj, sub.bestPoints = cand, obj, points
            base = resumable(P, cand, base, x0)
            return true
        end
        return false
    end
    local function copyBest()
        local cand = {}
        for y = 1, N do cand[y] = sub.best[y] end
        return cand
    end
    for _ = 1, KICK_SWEEPS do
        local improved = false
        for x = 1, N do
            if over() then return end
            local cur = sub.best[x]
            if cur then
                local opts = P.options[x]
                for o = 1, #opts do
                    local rec = opts[o]
                    if rec ~= sub.best[x] and serves(rec, x) then
                        local cand = copyBest()
                        cand[x] = rec
                        if try(cand, x) then improved = true end
                    end
                end
            end
        end
        for x = 1, N do
            if over() then return end
            local a = sub.best[x]
            if a and a.nonlinear then
                for y = 1, N do
                    if y ~= x and sub.best[x] == a and sub.best[y] ~= a and serves(a, y) then
                        local opts = P.options[x]
                        for o = 1, #opts do
                            local rec = opts[o]
                            if rec ~= a and serves(rec, x) then
                                local cand = copyBest()
                                cand[y], cand[x] = a, rec
                                if try(cand, x < y and x or y) then
                                    improved = true
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
        if not improved then break end
    end
end

-- The walk-judged search, then on routes short enough its compound steps: open, close or
-- swap a fee recipe, pay for a one-off or stop paying for one, start a maker feeding a
-- consumer, or put a maker's span before the span next to it that uses its product, each
-- followed by single-point changes and relocations judged by the walk. A route can need a
-- different fee recipe and its held-stock points moved at once, which no single change, and
-- no surrogate price for the held item, reaches; a maker the order-free surrogate put after
-- its product's user makes what nothing uses, and only the rebalancing after the two change
-- places shows what it saves.
local function polish(P, pool)
    descend(P, pool)
    if not pool.best or P.N > FINE_POINTS or stopped(P) then return end
    P.kickEnd = searchWork(P) + KICK_WORK
    if P.kickEnd > P.searchEnd then P.kickEnd = P.searchEnd end
    settleKick(P, pool)
    local keys = oneOffKeys(P)
    local usable = P.usable
    for _ = 1, KICK_ROUNDS do
        local base = pool.best
        local used, paid = usedPaid(base, P.N)
        local steps = {}
        for i = 1, #usable do
            local rec = usable[i]
            if rec.fee ~= 0 then
                if used[rec] then
                    steps[#steps + 1] = { rec, false }
                    for j = 1, #usable do
                        local b = usable[j]
                        if b.fee ~= 0 and not used[b] and b.klo <= rec.khi and rec.klo <= b.khi then
                            steps[#steps + 1] = { rec, b }
                        end
                    end
                else
                    steps[#steps + 1] = { false, rec }
                end
            end
        end
        for i = 1, #keys do
            if P.oneOffs[keys[i]].fee ~= 0 then
                if paid[keys[i]] then
                    steps[#steps + 1] = { false, false, false, keys[i] }
                else
                    steps[#steps + 1] = { false, false, keys[i] }
                end
            end
        end
        -- A consumer already on the route too: another point of it wants the maker points
        -- that feed that point, and neither comes in alone.
        for i = 1, #P.makerList do
            local m = P.makerList[i]
            local users = m.usable and P.consumers[m.output.item]
            if users then
                for j = 1, #users do
                    local c = users[j]
                    if c ~= m and c.usable then steps[#steps + 1] = { m, c, pair = true } end
                end
            end
        end
        local runs = runsOf(base, P.N)
        for i = 1, #runs - 1 do
            local user, maker = runs[i], runs[i + 1]
            if user.rec and maker.rec and maker.rec.output and consumes(user.rec, maker.rec.output.item) then
                steps[#steps + 1] = { user, maker, before = true }
            end
        end
        -- Every step is walked once, and the cheapest are settled first while work remains.
        local subs = {}
        for i = 1, #steps do
            pace(P)
            if searchWork(P) >= P.kickEnd or stopped(P) then break end
            local step = steps[i]
            local cand
            if step.before then
                cand = makerFirst(P, base, step[1], step[2])
            elseif step.pair then
                cand = paired(P, base, step[1], step[2])
            else
                cand = kicked(P, base, step[1], step[2], step[3], step[4])
            end
            if cand then
                local sub = newPool(P)
                offer(sub, cand)
                if sub.best then
                    sub.order = i
                    subs[#subs + 1] = sub
                end
            end
        end
        sort(subs, function(a, b)
            if a.bestPoints ~= b.bestPoints then return a.bestPoints > b.bestPoints end
            if a.bestObj ~= b.bestObj then return a.bestObj < b.bestObj end
            return a.order < b.order
        end)
        local adopted = false
        for i = 1, #subs do
            if searchWork(P) >= P.kickEnd or stopped(P) then return end
            local sub = subs[i]
            settleKick(P, sub)
            if pool.bestPoints < sub.bestPoints
                or (pool.bestPoints == sub.bestPoints and lessThan(sub.bestObj, pool.bestObj)) then
                pool.best, pool.bestObj, pool.bestPoints = sub.best, sub.bestObj, sub.bestPoints
                adopted = true
                break
            end
        end
        if not adopted then return end
        descend(P, pool)
        settleKick(P, pool)
    end
end

-- Every assignment judged by the walk, when they are few enough: held stock makes choosing
-- where to spend it a knapsack, which no local search settles exactly. The feasible one of
-- the lowest objective, ties to the least recipe ids from the first point; where none is,
-- the same over the longest first run of points some assignment serves, the rest a gap,
-- inside the same work again; nil when there are too many or none is feasible.
local function exhaustive(P)
    local N, options = P.N, P.options
    if P.barred then
        -- Only the recipes each point allows are walked.
        local allowed = {}
        for k = 1, N do
            local list = {}
            for _, rec in ipairs(options[k]) do
                if not (rec.barred and rec.barred[k - rec.klo + 1]) then list[#list + 1] = rec end
            end
            allowed[k] = list
        end
        options = allowed
    end
    local count = 1
    for k = 1, N do
        local n = #options[k]
        if n > 0 then count = count * n end
        if count * N > EXACT_WORK then return nil end
    end
    -- An assignment differs from the one before it from some point on: each rule's walk starts there.
    local work, tick = 0, P.tick
    local single = #askedOpen(P) == 0
    local rule, rules, walkers = single and ruleOf(P, {}), P.rules, {}
    for upto = N, 1, -1 do
        local idx, assign = {}, {}
        for k = 1, N do
            idx[k] = 1
            assign[k] = k <= upto and options[k][1] or false
        end
        for i = 1, #walkers do walkers[i].from = 1 end
        local best, bestObj
        while true do
            work = work + N
            if tick then pace(P) end
            if not single then rule = ruleOf(P, assign) end
            if not rule.next then
                if P.rules ~= rules then rules, walkers = P.rules, {} end
                newPass(P, rule).from = 1
                walkers[#walkers + 1] = rule
            end
            local obj = rule.next(assign, rule.from)
            rule.from = N + 1
            if isNum(obj) then
                local keep = not best or lessThan(obj, bestObj)
                if not keep and not lessThan(bestObj, obj) then
                    for k = 1, N do
                        local a, b = assign[k], best[k]
                        if a ~= b then
                            keep = a and (not b or a.id < b.id)
                            break
                        end
                    end
                end
                if keep then
                    best, bestObj = {}, obj
                    for k = 1, N do best[k] = assign[k] end
                end
            end
            local k = upto
            while k >= 1 do
                local opts = options[k]
                if #opts > 1 then
                    if idx[k] < #opts then
                        idx[k] = idx[k] + 1
                        assign[k] = opts[idx[k]]
                        break
                    end
                    idx[k] = 1
                    assign[k] = opts[1]
                end
                k = k - 1
            end
            if k < 1 then break end
            for i = 1, #walkers do
                if k < walkers[i].from then walkers[i].from = k end
            end
        end
        if best or work > EXACT_WORK then return best end
    end
    return nil
end

-- A route that is always feasible: each point its cheapest recipe whose reagents need no
-- held-only stock, else a gap.
local function safeAssign(P)
    local assign = {}
    for k = 1, P.N do
        local opts = P.options[k]
        local s = P.skill + k - 1
        local best, bc = false, huge
        P.lost = P.lost + #opts
        pace(P)
        for j = 1, #opts do
            local rec = opts[j]
            local ok = true
            for g = 1, #rec.reagents do
                if not P.decide(rec.reagents[g].item, s, { rec }) then
                    ok = false
                    break
                end
            end
            local c = rec.cost[k - rec.klo + 1]
            if ok and c < bc then best, bc = rec, c end
        end
        assign[k] = best
    end
    return assign
end

-- Sweeps the coupled items, each set to the price its net demand under the state's
-- assignment calls for, bisecting where that price flips the demand back. Every
-- assignment visited is offered. Returns whether a price moved.
local function couple(P, st, pool, coupled, assign)
    local priceMoved = false
    for _ = 1, COUPLING_SWEEPS do
        local sweepMoved = false
        for i = 1, #coupled do
            pace(P)
            if stopped(P) then return priceMoved end
            local item = coupled[i]
            local n = demandOf(P, assign, item)
            local lo, hi = consistentRange(P, item, n)
            local cur = P.price[item]
            if not cur then
                local kind, unit = P.decide(item, P.target - 1, {})
                cur = kind and unit or P.bigPrice
            end
            if cur < lo - tolOf(cur, lo) or cur > hi + tolOf(cur, hi) then
                local goal = cur < lo and lo or hi
                setItemPrice(P, st, item, goal)
                assign = stateAssign(P, st)
                offer(pool, assign)
                priceMoved, sweepMoved = true, true
                local n2 = demandOf(P, assign, item)
                local lo2, hi2 = consistentRange(P, item, n2)
                if goal < lo2 - tolOf(goal, lo2) or goal > hi2 + tolOf(goal, hi2) then
                    -- The regime flipped back: bisect between the two prices.
                    local a, b = cur, goal
                    for _ = 1, BISECTIONS do
                        if stopped(P) then return priceMoved end
                        local mid = (a + b) / 2
                        setItemPrice(P, st, item, mid)
                        assign = stateAssign(P, st)
                        offer(pool, assign)
                        local n3 = demandOf(P, assign, item)
                        local lo3, hi3 = consistentRange(P, item, n3)
                        if mid < lo3 - tolOf(mid, lo3) then
                            if a < b then a = mid else b = mid end
                        elseif mid > hi3 + tolOf(mid, hi3) then
                            if a < b then b = mid else a = mid end
                        else
                            break
                        end
                    end
                end
            end
        end
        if not sweepMoved then break end
    end
    return priceMoved
end

-- The surrogate's makers open as the state has them, and every cost and best recomputed.
local function reprice(P, st)
    local open, paid = {}, {}
    for rec in pairs(st.open) do open[rec] = true end
    for key in pairs(st.paid) do paid[key] = true end
    P.openSet, P.paidSet = open, paid
    refreshSourcing(P)
    computeAllCosts(P)
    refreshBest(P, st)
end

-- ── The second search ──────────────────────────────────────────────────────
-- The first search ends where no change of one point or one span (on short routes, no compound
-- step either) lowers the objective. A maker and a recipe using its product can be worth using
-- only together, each over many points, and no such change reaches that. The second starts
-- again from routes that take them together, of two kinds: for each item the route can both
-- make and use, the surrogate's routes at prices between its vendor price and its acquisition,
-- bisected towards where its makers and users balance, with every fee recipe that makes or uses
-- it counted paid for (`probe`); and for each maker and each recipe using its product, the two
-- brought in at once (`windowPair`). The best route of each kind is polished as the first
-- search's was, then the best route found is searched again with every move the first screened
-- out walked. The first search's route stands unless one of these is better.

-- The points from lo to hi, and what working out their bests again costs (bestAt's work).
local function bestWork(P, lo, hi)
    local w = 0
    for k = lo, hi do w = w + #P.options[k] end
    P.lost = P.lost + (hi - lo + 1)
    return w
end

-- An item is probed only when opening and closing its fee recipes and one price, set back
-- after, fit in what is left of the probes' share, and each further price only while it and the
-- closing still fit.
local function probe(P, st, pool, coupled)
    for i = 1, #coupled do
        local item = coupled[i]
        if P.madeHere[item] and searchWork(P) < P.probeEnd and not stopped(P) then
            -- The fee recipes making or using the item, and the one-offs they need, not yet
            -- paid for; the points whose bests that changes; and those one price changes.
            local opened, keys, olo, ohi, clo, chi, step = {}, {}, P.N + 1, 0, P.N + 1, 0, 0
            local function gather(list)
                if not list then return end
                for j = 1, #list do
                    local rec = list[j]
                    if rec.usable then
                        if rec.fee ~= 0 and not st.open[rec] then
                            st.open[rec] = true
                            opened[#opened + 1] = rec
                            if rec.klo < olo then olo = rec.klo end
                            if rec.khi > ohi then ohi = rec.khi end
                        end
                        for n = 1, #rec.needs do
                            local key = rec.needs[n]
                            if not st.paid[key] and P.oneOffs[key].fee ~= 0 then
                                st.paid[key] = true
                                keys[#keys + 1] = key
                            end
                        end
                        step = step + 2 * (rec.hi - rec.lo)
                        if rec.klo < clo then clo = rec.klo end
                        if rec.khi > chi then chi = rec.khi end
                    end
                end
            end
            gather(P.consumers[item])
            gather(P.producers[item])
            for j = 1, #opened do st.open[opened[j]] = nil end
            for j = 1, #keys do st.paid[keys[j]] = nil end
            if #keys > 0 then olo, ohi = 1, P.N end
            local refresh = olo <= ohi and bestWork(P, olo, ohi) or 0
            if clo <= chi then step = step + bestWork(P, clo, chi) end
            pace(P)
            if searchWork(P) + 2 * refresh + 2 * step <= P.probeEnd then
                for j = 1, #opened do st.open[opened[j]] = true end
                for j = 1, #keys do st.paid[keys[j]] = true end
                if olo <= ohi then refreshBest(P, st, olo, ohi) end
                local it = P.items[item]
                local kind, unit = P.decide(item, P.target - 1, {})
                local lo, hi = it and it.sell or 0, kind and unit or P.bigPrice
                local price, credit, charged = P.price[item], P.credit[item], P.charged[item]
                local last, repeats = nil, 0
                for _ = 1, PROBE_STEPS do
                    if hi - lo < 1 or searchWork(P) + 2 * step + refresh > P.probeEnd or stopped(P) then break end
                    local mid = (lo + hi) / 2
                    setItemPrice(P, st, item, mid)
                    local assign = stateAssign(P, st)
                    local key = assignKey(assign, P.N)
                    repeats = key == last and repeats + 1 or 0
                    if repeats >= 2 then break end
                    last = key
                    offer(pool, assign)
                    if demandOf(P, assign, item) > 0 then lo = mid else hi = mid end
                end
                priceItem(P, st, item, price, credit, charged)
                for j = 1, #opened do st.open[opened[j]] = nil end
                for j = 1, #keys do st.paid[keys[j]] = nil end
                if olo <= ohi then refreshBest(P, st, olo, ohi) end
            end
        end
    end
end

-- rec's cost at each point of its window with `item` at `price`; the surrogate's prices and
-- rec's own costs are left as they were.
local function costsAt(P, rec, item, price)
    local was, credit, charged = P.price[item], P.credit[item], P.charged[item]
    local cost, over = rec.cost, rec.over
    P.price[item], P.credit[item], P.charged[item] = price, price, chargedOf(P, item, price)
    rec.cost, rec.over = nil, nil
    computeCosts(P, rec)
    local out = rec.cost
    rec.cost, rec.over = cost, over
    P.price[item], P.credit[item], P.charged[item] = was, credit, charged
    return out
end

-- A maker m and a recipe c using its product brought into the route `base` at once, the
-- product at what m pays for its reagents: c given the points where it saves the most (the
-- best 1, 2, 4, ... of them, whichever comes cheapest with its maker), and m the points before
-- the first of those where it costs least extra a unit, as many as make what those points use
-- and what the route buys of the product already. Without c, m alone for what the route buys.
-- Nil when no such points exist.
local function windowPair(P, base, m, c)
    local item, q, N = m.output.item, m.output.qty, P.N
    local u = 0
    for j = 1, #m.reagents do
        local pr = priceFor(P, m.reagents[j].item, m.lo, m)
        if not pr then return nil end
        u = u + m.reagents[j].qty * pr
    end
    u = u / q
    local need = 0
    if c then
        for j = 1, #c.reagents do
            if c.reagents[j].item == item then need = need + c.reagents[j].qty end
        end
        if need == 0 then return nil end
    end
    -- What the route buys of the product, and the last point using it.
    local bought, lastUse = 0, 0
    for k = 1, N do
        local rec = base[k]
        if rec then
            local inv = (rec.xeff or rec.inv)[k - rec.klo + 1]
            for j = 1, #rec.reagents do
                if rec.reagents[j].item == item then
                    bought = bought + rec.reagents[j].qty * inv
                    lastUse = k
                end
            end
            if rec.output and rec.output.item == item then bought = bought - rec.output.qty * inv end
        end
    end
    P.work = P.work + N
    if bought < 0 then bought = 0 end
    local kind, unit = P.decide(item, P.target - 1, {})
    local paying = P.price[item] or (kind and unit) or P.bigPrice
    local mCost = costsAt(P, m, item, u)
    local cCost = c and costsAt(P, c, item, u)
    local function extra(cost, rec, x)
        local cur = base[x]
        if not cur or cur == m or cur == c then return nil end
        local a, b = cost[x - rec.klo + 1], cur.cost[x - cur.klo + 1]
        if a == huge or b == huge then return nil end
        return a - b
    end
    local ys, xs = {}, {}
    if c then
        for y = c.klo, c.khi do
            local e = extra(cCost, c, y)
            if e then ys[#ys + 1] = { y, e } end
        end
        sort(ys, function(a, b)
            if a[2] ~= b[2] then return a[2] < b[2] end
            return a[1] < b[1]
        end)
    end
    for x = m.klo, m.khi do
        local e = extra(mCost, m, x)
        if e then xs[#xs + 1] = { x, e, q * (m.xeff or m.inv)[x - m.klo + 1] } end
    end
    sort(xs, function(a, b)
        local pa, pb = a[2] / a[3], b[2] / b[3]
        if pa ~= pb then return pa < pb end
        return a[1] < b[1]
    end)
    P.work = P.work + #xs + #ys
    local best, bestL, bestPick = huge, nil, nil
    local L = 0
    while L <= #ys do
        local units, total, before = bought, -bought * (paying - u), L == 0 and lastUse + 1 or N + 1
        local taken = {}
        for i = 1, L do
            local y = ys[i][1]
            units = units + need * (c.xeff or c.inv)[y - c.klo + 1]
            total = total + ys[i][2]
            if y < before then before = y end
            taken[y] = true
        end
        if units > 0 then
            local made, pick = 0, {}
            for i = 1, #xs do
                if made >= units - REL * units then break end
                local x = xs[i][1]
                if x < before and not taken[x] then
                    made = made + xs[i][3]
                    total = total + xs[i][2]
                    pick[#pick + 1] = x
                end
            end
            if made >= units - REL * units and total < best then best, bestL, bestPick = total, L, pick end
        end
        -- The best 1, 2, 4, ... points, and all of them.
        if L == 0 then L = 1 elseif L < #ys and 2 * L > #ys then L = #ys else L = 2 * L end
        pace(P)
    end
    if not bestL then return nil end
    local cand = {}
    for x = 1, N do cand[x] = base[x] end
    for i = 1, bestL do cand[ys[i][1]] = c end
    for i = 1, #bestPick do cand[bestPick[i]] = m end
    return cand
end

-- The work the answer's spread will take on an assignment, as spreadOf counts its runs.
local function spreadWork(P, assign)
    local runs = SPREAD_RUNS
    if P.N > 0 and runs * P.N > SPREAD_WORK then runs = floor(SPREAD_WORK / P.N) end
    if runs < 64 then return 0 end
    for k = 1, P.N do
        local rec = assign[k]
        if rec and (rec.inv[k - rec.klo + 1] > 1 or (rec.pointy and luckyMakers(P, rec, P.skill + k - 1, { [rec] = true }, 0))) then
            return runs * P.N
        end
    end
    return 0
end

local function widen(P, st, pool, coupled)
    local spent = searchWork(P)
    local budget = SECOND_SHARE * (spent + spreadWork(P, pool.best))
    if budget > SECOND_WORK then budget = SECOND_WORK end
    P.searchEnd, P.probeEnd, P.deep = spent + budget, spent + budget / 2, true
    local pairsEnd = spent + budget * 3 / 4
    local probed, joined = newPool(P), newPool(P)
    probe(P, st, probed, coupled)
    for i = 1, #P.makerList do
        local m = P.makerList[i]
        if m.usable and searchWork(P) < pairsEnd and not stopped(P) then
            local cand = windowPair(P, pool.best, m, nil)
            if cand then offer(joined, cand) end
            local users = P.consumers[m.output.item]
            for j = 1, #users do
                local c = users[j]
                if c ~= m and c.usable and searchWork(P) < pairsEnd and not stopped(P) then
                    cand = windowPair(P, pool.best, m, c)
                    if cand then offer(joined, cand) end
                end
            end
        end
    end
    for _, start in ipairs({ probed, joined }) do
        if start.best and searchWork(P) < P.searchEnd and not stopped(P) then
            polish(P, start)
            if start.bestPoints > pool.bestPoints
                or (start.bestPoints == pool.bestPoints and lessThan(start.bestObj, pool.bestObj)) then
                pool.best, pool.bestObj, pool.bestPoints = start.best, start.bestObj, start.bestPoints
            end
        end
    end
    -- The search prices each point as if no side craft gave one, which the walk then counts: a
    -- start from costs that count them, searched inside the same share and kept only where the
    -- walk finds it better, so a route found above is never lost to the points.
    -- Only where the share left holds a pass of the costs and the span programme's start.
    if P.pointy and searchWork(P) + 6 * P.N * #P.usable < P.searchEnd and not stopped(P) then
        -- Its search stops at the share's end as at the cap, which it does not report.
        local cap, capped = P.cap, P.capped
        local shareEnd = P.searchEnd - P.skipped + P.extra
        if shareEnd < cap then P.cap = shareEnd end
        P.noSide = nil
        refreshSourcing(P)
        computeAllCosts(P)
        local sided = newPool(P)
        local assign, _, start = openAndAssign(P)
        offer(sided, start)
        offer(sided, assign)
        if sided.best and searchWork(P) < P.searchEnd and not stopped(P) then polish(P, sided) end
        if sided.best and (sided.bestPoints > pool.bestPoints
            or (sided.bestPoints == pool.bestPoints and lessThan(sided.bestObj, pool.bestObj))) then
            pool.best, pool.bestObj, pool.bestPoints = sided.best, sided.bestObj, sided.bestPoints
        end
        P.cap, P.capped = cap, capped
    end
    if searchWork(P) < P.searchEnd and not stopped(P) then descend(P, pool) end
    P.searchEnd, P.probeEnd, P.deep = huge, nil, nil
    -- Each check above stops at its share before asking about the cap: the cap is asked here.
    stopped(P)
end

-- Windows: on a short route, a run of two or more points, wherever it starts and ends, given
-- to one recipe that may serve all of it; every such change is walked and the one that gains
-- most taken, then the walk-judged search again, while the pass's work lasts. A maker on the
-- first points of its consumer's span, or held stock spent on a run across steps, gains only
-- as a whole, which no change of one point or of one step reaches. It starts from the best
-- route found and takes only what the walk says gains.
local function windows(P, pool)
    local N = P.N
    if N > FINE_POINTS then return end
    local stop = searchWork(P) + WINDOW_WORK
    P.searchEnd = stop
    for _ = 1, WINDOW_ROUNDS do
        local held = pool.best
        local base = resumable(P, held)
        local top, topPoints, topCand
        for a = 1, N - 1 do
            local opts = P.options[a]
            for o = 1, #opts do
                local rec = opts[o]
                local b, whole = a, held[a] == rec
                while serves(rec, a) and b < N and serves(rec, b + 1) do
                    b = b + 1
                    whole = whole and held[b] == rec
                    if searchWork(P) >= stop or stopped(P) then break end
                    if not whole then
                        local cand = {}
                        for x = 1, N do cand[x] = held[x] end
                        for x = a, b do cand[x] = rec end
                        local obj, points = measure(P, cand, base, a)
                        if isNum(obj) and walkBetter(pool, obj, points) and (not top or points > topPoints
                            or (points == topPoints and lessThan(obj, top))) then
                            top, topPoints, topCand = obj, points, cand
                        end
                    end
                end
            end
        end
        if not top then break end
        pool.best, pool.bestObj, pool.bestPoints = topCand, top, topPoints
        if searchWork(P) >= stop or stopped(P) then break end
        descend(P, pool)
    end
    P.searchEnd = huge
end

-- ── The tidy pass ──────────────────────────────────────────────────────────
-- A route a few copper cheaper for an extra step is not one a player follows: every step
-- is a recipe to find, often a trainer or an auction trip. Asked for by `instance.tidy`,
-- this pass gives a step's points to a neighbouring step's recipe, splits them between
-- both neighbours, or gives the steps between two uses of one recipe to it, shortest
-- steps first. Each change only reuses a recipe the route already pays for and is judged
-- by the walk; it is kept when it lowers the objective, or raises it by no more than the
-- instance's shares of the untidied objective, per change and in all.

local TIDY_SHARES = { step = 0.002, tentative = 0.01, total = 0.02 }

local function tidySpec(raw)
    if type(raw) ~= "table" then return nil end
    local spec = {}
    for key, default in pairs(TIDY_SHARES) do
        local v = raw[key]
        spec[key] = (isNum(v) and v >= 0) and v or default
    end
    return spec
end

local function covers(rec, a, b)
    return rec.usable and a >= rec.klo and b <= rec.khi
end

local function isTentative(rec)
    return type(rec.raw) == "table" and rec.raw.tentative == true
end

-- The changes that remove step i of `runs`: its points to the step before or after it, or
-- split between them, or the steps between the nearest earlier and later use of one
-- recipe given to that recipe, with no gap between. Each is { segs, tentative }, segs
-- being a, b, recipe triples laid over the assignment.
local function tidyMoves(runs, i)
    local moves = {}
    local R = runs[i]
    local prev, nxt = runs[i - 1], runs[i + 1]
    if prev and not prev.rec then prev = nil end
    if nxt and not nxt.rec then nxt = nil end
    local tent = isTentative(R.rec)
    if prev and covers(prev.rec, R.a, R.b) then moves[#moves + 1] = { { R.a, R.b, prev.rec }, tent } end
    if nxt and nxt.rec ~= (prev and prev.rec) and covers(nxt.rec, R.a, R.b) then
        moves[#moves + 1] = { { R.a, R.b, nxt.rec }, tent }
    end
    if prev and nxt and prev.rec ~= nxt.rec then
        for c = R.a, R.b - 1 do
            if covers(prev.rec, R.a, c) and covers(nxt.rec, c + 1, R.b) then
                moves[#moves + 1] = { { R.a, c, prev.rec, c + 1, R.b, nxt.rec }, tent }
            end
        end
    end
    local looked = {}
    for j = i - 1, 1, -1 do
        local X = runs[j].rec
        if not X then break end
        if not looked[X] then
            looked[X] = true
            for l = i + 1, #runs do
                local Y = runs[l].rec
                if not Y then break end
                if Y == X then
                    local a, b = runs[j].b + 1, runs[l].a - 1
                    if (j < i - 1 or l > i + 1) and covers(X, a, b) then
                        local t = false
                        for m = j + 1, l - 1 do
                            if isTentative(runs[m].rec) then t = true end
                        end
                        moves[#moves + 1] = { { a, b, X }, t }
                    end
                    break
                end
            end
        end
    end
    return moves
end

-- Moves of the boundary after step q by up to TIDY_SHIFT points either way, neither step
-- emptied: they remove no step, and only pair with a change that does.
local function tidyShifts(runs, q)
    local moves = {}
    local A, B = runs[q], runs[q + 1]
    if not (A and B and A.rec and B.rec) then return moves end
    for d = 1, TIDY_SHIFT do
        if d < A.b - A.a + 1 and covers(B.rec, A.b - d + 1, A.b) then
            moves[#moves + 1] = { { A.b - d + 1, A.b, B.rec }, false, shift = true }
        end
        if d < B.b - B.a + 1 and covers(A.rec, B.a, B.a + d - 1) then
            moves[#moves + 1] = { { B.a, B.a + d - 1, A.rec }, false, shift = true }
        end
    end
    return moves
end

local function laid(base, N, segs)
    local cand = {}
    for k = 1, N do cand[k] = base[k] end
    for s = 1, #segs, 3 do
        for k = segs[s], segs[s + 1] do cand[k] = segs[s + 2] end
    end
    return cand
end

-- Returns the tidied assignment, the steps it removed, and the untidied walked objective.
-- Steps are tried shortest first, then lowest skill, and the cheapest change the budget
-- allows for the first step that has one is kept; then the order is drawn again. Only
-- when no step has a single change allowed is each tried with one more change: another
-- step removed or a boundary moved, the pair judged together against the allowance of
-- the steps it removes. Held stock binds the route, and two changes that each move the
-- stock can cost less together than either alone.
local function tidy(P, assign, spec)
    local N = P.N
    local cur = laid(assign, N, {})
    local obj0, points = measure(P, cur)
    if not obj0 then return cur, 0, 0 end
    local scale = abs(obj0)
    local allowed = spec.total * scale
    local curObj, walks = obj0, 1
    local seen = {}
    local base
    local function judge(cand)
        local key = assignKey(cand, N)
        P.lost = P.lost + N
        pace(P)
        local obj = seen[key]
        if obj == nil then
            if walks >= TIDY_WALKS then return nil end
            walks = walks + 1
            if not base or base.assign ~= cur then base = resumable(P, cur) end
            local walked, served = measure(P, cand, base, firstDiff(cand, cur, N))
            obj = walked and served == points and walked or false
            seen[key] = obj
        end
        return obj or nil
    end
    local function limitOf(move)
        if move.shift then return 0 end
        return (move[2] and spec.tentative or spec.step) * scale
    end
    local function allows(obj, limit)
        if lessEq(obj, curObj) then return true end
        local delta, added = obj - curObj, obj - obj0
        return delta <= limit + tolOf(delta, limit) and added <= allowed + tolOf(added, allowed)
    end
    -- The cheapest allowed change removing step i, alone or, given `withSecond`, with one more.
    local function bestFor(runs, i, withSecond)
        local bestObj, bestCand
        local function consider(cand, limit)
            local obj = judge(cand)
            if obj and allows(obj, limit) and (not bestObj or lessThan(obj, bestObj)) then
                bestObj, bestCand = obj, cand
            end
            return obj
        end
        local moves = tidyMoves(runs, i)
        for m = 1, #moves do
            local first = laid(cur, N, moves[m][1])
            local limit = limitOf(moves[m])
            if not withSecond then
                consider(first, limit)
            elseif judge(first) then
                local after = runsOf(first, N)
                local at = 1
                while after[at].b < runs[i].a do at = at + 1 end
                for q = at - TIDY_REACH, at + TIDY_REACH do
                    if after[q] and after[q].rec then
                        local seconds = tidyMoves(after, q)
                        local shifts = tidyShifts(after, q)
                        for s = 1, #shifts do seconds[#seconds + 1] = shifts[s] end
                        for s = 1, #seconds do
                            consider(laid(first, N, seconds[s][1]), limit + limitOf(seconds[s]))
                        end
                    end
                end
            end
        end
        return bestCand, bestObj
    end
    local runs = runsOf(cur, N)
    local before = #runs
    local progressed = true
    while progressed and walks < TIDY_WALKS do
        progressed = false
        local order = {}
        for i = 1, #runs do
            if runs[i].rec then order[#order + 1] = i end
        end
        sort(order, function(x, y)
            local rx, ry = runs[x], runs[y]
            local px, py = rx.b - rx.a, ry.b - ry.a
            if px ~= py then return px < py end
            return rx.a < ry.a
        end)
        for pass = 1, 2 do
            for oi = 1, #order do
                local cand, obj = bestFor(runs, order[oi], pass == 2)
                if cand then
                    cur, curObj = cand, obj
                    runs = runsOf(cur, N)
                    progressed = true
                    break
                end
            end
            if progressed then break end
        end
    end
    return cur, before - #runs, obj0
end

-- The route for the chosen assignment, tidied when the instance asks.
-- Whether a recipe may serve the first point.
local function servesFirst(rec)
    return rec and rec.klo == 1 and not (rec.barred and rec.barred[1]) or false
end

-- The cooldown recipe the route casts once before its first point, or nil: of the castable
-- ones (by id), the one whose walk's objective is the least below the route's own, ties to
-- the lower id. With it the first point's rest goes to the second point's recipe where that
-- serves the first, else to none, which only a cast sure of its point allows. Answers it, the
-- assignment it is walked with, and the route's own objective.
local function cooldownOf(P, assign)
    local list = P.castable
    if not list or P.N == 0 then return nil end
    local own, served = measure(P, assign)
    if not isNum(own) then return nil end
    local rest = P.N >= 2 and servesFirst(assign[2]) and assign[2] or false
    local best, bestAssign, bestObj, bestPoints = nil, nil, own, served
    for i = 1, #list do
        local cand = {}
        for k = 1, P.N do cand[k] = assign[k] end
        cand[1] = rest
        local W = walk(P, cand, false, list[i])
        -- More points served first (a sure cast fills a first point no recipe serves), then less.
        if W and isNum(W.obj) and (W.points > bestPoints or (W.points == bestPoints and lessThan(W.obj, bestObj))) then
            best, bestAssign, bestObj, bestPoints = list[i], cand, W.obj, W.points
        end
    end
    return best, bestAssign, own
end

local function answer(P, assign, spec)
    local removed, obj0
    if spec then assign, removed, obj0 = tidy(P, assign, spec) end
    local cd, withCd, ownObj = cooldownOf(P, assign)
    if cd then assign = withCd end
    local W = walk(P, assign, true, cd)
    if not W then return nil end
    local route = finish(P, assign, W)
    if spec then
        -- What the tidy pass gave up is measured on its own route, before any cast.
        local tidiedObj = cd and roundCopper(ownObj) or route.totals.objective
        route.tidied = { steps = removed, cost = tidiedObj - roundCopper(obj0) }
    end
    return route
end

-- ── solve ──────────────────────────────────────────────────────────────────

-- Steps 2.4 to 2.6 and the final search, each candidate offered to `pool`; past the cap
-- each phase returns what it holds and the rest are not started.
local function search(P, pool, coupled)
    offer(pool, safeAssign(P))
    if stopped(P) then return end
    -- 2.4 and 2.5, twice: the second time with the makers the first opened counted open.
    local assign, st, start = openAndAssign(P)
    offer(pool, start)
    offer(pool, assign)
    local moved = false
    for rec in pairs(st.open) do
        if rec.output and P.consumers[rec.output.item] then moved = true end
    end
    if moved then
        P.openSet, P.paidSet = st.open, st.paid
        refreshSourcing(P)
        computeAllCosts(P)
        assign, st, start = openAndAssign(P)
        offer(pool, start)
        offer(pool, assign)
    end
    if stopped(P) then return end
    -- 2.6: one price per coupled item, consistent with the demand the assignment makes.
    if couple(P, st, pool, coupled, assign) then
        -- The open state was chosen at prices the coupling has since moved, and the coupling
        -- prices only within it: on routes short enough, the open search carries on from it
        -- at the coupled prices, and the coupling follows the demand that search makes,
        -- until neither moves.
        for _ = 1, P.N <= FINE_POINTS and SETTLE_ROUNDS or 0 do
            if stopped(P) then return end
            reprice(P, st)
            openSearch(P, st)
            assign = stateAssign(P, st)
            offer(pool, assign)
            if not couple(P, st, pool, coupled, assign) then break end
        end
        if stopped(P) then return end
        reprice(P, st)
        local priced, _, started = openAndAssign(P)
        offer(pool, started)
        offer(pool, priced)
    end
    if stopped(P) then return end
    polish(P, pool)
    if pool.best and not stopped(P) then widen(P, st, pool, coupled) end
    if pool.best and not stopped(P) then windows(P, pool) end
end

local function solve(instance)
    local P, why = prepare(instance)
    if not P then return emptyRoute(instance, nil, why) end
    local spec = tidySpec(instance.tidy)
    if P.N == 0 then return answer(P, {}, spec) end
    optionsOf(P)
    local exact = exhaustive(P)
    if exact then return answer(P, exact, spec) or emptyRoute(instance, P, "infeasible") end
    P.price, P.credit, P.charged, P.madeHere, P.openSet, P.paidSet = {}, {}, {}, {}, {}, {}
    P.noSide = true
    refreshSourcing(P)
    -- A held-only item past its stock: dear enough that no route leans on it unpriced.
    local dearest = 1
    for _, it in pairs(P.items) do
        if it.buy and it.buy > dearest then dearest = it.buy end
    end
    P.bigPrice = 1000 * dearest
    computeAllCosts(P)
    local nonlinear = {}
    local coupled = coupledItems(P)
    for i = 1, #coupled do nonlinear[coupled[i]] = true end
    for item in pairs(P.makersOf) do
        if P.consumers[item] then nonlinear[item] = true end
    end
    for i = 1, #P.usable do
        local rec = P.usable[i]
        for j = 1, #rec.reagents do
            if nonlinear[rec.reagents[j].item] then rec.nonlinear = true end
        end
        if rec.output and nonlinear[rec.output.item] then rec.nonlinear = true end
    end
    local pool = newPool(P)
    search(P, pool, coupled)
    local best = pool.best
    if not best then
        best = safeAssign(P)
        offer(pool, best)
        best = pool.best or best
    end
    return answer(P, best, spec) or emptyRoute(instance, P, "infeasible")
end

-- ── evaluate ───────────────────────────────────────────────────────────────

-- `quick` skips the spread's runs (p90 is then the Cornish-Fisher figure, mean the net):
-- for a caller pricing many candidate routes.
local function evaluate(instance, steps, quick)
    local P, why = prepare(instance)
    if not P then return nil, "infeasible", why end
    if type(steps) ~= "table" then return nil, "infeasible", "steps" end
    local assign = {}
    for k = 1, P.N do assign[k] = false end
    -- A cooldown recipe's step is its one cast where it is ready at the skill, else nothing;
    -- either way the first point's rest goes to the next step's recipe where that serves it.
    local cd, castStep = nil, false
    for _, step in ipairs(steps) do
        local rec = type(step) == "table" and not step.gap and P.byId[step.recipe] or nil
        if rec and rec.cooldown ~= nil then
            if castStep or step.from ~= P.skill or step.to ~= P.skill + 1 then
                return nil, "infeasible", { recipe = rec.id, why = "cooldown" }
            end
            castStep = true
            if rec.p0 then cd = rec end
        end
    end
    for _, step in ipairs(steps) do
        local cast = type(step) == "table" and not step.gap and P.byId[step.recipe]
        if type(step) == "table" and not step.gap and not (cast and cast.cooldown ~= nil) then
            local rec = P.byId[step.recipe]
            if not rec or not rec.usable then
                return nil, "infeasible", { recipe = step.recipe, why = "recipe" }
            end
            local a, b = step.from, step.to
            if not isInt(a) or not isInt(b) then return nil, "infeasible", { recipe = rec.id, why = "span" } end
            if a < P.skill then a = P.skill end
            if b > P.target then b = P.target end
            for s = a, b - 1 do
                if s < rec.lo or s >= rec.hi then
                    return nil, "infeasible", { recipe = rec.id, skill = s, why = "never_usable" }
                end
                if rec.barred and rec.barred[s - rec.lo + 1] then
                    return nil, "infeasible", { recipe = rec.id, skill = s, why = "barred" }
                end
                assign[s - P.skill + 1] = rec
            end
        end
    end
    if castStep and P.N >= 2 and not assign[1] and assign[2] and servesFirst(assign[2]) then assign[1] = assign[2] end
    local W, kind, detail = walk(P, assign, true, cd)
    if not W then return nil, kind, detail end
    return finish(P, assign, W, quick)
end

BBB.LevelingSolver = { chance = chance, solve = solve, evaluate = evaluate }

-- The page's whole casts for one step of `points` points from skill `from`, played craft by craft
-- as the walk sourced its points (`o.walk`: the step's points as `finish` reports them, `{ skill,
-- acq = { [item] = { stock, buy, make, makers = { [id] = units } } } }`). Each cast gathers its
-- reagents in one order (`orderOf`): those with no way in but the stock first, then one whose makers
-- take another before that other. A reagent comes from the units the step made and has not used,
-- then the stock on hand (`o.onHand(item)`: the whole units held, made by earlier steps or in the
-- bags, and the units bought and still in the mail), then what the walk did for it at the skill the
-- play stands at (the step's first where it stands below it), read again before every cast: its
-- purchase where it bought more than it made, else its most used maker that can be cast, its
-- purchase, its other makers; then what the walk's other points did for it, the span's own first,
-- the nearest first; then a purchase where it sells (`o.sold`); then the mail's units; then a
-- maker of the book that can be cast (`o.makersOf`, `o.maker`); else it is short. Nothing is bought that
-- nothing sells. A maker one of whose own reagents would go short is tried, put back, and kept for
-- the end of that list: the next way in that gives the units whole is taken instead. Each cast
-- counts its chance at the skill it is cast at, and one that finishes a point before the step's
-- last carries the part of itself past that point to the next skill at its own chance there; a
-- maker learned at the step's first skill can be cast from the step's start. The play stops at the
-- cast that reaches the end once the step has crafted its own recipe, and starts nothing after it:
-- what it gathered for a craft never cast goes back (drawn units to the stock, bought ones unbought,
-- made ones left over). `fixed` is a cooldown recipe's crafts, all of them; `start` the points the
-- step begins with. `o.maker(id)` answers `{ item, yield, reagents = { { item, qty } }, chance =
-- function(s), from }`; one with no item or no yield above 0 is never cast. Answers `{ crafts, casts =
-- { [id] = n }, over, drawn, mail, bought, made, taken, left, short }` (each of the last seven by
-- item; `left` the units made and not taken, the step's own product among them). Where its trials reach
-- the play's cap of casts, it plays again with none (`o.plain`), and answers `capped` where that too is
-- cut. It appends each event to `o.trace` where one is given: a cast names the skill it was chosen at,
-- which its feeders' casts may have passed, and whether one of its reagents went short.
function BBB.LevelingSolver.wholeCasts(o)
    local PLAY_DEPTH, PLAY_CASTS = 6, 200000
    local from, points, fixed, trace, trials = o.from, o.points, o.fixed, o.trace, not o.plain
    local last = from + (points > 1 and points - 1 or 0)
    local acc, crafts, guard, shorts = o.start or 0, 0, 0, 0
    local out = { casts = {}, drawn = {}, mail = {}, bought = {}, made = {}, taken = {}, short = {} }
    local pool, held, mail, bySkill = {}, {}, {}, {}
    for _, p in ipairs(o.walk or {}) do bySkill[p.skill] = p end
    local function add(t, item, n) t[item] = (t[item] or 0) + n end
    local function less(t, item, n)
        local v = (t[item] or 0) - n
        t[item] = v > REL and v or nil
    end
    local goal = points - REL
    local function reached() return acc >= goal and not fixed end
    local function halt() return crafts > 0 and acc >= goal and not fixed end
    local function skillNow() return from + floor(acc + REL) end
    -- What the caller's readers answer stands for the whole play: each is asked once for a skill, an
    -- item or a maker.
    local chances, sells, specs, books = {}, {}, {}, {}
    local function noPoint() return 0 end
    local function cast(chanceOf)
        local known = chances[chanceOf]
        if known == nil then
            known = {}
            chances[chanceOf] = known
        end
        local done = floor(acc + REL)
        local c = known[done]
        if c == nil then
            c = chanceOf(from + done)
            known[done] = c
        end
        local over = acc + c - (done + 1)
        if over > REL and done + 1 < points then
            local after = known[done + 1]
            if after == nil then
                after = chanceOf(from + done + 1)
                known[done + 1] = after
            end
            acc = done + 1 + over * after / c
        else
            acc = acc + c
        end
    end
    local function stockOf(item)
        if held[item] == nil then
            local h, m
            if o.onHand ~= nil then h, m = o.onHand(item) end
            held[item], mail[item] = h or 0, m or 0
        end
    end
    local function sold(item)
        local known = sells[item]
        if known == nil then
            known = o.sold ~= nil and o.sold(item) == true
            sells[item] = known
        end
        return known
    end
    local function makerOf(id)
        if id == nil then return nil end
        local m = specs[id]
        if m == nil then
            m = o.maker ~= nil and o.maker(id) or false
            specs[id] = m
        end
        return m or nil
    end
    local function bookOf(item)
        local ids = books[item]
        if ids == nil then
            ids = o.makersOf and o.makersOf(item) or {}
            books[item] = ids
        end
        return ids
    end
    local function makes(m) return m ~= nil and m.item ~= nil and (m.yield or 0) > REL end
    -- A maker that can be cast at s: learned by then or by the step's first skill, not on the path
    -- of casts it would feed, and within the play's depth.
    local function castable(id, s, path)
        local m = makerOf(id)
        if not makes(m) or (m.from or 0) > (s > from and s or from) or #path > PLAY_DEPTH then return nil end
        for i = 1, #path do
            if path[i] == id then return nil end
        end
        return m
    end
    local function reagentOf(g)
        local item, qty = g.item or g[1], g.qty or g[2]
        if item == nil or (qty or 0) <= REL then return nil end
        return item, qty
    end
    -- Whether a maker's own reagents can go short: one of them nothing sells.
    local risky = {}
    local function couldShort(m)
        local known = risky[m]
        if known == nil then
            known = false
            for _, g in ipairs(m.reagents or {}) do
                local item = reagentOf(g)
                if item ~= nil and not sold(item) then known = true end
            end
            risky[m] = known
        end
        return known
    end
    -- The whole play's state, for a trial put back; `restore` takes it back.
    local OUTS = { "casts", "drawn", "mail", "bought", "made", "taken", "short" }
    local function copyOf(t)
        local c = {}
        for k, v in pairs(t) do c[k] = v end
        return c
    end
    local function playState()
        local sn = { acc, shorts, copyOf(pool), copyOf(held), copyOf(mail), trace and #trace or 0 }
        for i, k in ipairs(OUTS) do sn[6 + i] = copyOf(out[k]) end
        return sn
    end
    local function restore(sn)
        acc, shorts, pool, held, mail = sn[1], sn[2], sn[3], sn[4], sn[5]
        for i = trace and #trace or 0, sn[6] + 1, -1 do trace[i] = nil end
        for i, k in ipairs(OUTS) do out[k] = sn[6 + i] end
    end
    -- The makers named for an item: the walk's, at any of its points, then the book's.
    local named = {}
    local function makersNamed(item)
        if named[item] == nil then
            local ids, seen = {}, {}
            local function put(id) if not seen[id] then seen[id], ids[#ids + 1] = true, id end end
            for _, p in ipairs(o.walk or {}) do
                for id in pairs(p.acq and p.acq[item] and p.acq[item].makers or {}) do put(id) end
            end
            for _, id in ipairs(bookOf(item)) do put(id) end
            named[item] = ids
        end
        return named[item]
    end
    -- Whether making an item takes another, directly or through the makers of its reagents.
    local function takes(item, target, depth, visited)
        if depth > PLAY_DEPTH or visited[item] then return false end
        visited[item] = true
        for _, id in ipairs(makersNamed(item)) do
            local m = makerOf(id)
            for _, g in ipairs(m and m.reagents or {}) do
                local gi = reagentOf(g)
                if gi == target or (gi ~= nil and takes(gi, target, depth + 1, visited)) then return true end
            end
        end
        return false
    end
    -- One list of reagents in the order a cast gathers them: those nothing sells and no maker named
    -- for them makes inside the step first, so they take the stock before a maker of another can;
    -- then one whose makers take another before that other.
    local orders = {}
    local function orderOf(key, list)
        if orders[key] then return orders[key] end
        local ordered, rest = {}, {}
        for _, g in ipairs(list or {}) do
            local item, qty = reagentOf(g)
            if item ~= nil then
                local alone = not sold(item)
                for _, id in ipairs(alone and makersNamed(item) or {}) do
                    local m = makerOf(id)
                    if makes(m) and (m.from or 0) <= last then alone = false end
                end
                local into = alone and ordered or rest
                into[#into + 1] = { item, qty }
            end
        end
        while #rest > 0 do
            local pick = 1
            for i = 1, #rest do
                local fed = false
                for k = 1, #rest do
                    if k ~= i and takes(rest[k][1], rest[i][1], 1, {}) then fed = true end
                end
                if not fed then
                    pick = i
                    break
                end
            end
            ordered[#ordered + 1] = table.remove(rest, pick)
        end
        orders[key] = ordered
        return ordered
    end
    -- The walk's points that made or bought an item, grouped by the makers and purchase they name: a
    -- later point of a group could offer nothing its first did not.
    local groups = {}
    local function groupsOf(item)
        local gs = groups[item]
        if gs == nil then
            gs = {}
            local bySign = {}
            for _, p in ipairs(o.walk or {}) do
                local a = p.acq and p.acq[item]
                if a and ((a.make or 0) > REL or (a.buy or 0) > REL) then
                    local ids = {}
                    for id, u in pairs(a.makers or {}) do
                        if (u or 0) > REL then ids[#ids + 1] = tostring(id) end
                    end
                    sort(ids)
                    local sign = concat(ids, ",") .. (((a.buy or 0) > REL and sold(item)) and "+" or "")
                    local g = bySign[sign]
                    if g == nil then
                        g = {}
                        bySign[sign], gs[#gs + 1] = g, g
                    end
                    g[#g + 1] = p.skill
                end
            end
            groups[item] = gs
        end
        return gs
    end
    -- The walk's other points to read for an item from ps: of each group its point the span's own
    -- first, then the nearest to ps, the lower first; the groups in that order of their points.
    local nearest = {}
    local function nearestOf(item, ps)
        local known = nearest[item]
        if known == nil then
            known = {}
            nearest[item] = known
        end
        if known[ps] ~= nil then return known[ps] end
        local function before(x, y)
            local ox, oy = x >= from and x <= last, y >= from and y <= last
            if ox ~= oy then return ox end
            if abs(x - ps) ~= abs(y - ps) then return abs(x - ps) < abs(y - ps) end
            return x < y
        end
        local list = {}
        for _, g in ipairs(groupsOf(item)) do
            local best
            for _, k in ipairs(g) do
                if k ~= ps and (best == nil or before(k, best)) then best = k end
            end
            if best ~= nil then list[#list + 1] = best end
        end
        sort(list, before)
        known[ps] = list
        return list
    end
    local function release(hands)
        for i = #hands, 1, -1 do
            local item, n, src = hands[i][1], hands[i][2], hands[i][3]
            if src == "pool" then
                pool[item] = (pool[item] or 0) + n
            elseif src == "drawn" then
                held[item] = held[item] + n
                less(out.drawn, item, n)
            elseif src == "mail" then
                mail[item] = mail[item] + n
                less(out.mail, item, n)
            elseif src == "bought" then
                less(out.bought, item, n)
            else
                less(out.short, item, n)
                shorts = shorts - 1
            end
            if trace then trace[#trace + 1] = { "back", item, n, src } end
        end
    end
    local function use(hands)
        for i = 1, #hands do add(out.taken, hands[i][1], hands[i][2]) end
    end
    local gather
    -- One cast of a maker for `need` units of an item, its reagents gathered first; answers the units it
    -- puts in `hands`, or false where the play halts first.
    local function makeOne(item, id, m, how, s, path, hands, need)
        if halt() then return false end
        local sub, ok, before = {}, true, shorts
        local list = orderOf(id, m.reagents)
        path[#path + 1] = id
        for i = 1, #list do
            if not gather(list[i][1], list[i][2], path, sub) then
                ok = false
                break
            end
        end
        path[#path] = nil
        if not ok or halt() then
            release(sub)
            return false
        end
        use(sub)
        local at, yield = skillNow(), m.yield
        cast(m.chance or noPoint)
        out.casts[id] = (out.casts[id] or 0) + 1
        out.made[item] = (out.made[item] or 0) + yield
        if trace then trace[#trace + 1] = { "cast", id, at, item, yield, how, s, shorts > before or nil } end
        local u = yield < need and yield or need
        hands[#hands + 1] = { item, u, "pool" }
        if yield > u then pool[item] = (pool[item] or 0) + yield - u end
        return u
    end
    -- Units of an item the step made and has not used, into `hands`; answers what is still needed.
    local function fromPool(item, need, hands)
        local p = pool[item]
        if not p or p <= REL then return need end
        local u = p < need and p or need
        pool[item] = p - u
        hands[#hands + 1] = { item, u, "pool" }
        return need - u
    end
    -- The mail's units, then where `buy` says so a purchase of the rest; answers what is still needed.
    local function fetch(item, need, buy, s, how, hands)
        local m = mail[item]
        if m > REL then
            local u = m < need and m or need
            mail[item] = m - u
            need = need - u
            add(out.mail, item, u)
            hands[#hands + 1] = { item, u, "mail" }
            if trace then trace[#trace + 1] = { "mail", item, u, s, how } end
        end
        if buy and need > REL then
            add(out.bought, item, need)
            hands[#hands + 1] = { item, need, "bought" }
            if trace then trace[#trace + 1] = { "buy", item, need, s, how } end
            need = 0
        end
        return need
    end
    -- One way in tried for a gather's turn `g` (`gather` says what it holds): answers whether it was taken.
    local function try(g, kind, id, how)
        if g.done or (kind == "make" and g.tried[id]) then return g.done end
        local item, hands = g.item, g.hands
        if kind ~= "make" then
            g.need, g.done = fetch(item, g.need, kind == "buy", g.s, how, hands), true
            return true
        end
        g.tried[id] = true
        local m = makerOf(id)
        local sn = trials and couldShort(m) and playState() or nil
        local before, mark = shorts, #hands
        local u = makeOne(item, id, m, how, g.s, g.path, hands, g.need)
        if sn ~= nil and shorts > before then
            -- It went short: keep the first such trial whole, put it back, try the next.
            if g.kept == nil then
                local kept = { playState(), {}, {}, u }
                for i = sn[6] + 1, trace and #trace or 0 do kept[2][#kept[2] + 1] = trace[i] end
                for i = mark + 1, #hands do kept[3][#kept[3] + 1] = hands[i] end
                g.kept = kept
            end
            restore(sn)
            for i = #hands, mark + 1, -1 do hands[i] = nil end
            return false
        end
        if u == false then g.halted = true else g.need = g.need - u end
        g.done = true
        return true
    end
    -- What the walk's point at ps did for the turn's item, tried until one is taken: its purchase first
    -- where it bought more than it made, else its most used maker that can be cast there and was not
    -- tried, its purchase, its other makers. Answers whether one was taken.
    local ranked, units = {}, nil
    local function mostUsed(x, y)
        if abs(units[x] - units[y]) > REL then return units[x] > units[y] end
        return x < y
    end
    local function pointOffer(g, ps, how)
        local item, point = g.item, bySkill[ps]
        local a = point and point.acq and point.acq[item]
        if not a then return false end
        -- One or two makers keep one order whichever of them can be cast.
        local all = ranked[a]
        if all == nil then
            all = {}
            for id, u in pairs(a.makers or {}) do
                if (u or 0) > REL then all[#all + 1] = id end
            end
            units = a.makers
            if #all == 2 then sort(all, mostUsed) end
            ranked[a] = all
        end
        local ids = NONE
        for i = 1, #all do
            if not g.tried[all[i]] and castable(all[i], g.s, g.path) then
                if ids == NONE then ids = {} end
                ids[#ids + 1] = all[i]
            end
        end
        if #all > 2 and #ids > 1 then
            units = a.makers
            sort(ids, mostUsed)
        end
        local buys = (a.buy or 0) > REL and sold(item)
        if buys and a.buy > (a.make or 0) + REL and try(g, "buy", nil, how) then return true end
        if ids[1] ~= nil and try(g, "make", ids[1], how) then return true end
        if buys and try(g, "buy", nil, how) then return true end
        for i = 2, #ids do
            if try(g, "make", ids[i], how) then return true end
        end
        return false
    end
    -- Gathers `qty` of an item into `hands` for one cast; false where the play halts first.
    gather = function(item, qty, path, hands)
        if halt() then return false end
        local need = fromPool(item, qty, hands)
        if need > REL then
            stockOf(item)
            local h = held[item]
            if h > REL then
                local u = h < need and h or need
                held[item] = h - u
                need = need - u
                add(out.drawn, item, u)
                hands[#hands + 1] = { item, u, "drawn" }
                if trace then trace[#trace + 1] = { "draw", item, u, skillNow() } end
            end
        end
        -- A turn: the units needed, the skill the play stands at, the makers tried there, the first
        -- trial that went short, and whether a way in was taken or the play halted.
        local g
        while need > REL do
            if halt() then return false end
            -- A feeder's cast can leave units of this very item.
            need = fromPool(item, need, hands)
            if need <= REL then break end
            guard = guard + 1
            if guard > PLAY_CASTS then
                out.capped = true
                return false
            end
            local s = skillNow()
            if s < from then s = from end
            if g == nil then
                g = { item = item, path = path, hands = hands, tried = {}, need = 0, s = 0, done = false, halted = false }
            elseif next(g.tried) ~= nil then
                g.tried = {}
            end
            g.need, g.s, g.done, g.kept = need, s, false, nil
            if not pointOffer(g, s, nil) then
                for _, ps in ipairs(nearestOf(item, s)) do
                    if pointOffer(g, ps, "nearest") then break end
                end
            end
            if not g.done and sold(item) then try(g, "buy", nil, "sold") end
            if not g.done and mail[item] > REL then try(g, "mail", nil, "mail") end
            for _, id in ipairs(g.done and NONE or bookOf(item)) do
                if not g.tried[id] and castable(id, s, path) and try(g, "make", id, "book") then break end
            end
            need = g.need
            if not g.done and g.kept ~= nil then
                local kept = g.kept
                restore(kept[1])
                for i = 1, #kept[2] do trace[#trace + 1] = kept[2][i] end
                for i = 1, #kept[3] do hands[#hands + 1] = kept[3][i] end
                if kept[4] == false then g.halted = true else need = need - kept[4] end
            elseif not g.done then
                add(out.short, item, need)
                hands[#hands + 1] = { item, need, "short" }
                if trace then trace[#trace + 1] = { "short", item, need, s } end
                shorts = shorts + 1
                need = 0
            end
            if g.halted then return false end
        end
        return true
    end
    local output = o.output
    if output ~= nil and (output.item == nil or (output.qty or 0) <= REL) then output = nil end
    local order, path = orderOf("craft", o.reagents), { o.recipe }
    while (crafts == 0 or not reached()) and (not fixed or crafts < fixed) and not out.capped do
        local before = acc
        local hands, ok = {}, true
        for i = 1, #order do
            if not gather(order[i][1], order[i][2], path, hands) then
                ok = false
                break
            end
        end
        if not ok or halt() then
            release(hands)
            break
        end
        use(hands)
        local at = skillNow()
        cast(o.chanceAt)
        crafts = crafts + 1
        if trace then trace[#trace + 1] = { "craft", o.recipe, at } end
        if output then
            add(out.made, output.item, output.qty)
            pool[output.item] = (pool[output.item] or 0) + output.qty
        end
        -- A craft and its side casts that give no point never reach the end.
        if not fixed and acc <= before + REL then break end
    end
    if out.capped and trials then
        for i = trace and #trace or 0, 1, -1 do trace[i] = nil end
        return BBB.LevelingSolver.wholeCasts(setmetatable({ plain = true }, { __index = o }))
    end
    out.crafts, out.over, out.left = crafts, acc - points, {}
    for item, n in pairs(pool) do
        if n > REL then out.left[item] = n end
    end
    return out
end

-- The order a player casts a step's side crafts in: a maker before the maker that takes its
-- product, ties in the order given (the walk's). `sides[i] = { item, takes }`, `takes` by item.
-- Answers the indices in that order.
function BBB.LevelingSolver.castOrder(sides)
    local order, placed = {}, {}
    while #order < #sides do
        local pick
        for i = 1, #sides do
            if not placed[i] then
                local ready = true
                for k = 1, #sides do
                    local feeds = sides[k].item
                    if k ~= i and not placed[k] and feeds ~= nil and sides[i].takes
                        and (sides[i].takes[feeds] or 0) > 0 then
                        ready = false
                        break
                    end
                end
                if ready then
                    pick = i
                    break
                end
            end
        end
        -- Makers that feed each other: the first left, in the order given.
        if pick == nil then
            for i = 1, #sides do
                if not placed[i] then
                    pick = i
                    break
                end
            end
        end
        placed[pick] = true
        order[#order + 1] = pick
    end
    return order
end
