-- CraftPlan.lua — Retail and WoW Forever: what the craft queue takes before it can be made, worked
-- out afresh from the queue, the stock and the recipes this character knows and never stored: the
-- parts it makes first, what is left to buy, and the one write of that to the crafting menu's
-- shopping list. `_Mainline.toc` alone lists this file, last of the three that take Crafting.lua's
-- private table at load.
--
-- One count over the whole queue, so two recipes never both claim one stack. What the account
-- already holds of a part's materials is made into the part before any is bought, by makers that lack
-- no station or tool; past that a part is made where making all the queue takes of it pays for its
-- whole crafts and for the station or tool nobody holds (CraftQueue.lua's rule), two levels of making
-- at most, and bought otherwise. A station or a tool the queue needs is bought once, where the account
-- holds none. Goods bought and still in the mail count as held here, and never as ready to craft. It
-- crafts nothing, buys nothing, and every figure is CraftNeeds'.

local _, BBB = ...

local view = BBB._craftingShared
BBB._craftingShared = nil
if type(view) ~= "table" then return end

-- `DEPTH`: the levels of making the cost takes (CraftQueue.lua's MAKE_DEPTH). `ROUNDS`: how
-- often the count is made again over the parts the last one found; a part's own part an own row
-- counts made too can take one past the depth.
local P = { DEPTH = 2, ROUNDS = 4 }

local function callable(value) return type(value) == "function" end

-- A figure the queue's rows count as made, by a maker the quote named, or nil.
function P.made(figure)
    if type(figure) == "table" and figure.basis == "made" and type(figure.recipe) == "table"
        and type(figure.maker) == "string" then
        return figure
    end
    return nil
end

-- Every item one material slot takes: its own, then each tier or alternative.
function P.ids(reagent)
    local out = { reagent.itemId }
    for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
        out[#out + 1] = other
    end
    return out
end

-- A memo that prices nothing and reads nothing, for a count asked with no paint's memo (the
-- sidebar's badge): what is made from stock hangs on no price.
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

-- Every item `reagents` or the making of them, `depth` levels down, could draw on, in `asked`.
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

-- What a part may be made from: the units `left` by the last count's lines, or held where no line
-- asked for the item, in the bags, this character's banks and mail and its other characters; never
-- a stack the player locked.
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

-- Whether this character can use the recipe `key` with what the account holds: it lacks no station and
-- no tool, but for one in the bank, the mail or on another character.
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

-- Whether `maker` takes an item being made on the way to it.
function P.loops(maker, path)
    for _, reagent in ipairs(maker.reagents) do
        for _, id in ipairs(P.ids(reagent)) do
            if path[id] then return true end
        end
    end
    return false
end

-- The most crafts of `maker`, `most` at most, that `free` covers with nothing bought, its own
-- materials made from stock too while `depth` allows. Taken from `free`, and noted on `runs`, a
-- part of a part ahead of the part.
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
    -- What covers some crafts covers fewer, so the most is found by halving.
    local low, high, best, bestNoted = 0, most, nil, nil
    while low < high do
        local mid = math.floor((low + high + 1) / 2)
        local taken, noted = try(mid)
        if taken ~= nil then
            low, best, bestNoted = mid, taken, noted
        else
            high = mid - 1
        end
    end
    if low < 1 then return 0 end
    for id, n in pairs(best) do free[id] = n end
    for _, run in ipairs(bestNoted) do runs[#runs + 1] = run end
    runs[#runs + 1] = { maker = maker, crafts = low }
    return low
end

-- Units of any of `ids`, `units` at most, that this character can make out of `free` by a maker it is
-- equipped for; what a whole craft makes past them is left in `free` for the next that takes the item.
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

-- Whether the player counts `itemId` bought in a recipe of the queue that takes it (the word on
-- the recipe's pane), or the plan is asked so (`buys`): nothing is then made into it unasked.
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

-- One short line: what this round's crafts made past another line's need, then what stock makes; the
-- rest joins `owed` under the item its maker makes, where it can be made: as a price decides
-- (`plan.open`), as the player chose or since nothing sells it, or for a part above it that counts it
-- made. `inner`: those the last level's parts count made, `{ [itemId] = { figure, units } }`.
function P.line(self, plan, line, depth, free, inner, runs, owed)
    local short = tonumber(line.short) or 0
    if short <= 0 or plan.once[line.itemId] then return end
    -- A slot whose tiers take counts of their own is counted in crafts (its key a string), never
    -- in units a maker makes.
    local units = type(line.key) ~= "string"
    local bought = units and P.choseToBuy(self, plan, line.itemId)
    -- A part the player buys is made from nothing but what a list holds to make it from (`plan.goods`).
    local from = not bought and free or plan.goods
    if depth > 0 and units and from ~= nil then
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

-- What `owed` gathered, made in one run of whole crafts where that pays (BBB:CraftMadePays), else left
-- to buy, and noted on `plan.ways`: `runs` takes the crafts, `deeper` the materials inside them counted
-- made. Answers whether a line is now priced another way than the count read it.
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

-- The station and the tools the recipe `key` lacks, among what the queue takes: each once however
-- many recipes need it, and none where the account holds one or the item cannot be bought. With every
-- material `covered` one may stand near, and none is taken until the game says it does not.
function P.addOnce(self, plan, key, covered)
    local lacks, answered = {}, false
    if callable(self.CraftLacks) then lacks, answered = self:CraftLacks(key, plan.carried) end
    if covered and not answered then return end
    for _, need in ipairs(lacks) do
        if not plan.once[need.itemId] and not need.bop then
            plan.once[need.itemId] = true
            if not self:CraftNeedStored(need, plan.carried) then
                plan.toGet[#plan.toGet + 1] = need.itemId
                plan.inputs[#plan.inputs + 1] = { crafts = 1,
                    recipe = { reagents = { { itemId = need.itemId, qty = 1 } } } }
            end
        end
    end
end

-- The crafts in `runs` as parts of the plan: one a maker, its materials among what the queue takes
-- and what it makes among what the queue makes.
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

--- What `ask` takes before it can be made. `ask`: `inputs`, each `{ recipe, crafts, covered }` as
--- CraftNeeds reads a row, `recipe.key` the recipe's own, `covered` where the bags hold every
--- material of its crafts; `made` and `priced` as CraftNeeds takes
--- them; `open`, the cost parts a price alone counts made or bought, by item (`view.notePriced`);
--- `carried` a BBB:CraftCarried reading; `memo` a paint's, or nil for no prices; `coming`, a shopping
--- list's goods held besides (`P.saved`), `{ [itemId] = units }`; and `buys(itemId)`, in place of the
--- player's word, whether a part is never made from what is held. Answers
--- `parts` (`{ key, itemId, makes, crafts, reagents }`: the recipe this character makes first, the
--- item, how many a craft makes and how many crafts), `needs` (CraftNeeds' count with the parts'
--- materials and the stations and tools still to get in, and their products out, so each short line
--- is what must be bought), `lines` (those, `{ itemId, short }` an item), `made` (every item the
--- queue or a part makes, in units), `ways` ("made" or "bought" for each `open` material that was short:
--- made where the account's stock covers it or its price decides so) and `toGet` (the stations and tools
--- to buy).
function BBB:CraftQueuePlan(ask)
    local plan = { own = ask.inputs, inputs = {}, made = {}, priced = ask.priced or {}, parts = {},
        byKey = {}, makers = {}, asked = {}, products = {}, once = {}, memo = ask.memo or P.blind(),
        open = ask.open or {}, ways = {}, toGet = {}, equipped = {}, buys = ask.buys,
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
    plan.stored = callable(self.CraftStoredCounts) and self:CraftStoredCounts(plan.asked) or {}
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

-- BBB:CraftQueuePlan contained: a count that raises stops no press and no page. Answers the plan, or the
-- last one a paint made of the same crafts, else nil; one with no prices (`P.blind`) is no answer for a
-- press, which goes by what each part costs.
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

--- The plan of a queue reading (`BBB:CraftQueueViewRows`), kept on it for the paint that took it:
--- the same bags and the same memo; nil where nothing readable is queued.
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

-- Whether `plan` makes or buys a part of the row's cost another way than the row counts it.
function P.moved(plan, row)
    for _, part in ipairs(type(row.math) == "table" and row.math.parts or {}) do
        local way = part.flip and part.choice == nil and plan.ways[part.itemId] or nil
        if way ~= nil and way ~= part.way then return true end
    end
    return false
end

-- `row`'s figures as `plan` has them: its cost counted again where the plan makes or buys a part the
-- other way.
function P.follow(self, plan, row, memo, typed)
    if not P.moved(plan, row) then return end
    row.ways = plan.ways
    view.attachMath(self, row, memo, typed)
end

--- What `crafts` crafts of one recipe row (a Recipes row priced by `memo`, else by a memo of its
--- own on the window's basis) take by themselves, kept on the row, which lives one paint; nil for a
--- row whose materials are unknown.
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

--- `row`, a known recipe of the Recipes list, as its pane shows it at `crafts` crafts: itself, or where
--- making that many makes or buys a part the other way than the one craft its row in the list counts, a
--- copy with the figures of that.
function view.atCount(self, row, crafts, memo)
    if row.learnRow or memo == nil then return row end
    local plan = view.rowPlan(self, row, crafts, memo)
    if plan == nil or not P.moved(plan, row) then return row end
    local shown = setmetatable({ crafts = crafts }, { __index = row })
    P.follow(self, plan, shown, memo, true)
    return shown
end

-- One part as a row of the queue, read as the player's own rows are; `part` marks it as worked
-- out, never stored: no count of its own to change and nothing to remove. `open`, `foreign`: the
-- paint's open profession and whether its window shows another player's book; `ways` the plan's.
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

-- What a row of the player's own that the bags cover no craft of waits for, where the queue makes
-- everything its next craft lacks out of what the rows before it left (`made`, by item): the first such
-- material, the units of it still to make, and how many more there are. Its status is then "parts",
-- never short.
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

--- `rows` (the player's own and the plan's, in order) with each part this character makes first
--- standing ahead of the first row that takes it, a part of a part ahead of the part, each with its
--- figures as the plan makes or buys its parts; the plan itself under `plan`. The same rows where
--- none of them is short.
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

--- What a waiting row says: "Make 15 × Bolt of Mageweave first", or nil for a row that waits for no
--- part.
function view.waitsText(self, row)
    local waits = type(row) == "table" and row.waits or nil
    if waits == nil then return nil end
    return BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST", "Make %s first",
        BBB.FormatLabel("CRAFT_BOM_SHORT_ENTRY", "%d × %s", waits.units,
            self:CraftReagentName({ itemId = waits.itemId })))
end

--- The same for `crafts` crafts of the Recipes row `row` where the account's stock makes all they lack;
--- nil where something is still to buy.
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

-- What the list has to hold for `lines`, as Bought.lua takes it.
function P.listed(lines)
    local want, rows = {}, {}
    for index, line in ipairs(lines) do
        want[line.itemId] = line.short
        rows[index] = { itemId = line.itemId, qty = line.short }
    end
    return want, rows
end

-- Whether a row of the player's own holds a recipe the game has not listed this session, or the count
-- over `rows` raised: what they take is unknown, so no line written earlier is lowered or taken off.
function P.unread(rows)
    if type(rows) == "table" and rows.uncounted then return true end
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        if row.origin == "local" and not row.readable then return true end
    end
    return false
end

-- What the crafts `both`, rows of a queue reading, ask of BBB:CraftQueuePlan by the bags and the prices of
-- the plan `whole`: each part that can be made and bought as `wayOf(id, open)` says, "made" or "bought",
-- `open` where a price alone decides it; nil leaves it as the rows count it.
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

-- The held leveling routes that count crafts the queue reading `rows` holds too (BBB:LevelingRouteLists'
-- answers), each with those crafts under `both` and what they take under `plan` (its `ask` beside it): a
-- plan of their own that draws on the stock ahead of every other craft and makes or buys each part as
-- `whole`, the queue's own, does. A craft two routes count is the first's.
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

-- What `goods` ({ [itemId] = units }, a shopping list's) save the crafts of `ask`, `{ [itemId] = units }` by
-- the lines of their `plan` without them: a part on the list saves its materials where the plan makes it, and
-- its materials there save the part where the plan buys it.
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

-- What the lists of `routes` (P.shared's) hold for the queue's crafts, by the queue's own lines, but for what
-- each route's press left to the crafting menu's list: `{ [itemId] = units }`, and the first list that holds
-- any, `{ id, name }`. The route of the profession `but` is left out.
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

--- What the crafting menu's list is to hold for the queue reading `rows`, short by its `plan`, `{ itemId,
--- short }` an item. A craft a held leveling route counts too is in both counts, and the route has a Shop
--- missing press and a list of its own: what that list holds for such crafts is left out here (`P.onRoutes`).
--- `plan.heldOn` is the first list that holds some of it, `{ id, name }`.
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

-- Every item the crafts of the recipe `key` on the queue draw on by its `plan`: its own materials and
-- those of each craft there that makes one of them, the player's own or a part, with the station and the
-- tools each lacks.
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

-- The bags, a paint's memo, the queue's rows and their plan, read now.
function P.read(self)
    local carried = self:CraftCarried()
    local basis = callable(self.CraftOverlayBasis) and self:CraftOverlayBasis() or nil
    local memo = self:CraftQuoteMemo(basis, nil, true)
    local rows = self:CraftQueueViewRows(carried, memo)
    return rows, view.planOf(self, rows, carried, memo)
end

--- What the crafting menu's shopping list holds for crafts on the queue that the held route of the
--- profession `lineId` counts too: `held`, as that route takes it (`{ [itemId] = units }`, a part it makes
--- as its materials and one it buys as itself), as good as in the mail to its own Shop missing; the list's
--- name; and `left`, the same by the list's own items, for BBB:BoughtSetLeft. nil where it holds none past
--- what the queue's other crafts want that no other route's list holds.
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
--- already where that is a leveling route's (`{ id, name }`).
function view.shopWrites(self, rows, plan)
    local short = plan ~= nil and #plan.lines or 0
    if not callable(self.BoughtListPlan) then return short, 0 end
    local lines = P.toList(self, rows, plan)
    local list = self:BoughtListPlan(self:CraftShopListName(), P.listed(lines))
    return short, #list.adds + (P.unread(rows) and 0 or #list.lowers), #lines == 0 and plan and plan.heldOn
        or nil
end

--- Bring the shopping list "Crafting materials" to what the whole craft queue is still short of, read
--- afresh, less what a held leveling route's list holds for it already (`P.toList`): what is missing is
--- added, what an earlier press put there goes down with the queue or away, and nothing of the player's
--- own is lowered. With `recipeKey`, a recipe on the queue, only what its crafts draw on (`P.itemsOf`) is
--- added, each at the whole queue's shortage. Opens nothing and buys nothing. Answers the list id (nil
--- where there is none and nothing is short), the lines added, lowered and taken off, what is short
--- (`{ itemId, short }` an item) and, where a route's list holds all of that, the list (`{ id, name }`); or
--- `nil, code, sentence` of the list's refusal.
function BBB:CraftShopQueue(recipeKey)
    local queued, plan = P.read(self)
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
    return listId, added, lowered, removed, lines, held
end
