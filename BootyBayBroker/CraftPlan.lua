-- CraftPlan.lua — Retail and WoW Forever: what the craft queue takes before it can be made, worked
-- out afresh from the queue, the stock and the recipes this character knows and never stored: the
-- parts it makes first, what is left to buy, and the one write of that to the crafting menu's
-- shopping list. `_Mainline.toc` alone lists this file, last of the three that take Crafting.lua's
-- private table at load.
--
-- One count over the whole queue, so two recipes never both claim one stack. What the account
-- already holds of a part's materials is made into the part before any is bought, three makings deep, by
-- makers that lack no station or tool; past that a part is made where making all the queue takes of it
-- pays for its whole crafts and for the station or tool nobody holds (CraftQueue.lua's rule), and
-- bought otherwise. A station or a tool the queue needs is bought once, where the account
-- holds none. Goods bought and still in the mail count as held here, and never as ready to craft. It
-- crafts nothing, buys nothing, and every figure is CraftNeeds'.

local _, BBB = ...

local view = BBB._craftingShared
BBB._craftingShared = nil
if type(view) ~= "table" then return end

-- `DEPTH`: how many makings below a queued craft the stock is followed. `ROUNDS`: how often the count is
-- made again over the parts the last one found; a part's own part an own row counts made too can take one
-- past the depth.
local P = { DEPTH = BBB.CRAFT_STOCK_DEPTH, ROUNDS = 4 }

local function callable(value) return type(value) == "function" end

-- `figure` where it is a cost of making by a named recipe, else nil.
function P.made(figure)
    if type(figure) == "table" and figure.basis == "made" and type(figure.recipe) == "table"
        and type(figure.maker) == "string" then
        return figure
    end
    return nil
end

-- Every item a material slot takes: its own, then each tier or alternative.
function P.ids(reagent)
    local out = { reagent.itemId }
    for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
        out[#out + 1] = other
    end
    return out
end

-- Stands in for a paint's memo where none is given: it prices nothing, and what stock can make
-- needs no price.
P.NONE = setmetatable({}, { __index = function() return false end, __newindex = function() end })
function P.blind()
    return { figures = P.NONE, vendor = P.NONE, reads = 0, open = nil, closed = false, broken = false }
end

function P.makers(self, plan, id)
    local held = plan.makers[id]
    if held == nil then
        held = callable(self.CraftMakers) and self:CraftMakers(id, plan.memo) or {}
        plan.makers[id] = held
    end
    return held
end

-- Collect in `plan.asked` every item `reagents`, or making them up to `depth` levels down, could
-- draw on.
function P.want(self, plan, reagents, depth)
    for _, reagent in ipairs(reagents) do
        if type(reagent) == "table" and reagent.itemId ~= nil and reagent.optional ~= true then
            for _, id in ipairs(P.ids(reagent)) do
                if (plan.asked[id] or -1) < depth then
                    plan.asked[id] = depth
                    for _, maker in ipairs(depth > 0 and P.makers(self, plan, id) or {}) do
                        P.want(self, plan, maker.reagents, depth - 1)
                    end
                end
            end
        end
    end
end

-- Units free to make parts from: what the last count left, or all the account holds of an item no
-- line asked for. Never a stack the player locked.
function P.stock(plan, left)
    return setmetatable({}, { __index = function(free, id)
        local place = left[id]
        local n
        if place ~= nil then
            n = place.bags + place.bank + place.alts
        else
            local carried, stored = plan.carried, plan.stored[id] or {}
            local locked = type(carried.heldById) == "table" and tonumber(carried.heldById[id]) or 0
            n = (tonumber(carried.byId[id]) or 0) - locked + (tonumber(stored.bank) or 0)
                + (tonumber(stored.alts) or 0)
        end
        if n < 0 then n = 0 end
        rawset(free, id, n)
        return n
    end })
end

-- Whether the account holds every station and tool the recipe lacks here, be it in the bank, the
-- mail or on another character.
function P.equipped(self, plan, key)
    local held = plan.equipped[key]
    if held == nil then
        held = true
        for _, need in ipairs(callable(self.CraftLacks) and (self:CraftLacks(key, plan.carried)) or {}) do
            held = held and self:CraftNeedStored(need, plan.carried)
        end
        plan.equipped[key] = held
    end
    return held
end

-- Whether `maker` takes an item that is itself being made, which would never end.
function P.loops(maker, path)
    for _, reagent in ipairs(maker.reagents) do
        for _, id in ipairs(P.ids(reagent)) do
            if path[id] then return true end
        end
    end
    return false
end

-- The most crafts of `maker`, up to `most`, that `free` covers with nothing bought. Takes them from
-- `free` and adds them to `runs`, a part's own parts first.
function P.fromStock(self, plan, maker, most, depth, free, runs, path)
    local function try(crafts)
        local taken, noted = setmetatable({}, { __index = free }), {}
        for _, reagent in ipairs(maker.reagents) do
            local left, inCrafts = 0, false
            if reagent.optional ~= true then
                left, inCrafts = view.queueSlotLeft(reagent, crafts, taken)
            end
            if left > 0 and not inCrafts and depth > 1 then
                left = left - P.cover(self, plan, P.ids(reagent), left, depth - 1, taken, noted, path)
            end
            if left > 0 then return nil end
        end
        return taken, noted
    end
    -- What covers some crafts covers fewer: one is tried, since mostly none is covered, then all, then the
    -- most between them is found by halving.
    local low, high, mid, best, bestNoted = 0, most, 1, nil, nil
    while low < high do
        local taken, noted = try(mid)
        if taken ~= nil then
            low, best, bestNoted = mid, taken, noted
        else
            high = mid - 1
        end
        mid = low == 1 and high == most and most or math.floor((low + high + 1) / 2)
    end
    if low < 1 then return 0 end
    for id, n in pairs(best) do free[id] = n end
    for _, run in ipairs(bestNoted) do runs[#runs + 1] = run end
    runs[#runs + 1] = { maker = maker, crafts = low }
    return low
end

-- Units of any of `ids`, up to `units`, made from `free`. What a whole craft makes beyond them goes
-- back into `free`.
function P.cover(self, plan, ids, units, depth, free, runs, path)
    local got = 0
    for _, id in ipairs(ids) do
        for _, maker in ipairs(not path[id] and P.makers(self, plan, id) or {}) do
            if got < units and not P.loops(maker, path) and P.equipped(self, plan, maker.key) then
                path[id] = true
                got = got + maker.makes * P.fromStock(self, plan, maker,
                    math.ceil((units - got) / maker.makes), depth, free, runs, path)
                path[id] = nil
                if got > units then
                    free[id] = free[id] + got - units
                    got = units
                end
            end
        end
    end
    return got
end

-- Whether the player chose to buy `itemId` for a queued recipe that takes it: it is then never made
-- unasked.
function P.choseToBuy(self, plan, itemId)
    if plan.buys ~= nil then return plan.buys(itemId) end
    if not callable(self.CraftMakeChoice) then return false end
    for _, entry in ipairs(plan.own) do
        if entry.recipe.key ~= nil and self:CraftMakeChoice(entry.recipe.key, itemId) == "buy" then
            return true
        end
    end
    return false
end

-- What is left of a list's goods for a part the player buys: never a unit something nearer has drawn, the
-- account's own drawn on before the list's. One taken here is gone from `free` too.
function P.goodsLeft(plan, free)
    return setmetatable({}, {
        __index = function(_, id) return math.min(plan.goods[id], free[id]) end,
        __newindex = function(from, id, n)
            local taken = from[id] - n
            plan.goods[id], free[id] = plan.goods[id] - taken, free[id] - taken
        end,
    })
end

-- One short line: use surplus from this round's crafts, then make from stock; the rest joins `owed`
-- where it can be made. `inner` holds the parts that the last level's parts count as made.
function P.line(self, plan, line, depth, free, inner, runs, owed)
    local short = tonumber(line.short) or 0
    if short <= 0 or plan.once[line.itemId] then return end
    -- A line with a string key counts crafts, not units, so no maker's output can be set against
    -- it.
    local units = type(line.key) ~= "string"
    local bought = units and P.choseToBuy(self, plan, line.itemId)
    -- A part the player buys is made only from goods a shopping list already holds for it.
    local from = not bought and free or plan.goods and P.goodsLeft(plan, free)
    if depth > 0 and units and from then
        local ids, path = line.tiers or { line.itemId }, {}
        for _, id in ipairs(bought and {} or ids) do
            local spare = math.min(short, from[id])
            from[id], short = from[id] - spare, short - spare
        end
        for output in pairs(plan.products[line.itemId] or {}) do path[output] = true end
        short = short - P.cover(self, plan, ids, short, depth, from, runs, path)
        if short <= 0 and plan.open[line.itemId] and plan.ways[line.itemId] == nil then
            plan.ways[line.itemId] = "made"
        end
    end
    local part = units and plan.open[line.itemId] or nil
    local id, figure, each = line.pricedId or line.itemId, P.made(line.figure), nil
    if part then
        id, figure, each = part.madeId, part.made, part.bought.copper
    elseif figure == nil and inner[id] ~= nil then
        figure, short = inner[id].figure, math.min(short, inner[id].units)
        each = line.figure ~= nil and line.figure.copper or nil
    end
    if short <= 0 or figure == nil then return end
    local entry = owed[id]
    if entry == nil then
        entry = { itemId = id, figure = figure, units = 0, copper = 0, lines = {} }
        owed[id], owed[#owed + 1] = entry, entry
    end
    entry.units = entry.units + short
    entry.copper = entry.copper ~= nil and each ~= nil and entry.copper + short * each or nil
    entry.lines[#entry.lines + 1] = { itemId = line.itemId, open = part }
end

-- Make what `owed` gathered where whole crafts pay, else leave it to buy. `deeper` takes the parts
-- inside those crafts that count as made. Answers whether a line's price changed, which calls for a
-- new count.
function P.settle(self, plan, owed, runs, deeper)
    local moved = false
    for _, entry in ipairs(owed) do
        local figure = entry.figure
        local pays = entry.copper == nil
            or (self:CraftMadePays(figure, entry.units, entry.copper, plan.memo, plan.once))
        for _, line in ipairs(entry.lines) do
            local counted = type(plan.priced[line.itemId]) == "table"
            if line.open then plan.ways[line.itemId] = pays and "made" or "bought" end
            if line.open and pays ~= counted then
                moved = true
                plan.priced[line.itemId] = pays and { figure = line.open.made, pricedId = line.open.madeId }
                    or "bought"
            end
        end
        if pays then
            local makes = math.max(1, tonumber(figure.makes) or 1)
            local crafts = math.ceil(entry.units / makes)
            runs[#runs + 1] = { crafts = crafts, maker = { key = figure.maker, output = entry.itemId,
                makes = makes, reagents = figure.recipe.reagents } }
            for _, part in ipairs(type(figure.parts) == "table" and figure.parts or {}) do
                local from = P.made(part.figure)
                if from ~= nil then
                    local item = part.pricedId or part.itemId
                    local under = deeper[item] or { figure = from, units = 0 }
                    under.units = under.units + (tonumber(part.qty) or 0) * crafts
                    deeper[item] = under
                end
            end
        end
    end
    return moved
end

-- Add the station and tools the recipe lacks to what must be bought, each once for the whole queue.
-- With every material `covered`, wait for the game's answer first: a station may stand nearby.
function P.addOnce(self, plan, key, covered)
    local lacks, answered = {}, false
    if callable(self.CraftLacks) then lacks, answered = self:CraftLacks(key, plan.carried) end
    if covered and not answered then return end
    for _, need in ipairs(lacks) do
        if not plan.once[need.itemId] and not need.bop then
            plan.once[need.itemId] = true
            local stored, other = self:CraftNeedStored(need, plan.carried)
            plan.away[need.itemId] = other
            if not stored then
                plan.toGet[#plan.toGet + 1] = need.itemId
                plan.inputs[#plan.inputs + 1] = { crafts = 1,
                    recipe = { reagents = { { itemId = need.itemId, qty = 1 } } } }
            end
        end
    end
end

-- Add the crafts in `runs` to the plan, one part for each maker.
function P.add(self, plan, runs)
    for _, run in ipairs(runs) do
        local maker = run.maker
        local part = plan.byKey[maker.key]
        if part == nil then
            part = { key = maker.key, itemId = maker.output, makes = maker.makes,
                reagents = maker.reagents, crafts = 0,
                input = { recipe = { key = maker.key, reagents = maker.reagents }, crafts = 0 } }
            plan.byKey[maker.key] = part
            plan.parts[#plan.parts + 1] = part
            plan.inputs[#plan.inputs + 1] = part.input
            P.addOnce(self, plan, maker.key)
        end
        part.crafts = part.crafts + run.crafts
        part.input.crafts = part.crafts
        plan.made[maker.output] = (plan.made[maker.output] or 0) + run.crafts * maker.makes
    end
end

function P.count(self, plan)
    return self:CraftNeeds({ rows = plan.inputs, carried = plan.carried, stored = plan.stored,
        memo = plan.memo, made = plan.made, priced = plan.priced })
end

--- What `ask` takes before it can be made, counted once over the whole queue so that two recipes
--- never claim one stack. Stock is made into parts before anything is bought; past that a part is
--- made only where whole crafts pay. `open` is `view.notePriced`'s, `coming` the units a shopping
--- list will bring, and `buys(itemId)` replaces the player's choice. In the answer `lines` is what
--- to buy, `ways` how each short `open` material was settled, `away` the stations and tools another
--- character has, and `unread` true while the other characters are still being read and count for
--- nothing.
function BBB:CraftQueuePlan(ask)
    local plan = { own = ask.inputs, inputs = {}, made = {}, priced = ask.priced or {}, parts = {},
        byKey = {}, makers = {}, asked = {}, products = {}, once = {}, memo = ask.memo or P.blind(),
        open = ask.open or {}, ways = {}, toGet = {}, away = {}, equipped = {}, buys = ask.buys,
        carried = type(ask.carried) == "table" and type(ask.carried.byId) == "table" and ask.carried
            or { byId = {} } }
    for index, entry in ipairs(ask.inputs) do plan.inputs[index] = entry end
    for _, entry in ipairs(ask.inputs) do
        P.want(self, plan, entry.recipe.reagents or {}, P.DEPTH)
        P.addOnce(self, plan, entry.recipe.key, entry.covered)
        local output = tonumber(entry.recipe.outputItemId)
        for _, reagent in ipairs(output ~= nil and entry.recipe.reagents or {}) do
            if type(reagent) == "table" and reagent.itemId ~= nil then
                plan.products[reagent.itemId] = plan.products[reagent.itemId] or {}
                plan.products[reagent.itemId][output] = true
            end
        end
    end
    for id, units in pairs(type(ask.made) == "table" and ask.made or {}) do plan.made[id] = units end
    if callable(self.CraftStoredCounts) then plan.stored, plan.unread = self:CraftStoredCounts(plan.asked) end
    plan.stored = plan.stored or {}
    if ask.coming ~= nil then plan.goods = setmetatable({}, { __index = function() return 0 end }) end
    for id, units in pairs(ask.coming or {}) do
        local held = plan.stored[id] or {}
        plan.stored[id] = { bank = (tonumber(held.bank) or 0) + units, alts = held.alts }
        plan.goods[id] = units
    end
    local needs, inner = P.count(self, plan), {}
    for level = 1, P.ROUNDS do
        local runs, deeper, owed = {}, {}, {}
        local free = P.stock(plan, needs.left)
        for _, line in ipairs(needs.lines) do
            P.line(self, plan, line, P.DEPTH - level + 1, free, inner, runs, owed)
        end
        if not P.settle(self, plan, owed, runs, deeper) and #runs == 0 then break end
        P.add(self, plan, runs)
        needs, inner = P.count(self, plan), deeper
    end
    plan.needs, plan.lines = needs, {}
    local byId = {}
    for _, line in ipairs(needs.lines) do
        local id, short = line.pricedId or line.itemId, tonumber(line.short) or 0
        if short > 0 then
            -- Two lines can be short of one item (a tier slot and a plain one).
            if byId[id] == nil then
                byId[id] = { itemId = id, short = 0 }
                plan.lines[#plan.lines + 1] = byId[id]
            end
            byId[id].short = byId[id].short + short
        end
    end
    return plan
end

-- ── The queue's own plan ────────────────────────────────────────────────────

-- A count that raises must stop no press and no page: it falls back to the last priced plan of the
-- same crafts, else nil. A plan without prices is never kept, since a press goes by what each part
-- costs.
function P.make(self, ask)
    local mark = {}
    for index, entry in ipairs(ask.inputs) do
        local first = entry.recipe.reagents[1] or {}
        mark[index] = tostring(entry.recipe.key or first.itemId) .. "x" .. entry.crafts
    end
    mark = table.concat(mark, ",")
    local ok, plan = pcall(self.CraftQueuePlan, self, ask)
    if ok then
        if ask.memo ~= nil then P.last = { mark = mark, plan = plan } end
        return plan
    end
    if callable(BBB.NoteFault) then BBB.NoteFault("data", plan, "craft queue count") end
    return P.last ~= nil and P.last.mark == mark and P.last.plan or nil
end

--- The plan of a queue reading, kept on it for the same bags and memo; nil where nothing readable
--- is queued.
function view.planOf(self, rows, carried, memo)
    if type(rows) ~= "table" then return nil end
    local held = rows.plan
    if held ~= nil and held.askedMemo == memo and held.askedCarried == carried then return held end
    local ask = view.needsInputs(self, rows)
    if #ask.inputs == 0 then return nil end
    ask.carried, ask.memo = carried, memo
    local plan = P.make(self, ask)
    rows.uncounted = plan == nil
    if plan == nil then return nil end
    plan.askedMemo, plan.askedCarried = memo, carried
    rows.plan = plan
    return plan
end

-- Whether `plan` makes a part that the row counts bought, or the other way round.
function P.moved(plan, row)
    for _, part in ipairs(type(row.math) == "table" and row.math.parts or {}) do
        local way = part.flip and part.choice == nil and plan.ways[part.itemId] or nil
        if way ~= nil and way ~= part.way then return true end
    end
    return false
end

-- Count the row's cost again where the plan settles a part the other way.
function P.follow(self, plan, row, memo, typed)
    if not P.moved(plan, row) then return end
    row.ways = plan.ways
    view.attachMath(self, row, memo, typed)
end

--- The plan of `crafts` crafts of one recipe row by themselves, kept on the row, which lives one
--- paint.
function view.rowPlan(self, row, crafts, memo)
    if type(row) ~= "table" or not row.readable then return nil end
    if row.planned ~= nil and row.plannedFor == crafts then return row.planned end
    if memo == nil then memo = self:CraftQuoteMemo(view.basis, nil, true) end
    local priced, open = {}, {}
    for _, part in ipairs(type(row.math) == "table" and row.math.parts or {}) do
        view.notePriced(priced, open, part.itemId, part)
    end
    local covered = true
    for _, reagent in ipairs(row.reagents) do
        covered = covered and reagent.need * crafts <= reagent.have + (tonumber(reagent.locked) or 0)
    end
    local ok, plan = pcall(self.CraftQueuePlan, self, { inputs = { { recipe = view.rowInput(self, row),
        crafts = crafts, covered = covered } }, priced = priced, open = open, carried = self:CraftCarried(),
        memo = memo })
    row.planned, row.plannedFor = ok and plan or nil, crafts
    return row.planned
end

--- `row` as its pane shows it at `crafts` crafts: a copy with new figures where that many makes or
--- buys a part the other way than one craft does.
function view.atCount(self, row, crafts, memo)
    if row.learnRow or memo == nil then return row end
    local plan = view.rowPlan(self, row, crafts, memo)
    if plan == nil or not P.moved(plan, row) then return row end
    local shown = setmetatable({ crafts = crafts }, { __index = row })
    P.follow(self, plan, shown, memo, true)
    return shown
end

-- A part as a queue row. `part` marks it as worked out, never stored: its count cannot be changed
-- and it cannot be removed.
function P.row(self, part, carried, memo, open, foreign, ways)
    local line = callable(self.CraftKnownLineOf) and self:CraftKnownLineOf(part.key) or nil
    local row = view.queueRecord(self, { key = part.key, qty = part.crafts, line = line }, carried,
        open, foreign, memo)
    row.ways = ways
    view.attachMath(self, row, memo)
    row.part, row.key = part, "q:part:" .. part.key
    row.figures = memo ~= nil and self:CraftQuotesUsable(memo) or false
    return row
end

-- Sets a short row to "parts" where the queue itself makes everything its next craft lacks. `made`
-- is what the rows before it left, and is drawn down here.
function P.waits(made, row)
    if row.origin ~= "local" or not row.readable or row.status ~= "short" or row.lacking ~= nil then
        return
    end
    local first, more, takes = nil, 0, {}
    for _, reagent in ipairs(row.reagents) do
        local lacks = (tonumber(reagent.perCraft) or 0) - (tonumber(reagent.have) or 0)
            - (tonumber(reagent.locked) or 0)
        if lacks > 0 then
            local by = nil
            for _, id in ipairs(P.ids(reagent)) do
                if by == nil and made[id] >= lacks then by = id end
            end
            if by == nil then return end
            takes[by] = math.min(reagent.missing, made[by])
            if first == nil then first = { itemId = by, units = takes[by] } else more = more + 1 end
        end
    end
    if first == nil then return end
    for id, units in pairs(takes) do made[id] = made[id] - units end
    first.more = more
    row.waits, row.status = first, "parts"
end

--- `rows` with each part placed ahead of the first row that takes it, a part's own parts first.
--- Answers `rows` itself where none is short.
function view.withParts(self, rows, carried, memo, open, foreign)
    local short = false
    for _, row in ipairs(rows) do
        local counts = row.origin == "local" and row.readable
            or row.origin == "plan" and (not row.blocked or row.waiting) and not row.done
        short = short or (counts and ((tonumber(row.short) or 0) > 0 or row.lacks ~= nil))
    end
    local plan = short and view.planOf(self, rows, carried, memo) or nil
    if plan == nil then return rows end
    for _, row in ipairs(rows) do P.follow(self, plan, row, memo) end
    local out, placed = { plan = plan }, {}
    local function place(reagents)
        for _, reagent in ipairs(reagents) do
            for _, id in ipairs(P.ids(reagent)) do
                for _, part in ipairs(plan.parts) do
                    if part.itemId == id and not placed[part] then
                        placed[part] = true
                        place(part.reagents)
                        out[#out + 1] = P.row(self, part, carried, memo, open, foreign, plan.ways)
                    end
                end
            end
        end
    end
    for _, row in ipairs(rows) do
        place(type(row.reagents) == "table" and row.reagents or {})
        out[#out + 1] = row
    end
    local made = setmetatable({}, { __index = function(_, id) return plan.made[id] or 0 end })
    for _, row in ipairs(out) do P.waits(made, row) end
    return out
end

--- For example "Make 15 × Bolt of Mageweave first".
function view.waitsText(self, row)
    local waits = type(row) == "table" and row.waits or nil
    if waits == nil then return nil end
    return BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST", "Make %s first",
        BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", waits.units,
            self:CraftReagentName({ itemId = waits.itemId })))
end

--- The same for `crafts` crafts of a Recipes row; nil where something is still to buy.
function view.partsFirst(self, row, crafts)
    local plan = view.rowPlan(self, row, crafts)
    if plan == nil or #plan.lines > 0 then return nil end
    for _, reagent in ipairs(row.reagents) do
        local missing = reagent.need * crafts - reagent.have - (tonumber(reagent.locked) or 0)
        for _, id in ipairs(missing > 0 and P.ids(reagent) or {}) do
            for _, part in ipairs(plan.parts) do
                if part.itemId == id then
                    return view.waitsText(self, { waits = { itemId = id, units = missing } })
                end
            end
        end
    end
    return nil
end

-- ── The shopping list ───────────────────────────────────────────────────────

function P.listed(lines)
    local want, rows = {}, {}
    for index, line in ipairs(lines) do
        want[line.itemId] = line.short
        rows[index] = { itemId = line.itemId, qty = line.short }
    end
    return want, rows
end

-- Whether what the queue takes is partly unknown (a recipe not listed this session, or a failed
-- count): no line written earlier may then be lowered or removed.
function P.unread(rows)
    if type(rows) == "table" and rows.uncounted then return true end
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if row.origin == "local" and not row.readable then return true end
    end
    return false
end

-- The `CraftQueuePlan` question for the rows `both`, on the bags and prices of `whole`. `wayOf(id,
-- open)` settles each part as "made" or "bought"; nil leaves it as the rows count it.
function P.askFor(self, whole, both, wayOf)
    local ask = view.needsInputs(self, both)
    for _, row in ipairs(both) do
        for _, part in ipairs(type(row.math) == "table" and row.math.parts or {}) do
            local id = part.itemId
            local way = part.flip and wayOf(id, ask.open[id]) or nil
            if way ~= nil then
                ask.open[id] = false
                ask.priced[id] = way == "made" and { figure = part.made, pricedId = part.madeId } or "bought"
            end
        end
    end
    ask.carried, ask.memo = whole.askedCarried, whole.askedMemo
    return ask
end

-- The held leveling routes that count crafts also on the queue, each with those crafts (`both`) and
-- a plan of their own that settles parts as `whole` does. A craft two routes count goes to the
-- first.
function P.shared(self, rows, whole)
    local ok, routes = false, nil
    if callable(self.LevelingRouteLists) then ok, routes = pcall(self.LevelingRouteLists, self) end
    local out, taken = {}, {}
    for _, route in ipairs(ok and type(routes) == "table" and routes or {}) do
        local both = {}
        for _, row in ipairs(rows) do
            local spell = row.origin == "local" and row.part == nil
                and tonumber(tostring(row.recipeKey):match("^s:(%d+)$")) or nil
            local crafts = math.min((tonumber(row.remaining) or 0) - (taken[row] or 0),
                spell and tonumber(route.crafts[spell]) or 0)
            if crafts >= 1 then
                taken[row] = (taken[row] or 0) + crafts
                both[#both + 1] = setmetatable({ remaining = crafts }, { __index = row })
            end
        end
        local ask = P.askFor(self, whole, both, function(id, open) return open and whole.ways[id] or nil end)
        local counted, plan = false, nil
        if #ask.inputs > 0 then counted, plan = pcall(self.CraftQueuePlan, self, ask) end
        if counted then
            out[#out + 1] = setmetatable({ both = both, ask = ask, plan = plan }, { __index = route })
        end
    end
    return out
end

-- How far `goods` on a shopping list lower each line of `plan`, in units. Counted by planning
-- again, since a part on the list saves its materials and materials there save the part.
function P.saved(self, ask, plan, goods)
    local saves = {}
    if next(goods) == nil then return saves end
    ask.coming = goods
    local ok, with = pcall(self.CraftQueuePlan, self, ask)
    ask.coming = nil
    local still = {}
    for _, line in ipairs(ok and with.lines or plan.lines) do still[line.itemId] = line.short end
    for _, line in ipairs(plan.lines) do
        local units = line.short - (still[line.itemId] or 0)
        if units > 0 then saves[line.itemId] = units end
    end
    return saves
end

-- What the routes' own shopping lists already hold for the queue's crafts, less what each route
-- left to the crafting list, and the first list that holds any. `but` is a profession to leave out.
function P.onRoutes(self, routes, but)
    local held, first = {}, nil
    for _, route in ipairs(routes) do
        if route.line ~= but then
            local goods, listId = self:BoughtWanted(route.list)
            local saves, left = P.saved(self, route.ask, route.plan, goods), self:BoughtLeft(route.line)
            for _, line in ipairs(route.plan.lines) do
                local units = math.min(saves[line.itemId] or 0, line.short - (left[line.itemId] or 0))
                if units > 0 then
                    held[line.itemId] = (held[line.itemId] or 0) + units
                    first = first or { id = listId, name = route.list }
                end
            end
        end
    end
    return held, first
end

--- What the crafting list must hold. A craft that a leveling route counts too is in both counts, so
--- what the route's own list holds for it is left out, or it would be bought twice.
function P.toList(self, rows, plan)
    if plan == nil then return {} end
    if plan.toList ~= nil then return plan.toList end
    local held, first = P.onRoutes(self, P.shared(self, rows, plan))
    plan.heldOn, plan.toList = first, first ~= nil and {} or plan.lines
    for _, line in ipairs(first ~= nil and plan.lines or {}) do
        local short = line.short - (held[line.itemId] or 0)
        if short > 0 then plan.toList[#plan.toList + 1] = { itemId = line.itemId, short = short } end
    end
    return plan.toList
end

-- Every item the queued crafts of recipe `key` draw on: its own materials, station and tools, and
-- those of each queued craft or part that makes one of them.
function P.itemsOf(self, plan, key)
    local items, followed = {}, {}
    local function follow(entry, recipeKey, reagents)
        followed[entry] = true
        for _, reagent in ipairs(reagents) do
            for _, id in ipairs(P.ids(reagent)) do items[id] = true end
        end
        for _, need in ipairs((self:CraftLacks(recipeKey, plan.carried))) do items[need.itemId] = true end
    end
    for _, entry in ipairs(plan.own) do
        if entry.recipe.key == key then follow(entry, key, entry.recipe.reagents) end
    end
    local more = next(items) ~= nil
    while more do
        more = false
        for _, entry in ipairs(plan.own) do
            if not followed[entry] and items[tonumber(entry.recipe.outputItemId) or 0] then
                more = true
                follow(entry, entry.recipe.key, entry.recipe.reagents)
            end
        end
        for _, part in ipairs(plan.parts) do
            if not followed[part] and items[part.itemId] then
                more = true
                follow(part, part.key, part.reagents)
            end
        end
    end
    return items
end

function P.read(self)
    local carried = self:CraftCarried()
    local basis = callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    local memo = self:CraftQuoteMemo(basis, nil, true)
    local rows = self:CraftQueueViewRows(carried, memo)
    return rows, view.planOf(self, rows, carried, memo)
end

--- What the crafting list holds for queued crafts that the route of profession `lineId` counts too,
--- so that the route's Shop missing does not ask for it again. Answers the units as the route
--- counts them, the list's name, and the units by the list's own items for `BoughtSetLeft`; nil
--- where nothing is spare for the route.
function BBB:CraftShopShared(lineId)
    local name = self:CraftShopListName()
    local wanted = self:BoughtWanted(name)
    if next(wanted) == nil then return nil end
    local rows, plan = P.read(self)
    local routes, mine = plan ~= nil and P.shared(self, rows, plan) or {}, nil
    for _, route in ipairs(routes) do
        if route.line == lineId then mine = route end
    end
    if mine == nil then return nil end
    local others, spare, left = P.onRoutes(self, routes, lineId), {}, {}
    for id, units in pairs(wanted) do spare[id] = units end
    for _, line in ipairs(plan.lines) do
        spare[line.itemId] = (spare[line.itemId] or 0) - line.short + (others[line.itemId] or 0)
    end
    for _, line in ipairs(mine.plan.lines) do
        local units = math.min(line.short, wanted[line.itemId] or 0, line.short + (spare[line.itemId] or 0))
        if units > 0 then left[line.itemId] = units end
    end
    if next(left) == nil then return nil end
    local ask = P.askFor(self, plan, mine.both, function(id) return mine.makes[id] and "made" or "bought" end)
    ask.buys = function(id) return not mine.makes[id] end
    local alone = self:CraftQueuePlan(ask)
    ask.buys = nil
    return P.saved(self, ask, alone, left), name, left
end

--- How many materials the queue reading `rows` is short of by its `plan`, how many lines of the crafting
--- menu's list a press would add, raise, lower or take off for it now, and the list that holds all of it
--- already where that is a leveling route's (`{ id, name }`). A plan still `unread` writes nothing.
function view.shopWrites(self, rows, plan)
    local short = plan ~= nil and #plan.lines or 0
    if plan ~= nil and plan.unread then return short, 0 end
    if not callable(self.BoughtListPlan) then return short, 0 end
    local lines = P.toList(self, rows, plan)
    local list = self:BoughtListPlan(self:CraftShopListName(), P.listed(lines))
    return short, #list.adds + (P.unread(rows) and 0 or #list.lowers), #lines == 0 and plan and plan.heldOn
        or nil
end

--- What one of `itemId` costs this character to make, in copper at the prices held, where the queue would
--- make `units` of it over buying them for `copper` in all (BBB:CraftMadePays); nil where it would buy them,
--- and, with no price read, for what no recipe off its cooldown makes.
function BBB:CraftMadeEach(itemId, units, copper)
    local basis = callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    local memo = self:CraftQuoteMemo(basis, nil, true)
    if self:CraftMakers(itemId, memo)[1] == nil then return nil end
    local part = self:CraftRowMath({ reagents = { { itemId = itemId, qty = 1 } } }, memo).parts[1]
    local made = part ~= nil and part.made or nil
    if made == nil or not self:CraftQuotesUsable(memo) then return nil end
    return self:CraftMadePays(made, units, copper, memo) and made.copper or nil
end

-- The units of each material bought that `times` of a craft's `parts` take, those of the parts it makes
-- among them, on `into`: `{ units, copper }` by item, `copper` what one is priced at.
function P.bought(parts, times, into)
    for _, part in ipairs(type(parts) == "table" and parts or {}) do
        local figure, units = part.figure, (tonumber(part.qty) or 0) * times
        local made = P.made(figure)
        if made ~= nil then
            P.bought(made.parts, units / math.max(1, tonumber(made.makes) or 1), into)
        elseif figure ~= nil then
            for index, id in ipairs({ part.itemId, part.pricedId }) do
                if index == 1 or id ~= part.itemId then
                    into[id] = into[id] or { units = 0, copper = figure.copper }
                    into[id].units = into[id].units + units
                end
            end
        end
    end
    return into
end

--- What the crafts on the queue stop paying at, by each material they buy, for the parts they make too:
--- `{ [itemId] = copper }`, the most one may cost before the first of those that pay at the prices held
--- pays nothing. What the queue makes for its own crafts is sold by none of them, so it has no say.
function BBB:CraftStopsPaying()
    local out = {}
    local rows, plan = P.read(self)
    for _, row in ipairs(rows) do
        local own = row.part == nil and plan ~= nil and plan.products[tonumber(row.outputItemId) or 0] == nil
        local sums = own and type(row.math) == "table" and row.math or {}
        local profit = tonumber(sums.profit) or 0
        for id, takes in pairs(profit > 0 and P.bought(sums.parts, 1, {}) or {}) do
            local most = math.floor(takes.copper + profit / takes.units)
            if out[id] == nil or most < out[id] then out[id] = most end
        end
    end
    return out
end

-- Whether a list may hold `a` for what `b` is wanted for now: one is made from the other, by the recipes
-- this character knows, or a slot of `plan`'s crafts takes either. `reach`: what each item's making draws
-- on, kept between calls.
function P.standsFor(self, plan, reach, a, b)
    for _, id in ipairs({ a, b }) do
        if reach[id] == nil then
            local from = { asked = {}, makers = {}, memo = P.blind() }
            P.want(self, from, { { itemId = id } }, P.DEPTH)
            reach[id] = from.asked
        end
    end
    if reach[a][b] ~= nil or reach[b][a] ~= nil then return true end
    for _, input in ipairs(plan ~= nil and plan.inputs or {}) do
        for _, reagent in ipairs(input.recipe.reagents or {}) do
            local ids = {}
            for _, id in ipairs(P.ids(reagent)) do ids[id] = true end
            if ids[a] and ids[b] then return true end
        end
    end
    return false
end

-- The items of which units here may be for something besides the list named `listName`, `{ [itemId] = true }`:
-- what another list of the player's bought, had taken off as held or asks for by a press on this character;
-- what a task of the website's buys; what a route shopped for takes, and the crates; on the crafting menu's
-- list, what a held route's press left to it; on any other, what the crafts on the queue take.
function P.askedBeside(self, listName)
    local out, mine = {}, BBB.FoldCase(listName)
    for _, list in ipairs(self:ShoppingLocalLists()) do
        for _, line in ipairs(BBB.FoldCase(list.name) ~= mine and list.lines or {}) do
            if line.bought > 0 or not list.others and self:BoughtOnLine(line) > 0
                or callable(self.ShoppingStockOffset) and self:ShoppingStockOffset(line.key) > 0 then
                out[line.itemId] = true
            end
        end
    end
    for _, task in ipairs(callable(self.WorkflowTasks) and self:WorkflowTasks() or {}) do
        local what = task.kind == "buy" and self:WorkflowTaskIdentity(task.taskUid) or nil
        local id = what ~= nil and tonumber(tostring(what.itemKey):match("^i:(%d+)")) or nil
        if id ~= nil then out[id] = true end
    end
    if mine == BBB.FoldCase(self:CraftShopListName()) then
        for _, route in ipairs(callable(self.LevelingRouteLists) and self:LevelingRouteLists() or {}) do
            for id in pairs(self:BoughtLeft(route.line)) do out[id] = true end
        end
    else
        local _, plan = P.read(self)
        for id in pairs(plan ~= nil and plan.needs.left or {}) do out[id] = true end
    end
    -- What was shopped for and is all held now has no line, and is wanted all the same.
    for _, route in ipairs(callable(self.LevelingRouteLists) and self:LevelingRouteLists() or {}) do
        if BBB.FoldCase(route.list) ~= mine and self:BoughtSpan(route.line) ~= nil then
            for id in pairs(route.needs) do out[id] = true end
        end
    end
    if not callable(self.FavorListName) or BBB.FoldCase(self:FavorListName()) ~= mine then
        for id in pairs(callable(self.FavorTakes) and self:FavorTakes() or {}) do out[id] = true end
        for id in pairs(callable(self.CrateNeeds) and self:CrateNeeds() or {}) do out[id] = true end
    end
    return out
end

--- Lower what presses of ours put on the list named `listName` to `want`, as the next press with `rows`
--- (BoughtListPlan's) would, and add nothing. A line stands until that press where its goods, or what they are
--- made of or stand for, may be for something else (P.askedBeside, a quest), and while the press would add what
--- it may stand for (P.standsFor, over the queue's `plan` where there is one); one a route's press wrote keeps
--- the margin `rows` give it. Answers how many went down or away.
function BBB:CraftSettleList(listName, want, rows, plan)
    local moves, reach = self:BoughtListPlan(listName, want, rows), {}
    if #moves.lowers == 0 then return 0 end
    local beside = P.askedBeside(self, listName)
    for _, low in ipairs(moves.lowers) do
        if callable(self.QuestAsksFor) and self:QuestAsksFor(low.item, true) then want[low.item] = math.huge end
        for id in pairs(beside) do
            if id == low.item or P.standsFor(self, plan, reach, low.item, id) then want[low.item] = math.huge end
        end
        for _, add in ipairs(moves.adds) do
            if P.standsFor(self, plan, reach, low.item, add.itemId) then want[low.item] = math.huge end
        end
    end
    local margins = {}
    for index, row in ipairs(rows) do margins[index] = { itemId = row.itemId, qty = 0, spare = row.spare } end
    local _, _, lowered, removed = self:BoughtListWrite(listName, want, margins)
    return (tonumber(lowered) or 0) + (tonumber(removed) or 0)
end

--- What a press put on the crafting menu's list, lowered to what the queue is still short of
--- (BBB:CraftSettleList): crafts made and goods that came in since.
function BBB:CraftShopSettle()
    local listName = self:CraftShopListName()
    if next((self:BoughtWanted(listName))) == nil then return 0 end
    local queued, plan = P.read(self)
    if P.unread(queued) then return 0 end
    local want, rows = P.listed(P.toList(self, queued, plan))
    -- What another character holds is not here: a press alone takes it off, and says who has it.
    for id, units in pairs(plan ~= nil and plan.needs.fetched or {}) do want[id] = (want[id] or 0) + units end
    -- A station or a tool goes once one is held, not as the materials come in.
    for _, entry in ipairs(plan ~= nil and plan.own or {}) do
        for _, need in ipairs(entry.recipe.key ~= nil and (self:CraftLacks(entry.recipe.key, plan.carried)) or {}) do
            if not self:CraftNeedStored(need, plan.carried) then want[need.itemId] = math.max(want[need.itemId] or 0, 1) end
        end
    end
    return self:CraftSettleList(listName, want, rows, plan)
end

-- P.read's plan for what asks at every paint: read again once the queue or the bags moved, and with the next second.
function P.now(self)
    local queued, recipes = self:CraftQueueSerial()
    local key = table.concat({ math.floor(tonumber(BBB.ClientCall(_G.GetTime)) or 0), tostring(queued),
        tostring(recipes), callable(self.NeedBags) and self:NeedBags() or 0 }, "|")
    if P.kept == nil or P.kept.key ~= key then P.kept = { key = key, plan = select(2, P.read(self)) } end
    return P.kept.plan
end

--- How many of `itemId` the queue is short of by its plan, as the Materials tab says it; nil while the player's
--- other characters are still being read, which leaves it unknown.
function BBB:CraftQueueShort(itemId)
    local plan = P.now(self)
    if plan ~= nil and plan.unread then return nil end
    for _, line in ipairs(plan ~= nil and plan.lines or {}) do
        if line.itemId == itemId then return line.short end
    end
    return 0
end

--- Whether one of the two items may be wanted for what the other is wanted for (P.standsFor, over the queue's
--- plan as it stands): to buy both at once could meet one need twice.
function BBB:CraftStandsFor(a, b)
    local plan = P.now(self)
    local reach = plan ~= nil and plan.reach or {}
    if plan ~= nil then plan.reach = reach end
    return P.standsFor(self, plan, reach, a, b)
end

-- What the crafts of `plan` take from the player's other characters, a station and a tool among it, which no
-- list then holds: `{ { itemId, units } }`, the most first, those of `items` alone where given.
function P.leftOff(plan, items)
    local out = {}
    for id, units in pairs(plan ~= nil and plan.needs.fetched or {}) do
        if items == nil or items[id] then out[#out + 1] = { itemId = id, units = units } end
    end
    for id, held in pairs(plan ~= nil and plan.away or {}) do
        if items == nil or items[id] then out[#out + 1] = { itemId = held, units = 1 } end
    end
    table.sort(out, function(a, b)
        if a.units ~= b.units then return a.units > b.units end
        return a.itemId < b.itemId
    end)
    return out
end

--- Bring the crafting shopping list to what the whole queue still lacks. Lines from an earlier
--- press go down with the queue; the player's own are never lowered. With `recipeKey`, only what
--- that recipe draws on is added, each at the whole queue's shortage. Answers the list id, the
--- lines added, lowered and removed, what is short, the route's list where that holds it all, and
--- what is on no list because another character has it; or nil, a code and a sentence, also while
--- the other characters are still being read.
function BBB:CraftShopQueue(recipeKey)
    local queued, plan = P.read(self)
    if plan ~= nil and plan.unread then
        return nil, "not_ready", BBB.UI.OpenOnCapital(BBB.LocaleLabel("UI_CONFIRM_NOT_READY", "ready in a moment."))
    end
    local items = recipeKey ~= nil and plan ~= nil and P.itemsOf(self, plan, recipeKey) or nil
    local function its(all)
        local out = {}
        for _, line in ipairs(all) do
            if items == nil or items[line.itemId] then out[#out + 1] = line end
        end
        return out
    end
    local whole = P.toList(self, queued, plan)
    local lines = its(whole)
    local _, rows = P.listed(lines)
    local listId, added, lowered, removed = self:BoughtListWrite(self:CraftShopListName(),
        (P.listed(whole)), rows, P.unread(queued))
    if type(added) ~= "number" then return nil, added, lowered end
    local held = plan ~= nil and #lines == 0 and #its(plan.lines) > 0 and plan.heldOn or nil
    return listId, added, lowered, removed, lines, held, P.leftOff(plan, items)
end
