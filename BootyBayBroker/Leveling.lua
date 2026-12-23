-- Leveling.lua — WoW Forever only: the profession leveling route's model. It joins the
-- recipe book (LevelingBook.lua), what this character knows and what its trainers and
-- merchants have shown (LevelingObserve.lua, CraftQueue.lua's known-recipe index), the
-- quote and the bags into one solver instance (LevelingSolver.lua), keeps the route the
-- player is following so buying its materials never reshuffles it, and hands off to the
-- shopping list and the craft queue on the player's press.
--
-- It reads no price itself: every figure comes from CraftQueue.lua's quote through the
-- paint's own memo, and the bags from the paint's own walk. Its listeners and events only
-- mark the routes dirty and tell the watchers; a route is priced only inside
-- LevelingViewModel, which the tab calls while it is on screen, and a fresh solve, like the
-- full walk a route's spread waits for, runs in turns one frame apart while that tab shows
-- its profession. A skill point or a bag change only trims and re-prices the held route;
-- prices, known recipes, trainer facts and the colour check solve afresh, as does a held
-- route that can no longer be followed, and a route's end moved solves for the new end
-- before any route is shown for it. It moves no money and writes the player's queue and
-- lists only inside LevelingShopMissing and LevelingQueueCraft. The view model holds
-- numbers, codes, ids, figures and the client's own names, never a sentence: the view
-- words it.
local _, BBB = ...

local floor, sqrt = math.floor, math.sqrt
local type, pairs, ipairs, tostring, tonumber = type, pairs, ipairs, tostring, tonumber
local sort, concat = table.sort, table.concat

local Z90 = 1.2815515655446004
-- A step is a long shot when its last point takes four crafts or more (a chance of one in
-- four or less).
local LEVELING_LONG_SHOT = 0.25
-- What the route's choice charges a second of casting, in copper: a recipe's crafts take
-- time, and time saved counts against the money it costs. Shown as time, never as money.
-- CraftQueue.lua's figure, which the crafting pages make or buy a part by.
local CAST_COPPER = tonumber(BBB.CRAFT_SECOND_COPPER) or 60
-- The share of what a vendor pays beyond a product's own cost that still counts for the
-- choice, at most: enough to tell two equally quick routes apart. It is lowered until no
-- recipe's product could earn back more than KEEP_OF_EFFORT of that recipe's effort, so
-- repeating a craft never pays.
local KEEP, KEEP_OF_EFFORT = 0.01, 0.5
-- A better fresh route is offered only past both margins of what the route minimises, so
-- the held route's own materials going into the bags never make one; a route no cheaper
-- is offered only where it saves at least this many seconds of casting.
local OFFER_SHARE, OFFER_FLOOR, OFFER_SECONDS = 0.03, 5000, 60
-- The mark a stored route carries: one stored under another rule of choice, or without the
-- end, the pricing and the options it was solved for, is not followed. One stored under the
-- rule before the options (`M.RULE_BEFORE`) reads as solved under the default options.
local HELD_RULE = "5;"
-- Where the route draws on held stock (a run that needs more than is held buys the rest,
-- or cannot finish) and the simulated mean of the cost is this much over the
-- expected-count net, the mean is the headline, so the expected cost never understates
-- what following the route costs. Elsewhere the cost is linear in the counts, the mean
-- differs from the net by sampling alone, and the net heads.
local MEAN_OVER_NET = 1.02
-- The ranks are 75 points apart; each ceiling under the cap is trained before going on.
local RANK_STEP = 75
-- A fresh solve runs in turns, one a frame while the tab shows it: each ends past this many
-- milliseconds of the profiling clock, or where the game offers none past this much of
-- the solver's work. The search stops at the work cap and answers its best route so far.
local TURN_MS, TURN_WORK, WORK_CAP = 8, 4000, 2500000
-- How often, in seconds of the game's clock, a running solve asks the tab to show its
-- progress.
local PROGRESS_EVERY = 0.25
local SLOW_CRAFTS = 30
local QUEUE_CEILING = 1000
local PREVIEW_MAX = 3
local LEFT_OUT_ITEMS = 3
local MAX_SPANS = 300
local SKILL_MAX = 999
-- What the solver may give up for fewer steps: shares of the route's cost per step
-- removed, per tentative step removed, and in all.
local TIDY = { step = 0.002, tentative = 0.01, total = 0.02 }
local BPS = 10000
-- Mining: the points its recipes leave out are won at veins.
local VEINS_LINE = 186
local EPS = 1e-9

-- Whether a batch the Leveling route's Craft press started is stopped once its step's last
-- point is in, on a client that has the call (LevelingObserve.lua): what a lucky batch would
-- still make is saved. The batch's size never leans on it (BBB:LevelingCraftStep).
if BBB.LEVELING_CRAFT_STOP_ENABLED == nil then BBB.LEVELING_CRAFT_STOP_ENABLED = true end

local USABLE = {
    known = true, trainer = true, scroll_held = true, scroll = true, unseen = true, favor = true,
}

-- The route's pricing and its material rows, kept off the file's locals; `reads` holds each
-- book line's items by the line's own table.
local M = { auction = { buyout = true, market = true }, reads = setmetatable({}, { __mode = "k" }),
    learnable = { trainer = true, scroll = true, scroll_held = true, scroll_unpriced = true,
        unseen = true, favor = true }, RULE_BEFORE = "4;", OPTIONS_MARK_MAX = 160,
    mine = { struck = true, buy_ready = true } }

-- The worn slots a tool is looked for in: the paper doll's nineteen.
M.WORN_SLOTS = 19

-- The play that turns a step's expected crafts into whole casts enough for its points, and the
-- order a player casts a step's side crafts in.
M.wholeCasts = BBB.LevelingSolver and BBB.LevelingSolver.wholeCasts
M.castOrder = BBB.LevelingSolver and BBB.LevelingSolver.castOrder

-- The route's whole stock as its lines draw it: the units its earlier steps made first, then the
-- bags `haveFor(item)` counts and the units bought and still in the mail (`comingFor`, the mail's
-- own count where absent). The plans and M.rows keep this one account, so the stock a plan's side
-- casts count on is what its lines then draw. `keptFor`: the bags' units kept for the route's own
-- purchases (M.splitWalk), which a plan draws only where the walk bought, as it draws the mail.
function M.stockOf(haveFor, comingFor, keptFor)
    return { haveFor = haveFor, comingFor = comingFor, keptFor = keptFor, made = {}, bag = {}, bags = {},
        mail = {}, kept = {}, start = {} }
end

-- What is left in the bags and the mail of an item, read once.
function M.stockBag(st, item)
    if st.start[item] == nil then
        local n = floor((tonumber(st.haveFor(item)) or 0) + EPS)
        st.bags[item], st.mail[item] = n > 0 and n or 0, st.comingFor and st.comingFor(item) or M.coming(item)
        st.kept[item] = st.keptFor and st.keptFor(item) or 0
        st.start[item] = st.bags[item] + st.mail[item]
        st.bag[item] = st.start[item]
    end
    return st.bag[item]
end

-- The whole units of an item on hand now: those held, made by earlier steps or in the bags, and
-- those bought and still in the mail, which lines draw last, beside the bags' units kept for the
-- route's own purchases: the play draws both only where the walk bought.
function M.stockSplit(st, item)
    local bag = M.stockBag(st, item)
    local mail = (st.mail[item] or 0) + (st.kept[item] or 0)
    if mail > bag then mail = bag end
    return (st.made[item] or 0) + bag - mail, mail
end

-- A line of `count` drawn: the made units first, then the bags. Answers what it took of each
-- and what is still short.
function M.stockDraw(st, item, count)
    local made, bag = st.made[item] or 0, M.stockBag(st, item)
    local fromMade = count < made and count or made
    local fromBag = count - fromMade
    if fromBag > bag then fromBag = bag end
    st.made[item], st.bag[item] = made - fromMade, bag - fromBag
    return fromMade, fromBag, count - fromMade - fromBag
end

-- What a step leaves for those after it: its product and what its side crafts make past its lines.
function M.stockLeave(st, plan)
    if plan.output then st.made[plan.output.item] = (st.made[plan.output.item] or 0) + plan.output.qty end
    for item, n in pairs(plan.left or {}) do st.made[item] = (st.made[item] or 0) + n end
end

-- The route's pace: what a second of casting is charged, in copper, under each word.
-- Cheapest charges nothing, so its share of the surplus is none and what a vendor pays still
-- only covers a product's own cost; it trades no money for fewer steps either. Balanced is
-- CAST_COPPER. What each pace promises against Balanced (`M.paceBetter`): Cheapest never
-- costs more money, Fewest crafts never casts longer.
M.PACE = { cheapest = 0, balanced = CAST_COPPER, fewest = 180 }
M.PACE_MEASURE = { cheapest = "net", fewest = "effort" }
M.PACE_UNTIDY = { cheapest = true }

-- ── Small helpers ───────────────────────────────────────────────────────────

local function callable(value) return type(value) == "function" end

local function whole(value, low, high)
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 then return nil end
    if (low and value < low) or (high and value > high) then return nil end
    return value
end

local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c, d
end

local function api(space, name)
    local ns = rawget(_G, space)
    if type(ns) ~= "table" then return nil end
    local fn = rawget(ns, name)
    if callable(fn) then return fn end
    return nil
end

local function global(name)
    local fn = rawget(_G, name)
    if callable(fn) then return fn end
    return nil
end

local function roundHalf(x) return floor(x + 0.5) end

local function ceilOf(x)
    local f = floor(x + EPS)
    if f < x - EPS then return f + 1 end
    return f
end

-- What a walk's totals say the route minimises, and its whole seconds of casting.
local function objectiveOf(totals)
    return tonumber(totals.objective) or tonumber(totals.net) or 0
end

-- A walk's whole seconds of casting: its effort over the instance's rate, or where the pace
-- charges nothing for time, its crafts and side crafts at their recipes' cast times.
function M.walkSeconds(ctx, walk)
    local rate = tonumber(ctx.instance and ctx.instance.rate) or CAST_COPPER
    if rate > 0 then return floor((tonumber(walk.totals and walk.totals.effort) or 0) / rate + 0.5) end
    local function cast(spell)
        local info = ctx.info and ctx.info[spell]
        return tonumber(info and info.book.cast) or 0
    end
    local sum = 0
    for _, step in ipairs(walk.steps or {}) do
        if not step.gap then
            sum = sum + (tonumber(step.crafts) or 0) * cast(step.recipe)
            for _, mk in ipairs(step.makes or {}) do sum = sum + (tonumber(mk.crafts) or 0) * cast(mk.recipe) end
        end
    end
    return floor(sum + 0.5)
end

local function solver()
    local s = rawget(BBB, "LevelingSolver")
    if type(s) == "table" and callable(s.solve) and callable(s.evaluate)
        and callable(s.chance) then
        return s
    end
    return nil
end

local function chanceOf(s, recipe)
    local lib = solver()
    if lib == nil then return 0 end
    return lib.chance(s, recipe.yellow, recipe.grey, 0)
end

local function spellName(spellId)
    local modern = api("C_Spell", "GetSpellName")
    if modern then
        local ok, name = pcall(modern, spellId)
        name = BBB.PlainValue(name)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    local legacy = global("GetSpellInfo")
    if legacy then
        local ok, name = pcall(legacy, spellId)
        name = BBB.PlainValue(name)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

local function bookLine(lineId)
    if not callable(BBB.LevelingBookLine) or whole(lineId, 1) == nil then return nil end
    local ok, line = pcall(BBB.LevelingBookLine, BBB, lineId)
    if ok and type(line) == "table" and type(line.recipes) == "table" then return line end
    return nil
end

local function lineNameOf(lineId)
    local name = ask(BBB.LevelingLineName, BBB, lineId)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

local function figureCopper(figure)
    if type(figure) == "table" and type(figure.copper) == "number" then return figure.copper end
    return nil
end

-- One item's unit figure for this paint (a reagent the player buys, so a merchant's
-- price counts where it is the cheaper), or nil.
local function quote(item, memo)
    local figure = ask(BBB.CraftQuote, BBB, item, memo, true)
    if type(figure) == "table" and figureCopper(figure) ~= nil then return figure end
    return nil
end

-- Every item a book line can read, usable recipe or not: the reagents, the products, the
-- recipe items, the station items, the tools and the book a rank is learned from. Built once a line.
function M.readsOf(line)
    local reads = M.reads[line]
    if reads ~= nil then return M.withMakers(line, reads) end
    reads = {}
    for _, r in ipairs(line.recipes) do
        for _, g in ipairs(r.reagents or {}) do
            local item = g.item or g[1]
            if item ~= nil then reads[item] = true end
        end
        if r.output then reads[r.output.item or r.output[1]] = true end
        if type(r.scroll) == "table" and r.scroll.item ~= nil then reads[r.scroll.item] = true end
        if r.station ~= nil then
            local entry = ask(BBB.LevelingBookStation, BBB, r.station)
            if type(entry) == "table" and entry.item ~= nil then reads[entry.item] = true end
        end
        for _, category in ipairs(r.tools or {}) do
            local tool = M.toolEntry(category)
            if tool ~= nil then reads[tool.item] = true end
        end
    end
    for rank = 1, 4 do
        local _, item = ask(BBB.LevelingBookRankSource, BBB, line.id, rank)
        if item ~= nil then reads[item] = true end
    end
    M.reads[line] = reads
    return M.withMakers(line, reads)
end

-- The pricing a memo asks for on one book line: the word every item takes, the items of the
-- line asked by the other figure (one the line never reads prices nothing here), and the
-- mark a held route carries for it (the word's letter, then where items differ their count
-- and a checksum of their sorted ids).
function M.pricingOf(memo, line)
    memo = type(memo) == "table" and memo or {}
    local all = memo.basis == "market" and "market" or "buyout"
    local except, ids, reads = {}, {}, M.readsOf(line)
    for item, basis in pairs(type(memo.basisFor) == "table" and memo.basisFor or {}) do
        local word = basis == "market" and "market" or "buyout"
        if whole(item, 1) ~= nil and basis and word ~= all and reads[item] then
            except[item] = true
            ids[#ids + 1] = item
        end
    end
    sort(ids)
    local mark = all == "market" and "m" or "b"
    if #ids > 0 then
        local sum = 0
        for _, id in ipairs(ids) do sum = (sum * 31 + id) % 2147483647 end
        mark = mark .. ":" .. #ids .. ":" .. tostring(sum)
    end
    return { all = all, changed = #ids, except = except, mark = mark, ids = ids }
end

-- What using one held unit gives up: the larger of what a vendor pays and what it would
-- fetch at auction after the house's cut, where an auction figure prices it; what a
-- vendor pays alone where only a merchant's price or none does. Never above what buying
-- one costs (`buy`), as the solver holds it.
local function ownOf(item, memo, sell, buy, cutBps)
    local own = sell
    local market = ask(BBB.CraftQuote, BBB, item, memo)
    local copper = figureCopper(market)
    if copper ~= nil and (market.basis == "buyout" or market.basis == "market") then
        local net = floor(copper * (BPS - cutBps) / BPS)
        if net > own then own = net end
    end
    if buy ~= nil and own > buy then own = buy end
    return own
end

-- The units of the item in carried stacks the player locked. They are the player's own: the
-- route counts them as held, and only a material row's hover names them.
function M.lockedOf(carried, item)
    local n = type(carried) == "table" and type(carried.heldById) == "table"
        and carried.heldById[item]
    n = tonumber(n) or 0
    return n > 0 and n or 0
end

-- What the craft press itself would count for the item.
local function haveOf(item, carried)
    local bags = type(carried) == "table" and type(carried.byId) == "table"
        and carried.byId[item] or 0
    local count = ask(BBB.CraftMaterialCount, BBB, "i:" .. item, bags)
    count = tonumber(count) or bags
    if count < 0 then count = 0 end
    return count
end

local function carriedOf(carried, item)
    local n = type(carried) == "table" and type(carried.byId) == "table" and carried.byId[item]
    return tonumber(n) or 0
end

-- ── Watchers and dirt ───────────────────────────────────────────────────────

local watchers = {}
-- Bumped by every listener and event; a route built at an older value re-prices.
local generation = 0
local caches = {}

local function notify(reason, lineId)
    for i = 1, #watchers do pcall(watchers[i], reason, lineId) end
end

local function markDirty(reason, lineId)
    generation = generation + 1
    -- The bags moved: a paint made before stands no longer for what a step makes first.
    if reason == "bags" then M.bagMark = (M.bagMark or 0) + 1 end
    notify(reason, lineId)
end

--- `fn(reason, line)` whenever something a route reads may have changed (`line` nil
--- for every profession). The tab schedules one repaint; nothing is solved here.
function BBB:LevelingWatch(fn)
    if not callable(fn) then return false end
    for i = 1, #watchers do
        if rawequal(watchers[i], fn) then return true end
    end
    watchers[#watchers + 1] = fn
    return true
end

--- A profession's recipes were read for the first time (CraftQueue.lua's walk of its window), which no
--- event of the game's says: what asked for that window goes on.
function BBB:LevelingRecipesRead() markDirty("recipes", nil) end

local function cacheOf(lineId)
    local c = caches[lineId]
    if c == nil then
        c = {}
        caches[lineId] = c
    end
    return c
end

local function frameTime()
    local now = ask(global("GetTime"))
    if type(now) == "number" and now == now then return now end
    return nil
end

-- ── The held route ──────────────────────────────────────────────────────────

-- The stored text: the mark, the end the route was solved for, the pricing and the options
-- it was solved under (`@<end>:<pricing>/<options>`, no `/` for the default options), then
-- its spans. Answers the spans, that end, that pricing and those options, or nil for
-- anything else.
local function parseHeld(text)
    if type(text) ~= "string" then return nil end
    local rule = text:sub(1, #HELD_RULE)
    if rule ~= HELD_RULE and rule ~= M.RULE_BEFORE then return nil end
    local spans, last, endSkill, pricing, options = {}, nil, nil, nil, ""
    for cell in text:sub(#HELD_RULE + 1):gmatch("[^,]+") do
        if endSkill == nil then
            local at, mark = cell:match("^@(%d+):(.+)$")
            endSkill = whole(tonumber(at), 1, SKILL_MAX)
            local priced, opts = nil, nil
            if mark ~= nil and rule == HELD_RULE then priced, opts = mark:match("^([^/]+)/(.+)$") end
            if opts ~= nil then
                if #opts > M.OPTIONS_MARK_MAX or not opts:match("^[%w=%._%+]+$") then return nil end
                mark, options = priced, opts
            end
            local count = mark and mark:match("^[mb]:(%d+):%d+$")
            if endSkill == nil or not (mark == "m" or mark == "b"
                or whole(tonumber(count), 1) ~= nil) then
                return nil
            end
            pricing = mark
        else
            local spell, from, to = cell:match("^(%d+):(%d+):(%d+)$")
            spell, from, to = tonumber(spell), tonumber(from), tonumber(to)
            if not (whole(spell, 1) and whole(from, 0, SKILL_MAX) and whole(to, 1, endSkill))
                or from >= to or (last ~= nil and from < last) or #spans >= MAX_SPANS then
                return nil
            end
            spans[#spans + 1] = { recipe = spell, from = from, to = to }
            last = to
        end
    end
    if #spans == 0 then return nil end
    return spans, endSkill, pricing, options
end

local function heldText(spans, endSkill, pricing, options)
    local parts = { "@" .. tostring(endSkill) .. ":" .. tostring(pricing)
        .. ((type(options) == "string" and options ~= "") and ("/" .. options) or "") }
    for i, span in ipairs(spans) do
        parts[i + 1] = span.recipe .. ":" .. span.from .. ":" .. span.to
    end
    return HELD_RULE .. concat(parts, ",")
end

local function copySpans(spans)
    local out = {}
    for i, span in ipairs(spans or {}) do
        out[i] = { recipe = span.recipe, from = span.from, to = span.to }
    end
    return out
end

-- The spans from the skill on, and (`target` given) cut at the route's end: what a walk
-- reads, while the route held stays whole.
local function trimmed(spans, skill, target)
    local out = {}
    for _, span in ipairs(spans or {}) do
        if span.to > skill and (target == nil or span.from < target) then
            local to = (target ~= nil and span.to > target) and target or span.to
            out[#out + 1] = { recipe = span.recipe, from = span.from < skill and skill or span.from,
                to = to }
        end
    end
    return out
end

local function spansOf(route)
    local out = {}
    for _, step in ipairs(route and route.steps or {}) do
        if not step.gap then out[#out + 1] = { recipe = step.recipe, from = step.from, to = step.to } end
    end
    return out
end

-- Hold `spans` for the line, followed to `endSkill` under `pricing` and `options`: in the
-- session always, in the store with that end, pricing and options while it fits.
local function hold(c, lineId, spans, endSkill, pricing, options)
    c.held, c.heldEnd, c.heldPricing, c.heldOptions = spans, endSkill, pricing, options
    local text = heldText(spans, endSkill, pricing, options)
    if text == c.heldText then return end
    c.heldText = text
    -- The banner's quiet build was made over the route held before: it goes here, so a build
    -- that raises after this, before it stamps its cache, leaves no quiet build in front.
    M.quiet[lineId], M.quietFailed[lineId] = nil, nil
    -- A preview's route is the session's alone.
    if c.preview then return end
    if callable(BBB.LevelingSetHeld) then
        local ok, written = false, false
        if #spans > 0 then ok, written = pcall(BBB.LevelingSetHeld, BBB, lineId, text) end
        -- Too long to store: an older route must not come back after a reload.
        if not (ok and written == true) then pcall(BBB.LevelingSetHeld, BBB, lineId, nil) end
    end
end

-- A cooldown cast the held route still names where the walk no longer casts it (cast, its
-- cooldown running again, or no longer to be made): the held route becomes the route the walk
-- walked, so the page shows that route and its next paint walks the same.
function M.spendCasts(c, ctx, walkOf)
    local held, bySpell = c.held, ctx.line and ctx.line.bySpell
    if type(held) ~= "table" or type(bySpell) ~= "table" then return end
    local due = false
    for _, span in ipairs(held) do
        local book = bySpell[span.recipe]
        if book ~= nil and book.cooldown ~= nil and span.to > ctx.skill then due = true end
    end
    if not due then return end
    local eval = walkOf()
    if type(eval) ~= "table" then return end
    local cast = type(eval.cooldown) == "table" and eval.cooldown.recipe or nil
    local spent = false
    for _, span in ipairs(held) do
        local book = bySpell[span.recipe]
        if book ~= nil and book.cooldown ~= nil and span.to > ctx.skill and span.recipe ~= cast then spent = true end
    end
    if not spent then return end
    local out = {}
    for _, span in ipairs(held) do
        local book = bySpell[span.recipe]
        if span.to <= ctx.skill and not (book ~= nil and book.cooldown ~= nil) then
            out[#out + 1] = { recipe = span.recipe, from = span.from, to = span.to }
        end
    end
    for _, step in ipairs(eval.steps or {}) do
        if not step.gap then out[#out + 1] = { recipe = step.recipe, from = step.from, to = step.to } end
    end
    hold(c, ctx.lineId, out, c.heldEnd, c.heldPricing, c.heldOptions)
end

-- The held spans, read from the store with the end, the pricing and the options they were
-- solved for (`c.heldEnd`, `c.heldPricing`, `c.heldOptions`) at a session's first paint.
local function heldSpans(c, lineId)
    if c.held == nil then
        local text = ask(BBB.LevelingHeld, BBB, lineId)
        local spans, endSkill, pricing, options = parseHeld(text)
        c.held, c.heldEnd, c.heldPricing, c.heldOptions = spans or {}, endSkill, pricing, options
        c.heldText = type(text) == "string" and text or nil
        local _, owed = ask(BBB.LevelingGuesses, BBB, lineId)
        if owed then c.notice = { kind = "replaced", why = "shown", owed = true } end
    end
    return c.held
end

-- ── The instance ────────────────────────────────────────────────────────────

-- The spells this character knows in the line, and how many keys its index holds: the
-- index is rebuilt by a paced walk that ends with no event, so a paint compares the count.
local function knownSpells(lineName)
    local out = {}
    local list = ask(BBB.CraftKnownRecipes, BBB, lineName)
    list = type(list) == "table" and list or {}
    for _, entry in ipairs(list) do
        local spell = type(entry) == "table" and type(entry.key) == "string"
            and tonumber(entry.key:match("^s:(%d+)$")) or nil
        if spell then out[spell] = true end
    end
    return out, #list
end

local function knownCount(lineName)
    local list = ask(BBB.CraftKnownRecipes, BBB, lineName)
    return type(list) == "table" and #list or 0
end

local function linesRead(lineName)
    local list = ask(BBB.CraftKnownLines, BBB)
    for _, name in ipairs(type(list) == "table" and list or {}) do
        if name == lineName then return true end
    end
    return false
end

local function specKnown(spell)
    for _, name in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
        local fn = global(name)
        if fn then
            local ok, known = pcall(fn, spell)
            if ok and known then return true end
        end
    end
    return false
end

local function characterLevel()
    local level = ask(global("UnitLevel"), "player")
    return tonumber(BBB.PlainValue(level)) or 0
end

local function pairCopy(g)
    local item, qty = g.item or g[1], g.qty or g[2]
    return { item = item, qty = qty }
end

-- ── Makers from outside the line ────────────────────────────────────────────

-- A maker from outside the line gives no point and is never a step.
M.outside = { maker = true, convert = true }
M.readsWith = setmetatable({}, { __mode = "k" })

-- Whether this character has the book line `id` now: the stored recipe index of a profession
-- it dropped stays until another window's walk prunes it, and makes nothing.
function M.has(id)
    return ask(BBB.LevelingSkill, BBB, id) ~= nil
end

-- How many recipes each other profession this character has and has read knows: a recipe
-- learned there, or the profession dropped, moves the makers a line's route may use.
function M.otherKnownMark(lineName)
    local parts, read = {}, {}
    for _, name in ipairs(ask(BBB.CraftKnownLines, BBB) or {}) do read[name] = true end
    for _, id in ipairs(ask(BBB.LevelingBookLines, BBB) or {}) do
        local name = lineNameOf(id)
        if name ~= nil and name ~= lineName and read[name] and M.has(id) then
            parts[#parts + 1] = name .. "=" .. knownCount(name)
        end
    end
    return concat(parts, ",")
end

-- The makers outside a line that `items` reach, in the order found: the recipes this
-- character knows in the other professions it has that make one of them, never one with a
-- cooldown, a place, a camp station or a tool (none of them is modelled for a side craft),
-- then the game's own conversions; through each one's reagents, the makers of those. An item
-- in `skip` (bought ready-made) brings none, nor a maker `keep(m)` refuses. Each `{ r, line,
-- lineName }` or `{ r, convert }`.
function M.makersFrom(lineId, lineName, items, skip, keep)
    local byItem, read = {}, {}
    local function offer(item, m)
        byItem[item] = byItem[item] or {}
        byItem[item][#byItem[item] + 1] = m
    end
    for _, name in ipairs(ask(BBB.CraftKnownLines, BBB) or {}) do read[name] = true end
    for _, id in ipairs(ask(BBB.LevelingBookLines, BBB) or {}) do
        local name = id ~= lineId and lineNameOf(id) or nil
        local line = name ~= nil and name ~= lineName and read[name] and M.has(id) and bookLine(id) or nil
        if line ~= nil then
            local known = knownSpells(name)
            for _, r in ipairs(line.recipes) do
                if known[r.spell] and r.output and r.cooldown == nil and r.place == nil
                    and r.station == nil and r.tools == nil then
                    offer(r.output.item or r.output[1], { r = r, line = id, lineName = name })
                end
            end
        end
    end
    for _, r in ipairs(ask(BBB.LevelingBookConversions, BBB) or {}) do
        offer(r.output.item or r.output[1], { r = r, convert = true })
    end
    local out, seen, queue, i = {}, {}, {}, 1
    for k, item in ipairs(items) do queue[k] = item end
    while queue[i] ~= nil do
        local item = queue[i]
        i = i + 1
        if not seen[item] and not (skip and skip[item]) then
            seen[item] = true
            for _, m in ipairs(byItem[item] or {}) do
                if keep == nil or keep(m) then
                    out[#out + 1] = m
                    for _, g in ipairs(m.r.reagents) do queue[#queue + 1] = g.item or g[1] end
                end
            end
        end
    end
    return out
end

-- A line's own items and those of the makers outside it this character can use, kept per
-- line until what its other professions know moves.
function M.withMakers(line, reads)
    local lineName = lineNameOf(line.id)
    local mark = M.otherKnownMark(lineName)
    local kept = M.readsWith[line]
    if kept ~= nil and kept.mark == mark and kept.own == reads then return kept.set end
    local set, start = {}, {}
    for item in pairs(reads) do
        set[item] = true
        start[#start + 1] = item
    end
    sort(start)
    for _, m in ipairs(M.makersFrom(line.id, lineName, start)) do
        for _, g in ipairs(m.r.reagents) do set[g.item or g[1]] = true end
        set[m.r.output.item or m.r.output[1]] = true
    end
    M.readsWith[line] = { mark = mark, own = reads, set = set }
    return set
end

-- Whether a conversion can make its item for less than buying it at the paint's figures:
-- what one use takes has a figure, and the item none or a dearer one. Its item's other
-- maker is the conversion back, so one that cannot win here never wins, and a maker costs
-- every walk of the solve.
function M.converts(ctx, r)
    if not ctx.priced then return false end
    local g, out = r.reagents[1], r.output
    local from = figureCopper(quote(g.item or g[1], ctx.memo))
    if from == nil then return false end
    local to = figureCopper(quote(out.item or out[1], ctx.memo))
    return to == nil or from * (g.qty or g[2]) < to * (out.qty or out[2])
end

-- The makers outside the line its usable recipes reach, as solver recipes that give no
-- point: yellow and grey 0, no fee, a maker's casting its effort at the pace's `rate` and a
-- conversion's none. `ctx.info` names each one's profession, or that it is a conversion.
function M.addMakers(ctx, recipes, rate)
    local start, ids = {}, {}
    for _, rec in ipairs(recipes) do
        ids[rec.id] = true
        for _, g in ipairs(rec.reagents) do start[#start + 1] = g.item end
    end
    local skip = ctx.options and ctx.options.buy or nil
    local function keep(m) return not m.convert or M.converts(ctx, m.r) end
    for _, m in ipairs(M.makersFrom(ctx.lineId, ctx.lineName, start, skip, keep)) do
        local r = m.r
        if not ids[r.spell] then
            ids[r.spell] = true
            local cast = m.convert and 0 or (tonumber(r.cast) or 0)
            local rec = { id = r.spell, yellow = 0, grey = 0, from = 0, fee = 0, reagents = {},
                effort = cast * rate,
                output = pairCopy(r.output), state = m.convert and "convert" or "maker" }
            for i, g in ipairs(r.reagents) do rec.reagents[i] = pairCopy(g) end
            recipes[#recipes + 1] = rec
            ctx.info[r.spell] = { state = m.convert and "convert" or "known", from = 0, fee = 0,
                book = r, effort = cast * CAST_COPPER, maker = m.line, makerName = m.lineName }
        end
    end
end

-- ── Recipes behind a side, a standing or Merchant's Favor ───────────────────

-- A client answer, or nil where it is a secret.
function M.plain(value)
    if callable(BBB.PlainValue) then return BBB.PlainValue(value) end
    return value
end

-- This character's side, "Alliance" or "Horde", read once a paint; nil where the client
-- would not say, which no side's recipe is open to.
function M.sideOf(ctx)
    if ctx.side == nil then
        local side = M.plain((ask(global("UnitFactionGroup"), "player")))
        ctx.side = (side == "Alliance" or side == "Horde") and side or false
    end
    return ctx.side or nil
end

-- A faction's standing for this character (the client's standing id, 1 Hated to 8 Exalted)
-- and the client's name for it, each nil where the client would not say; read once a paint.
function M.standingOf(ctx, faction)
    ctx.standings = ctx.standings or {}
    local held = ctx.standings[faction]
    if held == nil then
        local standing, name = nil, nil
        local byId = api("C_Reputation", "GetFactionDataByID")
        local data = byId and M.plain((ask(byId, faction))) or nil
        if type(data) == "table" then standing, name = M.plain(data.reaction), M.plain(data.name) end
        local legacy = global("GetFactionInfoByID")
        if standing == nil and legacy then
            local n, _, s = ask(legacy, faction)
            standing, name = M.plain(s), name or M.plain(n)
        end
        held = { standing = whole(standing, 1, 8),
            name = type(name) == "string" and name ~= "" and name or nil }
        ctx.standings[faction] = held
    end
    return held.standing, held.name
end

-- The client's own word for a standing id ("Honored"), or nil.
function M.standingLabel(standing)
    local id = whole(standing, 1, 8)
    local word = id and M.plain(rawget(_G, "FACTION_STANDING_LABEL" .. id)) or nil
    if type(word) == "string" and word ~= "" then return word end
    return nil
end

-- Whether a recipe item's reputation is met: the standing it asks at or under this
-- character's. One not read is not met.
function M.repMet(ctx, scroll)
    if not scroll.rep then return true end
    if scroll.repFaction == nil or scroll.repStanding == nil then return false end
    local have = M.standingOf(ctx, scroll.repFaction)
    return have ~= nil and have >= scroll.repStanding
end

-- Whether a teaching item's side shuts this character out. A side the book read off an item's
-- reputation yields to a standing the client says this character has met.
function M.scrollShut(ctx, scroll)
    if scroll.side == nil or scroll.side == M.sideOf(ctx) then return false end
    return not (scroll.rep and scroll.repFaction ~= nil and M.repMet(ctx, scroll))
end

-- What holds a book recipe back from this character, for the words: `{ kind = "side", side }`
-- (another side's recipe, or its teaching item another side's), `{ kind = "standing",
-- faction, standing, name, label }` (a reputation not met), or nil.
function M.gateOf(ctx, r)
    local side = M.sideOf(ctx)
    local scroll = type(r.scroll) == "table" and r.scroll or nil
    local other = (r.side ~= nil and r.side ~= side and r.side)
        or (scroll and M.scrollShut(ctx, scroll) and scroll.side) or nil
    if other then return { kind = "side", side = other } end
    if scroll == nil or M.repMet(ctx, scroll) then return nil end
    return M.needOf(ctx, scroll.repFaction, scroll.repStanding)
end

-- What a reputation asks, for the words: the faction, the standing id and the client's own
-- names for both (nil where it would not say).
function M.needOf(ctx, faction, standing)
    local name = nil
    if faction ~= nil then name = select(2, M.standingOf(ctx, faction)) end
    return { kind = "standing", faction = faction, standing = standing, name = name,
        label = M.standingLabel(standing) }
end

-- The standings of every faction a reputation recipe of a held route's line asks, as one
-- string: a reputation point moves nothing a route reads until a standing moves.
M.repFactions = setmetatable({}, { __mode = "k" })
function M.standingsMark()
    local ids, seen, ctx, parts = {}, {}, {}, {}
    for lineId in pairs(caches) do
        local line = bookLine(lineId)
        local list = line and M.repFactions[line]
        if line ~= nil and list == nil then
            list = {}
            for _, r in ipairs(line.recipes) do
                local f = type(r.scroll) == "table" and r.scroll.repFaction or nil
                if f ~= nil then list[#list + 1] = f end
            end
            M.repFactions[line] = list
        end
        for _, f in ipairs(list or {}) do
            if not seen[f] then seen[f], ids[#ids + 1] = true, f end
        end
    end
    sort(ids)
    for i, f in ipairs(ids) do parts[i] = f .. "=" .. tostring(M.standingOf(ctx, f)) end
    return concat(parts, ",")
end

-- A recipe item's cost in Merchant's Favor as a merchant last showed it this character:
-- `{ count, sold }` (sold false where the merchant would not sell it to this character), or nil.
function M.favorOf(item)
    local count, sold = ask(BBB.LevelingFavorFact, BBB, item)
    count = whole(count, 1)
    if count == nil then return nil end
    return { count = count, sold = sold ~= false }
end

-- How one book recipe may be learned: its state, and for one that can be its first skill,
-- its fee and what the view says about learning it. With `ctx.ceiling`, an item learned
-- above it answers "above" before its price is read.
local function learnState(ctx, r)
    local spell = r.spell
    local skill = ctx.skill
    if ctx.known[spell] then return "known", skill > 1 and skill or 1, 0 end
    -- Another side's recipe is never one to learn, a trainer's listing included.
    if r.side ~= nil and r.side ~= M.sideOf(ctx) then return "other_side" end
    local tSkill, tFee, tAt = nil, nil, nil
    -- A profession not learned yet: no trainer listing of it is this character's.
    if not ctx.preview then tSkill, tFee, tAt = ask(BBB.LevelingTrainerFact, BBB, spell) end
    tSkill, tFee = whole(tonumber(tSkill), 0), whole(tonumber(tFee), 0)
    if tSkill ~= nil and tFee ~= nil then
        return "trainer", tSkill > 1 and tSkill or 1, ctx.priced and tFee or 0,
            { kind = "trainer", seen = true, skill = tSkill, fee = tFee, at = tAt }
    end
    -- No item the game still has teaches it: only a trainer's listing brings it in.
    if r.orphan then return "no_source" end
    local scroll = r.scroll
    if type(scroll) == "table" then
        -- A teaching item only another side may use teaches this character nothing.
        if M.scrollShut(ctx, scroll) then return "other_side" end
        local from = scroll.skill > 1 and scroll.skill or 1
        local learn = { kind = "scroll", item = scroll.item, bop = scroll.bop == true,
            rep = scroll.rep == true, level = scroll.level, repFaction = scroll.repFaction,
            repStanding = scroll.repStanding }
        -- The gates first: holding the item proves none of them.
        if not M.repMet(ctx, scroll) or (scroll.spec ~= nil and not specKnown(scroll.spec))
            or (scroll.level ~= nil and scroll.level > ctx.level) then
            return "scroll_gated"
        end
        if ctx.ceiling ~= nil and from > ctx.ceiling then return "above" end
        local figure = quote(scroll.item, ctx.memo)
        -- Held or not, a fresh solve reads the item's price alone: buying it is a bag change.
        learn.sig = "scroll:" .. tostring(ctx.priced and figure and figure.copper or "-")
        if haveOf(scroll.item, ctx.carried) > 0 then
            learn.held = true
            return "scroll_held", from, 0, learn
        end
        if not ctx.priced then return "scroll", from, 0, learn end
        if figure == nil then
            -- A recipe item a merchant sells for Merchant's Favor alone: learned at no gold
            -- where the player lets the route use one, its tokens named.
            local favor = M.favorOf(scroll.item)
            if favor ~= nil then
                learn.favor = favor.count
                if ctx.options ~= nil and ctx.options.favor and favor.sold then
                    learn.sig = "favor:" .. favor.count
                    return "favor", from, 0, learn
                end
            end
            return "scroll_unpriced", from, 0, learn
        end
        learn.figure = figure
        return "scroll", from, figure.copper, learn
    end
    local guess = r.minSkill or r.yellow
    -- Learned with the profession: from its first point.
    if ctx.preview and r.auto then guess = 1 end
    local from = guess > 1 and guess or 1
    -- A trainer window that listed every service, up to a skill past this guess, and not
    -- this recipe: that trainer does not teach it.
    if ctx.visitFull and ctx.trainerTop ~= nil and from <= ctx.trainerTop then
        return "not_at_trainer"
    end
    -- A fee another character of this side saw a trainer ask counts as seen, and says whose.
    local sSkill, sFee, sAt = nil, nil, nil
    if not ctx.preview then sSkill, sFee, sAt = ask(BBB.LevelingTrainerFeeSeenElsewhere, BBB, spell) end
    sSkill, sFee = whole(tonumber(sSkill), 0), whole(tonumber(sFee), 0)
    if sSkill ~= nil and sFee ~= nil then
        return "trainer", sSkill > 1 and sSkill or 1, ctx.priced and sFee or 0,
            { kind = "trainer", seen = true, skill = sSkill, fee = sFee, at = sAt, shared = true }
    end
    return "unseen", from, 0, { kind = "trainer", seen = false, skill = from }
end

-- How one book recipe may be used (model-spec section 2): the player's own word first (a
-- recipe left out, a maker of an item bought ready-made), the route's own checks, then how
-- it is learned.
local function recipeState(ctx, r)
    local opts = ctx.options
    if opts ~= nil then
        if opts.struck[r.spell] then return "struck" end
        local made = r.output and (r.output.item or r.output[1]) or nil
        if made ~= nil and opts.buy[made] then return "buy_ready" end
    end
    if r.cooldown ~= nil and not ctx.known[r.spell] then return "cooldown" end
    if r.place ~= nil then return "place" end
    if ctx.mismatched[r.spell] then return "mismatch" end
    return learnState(ctx, r)
end

-- A camp station: free when its item is held where the craft press counts it, else that item's
-- figure; nil when the book names no item or nothing prices it.
local function stationOf(ctx, key)
    local cached = ctx.stations[key]
    if cached ~= nil then return cached or nil end
    local entry = ask(BBB.LevelingBookStation, BBB, key)
    local item = type(entry) == "table" and entry.item or nil
    local st = false
    if item ~= nil then
        local figure = quote(item, ctx.memo)
        local sig = tostring(ctx.priced and figure and figure.copper or "-")
        if haveOf(item, ctx.carried) > 0 then
            st = { item = item, held = true, fee = 0, sig = sig }
        elseif not ctx.priced then
            st = { item = item, fee = 0, sig = sig }
        elseif figure ~= nil then
            st = { item = item, figure = figure, fee = figure.copper, sig = sig }
        end
    end
    ctx.stations[key] = st
    return st or nil
end

-- The items this character wears, by id, read once a paint: a worn tool counts as a
-- carried one.
function M.wornOf(ctx)
    if ctx.worn ~= nil then return ctx.worn end
    local worn = {}
    local read = global("GetInventoryItemLink")
    local parse = type(BBB.Containers) == "table" and BBB.Containers.ParseItemLink or nil
    if read and callable(parse) and callable(BBB.PlainValue) then
        for slot = 1, M.WORN_SLOTS do
            local ok, link = pcall(read, "player", slot)
            link = ok and BBB.PlainValue(link) or nil
            if type(link) == "string" then
                local id = parse(link)
                if id ~= nil then worn[id] = true end
            end
        end
    end
    ctx.worn = worn
    return worn
end

-- A tool category a book recipe names, as the book maps it: the item bought for it, whether
-- that item binds when picked up, and every item that holds it; nil for one it does not map.
function M.toolEntry(category)
    local entry = ask(BBB.LevelingBookTool, BBB, category)
    if type(entry) ~= "table" then return nil end
    return entry
end

-- The item a tool category is held by, carried or worn, or nil.
function M.toolHeldBy(entry, carried, worn)
    for _, item in ipairs(entry.items) do
        if carriedOf(carried, item) > 0 or worn[item] then return item end
    end
    return nil
end

-- A tool a recipe names, as a one-off: free where held (`heldBy`), else its item's figure
-- (a merchant's price this character has seen, else the quote's), and free with no figure,
-- so a tool nothing prices never takes a recipe off the route. nil for a category with no
-- item known.
function M.toolOf(ctx, category)
    local cached = ctx.tools[category]
    if cached ~= nil then return cached or nil end
    local entry = M.toolEntry(category)
    local st = false
    if entry ~= nil then
        local figure = quote(entry.item, ctx.memo)
        st = { category = category, key = -category, item = entry.item, bop = entry.bop,
            items = entry.items, fee = 0, quote = figure,
            sig = tostring(ctx.priced and figure and figure.copper or "-"),
            heldBy = M.toolHeldBy(entry, ctx.carried, M.wornOf(ctx)) }
        if st.heldBy == nil and ctx.priced and figure ~= nil then
            st.figure, st.fee = figure, figure.copper
        end
    end
    ctx.tools[category] = st
    return st or nil
end

-- Whether a known cooldown recipe may be cast once now: "ready" where this character's
-- stored reading (Professions.lua's) says its cooldown has ended and the skill is below the
-- rank trained, "waiting" where it has not ended, "ceiling" at the rank's ceiling, where no
-- point comes, and "unread" where nothing was read. Read once a paint, with no client call
-- but the server clock.
function M.cooldownOf(ctx, spell)
    if ctx.cooldowns == nil then
        local ok, read = false, nil
        if callable(BBB.ProfessionCooldowns) then ok, read = pcall(BBB.ProfessionCooldowns, BBB) end
        ctx.cooldowns = ok and type(read) == "table" and read or {}
        local okNow, now = false, nil
        if callable(BBB.ServerNow) then okNow, now = pcall(BBB.ServerNow, BBB) end
        ctx.cooldownNow = okNow and tonumber(M.plain(now)) or nil
    end
    local at = tonumber(ctx.cooldowns[spell])
    if at == nil or ctx.cooldownNow == nil then return "unread" end
    if at > ctx.cooldownNow then return "waiting" end
    if ctx.maxRank ~= nil and ctx.skill >= ctx.maxRank then return "ceiling" end
    return "ready"
end

-- The solver's instance for the line, priced through the paint's memo or (`priced`
-- false) with every item free, for counts with no figure. `ctx.info[spell]` keeps what
-- the view needs per recipe; `instance.states` names every book recipe's state.
local function buildInstance(ctx)
    local line = ctx.line
    local recipes, states, oneOffs, items = {}, {}, {}, {}
    -- Whether the last trainer visit listed every service, and the highest skill that
    -- visit itself listed a recipe of the line at: an earlier trainer's list says nothing
    -- of what this one teaches.
    local _, _, full, top = ask(BBB.LevelingTrainerVisit, BBB, ctx.lineId)
    ctx.visitFull, ctx.trainerTop = full == true and not ctx.preview, whole(tonumber(top), 0)
    ctx.info, ctx.stations, ctx.figures, ctx.itemIds, ctx.oneOffSig = {}, {}, {}, {}, {}
    ctx.tools, ctx.worn = {}, nil
    local rate = M.PACE[ctx.options and ctx.options.pace] or CAST_COPPER
    for _, r in ipairs(line.recipes) do
        local state, from, fee, learn = recipeState(ctx, r)
        local station
        if USABLE[state] and r.station ~= nil then
            station = stationOf(ctx, r.station)
            if station == nil then state = "station_unpriced" end
        end
        states[r.spell] = state
        if USABLE[state] then
            local rec = { id = r.spell, yellow = r.yellow, grey = r.grey, from = from, fee = fee,
                effort = (tonumber(r.cast) or 0) * rate,
                reagents = {}, state = state, tentative = state == "unseen" or nil }
            for i, g in ipairs(r.reagents) do rec.reagents[i] = pairCopy(g) end
            if r.output then rec.output = pairCopy(r.output) end
            if station ~= nil then
                rec.needs = { r.station }
                oneOffs[r.station] = { fee = station.fee }
                ctx.oneOffSig[r.station] = station.sig
            end
            -- Each tool it names is a one-off of its own, keyed apart from the stations.
            for _, category in ipairs(r.tools or {}) do
                local tool = M.toolOf(ctx, category)
                if tool ~= nil then
                    rec.needs = rec.needs or {}
                    rec.needs[#rec.needs + 1] = tool.key
                    oneOffs[tool.key] = { fee = tool.fee }
                    ctx.oneOffSig[tool.key] = tool.sig
                end
            end
            -- A known cooldown recipe: cast once at the skill where its reading says it is ready.
            if r.cooldown ~= nil then
                rec.cooldown = M.cooldownOf(ctx, r.spell)
                if rec.cooldown ~= "ready" then states[r.spell] = "cooldown" end
            end
            recipes[#recipes + 1] = rec
            -- The view's measure of a recipe's time, at CAST_COPPER whatever the pace.
            ctx.info[r.spell] = { state = state, from = from, fee = fee, learn = learn,
                station = station, book = r, effort = (tonumber(r.cast) or 0) * CAST_COPPER }
        end
    end
    M.addMakers(ctx, recipes, rate)
    local cutBps = whole(tonumber((ask(BBB.CraftCutBps, BBB))), 0, BPS) or 0
    for _, rec in ipairs(recipes) do
        local list = { rec.output }
        for _, g in ipairs(rec.reagents) do list[#list + 1] = g end
        for _, g in ipairs(list) do
            local item = g.item
            if items[item] == nil then
                local figure = quote(item, ctx.memo)
                if not ctx.priced then figure = nil end
                local sold = ask(BBB.LevelingBookItem, BBB, item)
                local sell = type(sold) == "table" and tonumber(sold.sell) or 0
                -- The book's price of a good no merchant buys is nobody's pay.
                if sell > 0 and ask(BBB.MerchantRefuses, BBB, item) == true then sell = 0 end
                local buy = figureCopper(figure)
                local own = sell
                if ctx.priced then
                    own = ownOf(item, ctx.memo, sell, buy, cutBps)
                else
                    buy = 0
                end
                items[item] = { buy = buy, sell = sell, have = haveOf(item, ctx.carried), own = own }
                ctx.figures[item] = figure
                ctx.itemIds[#ctx.itemIds + 1] = item
            end
        end
    end
    sort(ctx.itemIds)
    if ctx.options and ctx.options.noGreen then M.greenBars(ctx, recipes, items) end
    local tidy = not M.PACE_UNTIDY[ctx.options and ctx.options.pace]
        and { step = TIDY.step, tentative = TIDY.tentative, total = TIDY.total } or nil
    return { skill = ctx.skill, target = ctx.target, boost = 0, recipes = recipes, items = items,
        oneOffs = oneOffs, states = states, keep = M.keepOf(recipes, items), rate = rate, tidy = tidy }
end

-- The share of the surplus that counts: KEEP, lowered until no recipe's product could earn
-- back more than KEEP_OF_EFFORT of that recipe's effort, at whatever rate the effort is.
function M.keepOf(recipes, items)
    local keep = KEEP
    for _, rec in ipairs(recipes) do
        local out = not M.outside[rec.state] and rec.cooldown == nil and rec.output or nil
        local vend = out and items[out.item] and out.qty * items[out.item].sell or 0
        if vend > 0 and keep * vend > KEEP_OF_EFFORT * rec.effort then
            keep = KEEP_OF_EFFORT * rec.effort / vend
        end
    end
    return keep
end

-- The first skill a recipe's points are green at, the band the colour check holds the book to.
function M.greenAt(yellow, grey)
    return BBB:LevelingGreenAt(yellow, grey)
end

-- No green recipes: each recipe's green points where another recipe of the instance gives
-- that point without being green become its bars. A recipe counts as giving a point only
-- where every material it takes can be bought there, or made from what can (held stock
-- does not count: it can run out), so a bar never takes away a point's last recipe.
function M.greenBars(ctx, recipes, items)
    local skill, target = ctx.skill, ctx.target
    -- The first skill each item can be had at, through chains of at most four makers.
    local had = {}
    for item, it in pairs(items) do
        if it.buy ~= nil then had[item] = 0 end
    end
    local function firstOf(rec, at)
        for _, g in ipairs(rec.reagents) do
            local f = had[g.item]
            if f == nil then return nil end
            if f > at then at = f end
        end
        return at
    end
    for _ = 1, 4 do
        local nextHad, moved = {}, false
        for item, at in pairs(had) do nextHad[item] = at end
        for _, rec in ipairs(recipes) do
            local out = rec.output and rec.output.item
            local at = out ~= nil and firstOf(rec, rec.from) or nil
            if at ~= nil and (nextHad[out] == nil or at < nextHad[out]) then
                nextHad[out], moved = at, true
            end
        end
        had = nextHad
        if not moved then break end
    end
    -- How many recipes give each point without being green.
    local step = {}
    for _, rec in ipairs(recipes) do
        -- A cooldown recipe gives a point once at most: it leaves no other recipe's point green.
        local at = rec.cooldown == nil and firstOf(rec, rec.from > skill and rec.from or skill) or nil
        local stop = M.greenAt(rec.yellow, rec.grey)
        if stop > target then stop = target end
        if at ~= nil and at < stop then
            step[at] = (step[at] or 0) + 1
            step[stop] = (step[stop] or 0) - 1
        end
    end
    local plain, open = {}, 0
    for s = skill, target - 1 do
        open = open + (step[s] or 0)
        plain[s] = open > 0
    end
    for _, rec in ipairs(recipes) do
        local from = M.greenAt(rec.yellow, rec.grey)
        if from < rec.from then from = rec.from end
        if from < skill then from = skill end
        local to = rec.grey < target and rec.grey or target
        local bars, start = nil, nil
        for s = from, to do
            local on = s < to and plain[s]
            if on and start == nil then
                start = s
            elseif not on and start ~= nil then
                bars = bars or {}
                bars[#bars + 1] = { start, s }
                start = nil
            end
        end
        rec.bars = bars
    end
end

-- What a fresh solve depends on, and the bags, as two strings. The skill and the bags are
-- not in the first: a point gained or a material bought only trims and re-prices the held
-- route, so a known recipe's first skill (the skill itself) is left out with them, and
-- whether a recipe item, a station item or a tool is held is in the second. The pricing is
-- in the first, as the end is.
local function signatures(ctx, instance)
    local parts = { ctx.maxRank .. ":" .. ctx.target .. ":" .. ctx.pricing.mark .. "/"
        .. (ctx.options and ctx.options.mark or "") }
    local bags = {}
    for _, rec in ipairs(instance.recipes) do
        local from = rec.state == "known" and "" or rec.from
        local learn = ctx.info[rec.id] and ctx.info[rec.id].learn
        local how = learn and learn.sig or (rec.state .. ":" .. rec.fee)
        if rec.cooldown ~= nil then how = how .. ":" .. rec.cooldown end
        parts[#parts + 1] = rec.id .. ":" .. how .. ":" .. from
        if learn and learn.held then bags[#bags + 1] = "r" .. learn.item end
    end
    local keys = {}
    for key in pairs(instance.oneOffs) do keys[#keys + 1] = key end
    sort(keys)
    for _, key in ipairs(keys) do
        parts[#parts + 1] = "f" .. key .. ":" .. tostring(ctx.oneOffSig[key] or instance.oneOffs[key].fee)
        local station = ctx.stations[key]
        if station and station.held then bags[#bags + 1] = "t" .. station.item end
    end
    -- A tool held, and by which item: buying or looting one re-prices the held route.
    local held = {}
    for category, tool in pairs(ctx.tools or {}) do
        if tool and tool.heldBy ~= nil then held[#held + 1] = category end
    end
    sort(held)
    for _, category in ipairs(held) do
        bags[#bags + 1] = "w" .. category .. ":" .. ctx.tools[category].heldBy
    end
    for _, item in ipairs(ctx.itemIds) do
        local it = instance.items[item]
        parts[#parts + 1] = item .. ":" .. tostring(it.buy) .. ":" .. it.own
        if it.have > 0 then bags[#bags + 1] = item .. ":" .. it.have end
    end
    return concat(parts, ","), concat(bags, ",")
end

-- ── The fresh solve and the full walk, in turns ─────────────────────────────
-- One job at a time, in a coroutine the solver's own tick yields: a fresh solve, or the
-- full walk of the held route a paint owes for its spread (`kind` "solve" or "walk"). A turn
-- a frame through BBB.ClientAfter while the tab shows its profession, none in combat, none
-- while hidden (the coroutine waits for the tab's return, or goes when its inputs changed).
-- A line's solve goes before its walk. No turn is armed at login or by a paint with nothing
-- owed.

local S = { job = nil, armed = false, line = nil, probe = nil, inline = false, trainer = nil,
    -- An open trainer was told to wait while the page's own job went first.
    waits = false }

local function clockMs()
    local ms = ask(global("debugprofilestop"))
    if type(ms) == "number" and ms == ms then return ms end
    return nil
end

-- A fight, or a lockdown that raises or answers a secret; a client with none is in no fight.
local function inCombat()
    local fn = global("InCombatLockdown")
    if fn == nil then return false end
    local ok, fighting = pcall(fn)
    if not ok or (type(fighting) ~= "nil" and BBB.PlainValue(fighting) == nil) then return true end
    return fighting and true or false
end

-- The profession the tab shows: the view's own answer once it registered one, else the
-- last one a paint asked for.
local function onScreen(lineId)
    if S.probe ~= nil then
        local ok, line = pcall(S.probe)
        return ok and line == lineId
    end
    return S.line == lineId
end

-- Whether a line's jobs take their turns: its page is on screen, or its route is being worked
-- out at an open trainer (BBB:LevelingAtTrainer).
function M.wanted(lineId) return onScreen(lineId) or S.trainer == lineId end

-- The job's own copy of the instance, its tick yielding the turn.
local function jobInstance(job, instance)
    local inst = {}
    for k, v in pairs(instance) do inst[k] = v end
    inst.tick = function(work)
        job.work = (job.base or 0) + work
        if job.t0 == nil or coroutine.running() ~= job.co then return end
        if job.t0 then
            local now = clockMs()
            -- Another addon may restart the shared clock: one that went back ends the turn.
            if now == nil or now < job.t0 or now - job.t0 >= TURN_MS then coroutine.yield() end
        elseif job.work - job.w0 >= TURN_WORK then
            coroutine.yield()
        end
    end
    return inst
end

local function newJob(lib, instance, lineId, key, sig, bagSig, skill, pricing, options)
    local job = { kind = "solve", line = lineId, key = key, sig = sig, bagSig = bagSig,
        skill = skill, pricing = pricing, options = options, work = 0, total = WORK_CAP,
        recipes = #instance.recipes, turns = 0 }
    local inst = jobInstance(job, instance)
    inst.workCap = WORK_CAP
    job.co = coroutine.create(function() job.route = M.solveJob(lib, inst, job) end)
    return job
end

-- A job's solve, and under a pace other than Balanced the Balanced route of the same options
-- (the one held from an earlier solve, else solved here after it) walked under this pace:
-- held in its place where it keeps the pace's promise better, so the search never answers a
-- route its own Balanced solve beats on the pace's own measure. All of it in the job's turns.
function M.solveJob(lib, inst, job)
    local own = lib.solve(inst)
    local pace = job.pace
    if pace == nil or type(own) ~= "table" then
        if job.ownBalanced and type(own) == "table" then
            job.companion = M.companionOf(job.sig, own, inst, job.itemCount)
        end
        return own
    end
    local spans = pace.spans
    if spans == nil and pace.instance ~= nil then
        job.base = job.work
        local cinst = jobInstance(job, pace.instance)
        cinst.workCap = WORK_CAP
        local balanced = lib.solve(cinst)
        if type(balanced) == "table" then
            spans = spansOf(balanced)
            job.companion = M.companionOf(pace.sig, balanced, cinst, job.itemCount)
        end
    end
    if spans == nil then return own end
    job.base = job.work
    local walked = lib.evaluate(inst, trimmed(spans, job.skill), false)
    if type(walked) == "table" and M.paceBetter(walked, own, pace.measure) then return walked end
    return own
end

-- Whether `balanced` keeps the pace's promise better than `own`, both walked under the
-- pace's instance: as many points served, and less of the pace's measure (the money, or
-- the effort, which is the casting at the pace's rate).
function M.paceBetter(balanced, own, measure)
    local bp, op = tonumber(balanced.totals.points) or 0, tonumber(own.totals.points) or 0
    if bp ~= op then return bp > op end
    local b, o = tonumber(balanced.totals[measure]), tonumber(own.totals[measure])
    return b ~= nil and o ~= nil and b < o
end

-- The Balanced instance of a pace's: the same recipes at CAST_COPPER a second and its share.
function M.balancedInstance(ctx, instance)
    local recipes = {}
    for i, rec in ipairs(instance.recipes) do
        local copy = {}
        for k, v in pairs(rec) do copy[k] = v end
        local info = ctx.info[rec.id]
        copy.effort = info and info.effort or 0
        recipes[i] = copy
    end
    local inst = {}
    for k, v in pairs(instance) do inst[k] = v end
    inst.recipes, inst.rate = recipes, CAST_COPPER
    inst.keep = M.keepOf(recipes, instance.items)
    inst.tidy = { step = TIDY.step, tentative = TIDY.tentative, total = TIDY.total }
    return inst
end

-- A Balanced route kept to compare a pace with: its spans, the signature it was solved under
-- less the item prices that close it (`count` of them), and what each item its walk read was
-- priced at.
function M.companionOf(sig, route, inst, count)
    local reads = {}
    for item in pairs(route.items or {}) do
        local it = inst.items and inst.items[item]
        reads[item] = it ~= nil and (tostring(it.buy) .. ":" .. tostring(it.own)) or false
    end
    return { sig = sig, stem = M.stemOf(sig, count or 0), spans = spansOf(route), reads = reads }
end

-- A fresh solve's signature without the item prices that close it, `count` parts.
function M.stemOf(sig, count)
    local parts = {}
    for part in (tostring(sig) .. ","):gmatch("([^,]*),") do parts[#parts + 1] = part end
    return concat(parts, ",", 1, #parts > count and #parts - count or 0)
end

-- What a new job owes beside its own solve: under Balanced, its route is the Balanced route
-- of these options; under another pace, that route to compare with, held or to be solved.
-- One held stands for a new signature that moved only prices its route never read: only a
-- figure the Balanced route reads solves it again.
function M.paceJob(job, ctx, sig)
    local opts = ctx.options
    local measure = opts and M.PACE_MEASURE[opts.pace]
    job.itemCount = #ctx.itemIds
    if measure == nil then
        job.ownBalanced = true
        return
    end
    local balancedSig = M.withMark(sig, ctx, opts.balancedMark)
    if balancedSig == nil then return end
    local held = cacheOf(ctx.lineId).companion
    if held ~= nil and held.sig ~= balancedSig
        and held.stem == M.stemOf(balancedSig, job.itemCount) then
        local same = true
        for item, mark in pairs(held.reads or {}) do
            if M.priceMark(ctx, item) ~= mark then same = false end
        end
        if same then held.sig = balancedSig end
    end
    held = held and held.sig == balancedSig and held.spans or nil
    job.pace = { measure = measure, sig = balancedSig, spans = held,
        instance = held == nil and M.balancedInstance(ctx, ctx.instance) or nil }
    if held == nil then job.total = 2 * WORK_CAP end
end

-- The full walk of `spans` over the paint's instance, for the spread of walk key `key`.
local function newWalk(lib, instance, lineId, key, spans)
    local job = { kind = "walk", line = lineId, key = key, work = 0, turns = 0 }
    local inst = jobInstance(job, instance)
    job.co = coroutine.create(function() job.route = lib.evaluate(inst, spans, false) end)
    return job
end

-- One turn of the job; answers whether it still runs.
local function slice(job)
    job.t0, job.w0 = clockMs() or false, job.work
    local ok = coroutine.resume(job.co)
    job.t0 = nil
    job.turns = job.turns + 1
    if ok and coroutine.status(job.co) ~= "dead" then
        local now = frameTime()
        if job.kind == "solve" and (job.told == nil or now == nil or now - job.told >= PROGRESS_EVERY) then
            job.told = now or 0
            notify("solving", job.line)
        end
        return true
    end
    S.job = nil
    if job.kind == "probe" then return M.landProbe(job, ok) end
    local c = cacheOf(job.line)
    if job.kind == "walk" then
        -- A walk that refused keeps its key, with no figure: the quick walk's stand.
        local t = ok and type(job.route) == "table" and job.route.totals or {}
        c.spread = { key = job.key, net = t.net, mean = t.mean, p90 = t.p90, shortfall = t.shortfall }
        markDirty("walked", job.line)
        return false
    end
    if ok and type(job.route) == "table" then
        c.fresh, c.freshSig, c.freshBags, c.freshSkill = job.route, job.sig, job.bagSig, job.skill
        c.freshPricing, c.freshOptions, c.freshNew, c.failed = job.pricing, job.options, true, nil
    else
        c.failed = job.key
    end
    if job.companion then c.companion = job.companion end
    markDirty("solved", job.line)
    return false
end

local turn

-- The one timer seam every turn is armed through: whether `fn` was set to run after
-- `delay` seconds.
function M.after(delay, fn)
    local after = BBB.ClientAfter
    return callable(after) and after(delay, fn) and true or false
end

local function arm()
    local job = S.job
    if job == nil or S.armed or S.inline then return end
    if not M.wanted(job.line) then return end
    if inCombat() then
        job.combat = true
        return
    end
    if M.after(0, turn) then
        S.armed = true
        return
    end
    -- No timer: a solve runs here, to its end; a full walk never runs inside a paint.
    if job.kind ~= "solve" then
        S.job = nil
        return
    end
    S.inline = true
    while S.job == job and slice(job) do end
    S.inline = false
end

turn = function()
    S.armed = false
    local job = S.job
    if job == nil then return end
    if not M.wanted(job.line) then
        -- The page was left: a trainer who waited for its job is told, once.
        if S.waits then
            S.waits = false
            notify("left", job.line)
        end
        return
    end
    if inCombat() then
        if not job.combat then
            job.combat = true
            if job.kind == "solve" then notify("solving", job.line) end
        end
        return
    end
    job.combat = false
    if slice(job) then arm() end
end

-- The solve a paint owes for `key`: the running one when it is that, else a new one in the
-- place of any other job.
local function ensureJob(lib, ctx, key, sig, bagSig)
    local job = S.job
    if job ~= nil and job.kind == "solve" and job.line == ctx.lineId and job.key == key then return end
    S.job = newJob(lib, ctx.instance, ctx.lineId, key, sig, bagSig, ctx.skill, ctx.pricing.mark,
        ctx.options.mark)
    M.paceJob(S.job, ctx, sig)
end

-- The full walk a paint owes for walk key `key`, asked only where the line owes no solve:
-- the running one when it is that, else a new one in the place of any other job.
local function ensureWalk(lib, ctx, key, spans, instance)
    local job = S.job
    if job ~= nil and job.kind == "walk" and job.line == ctx.lineId and job.key == key then return end
    S.job = newWalk(lib, instance or ctx.instance, ctx.lineId, key, spans)
end

local function dropJob(lineId)
    if S.job ~= nil and S.job.line == lineId then S.job = nil end
end

-- A solve's progress, for the view model; a walk shows none.
local function progressOf(lineId)
    local job = S.job
    if job == nil or job.line ~= lineId or job.kind ~= "solve" then return nil end
    local done = job.work < job.total and job.work or job.total
    return { done = done, total = job.total, combat = job.combat == true, recipes = job.recipes }
end

-- Why the held route can no longer be followed, from evaluate's refusal.
local function refusalWhy(ctx, instance, fresh, kind, detail)
    local spell = type(detail) == "table" and detail.recipe or nil
    local info = spell and ctx.info[spell] or nil
    local name = spell and spellName(spell) or nil
    if kind ~= "infeasible" or type(detail) ~= "table" then return { why = "other" } end
    if detail.why == "no_source" then
        return { why = "no_price", item = detail.item, recipe = spell, name = name }
    end
    if detail.why == "recipe" then
        local state = instance.states[spell]
        local r = type(ctx.line.bySpell) == "table" and ctx.line.bySpell[spell] or nil
        if state == "scroll_unpriced" and r and r.scroll then
            return { why = "no_price", item = r.scroll.item, recipe = spell, name = name }
        end
        if state == "station_unpriced" and r and r.station then
            local entry = ask(BBB.LevelingBookStation, BBB, r.station)
            return { why = "no_price", item = type(entry) == "table" and entry.item or nil,
                recipe = spell, name = name }
        end
        for _, d in ipairs(fresh and fresh.dropped or {}) do
            if d.recipe == spell and d.why == "no_price" then
                return { why = "no_price", item = d.item, recipe = spell, name = name }
            end
        end
        if r and r.grey <= ctx.skill then return { why = "grey", recipe = spell, name = name } end
        return { why = "other", recipe = spell, name = name }
    end
    if detail.why == "never_usable" and info then
        local s = detail.skill
        if type(s) == "number" and s >= info.book.grey then
            return { why = "grey", recipe = spell, name = name }
        end
        if type(s) == "number" and s < info.from and info.state == "trainer" then
            return { why = "trainer", recipe = spell, name = name, skill = info.from }
        end
    end
    return { why = "other", recipe = spell, name = name }
end

-- ── The view model ──────────────────────────────────────────────────────────

-- Where a route ends with no target of the player's own: the rank this character has
-- trained, or standing at that ceiling the next rank's, never past the line's cap.
local function defaultEnd(skill, maxRank, cap)
    local to = maxRank
    if to <= skill then to = (floor(skill / RANK_STEP) + 1) * RANK_STEP end
    if to > cap then to = cap end
    return to
end

-- Every rank ceiling from the character's own up to the cap: no point is won at one
-- until the next rank is trained.
local function ceilingsOf(skill, cap, maxRank)
    local out = {}
    if maxRank < 1 then return out end
    local r = maxRank
    while r < cap do
        if r >= skill then out[#out + 1] = r end
        r = r + RANK_STEP
    end
    return out
end

-- The spans the view shows, up to the route's end (`cap`, the target): the held spans
-- split wherever they cross a rank ceiling below it, with the gaps between them.
local function displaySpans(spans, skill, cap, ceilings)
    local out, at = {}, skill
    for _, span in ipairs(spans) do
        if span.from >= cap then break end
        local to = span.to < cap and span.to or cap
        if span.from > at then out[#out + 1] = { gap = true, from = at, to = span.from } end
        local from = span.from
        for _, ceiling in ipairs(ceilings) do
            if from < ceiling and to > ceiling then
                out[#out + 1] = { recipe = span.recipe, from = from, to = ceiling }
                from = ceiling
            end
        end
        out[#out + 1] = { recipe = span.recipe, from = from, to = to }
        at = to
    end
    if at < cap then out[#out + 1] = { gap = true, from = at, to = cap } end
    return out
end

local function stepCrafts(recipe, from, to)
    local crafts, var = 0, 0
    for s = from, to - 1 do
        local p = chanceOf(s, recipe)
        if p > 0 then
            crafts = crafts + 1 / p
            var = var + (1 - p) / (p * p)
        end
    end
    return crafts, var
end

-- The running solve's progress on the view model, moved in place while one runs.
local function progressInto(vm, lineId)
    local progress = progressOf(lineId)
    if progress ~= nil and vm.solving ~= nil then
        vm.solving.done, vm.solving.combat = progress.done, progress.combat
    else
        vm.solving = progress
    end
end

-- ── The walk's own figures per row ──────────────────────────────────────────

-- The book recipe that makes a side craft: this line's, else another profession's or the game's
-- own conversion, as the route took it in.
function M.makerOf(ctx, recipe)
    local info = ctx.info[recipe]
    local bySpell = type(ctx.line.bySpell) == "table" and ctx.line.bySpell or {}
    return (info and info.book) or bySpell[recipe]
end

-- What one cast of a recipe takes, by item.
function M.takesOf(r)
    local takes = {}
    for _, g in ipairs(r and r.reagents or {}) do
        local item = g.item or g[1]
        takes[item] = (takes[item] or 0) + (g.qty or g[2])
    end
    return takes
end

-- A step's side crafts in the order a player casts them (LevelingSolver.castOrder): a maker
-- before the maker that takes its product, ties in the walk's order.
function M.inCastOrder(ctx, sides)
    if #sides < 2 or M.castOrder == nil then return sides end
    local spec = {}
    for i, side in ipairs(sides) do
        spec[i] = { item = side.item, takes = M.takesOf(M.makerOf(ctx, side.recipe)) }
    end
    local out = {}
    for k, i in ipairs(M.castOrder(spec)) do out[k] = sides[i] end
    return out
end

-- Each display span's share of the walk step it lies in: the step's cost and its side
-- crafts split by expected crafts, the cost's rounding on the last piece, so the pieces
-- add up to the step and the steps with the fees to the net. The runner-up is the whole
-- step's, so only its last piece carries it.
local function piecesOf(ctx, spans, eval)
    local out = {}
    for _, es in ipairs(eval.steps or {}) do
        if not es.gap then
            local members, total = {}, 0
            for k, span in ipairs(spans) do
                if not span.gap and span.recipe == es.recipe and span.from >= es.from
                    and span.to <= es.to then
                    local r = ctx.info[span.recipe] and ctx.info[span.recipe].book
                    local crafts = r and stepCrafts(r, span.from, span.to) or 0
                    members[#members + 1] = { k = k, crafts = crafts }
                    total = total + crafts
                end
            end
            local placed = 0
            for i, m in ipairs(members) do
                local share = total > 0 and m.crafts / total or 1 / #members
                local cost
                if type(es.cost) == "number" then
                    if i == #members then
                        cost = es.cost - placed
                    else
                        cost = roundHalf(es.cost * share)
                        placed = placed + cost
                    end
                end
                local sides = {}
                for _, mk in ipairs(es.makes or {}) do
                    sides[#sides + 1] = { recipe = mk.recipe, item = mk.item, crafts = mk.crafts * share }
                end
                sides = M.inCastOrder(ctx, sides)
                -- Where side casts or a cooldown cast share its points, the walk's crafts.
                local crafts, var
                if es.sided then
                    crafts, var = (tonumber(es.crafts) or 0) * share, (tonumber(es.craftVar) or 0) * share
                end
                out[m.k] = { cost = cost, sides = sides, step = es, last = i == #members, crafts = crafts,
                    var = var }
            end
        end
    end
    -- A fee or a one-off lands on the row whose span holds the skill it is first paid at,
    -- so the rows add up to the net as the card heads it.
    local last = nil
    for k in pairs(out) do
        if last == nil or k > last then last = k end
    end
    local function charge(fee, at)
        if type(fee) ~= "number" or fee == 0 or last == nil then return end
        local into = last
        for k, piece in pairs(out) do
            if spans[k].from <= (at or -1) and (at or -1) < spans[k].to then into = k end
            if piece.cost == nil then return end
        end
        out[into].cost = out[into].cost + fee
    end
    for _, entry in ipairs(eval.learn or {}) do charge(entry.fee, entry.atSkill) end
    for _, entry in ipairs(eval.oneOffs or {}) do charge(entry.fee, entry.atSkill) end
    return out
end

local function queueCap()
    local n = whole(tonumber(BBB.CRAFT_QUEUE_MAX_QTY), 1)
    if n == nil or n > QUEUE_CEILING then return QUEUE_CEILING end
    return n
end

-- Of the figure set, the oldest (the stamp a player should judge every derived figure
-- by); a figure with no stamp only where none has one.
local function oldestOf(figures)
    local oldest, oldestAt = nil, nil
    for _, figure in ipairs(figures) do
        local at = ask(BBB.CraftFigureStamp, BBB, figure)
        at = tonumber(at)
        if oldest == nil or (at ~= nil and (oldestAt == nil or at < oldestAt)) then
            oldest, oldestAt = figure, at
        end
    end
    return oldest
end

-- One material row: what the route takes of `item` from the bags (`have`) and still buys
-- (`buy`), the margin past that a run with bad luck may take (`spare`), and its figure.
function M.row(c, item, have, buy, spare, figure)
    figure = figure or (c.figures and c.figures[item]) or nil
    local basis = figure and figure.basis or nil
    local qty = buy + spare
    return { item = item, need = have + buy, have = have, buy = buy, spare = spare,
        figure = figure, basis = basis, changed = c.except and c.except[item] or nil,
        merchant = basis == "vendor" or nil,
        total = (qty > 0 and figureCopper(figure)) and qty * figure.copper or nil }
end

function M.rowBefore(a, b)
    local aBuys, bBuys = a.buy + a.spare > 0, b.buy + b.spare > 0
    if aBuys ~= bBuys then return aBuys end
    if aBuys then
        local at, bt = a.total or -1, b.total or -1
        if at ~= bt then return at > bt end
    elseif a.need ~= b.need then
        return a.need > b.need
    end
    return a.item < b.item
end

-- The route's whole lines walked over the bags `haveFor(item)` counts, by the plans the
-- steps show (`c.display`, `c.plans`): each step's lines (`lines[k]`: what its crafts take,
-- what the bags and earlier steps left for it, what is short), and one row per item the
-- steps take from the bags or buy, then one for each unheld recipe item, station item and
-- tool the route pays for, one that binds when picked up only at a merchant's price. A line draws
-- on the units an earlier step made before the bags, as the walk does, through the account the
-- plans drew on (M.stockOf), so a row's `have` is the bag units the route takes and its `buy` the
-- lines' shorts; its margin is the walk's own for the item at nine runs in ten, which the bags past
-- the route's need cover first. The page's rows and
-- Shop missing's list are both this. Units bought and still in the mail count as held: a
-- row's `coming` is how many there are, its `fromMail` how many of its `have` they are.
-- With `last`, only the display steps up to that one are walked, and a margin is the walk's
-- over them: each step's units bought vary as its crafts do. `comingFor`: the mail's count, as
-- in M.stockOf.
function M.rows(c, haveFor, carried, last, comingFor)
    local st = M.stockOf(haveFor, comingFor)
    local used, buy, order, lines, spread = {}, {}, {}, {}, {}
    for k in ipairs(c.display or {}) do
        if last ~= nil and k > last then break end
        local plan = c.plans and c.plans[k]
        if plan then
            local out = {}
            for i, need in ipairs(plan.needs) do
                local item, count = need.item, need.qty
                local pool = st.made[item] or 0
                local have = M.stockBag(st, item) + pool
                -- A craft draws on the bags alone: what of the line they hold, never the mail.
                local inBags = st.bags[item] - (used[item] or 0)
                local fromMade, fromBag, short = M.stockDraw(st, item, count)
                if used[item] == nil then
                    used[item], buy[item] = 0, 0
                    order[#order + 1] = item
                end
                used[item], buy[item] = used[item] + fromBag, buy[item] + short
                -- An extra craft of a step that draws on the bags or the list takes its whole
                -- share of them, as the walk's own margin counts it; one the route's own made
                -- units cover adds none.
                if last ~= nil and count > fromMade and plan.shown > 0 then
                    local per = count / plan.shown
                    spread[item] = (spread[item] or 0) + per * per * plan.var
                end
                out[i] = { item = item, need = count, have = have, short = short,
                    carried = (inBags > 0 and inBags or 0) + pool, fromBag = fromBag }
            end
            lines[k] = out
            M.stockLeave(st, plan)
        end
    end
    local start, bags, mail = st.start, st.bags, st.mail
    local rows, seen = {}, {}
    local shown = c.shown or c.eval
    local walked = shown and shown.items or {}
    local sd = {}
    for _, item in ipairs(order) do
        local var = tonumber(walked[item] and walked[item].boughtVar) or 0
        if last ~= nil then var = spread[item] or 0 end
        sd[item] = var > 0 and sqrt(var) or 0
    end
    M.foldHeldMargins(c, order, sd, walked, function(item) return M.stockBag(st, item) end, lines)
    for _, item in ipairs(order) do
        if used[item] + buy[item] > 0 then
            seen[item] = true
            local margin = sd[item] > 0 and ceilOf(Z90 * sd[item]) or 0
            local spare = used[item] + buy[item] + margin - start[item]
            spare = (spare > 0 and spare or 0) - buy[item]
            local row = M.row(c, item, used[item], buy[item], spare > 0 and spare or 0)
            if mail[item] > 0 then
                row.coming = mail[item]
                if used[item] > bags[item] then row.fromMail = used[item] - bags[item] end
            end
            local locked = M.lockedOf(carried, item)
            if locked > 0 then row.locked = locked end
            rows[#rows + 1] = row
        end
    end
    -- A one-off the route pays for is a row unless the player holds one where the craft press
    -- counts (the bags; the bank too on the modern family): the page and Shop missing ask the
    -- same count, so neither says to buy one already owned. One in the mail is held.
    for _, extra in ipairs(c.extras or {}) do
        if (last == nil or (extra.at or 0) <= last) and not seen[extra.item]
            and (not extra.bop or M.fromMerchant(extra.figure)) and not M.extraHeld(extra, carried) then
            seen[extra.item] = true
            local coming = comingFor and comingFor(extra.item) or M.coming(extra.item)
            local row = M.row(c, extra.item, coming > 0 and 1 or 0, coming > 0 and 0 or 1, 0,
                extra.figure)
            row.oneOff, row.at, row.bop = extra.kind, extra.at, extra.bop or nil
            if coming > 0 then row.coming, row.fromMail = coming, 1 end
            rows[#rows + 1] = row
        end
    end
    sort(rows, M.rowBefore)
    return { rows = rows, lines = lines }
end

-- An item the route only makes (the walk with empty bags buys none of it, nor does the walk shown),
-- drawn from the bags where the walk would make it, carries its margin on the item drawn; the
-- reagents of a maker a step shown casts for it take that margin instead (where no step shown names
-- one, the item keeps its own: the player is never told to make it), as a making's falls to its reagents in the walk (spec § 20.7): each reagent's spread
-- grows by the item's, scaled to what one unit takes, in quadrature where no step draws the reagent
-- beside the item's units from the bags (their points apart, as the walk would sum them), else added,
-- never less than the walk's own. A reagent the route draws none of takes it only where the bags
-- already hold that margin of it; else the item keeps its own. `startOf(item)`: the bags and mail of
-- an item; `lines`: each step's lines, with what each drew from the bags.
function M.foldHeldMargins(c, order, sd, walked, startOf, lines)
    local empty = c.emptyNow
    if empty == nil then return end
    local inOrder, makers = {}, {}
    for _, item in ipairs(order) do inOrder[item] = true end
    for k in ipairs(c.display or {}) do
        local plan = c.plans and c.plans[k]
        for _, side in ipairs(plan and plan.sides or {}) do
            if side.item ~= nil and makers[side.item] == nil and side.reagents ~= nil then makers[side.item] = side end
        end
    end
    local function apart(item, g)
        for _, out in pairs(lines or {}) do
            local fromBags, takes = false, false
            for _, l in ipairs(out) do
                if l.item == item and (l.fromBag or 0) > 0 then fromBags = true end
                if l.item == g then takes = true end
            end
            if fromBags and takes then return false end
        end
        return true
    end
    local function plus(a, b, square)
        if square then return sqrt(a * a + b * b) end
        return a + b
    end
    local spareSd = {}
    for _, item in ipairs(order) do
        local mk, w = makers[item], walked[item]
        if mk ~= nil and (mk.yield or 0) > 0 and sd[item] > 0 and (empty[item] or 0) == 0
            and (tonumber(w and w.bought) or 0) <= EPS then
            local covered = true
            for _, g in ipairs(mk.reagents) do
                local gi = g.item or g[1]
                if not inOrder[gi] then
                    local add = plus(spareSd[gi] or 0, (g.qty or g[2]) / mk.yield * sd[item], true)
                    if (tonumber(startOf(gi)) or 0) < ceilOf(Z90 * add) then covered = false end
                end
            end
            if covered then
                for _, g in ipairs(mk.reagents) do
                    local gi, f = g.item or g[1], (g.qty or g[2]) / mk.yield
                    if inOrder[gi] then
                        sd[gi] = plus(sd[gi], f * sd[item], apart(item, gi))
                    else
                        spareSd[gi] = plus(spareSd[gi] or 0, f * sd[item], true)
                    end
                end
                sd[item] = 0
            end
        end
    end
end

-- Whether the player holds a row's one-off where the craft press counts: a tool by any item
-- that counts for it.
function M.extraHeld(extra, carried)
    for _, item in ipairs(extra.items or { extra.item }) do
        if haveOf(item, carried) > 0 then return true end
    end
    return false
end

-- Units of an item bought and still in the mail (Bought.lua): held, for the route.
function M.coming(item)
    local n = tonumber((ask(BBB.BoughtComing, BBB, item))) or 0
    return n > 0 and floor(n) or 0
end

-- Whether a merchant's price is what a figure is.
function M.fromMerchant(figure)
    return type(figure) == "table" and figure.basis == "vendor"
end

-- Whether Shop missing writes the row to the shopping list: what the auction house prices, and
-- goods a merchant sells without limit, which Shopping marks as his; never what binds.
function M.listed(row)
    if row.bop then return false end
    return M.auction[row.basis] == true or (row.merchant and row.figure.unlimited) == true
end

-- The route's materials for the view model: its rows, what buying them costs, how many go on the
-- shopping list, how many a merchant sells that stay off it, and the first row still to buy that
-- nothing prices (a rank's book, a tool).
function M.materialsOf(rows)
    local buy, list = 0, { count = 0, merchant = 0 }
    for _, row in ipairs(rows) do
        buy = buy + (row.total or 0)
        if row.buy + row.spare > 0 then
            if M.listed(row) then
                list.count = list.count + 1
            elseif row.merchant then
                list.merchant = list.merchant + 1
            elseif list.unpriced == nil then
                list.unpriced = row.item
            end
        end
    end
    return { rows = rows, buy = buy, list = list }
end

-- Each row an auction figure prices, given the item's other auction figure where it holds
-- both, and each row a merchant prices, given the auction figure the other rule ends at
-- where that one is cheaper than the merchant: read on a memo asking every item the other
-- way.
function M.alternate(ctx, rows)
    local p = ctx.pricing
    local flipped = {}
    for item in pairs(p.except) do flipped[item] = p.all end
    local memo = ask(BBB.CraftQuoteMemo, BBB, p.all ~= "market" and "market" or nil, flipped)
    if type(memo) ~= "table" then return end
    for _, row in ipairs(rows) do
        if row.basis == "vendor" or M.auction[row.basis] then
            -- The figure the other rule prices the item by, a merchant's where it sells for less: an
            -- auction row whose other rule ends at a merchant carries none, and says so.
            local other = ask(BBB.CraftQuote, BBB, row.item, memo, true)
            if figureCopper(other) ~= nil and M.auction[other.basis] and other.basis ~= row.basis
                and other.copper ~= row.figure.copper then
                row.alt = other
            elseif row.basis ~= "vendor" and figureCopper(other) ~= nil and other.basis == "vendor" then
                row.altMerchant = true
            end
        end
    end
end

local function tallyOf(lineId)
    local t = ask(BBB.LevelingTally, BBB, lineId)
    if type(t) ~= "table" or type(t.crafts) ~= "number" then return nil end
    local slow = t.crafts >= SLOW_CRAFTS
        and t.points < t.expected - 2 * sqrt(t.variance or 0)
    return { crafts = t.crafts, points = t.points, expected = t.expected, slow = slow }
end

local function baseModel(ctx, state)
    return {
        line = ctx.lineId, name = ctx.lineName, skill = ctx.skill, maxRank = ctx.maxRank,
        cap = ctx.line.cap, target = ctx.target, targetDefault = ctx.targetDefault,
        state = state, figures = false, tally = tallyOf(ctx.lineId),
        basis = { all = ctx.pricing.all, changed = ctx.pricing.changed, apart = ctx.pricing.ids },
        options = M.optionsModel(ctx),
    }
end

-- What the player left out of the route and bought ready-made, for the page to list and put
-- back: each left-out recipe the line's book has, with its name and product, and each item.
function M.optionsModel(ctx)
    local opts = ctx.options
    local out = { struck = {}, bought = {} }
    if opts == nil then return out end
    local bySpell = type(ctx.line.bySpell) == "table" and ctx.line.bySpell or {}
    for _, spell in ipairs(opts.struckList) do
        local r = bySpell[spell]
        if r ~= nil then
            out.struck[#out.struck + 1] = { recipe = spell, name = spellName(spell),
                output = r.output and (r.output.item or r.output[1]) or nil }
        end
    end
    for _, item in ipairs(opts.buyList) do out.bought[#out.bought + 1] = { item = item } end
    return out
end

-- The route's green points on the page (whether the green rule is on or not), and under a
-- pace other than Balanced what the route on the page costs and casts against the Balanced
-- route of the same options, walked here quickly once that route is known; nothing is
-- solved for it in a paint.
function M.paceModel(ctx, c, lib, vm)
    local green = 0
    for _, step in ipairs(vm.steps or {}) do
        local info = not step.gap and ctx.info[step.recipe] or nil
        if info ~= nil then
            local from = M.greenAt(info.book.yellow, info.book.grey)
            if from < step.from then from = step.from end
            if step.to > from then green = green + step.to - from end
        end
    end
    vm.greenPoints = green
    local opts = ctx.options
    if not (opts and M.PACE_MEASURE[opts.pace]) or not vm.figures or type(vm.totals) ~= "table" then
        return
    end
    local comp, sig = c.companion, ctx.sig and M.withMark(ctx.sig, ctx, opts.balancedMark)
    if comp == nil or sig == nil or comp.sig ~= sig then return end
    local spans = trimmed(comp.spans, ctx.skill, ctx.target)
    local text = heldText(spans, ctx.target, "b", "")
    -- On the bags as the card reads them: split where the card's walk is.
    local split = c.shownInstance ~= nil and c.shownInstance ~= ctx.instance
    local key = tostring(c.walkKey) .. "|" .. (split and tostring(c.splitKey) or "") .. "|" .. text
    if c.paceKey ~= key then
        -- Walked under Balanced's own instance: what a route makes on the way for its points
        -- turns on what its casting is charged, so this is Balanced's money as its page says it.
        local walked = #spans > 0 and lib.evaluate(M.balancedInstance(ctx, c.shownInstance or ctx.instance), spans, true) or nil
        c.paceKey, c.paceWalk = key, type(walked) == "table" and walked or false
    end
    local w = c.paceWalk
    if not w then return end
    -- Both routes' money as the page counts it: the rank fees every route pays, and a tool an
    -- earlier step makes paid for by neither.
    vm.pace = { pace = opts.pace, net = vm.totals.net, seconds = vm.totals.seconds,
        balancedNet = w.totals.net + (tonumber(vm.totals.ranks) or 0) + (tonumber(vm.totals.books) or 0)
            - M.madeFees(ctx, spans, w).total,
        balancedSeconds = M.walkSeconds({ instance = { rate = CAST_COPPER }, info = ctx.info }, w),
        same = heldText(trimmed(c.held or {}, ctx.skill, ctx.target), ctx.target, "b", "") == text }
end

-- The line's route options as the solve reads them: the mark a held route carries for them,
-- and the recipes left out and the items bought ready-made, as lists and as sets.
function M.optionsOf(lineId)
    local mark = ask(BBB.LevelingRouteOptionsMark, BBB, lineId)
    local out = { mark = type(mark) == "string" and mark or "", struck = {}, buy = {},
        struckList = {}, buyList = {} }
    local pace = ask(BBB.LevelingRouteOption, BBB, lineId, "pace")
    out.pace = M.PACE[pace] and pace or "balanced"
    out.noGreen = ask(BBB.LevelingRouteOption, BBB, lineId, "noGreen") == true
    out.favor = ask(BBB.LevelingRouteOption, BBB, lineId, "favor") == true
    out.balancedMark = M.balancedMark(out.mark)
    for _, pair in ipairs({ { "LevelingStruck", out.struckList, out.struck },
        { "LevelingBuyReady", out.buyList, out.buy } }) do
        local list = ask(BBB[pair[1]], BBB, lineId)
        for _, id in ipairs(type(list) == "table" and list or {}) do
            if whole(id, 1) ~= nil and not pair[3][id] then
                pair[2][#pair[2] + 1], pair[3][id] = id, true
            end
        end
    end
    return out
end

-- The mark with its pace at Balanced: the options the Balanced route of this one is solved
-- under.
function M.balancedMark(mark)
    local parts = {}
    for part in tostring(mark or ""):gmatch("[^+]+") do
        if part:sub(1, 5) ~= "pace=" then parts[#parts + 1] = part end
    end
    return concat(parts, "+")
end

-- A fresh solve's signature (`sig`, for this paint's options) for the options `mark`.
function M.withMark(sig, ctx, mark)
    local head = ctx.maxRank .. ":" .. ctx.target .. ":" .. ctx.pricing.mark .. "/"
    local own = head .. (ctx.options and ctx.options.mark or "")
    if type(sig) ~= "string" or sig:sub(1, #own) ~= own then return nil end
    return head .. mark .. sig:sub(#own + 1)
end

-- Why no step serves a gap: a recipe the player left out where one would have served it,
-- veins on Mining, a recipe left out for a price, one held back by a reputation (with what
-- it asks), else no recipe at all.
local function gapWhyOf(ctx, from, to)
    for _, band in ipairs(ctx.mine or {}) do
        if band.from < to and band.grey > from then return "left_out" end
    end
    if ctx.lineId == VEINS_LINE then return "veins" end
    for _, band in ipairs(ctx.unpriced or {}) do
        if band.from < to and band.grey > from then return "unpriced" end
    end
    for _, band in ipairs(ctx.gated or {}) do
        if band.from < to and band.grey > from then return "standing", band.need end
    end
    return "none"
end

-- A rank no trainer teaches: a quest's costs nothing, a book's its item's price, nothing where the
-- bags hold it, and counted among what is not known yet where nothing prices it. The page lists the
-- book with the route's other one-offs (`acc.extras`, of step `acc.at`). Answers the cost added.
function M.rankBook(ctx, rank, item, priced, acc)
    if haveOf(item, ctx.carried) > 0 then return 0 end
    local figure = priced and quote(item, ctx.memo) or nil
    if acc.extras ~= nil then
        acc.extras[#acc.extras + 1] = { item = item, kind = "recipe", figure = figure, at = acc.at }
    end
    if not priced then return 0 end
    ctx.rankBooks = ctx.rankBooks or {}
    ctx.rankBooks[item] = figure or false
    if figure == nil then
        rank.unseen, rank.unpriced = (rank.unseen or 0) + 1, true
        acc.unseen, acc.booksUnseen = acc.unseen + 1, (acc.booksUnseen or 0) + 1
        return 0
    end
    rank.figure = figure
    acc.figures[#acc.figures + 1] = figure
    acc.books = acc.books + figure.copper
    return figure.copper
end

-- The rank ceiling `ceiling` opens, as a one-off of the step that owes it (`rank`): its fee
-- where a trainer showed this character one, else counted among the fees not seen; the
-- character level it asks, and whether this character is under it. One no trainer teaches is
-- M.rankBook's, or a quest's. Answers the cost added; `acc.fees` sums the trainers' fees and
-- `acc.books` the books.
function M.rankInto(ctx, rank, ceiling, priced, acc)
    local kind, item = ask(BBB.LevelingRankSource, BBB, ctx.lineId, ceiling)
    if kind ~= nil then
        rank.how, rank.item = rank.how or kind, rank.item or item
        return item ~= nil and M.rankBook(ctx, rank, item, priced, acc) or 0
    end
    local fee, level, at = ask(BBB.LevelingRankFact, BBB, ctx.lineId, floor(ceiling / RANK_STEP) + 1)
    fee, level = whole(fee, 0), whole(level, 1)
    if level ~= nil and (rank.level == nil or level > rank.level) then rank.level = level end
    if level ~= nil and level > (tonumber(ctx.level) or 0) then rank.short = true end
    if not priced then return 0 end
    if fee == nil then
        rank.unseen = (rank.unseen or 0) + 1
        acc.unseen = acc.unseen + 1
        return 0
    end
    rank.fee, rank.seen = (rank.fee or 0) + fee, rank.seen or whole(at, 1)
    acc.fees = acc.fees + fee
    return fee
end

-- A side craft's chance of a point at s: its own recipe's where it is of this line, none where
-- another profession or the game's own conversion makes it.
function M.sideChance(ctx, recipe, s)
    local info = ctx.info[recipe]
    if info == nil or info.maker ~= nil or info.state == "convert" or info.book == nil then return 0 end
    return chanceOf(s, info.book)
end

-- The book recipe that makes a side craft as the play casts it: its product, a cast's units, its
-- reagents, its chance of a point here and its learn skill; nil for one that makes nothing.
function M.makerSpec(ctx, id)
    local cache = ctx.makerSpecs or {}
    ctx.makerSpecs = cache
    if cache[id] ~= nil then return cache[id] or nil end
    local maker, info = M.makerOf(ctx, id), ctx.info[id]
    local out = maker and maker.output
    local spec = false
    if out ~= nil then
        spec = { item = out.item or out[1], yield = out.qty or out[2], reagents = maker.reagents,
            chance = function(s) return M.sideChance(ctx, id, s) end, from = info and info.from or 0 }
    end
    cache[id] = spec
    return spec or nil
end

-- The recipes of the route's instance that make an item, earliest learned first: what a step
-- falls back on for an item nothing sells that the walk drew from a stock the whole crafts outrun.
function M.bookMakers(ctx, item)
    local index = ctx.makersByItem
    if index == nil then
        index = {}
        for _, rec in ipairs(ctx.instance.recipes or {}) do
            local out = rec.output and (rec.output.item or rec.output[1])
            if out ~= nil and rec.cooldown == nil then
                index[out] = index[out] or {}
                index[out][#index[out] + 1] = rec
            end
        end
        for _, list in pairs(index) do
            sort(list, function(a, b)
                local af, bf = a.from or 0, b.from or 0
                if af ~= bf then return af < bf end
                return a.id < b.id
            end)
            for i, rec in ipairs(list) do list[i] = rec.id end
        end
        ctx.makersByItem = index
    end
    return index[item] or {}
end

-- The book's makers a step may fall back on for an item: those the character knows, the game's own
-- conversions and those the route itself learns (`ctx.routeLearns`); never one the route never paid for.
function M.fallbackMakers(ctx, item)
    local out = {}
    for _, id in ipairs(M.bookMakers(ctx, item)) do
        local info = ctx.info[id]
        local state = info and info.state
        if state == "known" or state == "convert" or (ctx.routeLearns and ctx.routeLearns[id]) then out[#out + 1] = id end
    end
    return out
end

-- One display span's whole counts (M.wholeCasts): the crafts the page shows and queues and the side
-- crafts cast before them, played craft by craft from what the walk did at each of the step's
-- points, over the stock on hand when the span begins (`stock`, M.stockOf's account: what earlier
-- steps made, then the bags, the mail drawn only where the walk bought). What the play drew from
-- the stock, bought or found short is each item's line (`needs`, `use` by item); what its casts
-- made and did not take is left for later steps (`left` by item, the step's own product as
-- `output`). `sides` lists every maker cast, in the order a player casts them, with its whole casts
-- and the walk's expected ones. `start` is what a cooldown cast just before it left of its own point.
local function planOf(ctx, span, piece, start, stock)
    local r = ctx.info[span.recipe].book
    local crafts, var = stepCrafts(r, span.from, span.to)
    -- A point takes a craft at least, unless side casts or a cooldown cast share its points.
    local least = span.to - span.from
    if piece.crafts ~= nil then crafts, var, least = piece.crafts, piece.var, 1 end
    local cast = piece.step ~= nil and piece.step.cooldown == true
    local items = ctx.instance.items
    local product = r.output and (r.output.item or r.output[1]) or nil
    local play = BBB.LevelingSolver and BBB.LevelingSolver.wholeCasts or M.wholeCasts
    local res = play({ from = span.from, points = span.to - span.from, start = start,
        fixed = cast and 1 or nil, chanceAt = function(s) return chanceOf(s, r) end, recipe = span.recipe,
        reagents = r.reagents, output = product and { item = product, qty = r.output.qty or r.output[2] } or nil,
        walk = piece.step and piece.step.byPoint or nil,
        onHand = function(item)
            if stock == nil then return 0, 0 end
            return M.stockSplit(stock, item)
        end,
        maker = function(id) return M.makerSpec(ctx, id) end,
        makersOf = function(item) return M.fallbackMakers(ctx, item) end,
        sold = function(item) return items[item] ~= nil and items[item].buy ~= nil end })
    local list, seen = {}, {}
    for _, side in ipairs(piece.sides) do
        if not seen[side.recipe] then
            seen[side.recipe] = true
            list[#list + 1] = { recipe = side.recipe, item = side.item, crafts = res.casts[side.recipe] or 0,
                walk = side.crafts }
        end
    end
    local extra = {}
    for id in pairs(res.casts) do
        if not seen[id] then extra[#extra + 1] = id end
    end
    sort(extra)
    for _, id in ipairs(extra) do
        list[#list + 1] = { recipe = id, item = M.makerSpec(ctx, id).item, crafts = res.casts[id], walk = 0 }
    end
    local sides = M.inCastOrder(ctx, list)
    for _, side in ipairs(sides) do
        local spec = M.makerSpec(ctx, side.recipe)
        if spec ~= nil then side.reagents, side.yield = spec.reagents, spec.yield end
    end
    -- Each line in the recipe's order, then the side crafts' reagents in theirs, then the rest.
    local needs, use, order, listed = {}, {}, {}, {}
    local function lineOf(item)
        if item ~= nil and not listed[item] then
            listed[item] = true
            order[#order + 1] = item
        end
    end
    for _, g in ipairs(r.reagents or {}) do lineOf(g.item or g[1]) end
    for _, side in ipairs(sides) do
        local spec = M.makerSpec(ctx, side.recipe)
        for _, g in ipairs(spec and spec.reagents or {}) do lineOf(g.item or g[1]) end
    end
    local rest = {}
    for _, by in ipairs({ res.drawn, res.mail, res.bought, res.short }) do
        for item in pairs(by) do
            if not listed[item] then rest[#rest + 1] = item end
        end
    end
    sort(rest)
    for _, item in ipairs(rest) do lineOf(item) end
    for _, item in ipairs(order) do
        local n = (res.drawn[item] or 0) + (res.mail[item] or 0) + (res.bought[item] or 0) + (res.short[item] or 0)
        n = ceilOf(n)
        if n > 0 then
            needs[#needs + 1] = { item = item, qty = n }
            use[item] = n
        end
    end
    local left, output = {}, nil
    for item, n in pairs(res.left) do
        n = floor(n + EPS)
        if n > 0 and item == product then
            output = { item = item, qty = n }
        elseif n > 0 then
            left[item] = n
        end
    end
    -- A play cut at its cap of casts shows at least the step's expected crafts.
    local shown = res.crafts
    if res.capped and shown < ceilOf(crafts) then shown = ceilOf(crafts) end
    return { crafts = crafts, var = var, shown = shown, sides = sides, needs = needs, use = use,
        output = output, least = least, left = left, over = cast and res.over or nil }
end

-- Every display span's plan, in order, over one stock account, and what the route itself learns:
-- its steps' recipes and the side crafts its walk uses.
function M.plansOf(ctx, spans, eval, account, pieces)
    pieces = pieces or piecesOf(ctx, spans, eval)
    ctx.routeLearns = {}
    for k, span in ipairs(spans) do
        if not span.gap then
            ctx.routeLearns[span.recipe] = true
            for _, side in ipairs(pieces[k] and pieces[k].sides or {}) do ctx.routeLearns[side.recipe] = true end
        end
    end
    local plans, owed = {}, nil
    for k, span in ipairs(spans) do
        if not span.gap then
            local plan = planOf(ctx, span, pieces[k] or { sides = {} }, owed, account)
            plans[k], owed = plan, plan.over
            for _, need in ipairs(plan.needs) do M.stockDraw(account, need.item, need.qty) end
            M.stockLeave(account, plan)
        end
    end
    return plans
end

-- The tools one display step needs that this character holds none of, its recipe's and its
-- side crafts', each once: priced where the walk first pays for it inside this step's span,
-- unpriced where nothing prices it. A tool's first such step puts it on the route's rows.
-- One an earlier step makes is not missing: it is answered apart, with that step's place,
-- and neither priced nor put on the rows.
function M.stepTools(ctx, r, sides, span, steps, eval, priced, acc)
    local bySpell = type(ctx.line.bySpell) == "table" and ctx.line.bySpell or {}
    local categories, seen = {}, {}
    local function take(list)
        for _, category in ipairs(type(list) == "table" and list or {}) do
            if not seen[category] then
                seen[category] = true
                categories[#categories + 1] = category
            end
        end
    end
    take(r.tools)
    for _, side in ipairs(sides or {}) do
        local maker = bySpell[side.recipe]
        take(maker and maker.tools)
    end
    local out, made, unpriced = {}, {}, false
    for _, category in ipairs(categories) do
        local tool = ctx.tools[category]
        local at = tool and tool.heldBy == nil and M.madeBefore(steps, tool.items) or nil
        if at ~= nil then
            made[#made + 1] = { item = tool.item, category = category, at = at }
        elseif tool and tool.heldBy == nil then
            local entry = { item = tool.item, category = category, bop = tool.bop }
            if priced and tool.figure ~= nil then
                if M.paidIn(eval, tool.key, span) then
                    entry.figure = tool.figure
                    acc.figures[#acc.figures + 1] = tool.figure
                end
            elseif priced then
                entry.unpriced, unpriced = true, true
                if not acc.seen[tool.item] then
                    acc.seen[tool.item] = true
                    acc.items[#acc.items + 1] = tool.item
                end
            end
            out[#out + 1] = entry
            if not acc.listed[category] then
                acc.listed[category] = true
                acc.extras[#acc.extras + 1] = { item = tool.item, bop = tool.bop, kind = "tool",
                    items = tool.items, figure = priced and tool.figure or nil, at = #steps + 1 }
            end
        end
    end
    if unpriced then acc.unpriced = acc.unpriced + 1 end
    return #out > 0 and out or nil, #made > 0 and made or nil
end

-- The place of the first step before this one that makes an item in `items`, or nil.
function M.madeBefore(steps, items)
    for k, step in ipairs(steps) do
        for _, item in ipairs(step.output ~= nil and items or {}) do
            if step.output == item then return k end
        end
    end
    return nil
end

-- What the walk of `spans` pays for tools a step before the first that needs them makes, by
-- the place of the span it pays them in, and in all (`total`): the page counts none of it.
function M.madeFees(ctx, spans, eval)
    local out = { total = 0 }
    for _, entry in ipairs(eval.oneOffs or {}) do
        local key, at, fee = tonumber(entry.key), entry.atSkill, tonumber(entry.fee) or 0
        local tool = key ~= nil and key < 0 and ctx.tools and ctx.tools[-key] or nil
        if tool and tool.heldBy == nil and fee > 0 and type(at) == "number" then
            local made = false
            for k, span in ipairs(spans) do
                if not span.gap and span.from <= at and at < span.to then
                    if made then out[k], out.total = (out[k] or 0) + fee, out.total + fee end
                    break
                end
                local info = not span.gap and ctx.info[span.recipe] or nil
                local output = info and info.book and info.book.output
                local item = output and (output.item or output[1]) or nil
                for _, each in ipairs(item ~= nil and tool.items or {}) do
                    if each == item then made = true end
                end
            end
        end
    end
    return out
end

-- The trainers' lessons a walk pays for, by the fees seen, each on the display step it is first
-- used in (`step.lessons`). Every other one-off is a material row.
function M.lessonsInto(ctx, eval, spans, steps)
    for _, entry in ipairs(eval.learn or {}) do
        local info = ctx.info[entry.recipe]
        local fee = info ~= nil and info.learn ~= nil and info.learn.kind == "trainer" and tonumber(entry.fee) or 0
        if fee > 0 then
            local at, into = entry.atSkill or -1, nil
            for k, span in ipairs(spans) do
                if not span.gap and (into == nil or span.from <= at) then into = k end
            end
            if into ~= nil then steps[into].lessons = (steps[into].lessons or 0) + fee end
        end
    end
end

-- A walk's totals less `fee` of its one-off costs.
function M.lessFees(t, fee)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    for _, k in ipairs({ "net", "fees", "mean", "p90" }) do
        if type(t[k]) == "number" then out[k] = t[k] - fee end
    end
    return out
end

-- Whether the walk first pays one-off `key` at a skill inside `span`.
function M.paidIn(eval, key, span)
    for _, entry in ipairs(eval.oneOffs or {}) do
        if entry.key == key then
            local at = entry.atSkill
            return type(entry.fee) == "number" and entry.fee > 0 and type(at) == "number"
                and at >= span.from and at < span.to
        end
    end
    return false
end

-- ── What the route already knows, said ──────────────────────────────────────

-- A step whose casting takes this many seconds or more is marked with its time.
M.SLOW_SECONDS = 300

-- A display span's casting in whole seconds: its expected crafts and its side crafts', each
-- at its own recipe's cast.
function M.secondsOf(ctx, crafts, info, sides)
    local effort = crafts * (info.effort or 0)
    for _, side in ipairs(sides or {}) do
        local sideInfo = ctx.info[side.recipe]
        effort = effort + (tonumber(side.crafts) or 0) * (sideInfo and sideInfo.effort or 0)
    end
    return floor(effort / CAST_COPPER + 0.5)
end

-- The crafts the bags cover on the current step: of its material lines (`lines`, M.rows'
-- own), the least carried over each craft's share of what the line needs, units still in the
-- mail left out; nil where they cover none of its crafts or all.
function M.coversOf(step, lines)
    local shown, least = step.craftsShown, nil
    for _, m in ipairs(lines or step.materials or {}) do
        if m.need > 0 then
            local n = floor((m.carried or m.have) * shown / m.need + EPS)
            if least == nil or n < least then least = n end
        end
    end
    if least ~= nil and least >= 1 and least < shown then return least end
    return nil
end

-- The crafts of the current step's recipe since the line's last point, read paint by paint
-- from the tally, which counts every craft of the line and adds each one's chance to its
-- expected count: counted only from a paint that saw the point's own craft land, then each
-- rise of crafts all at the step's chance `p` is the step's and a rise at no chance (a grey
-- side craft) is not; any other rise, a skill, point or boost rank that moved another way, or
-- a tally that went back leaves the count unknown (nil) until the next point. The tally keeps
-- no recipe, so another recipe's craft at the very same chance is counted.
function M.sinceOf(c, ctx, p)
    local t = ask(BBB.LevelingTally, BBB, ctx.lineId)
    local crafts, points, expected, rank = 0, 0, 0, ask(BBB.LevelingBoostRank, BBB)
    if type(t) == "table" and type(t.crafts) == "number" and type(t.points) == "number"
        and type(t.expected) == "number" then
        crafts, points, expected, rank = t.crafts, t.points, roundHalf(t.expected * 1000), t.rank
    end
    local each = roundHalf(p * 1000)
    local now = { skill = ctx.skill, points = points, crafts = crafts, expected = expected,
        rank = rank, each = each }
    local was = c.since
    c.since = now
    if was == nil or was.rank ~= rank or each <= 0 then return nil end
    if points == was.points + 1 and ctx.skill == was.skill + 1 and crafts == was.crafts + 1 then
        now.made = 0
    elseif was.made ~= nil and points == was.points and ctx.skill == was.skill
        and each == was.each and crafts >= was.crafts then
        local rise = expected - was.expected
        if rise == 0 then
            now.made = was.made
        elseif rise == (crafts - was.crafts) * each then
            now.made = was.made + crafts - was.crafts
        end
    end
    return now.made
end

-- What the route's leftovers would bring past a vendor's pay, sold at auction after the
-- house's cut wherever that pays more, with the oldest auction figure behind it; nil where
-- none pays more. Display only: the route counts every leftover at a vendor's pay.
function M.auctionOf(ctx, steps)
    local cutBps = whole(tonumber((ask(BBB.CraftCutBps, BBB))), 0, BPS) or 0
    local more, figures = 0, {}
    for _, step in ipairs(steps) do
        local makes = step.makes
        if type(makes) == "table" and makes.left > 0 then
            local figure = ask(BBB.CraftQuote, BBB, makes.item, ctx.memo)
            local copper = figureCopper(figure)
            if copper ~= nil and M.auction[figure.basis] then
                local net = floor(copper * (BPS - cutBps) / BPS)
                if net > makes.sell then
                    more = more + makes.left * (net - makes.sell)
                    figures[#figures + 1] = figure
                end
            end
        end
    end
    if more <= 0 then return nil end
    return { copper = roundHalf(more), oldest = oldestOf(figures) }
end

-- What later steps take of each display step's product: an item's makers in the route's order, a
-- running pool each, a step's use of it going to the earliest maker with units left, so the makers'
-- shares add up to the later use (no more than they made) and none is claimed twice.
function M.laterUse(ctx, spans, plans)
    local out, makers = {}, {}
    for k, span in ipairs(spans) do
        local plan = plans[k]
        if plan ~= nil and not span.gap then
            for item, n in pairs(plan.use) do
                local left = n
                for _, m in ipairs(makers[item] or {}) do
                    if left <= 0 then break end
                    local take = m.free < left and m.free or left
                    m.free, left = m.free - take, left - take
                    out[m.k] = (out[m.k] or 0) + take
                end
            end
            local info = ctx.info[span.recipe]
            local r = info and info.book
            if r ~= nil and r.output then
                local item = r.output.item or r.output[1]
                makers[item] = makers[item] or {}
                makers[item][#makers[item] + 1] = { k = k, free = (r.output.qty or r.output[2]) * plan.shown }
            end
        end
    end
    return out
end

-- The route's view model from the held spans and their walk (`eval`, the solver's
-- answer for them; `totals`, the figures to show for it, else its own): each row's cost
-- and side crafts are the walk's own.
local function routeModel(ctx, c, eval, totals)
    local vm = baseModel(ctx, "route")
    local priced = ctx.priced
    vm.figures = priced
    local spans = c.display
    local items = ctx.instance.items
    local pieces = piecesOf(ctx, spans, eval)
    local function haveFor(item) return items[item] and items[item].have or 0 end
    local kept = ctx.kept
    local plans = M.plansOf(ctx, spans, eval,
        M.stockOf(haveFor, nil, kept and function(item) return kept[item] or 0 end or nil), pieces)
    c.plans = plans
    local laterOf = M.laterUse(ctx, spans, plans)
    local steps, learned, stationed = {}, {}, {}
    local figures, extras = {}, {}
    local toolAcc = { listed = {}, extras = extras, figures = figures, unpriced = 0, items = {},
        seen = {} }
    -- A tool an earlier step makes is paid for nowhere on the page.
    local madeFees = priced and M.madeFees(ctx, spans, eval) or { total = 0 }
    local tentative, unseenFees, current = 0, {}, nil
    local ci, ceilings = 1, ctx.ceilings or {}
    local rankAcc = { fees = 0, books = 0, unseen = 0, figures = figures, extras = extras }
    local favorAcc = { count = 0, recipes = 0 }
    for k, span in ipairs(spans) do
        local step
        if span.gap then
            local why, need = gapWhyOf(ctx, span.from, span.to)
            step = { key = "gap:" .. span.to, gap = true, from = span.from, to = span.to,
                gapWhy = why, gapNeed = need }
            if vm.firstGap == nil then
                vm.firstGap = { from = span.from, to = span.to, why = step.gapWhy, need = need }
            end
        else
            local piece, plan = pieces[k] or { sides = {} }, plans[k]
            local info = ctx.info[span.recipe]
            local r = info.book
            -- The whole crafts the page says the step takes: every count in the step's
            -- detail is this many crafts' worth, so its lines multiply out.
            local crafts, var, shown = plan.crafts, plan.var, plan.shown
            local points = span.to - span.from
            local least = plan.least or points
            local crafts90 = ceilOf(crafts + Z90 * sqrt(var))
            if crafts90 < least then crafts90 = least end
            if crafts90 < shown then crafts90 = shown end
            local cFrom, cTo = chanceOf(span.from, r), chanceOf(span.to - 1, r)
            local queue = shown
            if queue > queueCap() then queue = queueCap() end
            step = {
                key = "s:" .. span.recipe .. ":" .. span.to, from = span.from, to = span.to,
                recipe = span.recipe, output = r.output and (r.output.item or r.output[1]) or nil,
                name = spellName(span.recipe), crafts = crafts, crafts90 = crafts90,
                craftsShown = shown, queueCrafts = queue, chanceFrom = cFrom, chanceTo = cTo,
                longShot = cTo <= LEVELING_LONG_SHOT, known = info.state == "known",
                cost = priced and piece.cost and piece.cost - (madeFees[k] or 0) or nil, marks = {},
                cooldown = piece.step and piece.step.cooldown or nil,
            }
            if step.longShot and cTo > 0 then step.longShotCrafts = roundHalf(1 / cTo) end
            -- The walk's side crafts at its expected casts, and a fallback maker's at its whole casts.
            local timed = {}
            for _, side in ipairs(piece.sides) do timed[#timed + 1] = side end
            for _, side in ipairs(plan.sides) do
                if side.walk == 0 and side.crafts > 0 then timed[#timed + 1] = side end
            end
            step.seconds = M.secondsOf(ctx, crafts, info, timed)
            step.slow = step.seconds >= M.SLOW_SECONDS
            if current == nil then
                current = step
                step.current = true
                if span.from == ctx.skill then
                    local made = M.sinceOf(c, ctx, cFrom)
                    if made ~= nil and made > 0 then step.made = made end
                end
            end
            -- The first step at or past each ceiling owes the rank it opens; a gap that
            -- crosses several leaves the earliest owed on the step after it.
            while ceilings[ci] ~= nil and span.from >= ceilings[ci] do
                if step.rank == nil then
                    step.rank = { at = ceilings[ci] }
                    step.marks[#step.marks + 1] = "rank"
                end
                rankAcc.at = k
                local fee = M.rankInto(ctx, step.rank, ceilings[ci], priced, rankAcc)
                if fee > 0 and type(step.cost) == "number" then step.cost = step.cost + fee end
                ci = ci + 1
            end
            local learn = info.learn
            if not step.known and learn ~= nil and not learned[span.recipe] then
                learned[span.recipe] = true
                if learn.kind == "trainer" then
                    step.learn = { kind = "trainer", seen = learn.seen, skill = learn.skill,
                        fee = priced and learn.fee or nil, at = learn.at, shared = learn.shared }
                    step.marks[#step.marks + 1] = "learn"
                    if not learn.seen then
                        unseenFees[span.recipe] = true
                        tentative = tentative + 1
                    end
                else
                    step.learn = { kind = "scroll", item = learn.item, held = learn.held,
                        figure = priced and learn.figure or nil, bop = learn.bop, rep = learn.rep,
                        level = learn.level,
                        need = learn.rep and M.needOf(ctx, learn.repFaction, learn.repStanding) or nil,
                        favor = info.state == "favor" and learn.favor or nil }
                    step.marks[#step.marks + 1] = learn.held and "learn" or "scroll"
                    -- Bought for Merchant's Favor, never at auction: its tokens are counted.
                    if step.learn.favor ~= nil then
                        favorAcc.count = favorAcc.count + learn.favor
                        favorAcc.recipes = favorAcc.recipes + 1
                    elseif not learn.held then
                        extras[#extras + 1] = { item = learn.item, bop = learn.bop, kind = "recipe",
                            figure = priced and learn.figure or nil, at = k }
                        if learn.figure then figures[#figures + 1] = learn.figure end
                    end
                end
            end
            local station = info.station
            if station ~= nil and not station.held and not stationed[r.station] then
                stationed[r.station] = true
                step.station = { item = station.item, figure = priced and station.figure or nil }
                step.marks[#step.marks + 1] = "station"
                extras[#extras + 1] = { item = station.item, kind = "station",
                    figure = priced and station.figure or nil, at = k }
                if station.figure then figures[#figures + 1] = station.figure end
            end
            -- The side crafts the step casts: one the stock before it covers is not made.
            local castSides = {}
            for _, side in ipairs(plan.sides) do
                if side.crafts > 0 then castSides[#castSides + 1] = side end
            end
            -- The tools it needs and the character holds none of.
            local tools, toolsMade = M.stepTools(ctx, r, castSides, span, steps, eval, priced, toolAcc)
            if tools ~= nil then
                step.tools = tools
                step.marks[#step.marks + 1] = "tool"
            end
            step.toolsMade = toolsMade
            -- What to make first for this step, in the order to make it: whole crafts,
            -- enough for the crafts shown.
            if #castSides > 0 then
                step.sideCrafts = {}
                for _, side in ipairs(castSides) do
                    local sideInfo = ctx.info[side.recipe]
                    local n = side.crafts
                    if n > queueCap() then n = queueCap() end
                    -- Buyable where a figure prices the item: then the player may buy it
                    -- ready-made instead.
                    local left = plan.left[side.item]
                    local entry = { recipe = side.recipe, item = side.item,
                        name = spellName(side.recipe), crafts = side.walk, queueCrafts = n,
                        left = left ~= nil and left > 0 and left or nil,
                        known = sideInfo ~= nil and sideInfo.state == "known",
                        buyable = priced and items[side.item] ~= nil and items[side.item].buy ~= nil }
                    -- Made in another profession, which the line names; or the game's own
                    -- conversion, with what its uses take.
                    if sideInfo ~= nil and sideInfo.maker ~= nil then
                        entry.line, entry.lineName = sideInfo.maker, sideInfo.makerName
                    elseif sideInfo ~= nil and sideInfo.state == "convert" then
                        local g = sideInfo.book.reagents[1]
                        entry.convert = true
                        entry.use = { item = g.item or g[1], qty = (g.qty or g[2]) * n }
                    end
                    step.sideCrafts[#step.sideCrafts + 1] = entry
                    -- A side craft's own recipe item is bought like a step's, and its fee
                    -- at a trainer not seen yet is counted like one.
                    local sideLearn = sideInfo and sideInfo.learn
                    if sideLearn and sideLearn.kind == "scroll" and not sideLearn.held
                        and sideInfo.state == "favor" and not learned[side.recipe] then
                        learned[side.recipe] = true
                        favorAcc.count = favorAcc.count + (sideLearn.favor or 0)
                        favorAcc.recipes = favorAcc.recipes + 1
                    elseif sideLearn and sideLearn.kind == "scroll" and not sideLearn.held
                        and sideInfo.state ~= "known" and not learned[side.recipe] then
                        learned[side.recipe] = true
                        extras[#extras + 1] = { item = sideLearn.item, bop = sideLearn.bop,
                            kind = "recipe", figure = priced and sideLearn.figure or nil, at = k }
                        if sideLearn.figure then figures[#figures + 1] = sideLearn.figure end
                    elseif sideLearn and sideLearn.kind == "trainer" and not sideLearn.seen
                        and sideInfo.state ~= "known" then
                        unseenFees[side.recipe] = true
                    end
                end
            end
            if r.output then
                local item, qty = r.output.item or r.output[1], r.output.qty or r.output[2]
                local made = qty * shown
                local later = laterOf[k] or 0
                -- A vendor's pay is the game's own figure and needs no age; the walk counts
                -- a leftover at no more than buying one costs, so where an item sells for
                -- less than a vendor pays this line stands above the step's cost.
                local sell = items[item] and items[item].sell or 0
                step.makes = { item = item, made = made, usedLater = later, left = made - later,
                    sell = sell, recoup = priced and (made - later) * sell or nil }
            end
            local es = piece.step
            if es and piece.last and priced and es.runnerUp and type(es.marginal) == "number" then
                local alt = es.runnerUp.recipe
                local altBook = type(ctx.line.bySpell) == "table" and ctx.line.bySpell[alt] or nil
                -- Slower: its crafts over the walk step's span take longer than the step's own.
                local altEffort = ctx.info[alt] and ctx.info[alt].effort or 0
                local slower = (tonumber(es.runnerUp.crafts) or 0) * altEffort
                    > (tonumber(es.crafts) or 0) * (info.effort or 0) + EPS
                step.runnerUp = { recipe = alt, name = spellName(alt),
                    output = altBook and altBook.output and (altBook.output.item or altBook.output[1]) or nil,
                    extra = es.runnerUp.cost - es.marginal, slower = slower or nil }
                M.runnerSpan(step.runnerUp, es)
                -- Its difference is a derived figure: the stamp covers what it read.
                for _, g in ipairs(altBook and altBook.reagents or {}) do
                    local figure = ctx.figures[g.item or g[1]]
                    if figure then figures[#figures + 1] = figure end
                end
                local altInfo = ctx.info[alt]
                if altInfo and altInfo.learn and altInfo.learn.figure then
                    figures[#figures + 1] = altInfo.learn.figure
                end
                if altInfo and altInfo.station and altInfo.station.figure then
                    figures[#figures + 1] = altInfo.station.figure
                end
            end
        end
        steps[#steps + 1] = step
    end
    -- What the crafts shown and their side crafts take from the bags or buy, never what they
    -- make, against what earlier steps left in stock; a line's total is what is still to buy.
    -- The margin for an unlucky run is on the route's rows, never a line's.
    if toolAcc.unpriced > 0 then
        vm.toolsUnpriced = { steps = toolAcc.unpriced, items = toolAcc.items }
    end
    c.extras, c.figures, c.except = extras, ctx.figures, ctx.pricing.except
    local walked = M.rows(c, haveFor, ctx.carried)
    for k, step in ipairs(steps) do
        if walked.lines[k] then
            step.materials = {}
            for i, line in ipairs(walked.lines[k]) do
                local figure = priced and ctx.figures[line.item] or nil
                step.materials[i] = { item = line.item, need = line.need, have = line.have,
                    short = line.short, figure = figure, basis = figure and figure.basis or nil,
                    changed = ctx.pricing.except[line.item],
                    total = line.short > 0 and figureCopper(figure) and figure.copper * line.short or nil }
                if figure then figures[#figures + 1] = figure end
            end
            if step.current then step.covers = M.coversOf(step, walked.lines[k]) end
        end
    end
    if priced then vm.materials = M.materialsOf(walked.rows) end
    vm.steps = steps
    vm.tentative = tentative
    local fees = rankAcc.unseen
    for _ in pairs(unseenFees) do fees = fees + 1 end
    -- The trainers' fees nobody knows yet, and the ranks' books nothing prices among them.
    vm.feesUnseen, vm.booksUnseen = fees, rankAcc.booksUnseen or 0
    if favorAcc.recipes > 0 then vm.favor = favorAcc end
    local t = totals or eval.totals
    if madeFees.total > 0 then t = M.lessFees(t, madeFees.total) end
    vm.totals = { crafts = t.crafts, points = t.points, seconds = M.walkSeconds(ctx, eval) }
    if priced then
        vm.totals.net, vm.totals.p90, vm.totals.mean = t.net, t.p90, t.mean
        vm.totals.spend, vm.totals.fees, vm.totals.recoup = t.spend, t.fees, t.recoup
        -- The held units the route uses, at what using them gives up: part of spend, so
        -- spend less stock is what the materials cost in cash.
        local stock = 0
        for item, st in pairs(eval.items or {}) do
            local it = items[item]
            if it ~= nil and type(st.fromStock) == "number" and st.fromStock > 0 then
                stock = stock + st.fromStock * it.own
            end
        end
        stock = roundHalf(stock)
        if type(t.spend) == "number" and stock > t.spend then stock = t.spend end
        vm.totals.stock = stock
        -- The one headline figure: the steps sum to net; the mean stands where held
        -- stock binds and makes it the higher by more than the margin.
        local mean = type(t.mean) == "number" and t.mean or t.net
        local binds = stock > 0 or (tonumber(t.shortfall) or 0) > 0
        vm.totals.expected = (binds and t.net > 0 and mean > t.net * MEAN_OVER_NET) and mean
            or t.net
        vm.oldest = oldestOf(figures)
        vm.totals.auction = M.auctionOf(ctx, steps)
        M.lessonsInto(ctx, eval, spans, steps)
        -- The ranks the route crosses are paid on the steps that owe them, outside the walk:
        -- every route to this end pays the same. A rank's book is a row to buy, never a fee.
        vm.totals.ranks, vm.totals.books = rankAcc.fees, rankAcc.books
        for _, key in ipairs({ "net", "p90", "mean", "fees", "expected" }) do
            if type(vm.totals[key]) == "number" then
                vm.totals[key] = vm.totals[key] + rankAcc.fees + rankAcc.books
            end
        end
    end
    return vm
end

-- What Shop missing would list of each item for the held spans with empty bags and an empty mail
-- (spec § 20): each row's buy and margin, by the page's own rows over the plans of one walk with
-- nothing held. It reads the route, the skill and the prices, never the bags, save an item nothing
-- sells: that is never what the route would buy, so its bags stay in the walk and it lists nothing.
-- Nil where that walk fails; the page then shows the walk with the bags whole.
function M.emptyList(ctx, lib, held)
    local base = ctx.instance
    local items, unsold = {}, {}
    for item, it in pairs(base.items) do
        local have = 0
        if it.buy == nil and it.have > 0 then have, unsold[item] = it.have, it.have end
        items[item] = { buy = it.buy, sell = it.sell, have = have, own = it.own }
    end
    local inst = {}
    for k, v in pairs(base) do inst[k] = v end
    inst.items = items
    local walked = lib.evaluate(inst, trimmed(held, ctx.skill, ctx.target), true)
    if type(walked) ~= "table" then return nil end
    local display = displaySpans(trimmed(held, ctx.skill), ctx.skill, ctx.target, ctx.ceilings)
    local function none() return 0 end
    local function bags(item) return unsold[item] or 0 end
    local plans = M.plansOf(ctx, display, walked, M.stockOf(bags, none))
    local rows = M.rows({ display = display, plans = plans, eval = walked, figures = ctx.figures,
        except = ctx.pricing.except }, bags, ctx.carried, nil, none).rows
    local list = {}
    for _, row in ipairs(rows) do
        local it = base.items[row.item]
        if not row.oneOff and it ~= nil and it.buy ~= nil then list[row.item] = row.buy + row.spare end
    end
    return list
end

-- The paint's instance with each item's bags split by `list`: as many as the route would buy of
-- it with empty bags, less what the mail already brings of it (`comingFor`), kept for its purchases
-- (`kept`), the rest held (`have`). Answers it, and the kept units by item, or the instance itself
-- and nil where none is kept.
function M.splitInstance(instance, list, comingFor)
    local items, kept = {}, nil
    for item, it in pairs(instance.items) do
        local k = it.have > 0 and (list[item] or 0) or 0
        if k > 0 and comingFor ~= nil then k = k - comingFor(item) end
        if k < 0 then k = 0 end
        if k > it.have then k = it.have end
        if k > 0 then
            kept = kept or {}
            kept[item] = k
            items[item] = { buy = it.buy, sell = it.sell, have = it.have - k, own = it.own, kept = k }
        else
            items[item] = it
        end
    end
    if kept == nil then return instance, nil end
    local inst = {}
    for k, v in pairs(instance) do inst[k] = v end
    inst.items = items
    return inst, kept
end

-- The walk the page shows, lists and queues where the bags hold what the route would buy (spec
-- § 20): what the bags hold of an item counts first toward what the route would buy of it with empty
-- bags (M.emptyList, kept per route, skill and prices and never walked again on a bag event); those
-- units stand in for the walk's purchases alone, and only the bags past them are held stock. Sets
-- `ctx.kept` for the plans' account and answers that walk and its instance, kept under the walk key;
-- nil where the bags hold nothing the route would buy, the page then showing the walk with the bags
-- whole (M.wholeOf). The search, the offers and the forced walks keep the bags whole.
function M.splitWalk(ctx, c, lib, held, walkKey)
    ctx.kept, c.shownInstance = nil, ctx.instance
    local items, any = ctx.instance.items, false
    for _, it in pairs(items) do
        if it.have > 0 then any = true end
    end
    if not any then return nil end
    -- The bags' tools and recipe items, which set fees, without their counts of materials, save
    -- those of an item nothing sells, which the walk with empty bags keeps.
    local tools = {}
    for part in (ctx.bagSig or ""):gmatch("[^,]+") do
        if not part:match("^%d") then tools[#tools + 1] = part end
    end
    for _, item in ipairs(ctx.itemIds or {}) do
        local it = items[item]
        if it ~= nil and it.buy == nil and it.have > 0 then tools[#tools + 1] = "u" .. item .. ":" .. it.have end
    end
    local key = ctx.sig .. "|" .. concat(tools, ",") .. "|" .. ctx.skill .. "|"
        .. heldText(held, ctx.target, ctx.pricing.mark, ctx.options.mark)
    if c.emptyKey ~= key then c.empty, c.emptyKey = M.emptyList(ctx, lib, held), key end
    c.emptyNow = c.empty
    if c.empty == nil then return nil end
    -- The mail counts first toward the route's purchases, so what it brings is in the split's key.
    local coming = {}
    for _, item in ipairs(ctx.itemIds or {}) do
        local it = items[item]
        if it ~= nil and it.have > 0 and (c.empty[item] or 0) > 0 then
            local n = M.coming(item)
            if n > 0 then coming[#coming + 1] = item .. ":" .. n end
        end
    end
    local splitKey = walkKey .. "|" .. concat(coming, ",")
    if c.splitKey ~= splitKey then
        local inst, kept = M.splitInstance(ctx.instance, c.empty, M.coming)
        local walked = kept and lib.evaluate(inst, trimmed(held, ctx.skill, ctx.target), true) or nil
        if type(walked) ~= "table" then walked, inst, kept = nil, nil, nil end
        c.split, c.splitInstance, c.splitKept, c.splitKey = walked, inst, kept, splitKey
    end
    if c.split == nil then return nil end
    ctx.kept, c.shownInstance = c.splitKept, c.splitInstance
    return c.split, c.splitInstance
end

-- The held route walked with the bags whole under walk key `key`, kept under it: the walk shown
-- where the bags hold nothing the route would buy, else walked only where an offer, a cooldown
-- cast's rewrite or a forced walk's figures read it. Nil, with the refusal, where it cannot be.
function M.wholeOf(ctx, c, lib, held, key)
    if c.wholeKey ~= key then
        local w, kind, detail = lib.evaluate(ctx.instance, trimmed(held, ctx.skill, ctx.target), true)
        c.whole, c.wholeKey, c.wholeWhy = type(w) == "table" and w or false, key, { kind, detail }
    end
    if c.whole == false then return nil, c.wholeWhy[1], c.wholeWhy[2] end
    return c.whole
end

-- The recipes left out for a material no price reaches, that could have given points,
-- the items holding back the most of them, and the recipes left out until a trainer lists
-- them (none teaches them, or the trainer's whole list left them out).
local function leftOutOf(ctx, fresh)
    local count, byItem, order = 0, {}, {}
    local trainer, bands, mine, gated = 0, {}, {}, {}
    for _, r in ipairs(ctx.line.recipes) do
        -- A recipe first usable at or past the route's end could not serve it.
        local start = (type(r.scroll) == "table" and r.scroll.skill) or r.minSkill or r.yellow
        local own = ctx.instance.states[r.spell]
        -- Left out by the player: the gap it would serve says so. A known one serves from
        -- the skill.
        local first = (M.mine[own] and ctx.known and ctx.known[r.spell]) and ctx.skill or start
        local state = first < ctx.target and own or nil
        if M.mine[state] and r.grey > ctx.skill then
            mine[#mine + 1] = { from = first > 1 and first or 1, grey = r.grey }
        elseif (state == "no_source" or state == "not_at_trainer") and r.grey > ctx.skill then
            trainer = trainer + 1
        elseif (state == "scroll_unpriced" or state == "station_unpriced") and r.grey > ctx.skill then
            -- Its recipe item or station has no price: the gap it would serve says so.
            local from = r.scroll and r.scroll.skill or r.yellow
            bands[#bands + 1] = { from = from > 1 and from or 1, grey = r.grey }
        elseif state == "scroll_gated" and r.grey > ctx.skill then
            -- Held back by a reputation: the gap it would serve names it.
            local need = M.gateOf(ctx, r)
            if need ~= nil and need.kind == "standing" then
                gated[#gated + 1] = { from = start > 1 and start or 1, grey = r.grey, need = need }
            end
        end
    end
    for _, d in ipairs(fresh and fresh.dropped or {}) do
        local r = d.why == "no_price" and ctx.line.bySpell and ctx.line.bySpell[d.recipe] or nil
        local info = r and ctx.info[d.recipe] or nil
        if r and r.grey > ctx.skill and ((info and info.from) or r.yellow) < ctx.target then
            bands[#bands + 1] = { from = info and info.from or r.yellow, grey = r.grey }
            count = count + 1
            if d.item ~= nil then
                if byItem[d.item] == nil then
                    byItem[d.item] = 0
                    order[#order + 1] = d.item
                end
                byItem[d.item] = byItem[d.item] + 1
            end
        end
    end
    sort(order, function(a, b)
        if byItem[a] ~= byItem[b] then return byItem[a] > byItem[b] end
        return a < b
    end)
    local items = {}
    for i = 1, math.min(LEFT_OUT_ITEMS, #order) do items[i] = order[i] end
    return { count = count, items = items, trainer = trainer, bands = bands, mine = mine,
        gated = gated }
end


local function offerNotice(offer)
    local held = offer.held or {}
    local changed, preview = 0, {}
    for _, span in ipairs(offer.steps) do
        local same = false
        for _, h in ipairs(held) do
            if h.recipe == span.recipe and h.from == span.from and h.to == span.to then
                same = true
                break
            end
        end
        if not same then
            changed = changed + 1
            if #preview < PREVIEW_MAX then
                local was
                for _, h in ipairs(held) do
                    if h.from <= span.from and h.to > span.from then
                        was = spellName(h.recipe)
                        break
                    end
                end
                preview[#preview + 1] = { from = span.from, to = span.to,
                    name = spellName(span.recipe), was = was }
            end
        end
    end
    return { kind = "offer", saves = offer.saving, quicker = offer.quicker, changed = changed,
        preview = preview }
end

-- The offer a fresh walk makes against the held one, or nil: better past both margins by
-- what the route minimises, and either cheaper or quicker by enough to say so. `saving`
-- is the money (below zero where the fresh route is dearer), `quicker` the seconds of
-- casting saved.
local function offerOf(ctx, heldWalk, freshWalk)
    local held, fresh = heldWalk.totals, freshWalk.totals
    local better = objectiveOf(held) - objectiveOf(fresh)
    if better < OFFER_FLOOR or better < OFFER_SHARE * objectiveOf(held) then return nil end
    local saving = held.net - fresh.net
    local quicker = M.walkSeconds(ctx, heldWalk) - M.walkSeconds(ctx, freshWalk)
    -- The time a dearer route must save is worth the same money at every pace; a pace that
    -- charges nothing for time offers no dearer route.
    local rate = tonumber(ctx.instance.rate) or CAST_COPPER
    if saving <= 0 and (rate <= 0 or quicker < OFFER_SECONDS * CAST_COPPER / rate) then return nil end
    return { saving = saving, quicker = quicker }
end

-- Whether a recipe of the instance makes `item`.
local function madeOnRoute(inst, item)
    for _, rec in ipairs(inst.recipes or {}) do
        local out = rec.output
        if out ~= nil and (out.item or out[1]) == item then return true end
    end
    return false
end

-- Whether held stock may run out part of the time: a run that needs more than is held buys
-- the rest, so the cost bends where the stock ends, which only the simulated spread sees.
-- Stock that covers nine runs in ten, or that every run outlasts, bends nothing worth a
-- full walk: the expected counts' figures stand there.
local function stockBinds(walked, inst)
    local items = inst.items or {}
    for item, st in pairs(walked.items or {}) do
        if (tonumber(st.fromStock) or 0) > EPS then
            local it = items[item]
            local free = type(it) == "table" and tonumber(it.have) or 0
            local kept = type(it) == "table" and tonumber(it.kept) or 0
            local have = free + kept
            local need = st.fromStock + (tonumber(st.bought) or 0)
            local sd = sqrt(tonumber(st.boughtVar) or 0)
            if have < need + Z90 * sd and have > need - 2 * sd then return true end
            -- The units kept for purchases stand in for no making: where the free ones alone may run
            -- out where a recipe of the route would make the item, the stock binds whatever is kept.
            if free > 0 and kept > 0 and madeOnRoute(inst, item) then
                local freeNeed = st.fromStock - (tonumber(st.fromKept) or 0)
                if free < freeNeed + Z90 * sd and free > freeNeed - 2 * sd then return true end
            end
        end
    end
    return false
end

-- The walk a paint shows for `spans`: the quick one, whose figures are the expected
-- counts' (the cost is linear in them where held stock bends nothing, and a full walk is
-- too dear for any paint). A fresh solve's own full walk (`walked`, `own`) stands for it
-- where held stock may run out, since its spread is the one `shownTotals` would wait for.
local function paintWalk(lib, instance, spans, walked, own)
    if walked ~= nil and (not own or stockBinds(walked, instance)) then return walked end
    local quick = lib.evaluate(instance, spans, true)
    if type(quick) == "table" then return quick end
    return walked
end

-- The figures a paint shows for `eval` at walk key `key`, and whether a full walk is owed for
-- them. Where held stock may run out part of the time, the mean, the nine-in-ten figure and
-- the shortfall are the full walk's: the spread held for this key; until its walk ends, the
-- last spread's distance from its own net carried onto this net (a nine-in-ten figure it did
-- not have stays absent); with none in hand, the quick walk's. Elsewhere the quick walk's.
local function shownTotals(c, eval, key, inst)
    local t = eval.totals
    if not stockBinds(eval, inst) then return t, false end
    local out, spread = {}, c.spread
    for k, v in pairs(t) do out[k] = v end
    local same = spread ~= nil and spread.key == key
    if spread ~= nil and spread.net ~= nil and type(t.net) == "number" then
        local base = same and spread.net or t.net
        out.mean = spread.mean ~= nil and base + (spread.mean - spread.net) or t.mean
        out.p90 = spread.p90 ~= nil and base + (spread.p90 - spread.net) or nil
        out.shortfall = spread.shortfall
    end
    return out, not same
end

-- The key a spread stands under: the split's, which carries what the mail brings, where the bags
-- split (`inst` is not the paint's `instance`), else the walk key.
function M.spreadKey(c, inst, instance, walkKey)
    if inst ~= instance and c.splitKey ~= nil then return c.splitKey end
    return walkKey
end

-- Every recipe a route takes: its spans' own and what its walk makes first.
function M.recipesIn(spans, eval)
    local out, seen = {}, {}
    local function add(spell)
        if not seen[spell] then seen[spell], out[#out + 1] = true, spell end
    end
    for _, span in ipairs(spans or {}) do add(span.recipe) end
    for _, step in ipairs(eval and eval.steps or {}) do
        for _, mk in ipairs(step.makes or {}) do add(mk.recipe) end
    end
    return out
end

-- The recipes of the route held that were a guess when a solve last met it (no trainer had shown one to
-- this character or another of its side: its skill guessed, its fee left out), kept with the route for
-- later sessions; nil where nothing says what it was worked out on.
function M.guessesOf(c, lineId)
    if c.guesses == nil then c.guesses = ask(BBB.LevelingGuesses, BBB, lineId) end
    return c.guesses
end

-- Whether a route takes one of those that a trainer has shown since.
function M.guessShown(c, lineId, spans, eval)
    local guesses = M.guessesOf(c, lineId) or {}
    for _, spell in ipairs(M.recipesIn(spans, eval)) do
        if guesses[spell] and (ask(BBB.LevelingTrainerFact, BBB, spell) ~= nil
            or ask(BBB.LevelingTrainerFeeSeenElsewhere, BBB, spell) ~= nil) then
            return true
        end
    end
    return false
end

-- A solve has met the route held: which of its recipes are a guess still.
function M.keepGuesses(ctx, c, held, shown)
    local list, set = {}, {}
    for _, spell in ipairs(M.recipesIn(held, shown)) do
        local info = ctx.info[spell]
        if info ~= nil and info.state == "unseen" then list[#list + 1], set[spell] = spell, true end
    end
    c.guesses = set
    ask(BBB.LevelingSetGuesses, BBB, ctx.lineId, list, c.notice ~= nil and c.notice.owed == true)
end

-- Whether the player chose the route held over the better `offer`, or has goods of it bought and still
-- in the mail: then it is never replaced for him.
function M.keptByPlayer(ctx, c, offer, eval)
    if c.declined ~= nil and M.stillDeclined(ctx, c.declined, offer, eval) then return true end
    local items = {}
    for item in pairs(eval.items or {}) do
        if M.drawn(eval, item) then items[#items + 1] = item end
    end
    for _, spell in ipairs(M.recipesIn(offer.held, eval)) do
        local info = ctx.info[spell] or {}
        items[#items + 1] = info.learn and info.learn.item
        items[#items + 1] = info.station and info.station.item
        for _, category in ipairs(info.book and info.book.tools or {}) do
            items[#items + 1] = ctx.tools[category] and ctx.tools[category].item or nil
        end
    end
    for _, item in ipairs(items) do
        if M.coming(item) > 0 then return true end
    end
    return false
end

-- A finished fresh solve met at this paint, with the walk of the route held for this same
-- end (`eval`, nil when it cannot be followed, `kind` and `detail` its refusal): held when
-- the held one reaches less far or the fresh one fills a gap the held one has, or where it is
-- better past the margins and the held one stood on a guess a trainer has since shown and the
-- player has put nothing into it (M.keptByPlayer), else offered past the margins. Both are
-- compared under this paint's instance. Answers the held spans, their walk and whether the fresh
-- solve's own full walk is theirs at this paint, or nil when the fresh route cannot be walked
-- here either.
local function meetFresh(ctx, c, lib, held, eval, kind, detail, bagSig)
    local fresh = c.fresh
    c.freshNew = false
    local spans = trimmed(spansOf(fresh), ctx.skill)
    local own = c.freshSkill == ctx.skill and c.freshBags == bagSig
    local freshEval = fresh
    if not own then
        freshEval = lib.evaluate(ctx.instance, spans, true)
        if type(freshEval) ~= "table" then return nil end
    end
    c.offer = nil
    if eval ~= nil and eval.reached >= freshEval.reached
        and (tonumber(eval.totals.points) or 0) >= (tonumber(freshEval.totals.points) or 0) then
        local offer = offerOf(ctx, eval, freshEval)
        if offer ~= nil then
            offer.steps, offer.fresh, offer.held, offer.target = spans, freshEval, held, ctx.target
            offer.pricing, offer.options = ctx.pricing.mark, ctx.options.mark
            if M.guessShown(c, ctx.lineId, held, eval) and not M.keptByPlayer(ctx, c, offer, eval) then
                c.notice = { kind = "replaced", why = "shown", owed = true }
                return spans, paintWalk(lib, ctx.instance, spans, freshEval, own), own
            end
            c.offer = offer
        end
        return held, eval, own
            and heldText(held, ctx.target, ctx.pricing.mark, ctx.options.mark)
                == heldText(spans, ctx.target, ctx.pricing.mark, ctx.options.mark)
    end
    if eval == nil and #held > 0 then
        local why = refusalWhy(ctx, ctx.instance, fresh, kind, detail)
        c.notice = { kind = "replaced", why = why.why, item = why.item, name = why.name,
            skill = why.skill, at = ctx.skill }
    end
    return spans, paintWalk(lib, ctx.instance, spans, freshEval, own), own
end

-- A finished fresh solve for an end or a pricing no route is held for: held outright, with
-- no offer and no notice, since nothing the player followed to this end is replaced.
-- Answers as `meetFresh` does.
local function adoptFresh(ctx, c, lib, bagSig)
    local fresh = c.fresh
    c.freshNew = false
    local spans = trimmed(spansOf(fresh), ctx.skill)
    if c.freshSkill == ctx.skill and c.freshBags == bagSig then
        return spans, paintWalk(lib, ctx.instance, spans, fresh, true), true
    end
    local walked = lib.evaluate(ctx.instance, trimmed(spans, ctx.skill, ctx.target), true)
    return spans, type(walked) == "table" and walked or nil, false
end

-- Prices, holds and fills the line's route for this paint (`ctx.priced` true): the route
-- held for this end trimmed to the skill and walked quickly, a finished fresh solve met,
-- and a job started in turns where one is owed: a fresh solve, else the full walk the
-- figures wait for. A route held for another end (the target or the rank trained moved) or
-- solved under another pricing is not walked or shown: the paint waits for this end's own
-- solve, as for a first one. Answers the held walk and the figures to show, or nil while
-- there is none to show.
local function solveOrReprice(ctx, c, lib)
    local instance = ctx.instance
    local mark, opts = ctx.pricing.mark, ctx.options.mark
    local sig, bagSig = signatures(ctx, instance)
    ctx.sig, ctx.bagSig = sig, bagSig
    local stored = heldSpans(c, ctx.lineId)
    local followed = c.heldEnd == ctx.target and c.heldPricing == mark and c.heldOptions == opts
    -- A quiet build (M.shadowOf) follows only the route held for this end, pricing and options.
    if c.quiet and not followed then return nil end
    if not followed then c.offer, c.notice = nil, nil end
    local held = followed and trimmed(stored, ctx.skill) or {}
    local function keyOf(spans)
        return sig .. "|" .. bagSig .. "|" .. ctx.skill .. "|" .. heldText(spans, ctx.target, mark, opts)
    end
    -- The walk shown: the bags split where they hold what the route would buy, else the bags whole.
    -- The walk with the bags whole (`eval`) is walked only where it is shown or something reads it,
    -- and each stands under its walk key: the same spans over the same inputs walk the same.
    local eval, kind, detail, shown, inst
    local function showFor(spans)
        local k = keyOf(spans)
        shown, inst = M.splitWalk(ctx, c, lib, spans, k)
        if shown == nil then
            eval, kind, detail = M.wholeOf(ctx, c, lib, spans, k)
            shown, inst = eval, instance
        end
    end
    c.shownInstance, c.emptyNow = nil, nil
    if followed and (#held > 0 or c.freshSig == sig) then showFor(held) end
    -- A quiet build walks the held route and nothing more: no fresh solve met or owed, no job,
    -- no offer re-priced, and no route held: its shadow reads the one record, the page's.
    if c.quiet then
        if shown == nil then return nil end
        c.walkKey = keyOf(held)
        return eval, (shownTotals(c, shown, M.spreadKey(c, inst, instance, c.walkKey), inst)), shown
    end
    local metNow, own = false, false
    if c.fresh ~= nil and c.freshSig == sig and (c.freshNew or not followed) then
        local spans, walked, mine
        if followed then
            -- Met against the held route with the bags whole; the split stands for it where that
            -- walk alone is refused.
            if eval == nil and shown ~= nil then eval, kind, detail = M.wholeOf(ctx, c, lib, held, keyOf(held)) end
            spans, walked, mine = meetFresh(ctx, c, lib, held, eval or shown, kind, detail, bagSig)
        else
            spans, walked, mine = adoptFresh(ctx, c, lib, bagSig)
        end
        if spans ~= nil then
            held, metNow, own = spans, true, mine == true
            -- The route now held walked with the bags whole, kept under its key; then the walk shown.
            if walked ~= shown then
                eval = walked
                c.whole, c.wholeKey, c.wholeWhy = walked or false, keyOf(held), {}
            end
            shown, inst = M.splitWalk(ctx, c, lib, held, keyOf(held))
            if shown == nil then shown, inst = eval, instance end
        end
    end
    -- A fresh solve is owed for inputs no solve has seen, or for a held route that cannot
    -- be followed; then the key names the bags and the skill too, so it is not the last one.
    local key = nil
    if c.freshSig ~= sig then
        key = sig
    elseif shown == nil then
        key = sig .. "|" .. bagSig .. "|" .. ctx.skill
    end
    local solving = key ~= nil and c.failed ~= key
    if solving then ensureJob(lib, ctx, key, sig, bagSig) end
    if shown == nil then return nil end
    hold(c, ctx.lineId, held, ctx.target, mark, opts)
    if c.freshSig == sig and not c.preview then M.keepGuesses(ctx, c, held, shown) end
    -- A standing offer, re-priced here too: it goes once it no longer saves past the margins.
    if c.offer and not metNow then
        if eval == nil then eval = M.wholeOf(ctx, c, lib, held, keyOf(held)) end
        local spans = trimmed(c.offer.steps, ctx.skill)
        local freshEval = lib.evaluate(instance, trimmed(spans, ctx.skill, ctx.target), true)
        local offer = eval ~= nil and type(freshEval) == "table" and offerOf(ctx, eval, freshEval) or nil
        if offer ~= nil then
            offer.steps, offer.fresh, offer.held, offer.target = spans, freshEval, held, ctx.target
            offer.pricing, offer.options = mark, opts
        end
        c.offer = offer
    end
    -- A replacement is said until the next point; one the page has not drawn yet, until it has.
    if c.notice and c.notice.kind == "replaced" and not c.notice.owed and c.notice.at ~= ctx.skill then
        c.notice = nil
    end
    c.walkKey = keyOf(held)
    -- A fresh solve's own full walk of the route now held is that route's spread here, unless
    -- the bags split: the walk shown is then another.
    if own and shown == eval then
        local t = c.fresh.totals
        c.spread = { key = c.walkKey, net = t.net, mean = t.mean, p90 = t.p90, shortfall = t.shortfall }
    end
    local spreadKey = M.spreadKey(c, inst, instance, c.walkKey)
    local totals, owed = shownTotals(c, shown, spreadKey, inst)
    -- The solve goes first: a walk for this route waits for what it answers.
    if not solving and owed then
        ensureWalk(lib, ctx, spreadKey, trimmed(held, ctx.skill, ctx.target), inst)
    elseif not solving then
        dropJob(ctx.lineId)
    end
    return eval, totals, shown
end

-- Whether every figure the cached route was built from reads the same in this paint
-- (false in the probe stands for "no figure").
local function sameFigures(c, memo)
    for item, buy in pairs(c.probe or {}) do
        if (figureCopper(quote(item, memo)) or false) ~= buy then return false end
    end
    return true
end

local function probeOf(ctx, eval)
    local probe = {}
    local any = false
    for item in pairs(eval and eval.items or {}) do
        probe[item] = figureCopper(ctx.figures[item]) or false
        any = true
    end
    if not any then
        for i = 1, math.min(8, #ctx.itemIds) do
            local item = ctx.itemIds[i]
            probe[item] = figureCopper(ctx.figures[item]) or false
        end
    end
    for _, info in pairs(ctx.info) do
        if info.learn and info.learn.figure then
            probe[info.learn.item] = info.learn.figure.copper
        end
        if info.station and info.station.figure then
            probe[info.station.item] = info.station.figure.copper
        end
    end
    for _, tool in pairs(ctx.tools or {}) do
        if tool then probe[tool.item] = figureCopper(tool.quote) or false end
    end
    for item, figure in pairs(ctx.rankBooks or {}) do probe[item] = figureCopper(figure or nil) or false end
    return probe
end

local function figuresUsable(memo)
    return ask(BBB.CraftQuotesUsable, BBB, memo) == true
end

-- The route with no figure: the spans held for this end, pricing and options walked with
-- every item free, for the counts. No route is held for another end, pricing or options,
-- and none can be solved without figures.
local function unpricedModel(ctx, c, lib)
    local stored = heldSpans(c, ctx.lineId)
    if c.heldEnd ~= ctx.target or c.heldPricing ~= ctx.pricing.mark
        or c.heldOptions ~= ctx.options.mark then
        return baseModel(ctx, "no_prices")
    end
    local held = trimmed(stored, ctx.skill)
    if #held == 0 then return baseModel(ctx, "no_prices") end
    ctx.priced = false
    ctx.instance = buildInstance(ctx)
    local eval = lib.evaluate(ctx.instance, trimmed(held, ctx.skill, ctx.target), true)
    if type(eval) ~= "table" then return baseModel(ctx, "no_prices") end
    c.display, c.paintHeld = displaySpans(held, ctx.skill, ctx.target, ctx.ceilings), c.heldText
    c.eval, c.walkKey, c.shown, c.shownInstance, c.emptyNow, ctx.kept = eval, nil, nil, nil, nil, nil
    local vm = routeModel(ctx, c, eval)
    vm.leftOut = { count = 0, items = {}, trainer = 0 }
    return vm
end

local function routeState(vm)
    for _, step in ipairs(vm.steps or {}) do
        if not step.gap then return "route" end
    end
    -- A gap the player's own choice left says so first, as the gap row does.
    local mine = type(vm.firstGap) == "table" and vm.firstGap.why == "left_out"
    if vm.leftOut and vm.leftOut.count > 0 and not mine then return "nothing_priced" end
    return "gap_only"
end

-- The notice the view is handed, the same table for as long as it says the same thing,
-- so a repaint never reads a standing replacement as a new one.
local function noticeOf(c)
    local notice = nil
    if c.offer and not c.offerHidden then
        notice = offerNotice(c.offer)
    elseif c.notice then
        notice = { kind = c.notice.kind, why = c.notice.why, item = c.notice.item,
            name = c.notice.name, skill = c.notice.skill }
    elseif M.leftoverShown(c) then
        notice = M.leftoverNotice(c.leftover)
    end
    if notice == nil then
        c.noticeVm, c.noticeSig = nil, nil
        return nil
    end
    local parts = { notice.kind, tostring(notice.why), tostring(notice.item), tostring(notice.name),
        tostring(notice.skill), tostring(notice.saves), tostring(notice.quicker),
        tostring(notice.changed), tostring(notice.units), tostring(notice.from), tostring(notice.to) }
    for _, step in ipairs(notice.preview or {}) do
        parts[#parts + 1] = step.from .. ":" .. step.to .. ":" .. tostring(step.name)
            .. ":" .. tostring(step.was)
    end
    local sig = concat(parts, "|")
    if c.noticeVm ~= nil and c.noticeSig == sig then return c.noticeVm end
    c.noticeVm, c.noticeSig = notice, sig
    return notice
end

-- What the solve's tidy pass gave up for fewer steps, while the held route is that
-- solve's own route: `{ steps, cost }`, or nil.
local function tidiedOf(c)
    local t = c.fresh and c.fresh.tidied
    if type(t) ~= "table" or type(t.steps) ~= "number" or type(t.cost) ~= "number"
        or t.steps < 1 then
        return nil
    end
    if heldText(c.held or {}, c.heldEnd, c.heldPricing, c.heldOptions)
        ~= heldText(trimmed(spansOf(c.fresh), c.heldSkill or 0), c.fresh.target, c.freshPricing,
            c.freshOptions) then
        return nil
    end
    return { steps = t.steps, cost = t.cost }
end

-- ── The route's cost moved, and an offer declined ────────────────────────────

-- The route's headline against the one the page last showed before it was left, while the
-- route, the skill, the bags, the rank trained and the recipes known all stand and the
-- figure is settled: `{ diff, was }` past both of the offer's margins, else nil. Anything
-- else makes this figure the one the next paint is measured against.
function M.movedOf(c, ctx, vm, eval)
    local now = type(vm.totals) == "table" and vm.totals.expected or nil
    if vm.state ~= "route" or not vm.figures or type(now) ~= "number" or c.walkKey == nil then
        return nil
    end
    local inst = c.shownInstance or ctx.instance
    local _, owed = shownTotals(c, eval, M.spreadKey(c, inst, ctx.instance, c.walkKey), inst)
    if owed then return nil end
    local known = 0
    for _ in pairs(ctx.known or {}) do known = known + 1 end
    local key = (c.walkKey:match("^[^|]*|(.*)$") or "") .. "|" .. ctx.maxRank .. "|" .. known
    c.cost = { key = key, expected = now }
    local ref = c.costRef
    if ref == nil or ref.key ~= key then
        c.costRef, c.moved = c.cost, nil
        return nil
    end
    local diff = now - ref.expected
    local size = diff < 0 and -diff or diff
    local base = ref.expected < 0 and -ref.expected or ref.expected
    if size < OFFER_FLOOR or size < OFFER_SHARE * base then
        c.moved = nil
        return nil
    end
    if c.moved == nil or c.moved.diff ~= diff or c.moved.was ~= ref.expected then
        c.moved = { diff = diff, was = ref.expected }
    end
    return c.moved
end

-- What an offer's verdict read of one item, and of one recipe's fees: compared as text.
function M.priceMark(ctx, item)
    local it = ctx.instance.items[item]
    return it ~= nil and (tostring(it.buy) .. ":" .. tostring(it.own)) or false
end

function M.feeMark(info)
    return { state = info.state, fee = tostring(info.fee) .. ":" .. tostring(info.station and info.station.fee) }
end

-- An offer as the player declined it: the two routes as they stood and what every item and
-- fee they read was priced at.
function M.declineOf(ctx, offer, heldWalk)
    local d = { target = ctx.target, pricing = ctx.pricing.mark, options = ctx.options.mark,
        held = copySpans(offer.held), steps = copySpans(offer.steps), items = {}, fees = {} }
    for _, walk in ipairs({ heldWalk or {}, offer.fresh or {} }) do
        for item in pairs(walk.items or {}) do d.items[item] = M.priceMark(ctx, item) end
    end
    for _, list in ipairs({ d.held, d.steps }) do
        for _, span in ipairs(list) do
            local info = ctx.info[span.recipe]
            d.fees[span.recipe] = info ~= nil and M.feeMark(info) or false
        end
    end
    return d
end

-- Whether the spans `now` are `was` trimmed to a later skill: the same spans from the end
-- back, the first of them perhaps begun.
function M.trimOf(now, was)
    now, was = now or {}, was or {}
    local off = #was - #now
    if off < 0 then return false end
    for i, span in ipairs(now) do
        local w = was[i + off]
        if span.recipe ~= w.recipe or span.to ~= w.to or span.from < w.from then return false end
    end
    return true
end

-- Whether the declined offer `d` still stands for `offer` over the held walk `heldWalk`: the
-- same end, pricing and options, both routes only trimmed by points gained, and every figure
-- the routes still read the same as declined. A fee of a recipe learned since is the route
-- followed, not a price; what a span passed since read is no longer behind the offer.
function M.stillDeclined(ctx, d, offer, heldWalk)
    if d.target ~= ctx.target or d.pricing ~= ctx.pricing.mark or d.options ~= ctx.options.mark then
        return false
    end
    if not (M.trimOf(offer.held, d.held) and M.trimOf(offer.steps, d.steps)) then return false end
    for _, walk in ipairs({ heldWalk or {}, offer.fresh or {} }) do
        for item in pairs(walk.items or {}) do
            local was = d.items[item]
            if was ~= nil and M.priceMark(ctx, item) ~= was then return false end
        end
    end
    for _, list in ipairs({ offer.held or {}, offer.steps or {} }) do
        for _, span in ipairs(list) do
            local was, info = d.fees[span.recipe], ctx.info[span.recipe]
            if was ~= nil and (info == nil) ~= (was == false) then return false end
            if was and info ~= nil and info.state == was.state and M.feeMark(info).fee ~= was.fee then
                return false
            end
        end
    end
    return true
end

-- The standing offer at this paint: what a decline would keep, and whether one already
-- keeps it off the page (a decline that no longer stands is forgotten).
function M.offerSeen(ctx, c, eval)
    c.offerHidden, c.offerAt = false, nil
    if c.offer == nil then return end
    c.offerAt = { ctx = ctx, held = eval }
    if c.declined == nil then return end
    c.offerHidden = M.stillDeclined(ctx, c.declined, c.offer, eval)
    if not c.offerHidden then c.declined = nil end
end

-- ── Why the route chose as it did: one span of it forced ─────────────────────
-- Three asks, each one quick walk of the held route with one span forced (`M.forced`): the
-- selected step's runner-up over its whole step, for the whole route's difference and why;
-- a holding the route draws none of put first through a recipe the character knows that
-- still gives points (a leftover, offered past the offer's margins); and the largest such
-- holding over the points it covers through the recipe that would use it best. Each walk is
-- a job of its own in the turns a solve takes, after the line's solve and full walk, never
-- in a paint, in combat or while the tab is hidden; it lands on the line's cache under the
-- held walk's key and marks the routes dirty, so the next paint reads it and asks the next.

-- A holding the route leaves alone is said only where it covers this many points.
M.UNUSED_POINTS = 5

-- The spans with [from, to) given to `recipe`, neighbours of one recipe joined.
function M.forced(spans, from, to, recipe)
    local pieces = { { recipe = recipe, from = from, to = to } }
    for _, span in ipairs(spans) do
        if span.to <= from or span.from >= to then
            pieces[#pieces + 1] = { recipe = span.recipe, from = span.from, to = span.to }
        else
            if span.from < from then pieces[#pieces + 1] = { recipe = span.recipe, from = span.from, to = from } end
            if span.to > to then pieces[#pieces + 1] = { recipe = span.recipe, from = to, to = span.to } end
        end
    end
    sort(pieces, function(a, b) return a.from < b.from end)
    local out = {}
    for _, piece in ipairs(pieces) do
        local last = out[#out]
        if last ~= nil and last.recipe == piece.recipe and last.to == piece.from then
            last.to = piece.to
        else
            out[#out + 1] = piece
        end
    end
    return out
end

function M.barredAt(rec, s)
    for _, bar in ipairs(rec.bars or {}) do
        if s >= bar[1] and s < bar[2] then return true end
    end
    return false
end

-- The points from `from` that `units` of an item cover where `rec` takes `qty` of it a craft,
-- at the expected crafts a point, up to its grey, a point barred to it and the route's end;
-- and those crafts.
function M.covers(rec, qty, units, from, target)
    local crafts, budget, s = 0, units / qty, from
    local stop = rec.grey < target and rec.grey or target
    while s < stop and not M.barredAt(rec, s) do
        local p = chanceOf(s, rec)
        if p <= 0 or crafts + 1 / p > budget + EPS then break end
        crafts = crafts + 1 / p
        s = s + 1
    end
    return s - from, crafts
end

-- What a point of `rec` costs over `points` points of `crafts` crafts at the instance's
-- figures (a held unit at what using it gives up), less what a vendor pays for what it makes,
-- with its fee; nil where a reagent has no figure.
function M.perPoint(items, rec, points, crafts)
    local craft = 0
    for _, g in ipairs(rec.reagents) do
        local it = items[g.item]
        local unit = it ~= nil and ((it.have > 0 and it.own) or it.buy) or nil
        if unit == nil then return nil end
        craft = craft + g.qty * unit
    end
    local out = rec.output and items[rec.output.item]
    if out ~= nil then craft = craft - rec.output.qty * (out.sell or 0) end
    return (crafts * craft + (rec.fee or 0)) / points
end

function M.drawn(walk, item)
    local st = walk.items and walk.items[item]
    return st ~= nil and (tonumber(st.consumed) or 0) > EPS
end

-- The walk step a runner-up would serve, and that step's own crafts with what it makes first.
function M.runnerSpan(runner, es)
    local crafts = tonumber(es.crafts) or 0
    for _, mk in ipairs(es.makes or {}) do crafts = crafts + (tonumber(mk.crafts) or 0) end
    runner.from, runner.to, runner.stepCrafts = es.from, es.to, crafts
end

function M.runnerId(runner)
    return "r:" .. runner.from .. ":" .. runner.to .. ":" .. runner.recipe
end

-- A holding the walk draws none of, put first through a recipe the character knows that gives
-- points at the skill, for as many points as it covers: the recipe whose points cost least.
function M.leftoverWant(ctx, walk, held)
    local items, skill, best = ctx.instance.items, ctx.skill, nil
    for _, rec in ipairs(ctx.instance.recipes) do
        if rec.state == "known" and chanceOf(skill, rec) > 0 then
            for _, g in ipairs(rec.reagents) do
                local it = items[g.item]
                if it ~= nil and it.have > 0 and not M.drawn(walk, g.item) then
                    local points, crafts = M.covers(rec, g.qty, it.have, skill, ctx.target)
                    local cost = points > 0 and M.perPoint(items, rec, points, crafts) or nil
                    if cost ~= nil and (best == nil or cost < best.cost
                        or (cost == best.cost and rec.id < best.recipe)) then
                        best = { cost = cost, item = g.item, units = it.have, recipe = rec.id,
                            from = skill, to = skill + points }
                    end
                end
            end
        end
    end
    if best == nil then return nil end
    best.id = "l:" .. best.item .. ":" .. best.recipe .. ":" .. best.from .. ":" .. best.to
    best.spans = M.forced(held, best.from, best.to, best.recipe)
    return best
end

-- The largest holding the walk draws none of (by what using it gives up, then by count, then
-- by id) that a recipe giving points on the route covers M.UNUSED_POINTS points of or more,
-- from where that recipe first gives one: through the recipe whose points cost least, over the
-- points it covers. `skip`: the item a leftover offer names.
function M.unusedWant(ctx, walk, held, skip)
    local items, skill, target, found = ctx.instance.items, ctx.skill, ctx.target, {}
    for _, rec in ipairs(ctx.instance.recipes) do
        local from = rec.from > skill and rec.from or skill
        if not M.outside[rec.state] and from < target and chanceOf(from, rec) > 0 then
            for _, g in ipairs(rec.reagents) do
                local it = items[g.item]
                if it ~= nil and it.have > 0 and g.item ~= skip and not M.drawn(walk, g.item) then
                    local points, crafts = M.covers(rec, g.qty, it.have, from, target)
                    local cost = points >= M.UNUSED_POINTS and M.perPoint(items, rec, points, crafts) or nil
                    local f = found[g.item]
                    if cost ~= nil and (f == nil or cost < f.cost or (cost == f.cost and rec.id < f.recipe)) then
                        found[g.item] = { cost = cost, item = g.item, units = it.have, recipe = rec.id,
                            from = from, to = from + points, worth = it.have * (tonumber(it.own) or 0) }
                    end
                end
            end
        end
    end
    local best = nil
    for _, f in pairs(found) do
        if best == nil or f.worth > best.worth or (f.worth == best.worth
            and (f.units > best.units or (f.units == best.units and f.item < best.item))) then
            best = f
        end
    end
    if best == nil then return nil end
    best.id = "u:" .. best.item .. ":" .. best.recipe .. ":" .. best.from .. ":" .. best.to
    best.spans = M.forced(held, best.from, best.to, best.recipe)
    return best
end

-- What the line owes a walk for, in order: the selected step's runner-up, the leftover, the
-- holding left alone. Kept while the paint's route and the selection stand.
function M.wantsOf(c)
    local at, kept = c.probeAt, c.wants
    if kept ~= nil and kept.at == at and kept.selected == c.selected then return kept.list end
    local list = {}
    for _, step in ipairs(at.steps or {}) do
        local r = step.key == c.selected and step.runnerUp or nil
        if type(r) == "table" and r.from ~= nil then
            list[#list + 1] = { id = M.runnerId(r), spans = M.forced(at.held, r.from, r.to, r.recipe) }
        end
    end
    list[#list + 1] = at.left
    list[#list + 1] = at.unused
    c.wants = { at = at, selected = c.selected, list = list }
    return list
end

-- The line's next walk owed, put in the place of another line's walk or another walk of a
-- forced span; a solve, and this line's own full walk, go first.
function M.schedule(c)
    local at = c.probeAt
    if at == nil then return end
    local line, job = at.ctx.lineId, S.job
    -- Another profession's solve goes first only while something still waits for it.
    if job ~= nil and job.kind ~= "probe"
        and (job.line == line or (job.kind == "solve" and M.wanted(job.line))) then
        return
    end
    local want = nil
    for _, w in ipairs(M.wantsOf(c)) do
        if want == nil and c.probed[w.id] == nil then want = w end
    end
    if want == nil then
        if job ~= nil and job.kind == "probe" and job.line == line then S.job = nil end
        return
    end
    if job ~= nil and job.kind == "probe" and job.id == want.id and job.walkKey == c.walkKey then return end
    local lib = solver()
    if lib == nil then return end
    local probe = { kind = "probe", line = line, id = want.id, walkKey = c.walkKey, ctx = at.ctx,
        work = 0, turns = 0 }
    local inst = jobInstance(probe, at.ctx.instance)
    -- The walk with the bags whole it is measured against, where no paint has walked it.
    local base = c.wholeKey ~= c.walkKey
    probe.co = coroutine.create(function()
        probe.route = lib.evaluate(inst, want.spans, true)
        if base then probe.base, probe.baseWalked = lib.evaluate(inst, at.held, true), true end
    end)
    S.job = probe
end

-- A walk of a forced span ended: its totals under the id it was asked for, or false where it
-- was refused, while the held walk's key still stands.
function M.landProbe(job, ok)
    local c = cacheOf(job.line)
    if job.baseWalked and c.walkKey == job.walkKey and c.wholeKey ~= job.walkKey then
        c.whole, c.wholeKey, c.wholeWhy = ok and type(job.base) == "table" and job.base or false, job.walkKey, {}
    end
    local done = c.probed
    if done == nil or done.key ~= job.walkKey then return false end
    local route = ok and type(job.route) == "table" and type(job.route.totals) == "table" and job.route or nil
    local t = route and route.totals
    done[job.id] = route and { route = route, net = t.net, spend = t.spend, fees = t.fees,
        recoup = t.recoup, crafts = t.crafts, objective = objectiveOf(t),
        seconds = M.walkSeconds(job.ctx, route) } or false
    markDirty("probed", job.line)
    return false
end

-- The runner-up's walk against the held one: the whole route's difference and one reason.
-- Dearer: the part of the difference that is largest (its materials, what a vendor pays back,
-- a fee or recipe to buy). Otherwise more crafts than the step takes (both counts), else
-- longer casting.
function M.exactOf(ctx, walk, got, runner)
    local h = walk.totals
    local exact = { diff = got.net - h.net }
    if exact.diff > 0 then
        local top = 0
        for _, part in ipairs({ { "materials", got.spend - h.spend }, { "back", h.recoup - got.recoup },
            { "fee", got.fees - h.fees } }) do
            if part[2] > top then exact.why, top = part[1], part[2] end
        end
        return exact
    end
    local own = tonumber(runner.stepCrafts) or 0
    local alt = roundHalf(own + (tonumber(got.crafts) or 0) - (tonumber(h.crafts) or 0))
    if alt > roundHalf(own) then
        exact.why, exact.crafts, exact.against = "crafts", alt, roundHalf(own)
    elseif got.seconds > M.walkSeconds(ctx, walk) then
        exact.why = "slower"
    end
    return exact
end

-- A leftover put first, offered where it saves past both of the offer's margins and the route
-- minimises less with it; hidden while the player's dismissal of it stands.
function M.leftoverOf(ctx, c, walk, want, got)
    local h = walk.totals
    local saving = h.net - got.net
    local base = h.net < 0 and -h.net or h.net
    if saving < OFFER_FLOOR or saving < OFFER_SHARE * base or got.objective >= objectiveOf(h) then
        return nil
    end
    local left = { item = want.item, units = want.units, recipe = want.recipe, from = want.from,
        to = want.to, saving = saving, steps = want.spans, held = c.probeAt.held, fresh = got.route,
        target = ctx.target, pricing = ctx.pricing.mark, options = ctx.options.mark }
    local d = c.leftDeclined
    if d ~= nil then
        if M.leftoverStill(ctx, d, left, walk) then left.hidden = true else c.leftDeclined = nil end
    end
    return left
end

-- Whether a dismissed leftover still stands: the same holding and recipe, end, pricing and
-- options, and every figure either walk reads as when it was dismissed.
function M.leftoverStill(ctx, d, left, walk)
    if d.left ~= left.item .. ":" .. left.recipe or d.target ~= ctx.target
        or d.pricing ~= ctx.pricing.mark or d.options ~= ctx.options.mark then
        return false
    end
    for _, w in ipairs({ walk, left.fresh or {} }) do
        for item in pairs(w.items or {}) do
            local was = d.items[item]
            if was ~= nil and M.priceMark(ctx, item) ~= was then return false end
        end
    end
    return true
end

function M.leftoverShown(c)
    local left = c.leftover
    if left == nil or left.hidden then return nil end
    return left
end

function M.leftoverNotice(left)
    return { kind = "leftover", item = left.item, units = left.units, recipe = left.recipe,
        name = spellName(left.recipe), output = left.output, saves = left.saving,
        from = left.from, to = left.to }
end

-- The holding left alone, forced: what the route would cost more (or less, and how much longer
-- it would cast) with it; nothing where the walk costs the same.
function M.unusedOf(ctx, walk, want, got)
    local diff = got.net - walk.totals.net
    if diff == 0 then return nil end
    local info = ctx.info[want.recipe]
    local r = info and info.book
    local out = { item = want.item, units = want.units, recipe = want.recipe,
        name = spellName(want.recipe), output = r and r.output and (r.output.item or r.output[1]) or nil,
        diff = diff }
    local longer = got.seconds - M.walkSeconds(ctx, walk)
    if diff < 0 and longer > 0 then out.seconds = longer end
    return out
end

-- The walks of forced spans for this paint's route: what landed set on the view model (each
-- runner-up's `exact`, `vm.unused`) and the leftover on the cache, the figures they read under
-- the stamp, and the next walk owed asked. Nothing is walked here. Which holding the route leaves
-- alone is read from the walk shown (`shown`); each forced walk is measured against the walk with
-- the bags whole, which its own turn walks where no paint has (M.schedule).
function M.probeModel(ctx, c, vm, shown)
    if vm.state ~= "route" or not vm.figures or c.walkKey == nil then return end
    if c.probed == nil or c.probed.key ~= c.walkKey then c.probed = { key = c.walkKey } end
    local done, held = c.probed, trimmed(c.held or {}, ctx.skill, ctx.target)
    local walk = c.wholeKey == c.walkKey and c.whole or nil
    local at = { ctx = ctx, walk = walk, held = held, steps = vm.steps }
    c.probeAt = at
    for _, step in ipairs(vm.steps or {}) do
        local runner = step.runnerUp
        local got = type(runner) == "table" and runner.from ~= nil and done[M.runnerId(runner)] or nil
        if got and walk then runner.exact = M.exactOf(ctx, walk, got, runner) end
    end
    local read = {}
    at.left = M.leftoverWant(ctx, shown, held)
    local got = at.left and done[at.left.id]
    if got and walk then
        c.leftover = M.leftoverOf(ctx, c, walk, at.left, got)
        if c.leftover ~= nil then
            local info = ctx.info[c.leftover.recipe]
            local r = info and info.book
            c.leftover.output = r and r.output and (r.output.item or r.output[1]) or nil
            read[#read + 1] = c.leftover.recipe
        end
    end
    if at.left == nil or got ~= nil then
        at.unused = M.unusedWant(ctx, shown, held, c.leftover and c.leftover.item)
        local un = at.unused and done[at.unused.id]
        if un and walk then
            vm.unused = M.unusedOf(ctx, walk, at.unused, un)
            if vm.unused ~= nil then read[#read + 1] = vm.unused.recipe end
        end
    end
    local figures = { vm.oldest }
    for _, spell in ipairs(read) do
        local info = ctx.info[spell]
        for _, g in ipairs(info and info.book.reagents or {}) do
            figures[#figures + 1] = ctx.figures[g.item or g[1]]
        end
    end
    if #read > 0 then vm.oldest = oldestOf(figures) end
    M.schedule(c)
end

local function buildModel(ctx, c, lib)
    ctx.priced = true
    c.probeAt, c.leftover = nil, nil
    ctx.ceilings = ceilingsOf(ctx.skill, ctx.target, ctx.maxRank)
    ctx.instance = buildInstance(ctx)
    if not figuresUsable(ctx.memo) then
        if c.quiet then return nil end
        dropJob(ctx.lineId)
        local vm = unpricedModel(ctx, c, lib)
        c.probe, c.usable = probeOf(ctx, c.eval), false
        return vm
    end
    local eval, totals, shown = solveOrReprice(ctx, c, lib)
    c.leftOut = c.fresh and leftOutOf(ctx, c.fresh) or nil
    if shown == nil then
        if c.quiet then return nil end
        -- Also where this end's solve failed and none runs: no other state's words are true
        -- of it, and the next change of what it reads solves again.
        local vm = baseModel(ctx, "solving")
        vm.solving = progressOf(ctx.lineId)
        c.probe, c.usable = probeOf(ctx, nil), true
        return vm
    end
    -- The walk with the bags whole, walked here only where a reader asks for it.
    local function wholeWalk()
        return eval or M.wholeOf(ctx, c, lib, c.held, c.walkKey)
    end
    if not c.quiet then M.offerSeen(ctx, c, c.offer ~= nil and wholeWalk() or nil) end
    ctx.unpriced, ctx.mine = c.leftOut and c.leftOut.bands or nil, c.leftOut and c.leftOut.mine or nil
    ctx.gated = c.leftOut and c.leftOut.gated or nil
    c.heldSkill = ctx.skill
    -- A cooldown cast is spent where the walk the page shows no longer casts it.
    M.spendCasts(c, ctx, function() return shown end)
    -- A quiet build's route held is the page's, which may start below the skill.
    c.display = displaySpans(trimmed(c.held, ctx.skill), ctx.skill, ctx.target, ctx.ceilings)
    c.paintHeld = c.heldText
    c.eval, c.shown = shown, shown
    local vm = routeModel(ctx, c, shown, totals)
    vm.solving = progressOf(ctx.lineId)
    local out = c.leftOut or {}
    vm.leftOut = { count = out.count or 0, items = out.items or {}, trainer = out.trainer or 0 }
    vm.state = routeState(vm)
    -- What the page says beside the route (a moved cost, an offer or a notice, the runner-up
    -- walks, the pace's comparison, each row's other figure) is the page's alone: a quiet build
    -- makes none of it, and answers only a route with a step to craft.
    if c.quiet then
        if vm.state ~= "route" then return nil end
        vm.shop = M.shopOf(ctx, c, vm)
        return vm
    end
    vm.moved = M.movedOf(c, ctx, vm, shown)
    if vm.state ~= "route" then
        vm.steps, vm.totals, vm.materials = nil, nil, nil
    end
    M.probeModel(ctx, c, vm, shown)
    vm.notice = noticeOf(c)
    if vm.state == "route" then
        vm.tidied = tidiedOf(c)
        M.paceModel(ctx, c, lib, vm)
    end
    local m = vm.materials
    if m ~= nil then M.alternate(ctx, m.rows) end
    vm.shop = M.shopOf(ctx, c, vm)
    c.probe, c.usable = probeOf(ctx, shown), true
    return vm
end

local function queueQty(recipe)
    return tonumber((ask(BBB.CraftQueueQty, BBB, "s:" .. recipe))) or 0
end

--- The quote memo the route is painted under: the player's own pricing, market value for
--- every item unless they chose min buyout, and every item's own word.
function BBB:LevelingQuoteMemo()
    local all, _, items = ask(self.LevelingBasis, self)
    local basisFor = nil
    for item, basis in pairs(type(items) == "table" and items or {}) do
        basisFor = basisFor or {}
        basisFor[item] = basis
    end
    return ask(self.CraftQuoteMemo, self, all ~= "buyout" and "market" or nil, basisFor) or {}
end

--- Price every item by `all` from one profession's page: the items its book reads drop
--- their own words, and every other item keeps its own. Answers whether it was written;
--- false for a line the book does not have.
function BBB:LevelingSetLineBasis(lineId, all)
    local line = bookLine(lineId)
    if line == nil then return false end
    return ask(self.LevelingSetBasis, self, all, M.readsOf(line)) == true
end

--- The route model for one profession (`line` a book skill line id), built from this
--- paint's quote memo (`BBB:LevelingQuoteMemo()` where none is given), whose pricing it
--- reads, and bag walk: see the view design's vm. nil for a line the book or this
--- character does not have. A fresh solve starts only when what it reads changed, and runs
--- in turns while the tab shows this profession; until a first one ends the model's state
--- is "solving" with `solving = { done, total, combat, recipes }` (no `solving` where that
--- solve failed and none runs).
function BBB:LevelingViewModel(lineId, memo, carried)
    return (M.viewModel(self, lineId, memo, carried))
end

-- LevelingViewModel's build; with `quiet` the step banner's (BBB:LevelingBannerRefresh), into a
-- shadow of the line's cache (M.shadowOf), with no cached model answered, no job armed and
-- the tab's profession left as it stood. Answers the model and the cache it stands on.
function M.viewModel(self, lineId, memo, carried, quiet)
    local line = bookLine(lineId)
    if line == nil then return nil end
    local skill, maxRank = self:LevelingSkill(lineId)
    -- A profession not learned yet, asked through LevelingPreviewModel: from its first point,
    -- trained to its first rank.
    local preview = (not quiet and skill == nil and M.previewing == lineId) or nil
    if preview then skill, maxRank = 1, math.min(RANK_STEP, line.cap) end
    skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
    if skill == nil or maxRank == nil then return nil end
    local lib = solver()
    -- The route's end: the player's own target while it lies above the skill, else the
    -- rank trained.
    local targetDefault = defaultEnd(skill, maxRank, line.cap)
    local target = whole(tonumber((ask(BBB.LevelingTarget, BBB, lineId))), 1, line.cap)
    if preview then target = M.previewEnd(lineId, line) end
    if target == nil or target <= skill then target = targetDefault end
    if type(memo) ~= "table" then memo = self:LevelingQuoteMemo() end
    local ctx = { lineId = lineId, line = line, skill = skill, maxRank = maxRank,
        lineName = lineNameOf(lineId), target = target, targetDefault = targetDefault,
        pricing = M.pricingOf(memo, line), options = M.optionsOf(lineId), preview = preview }
    if skill >= line.cap then return baseModel(ctx, "at_cap") end
    if ctx.lineName == nil or not (preview or linesRead(ctx.lineName)) then
        return baseModel(ctx, "unread")
    end
    if lib == nil then return nil end
    if type(carried) ~= "table" then carried = ask(BBB.CraftCarried, BBB) or { byId = {} } end
    local c
    if quiet then
        c = M.shadowOf(lineId)
    else
        c = M.cacheFor(lineId, preview)
        S.line = lineId
    end
    c.memoBasis, c.memoFor = memo.basis, memo.basisFor
    if not quiet and c.vm ~= nil and c.gen == generation and c.skill == skill
        and c.target == target and c.pricing == ctx.pricing.mark and c.options == ctx.options.mark
        and c.maxRank == maxRank and c.lineName == ctx.lineName
        and c.knownCount == knownCount(ctx.lineName)
        and c.otherKnown == M.otherKnownMark(ctx.lineName) then
        local same = sameFigures(c, memo)
        if same and figuresUsable(memo) == c.usable then
            M.schedule(c)
            arm()
            progressInto(c.vm, lineId)
            M.builds = M.builds + 1
            c.built = M.builds
            return c.vm, c
        end
    end
    ctx.memo, ctx.carried = memo, carried
    local known, count = knownSpells(ctx.lineName)
    if preview then known = {} end
    ctx.known = known
    local check = ask(BBB.LevelingColourCheck, BBB, lineId)
    ctx.mismatched = type(check) == "table" and type(check.mismatched) == "table"
        and check.mismatched or {}
    ctx.level = characterLevel()
    local vm = buildModel(ctx, c, lib)
    if vm == nil then return nil end
    if not quiet then arm() end
    progressInto(vm, lineId)
    c.vm, c.gen, c.skill, c.maxRank, c.lineName = vm, generation, skill, maxRank, ctx.lineName
    c.knownCount, c.target, c.pricing, c.options = count, target, ctx.pricing.mark, ctx.options.mark
    c.otherKnown, c.bagAt = M.otherKnownMark(ctx.lineName), M.bagMark or 0
    c.ctx = { lineId = lineId, lineName = ctx.lineName, skill = skill, maxRank = maxRank,
        cap = line.cap, target = target }
    M.builds = M.builds + 1
    c.built = M.builds
    return vm, c
end

--- Every book profession this character has, the open profession window's first, then by
--- name: `{ line, name, skill, maxRank, cap }`.
function BBB:LevelingProfessions()
    local out = {}
    local ids = ask(BBB.LevelingBookLines, BBB)
    local open = ask(BBB.CraftOpenLine, BBB)
    for _, lineId in ipairs(type(ids) == "table" and ids or {}) do
        local line = bookLine(lineId)
        local skill, maxRank = ask(BBB.LevelingSkill, BBB, lineId)
        skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
        if line ~= nil and skill ~= nil and maxRank ~= nil then
            out[#out + 1] = { line = lineId, name = lineNameOf(lineId), skill = skill,
                maxRank = maxRank, cap = line.cap }
        end
    end
    sort(out, function(a, b)
        local aOpen, bOpen = open ~= nil and a.name == open, open ~= nil and b.name == open
        if aOpen ~= bOpen then return aOpen end
        local an, bn = a.name or "", b.name or ""
        if an ~= bn then return an < bn end
        return a.line < b.line
    end)
    return out
end

-- The spells this character knows in `line` for the learn lists: the stored index first,
-- then `opts.witness`'s yes for a spell the index does not name, which never takes one
-- away. The witness counts only where it tells recipes apart (some no) and, for a line whose
-- index was never read, vouches for a recipe the profession teaches with itself. nil where
-- the index was never read and the witness does not count.
function M.learnKnown(line, lineName, opts)
    local read = linesRead(lineName)
    local known = read and (knownSpells(lineName)) or {}
    local witness = type(opts) == "table" and callable(opts.witness) and opts.witness or nil
    if witness == nil then return read and known or nil end
    local said, denied, vouched = {}, false, false
    for _, r in ipairs(line.recipes) do
        if not known[r.spell] then
            if witness(r.spell) == true then
                said[#said + 1] = r.spell
                if r.auto then vouched = true end
            else
                denied = true
            end
        end
    end
    if not denied or not (read or vouched) then return read and known or nil end
    for _, spell in ipairs(said) do known[spell] = true end
    return known
end

-- One recipe of the whole book (LevelingLearnable's `all`): its state, "known" for one
-- learned with the profession, and where the state names none the book's own learn skill
-- and teaching item.
function M.bookEntry(ctx, r)
    local state, from, _, learn = "known", nil, nil, nil
    if not r.auto then state, from, _, learn = learnState(ctx, r) end
    local scroll = type(r.scroll) == "table" and r.scroll or nil
    if state == "known" or from == nil then
        local guess = scroll and scroll.skill or r.minSkill or r.yellow
        from = guess > 1 and guess or 1
    end
    if learn == nil and state ~= "known" and scroll ~= nil then
        learn = { kind = "scroll", item = scroll.item, bop = scroll.bop == true,
            rep = scroll.rep == true, level = scroll.level,
            held = haveOf(scroll.item, ctx.carried) > 0 or nil }
    end
    return { spell = r.spell, recipe = r, state = state, from = from, learn = learn }
end

-- ── Professions not learned yet, and every profession side by side ─────────

-- Whether a line is a profession a trainer starts at its first point: one it teaches a recipe
-- with that serves inside the first rank. A gathering line teaches none, a class's skill
-- none so low.
function M.startsAtOne(line)
    for _, r in ipairs(line.recipes) do
        if r.auto and (r.minSkill or r.yellow) <= RANK_STEP then return true end
    end
    return false
end

--- The book's professions this character has not learned and a trainer starts at their
--- first point, by name: `{ line, name, cap }`. Each can be planned as a preview
--- (`BBB:LevelingPreviewModel`).
function BBB:LevelingOtherProfessions()
    local out = {}
    local ids = ask(BBB.LevelingBookLines, BBB)
    for _, lineId in ipairs(type(ids) == "table" and ids or {}) do
        local line = bookLine(lineId)
        local name = line ~= nil and M.startsAtOne(line) and lineNameOf(lineId) or nil
        if name ~= nil and ask(BBB.LevelingSkill, BBB, lineId) == nil then
            out[#out + 1] = { line = lineId, name = name, cap = line.cap }
        end
    end
    sort(out, function(a, b)
        if a.name ~= b.name then return a.name < b.name end
        return a.line < b.line
    end)
    return out
end

-- A preview's own end, the player's last choice, kept in the line's route options; nothing
-- else of a preview is stored.
ask(BBB.LevelingRegisterRouteOption, BBB, "previewEnd",
    { kind = "count", min = 0, max = SKILL_MAX, default = 0, solves = false })

function M.previewEnd(lineId, line)
    local value = tonumber((ask(BBB.LevelingRouteOption, BBB, lineId, "previewEnd")))
    return whole(value, 2, line.cap)
end

-- The line's cache, started again when it held the other kind: a preview's route lives in the
-- session alone and starts with none, a learned line's reads the store.
function M.cacheFor(lineId, preview)
    local c = caches[lineId]
    if c ~= nil and (c.preview == true) ~= (preview == true) then
        dropJob(lineId)
        c = nil
        M.quiet[lineId], M.quietFailed[lineId] = nil, nil
    end
    if c == nil then
        c = { preview = preview or nil, held = preview and {} or nil }
        caches[lineId] = c
    end
    return c
end

--- The route of a profession this character has not learned (`line` a book skill line id),
--- as LevelingViewModel answers one it has, with `preview` true: from skill 1, trained to
--- its first rank, to the end the player chose for the preview or that rank; no recipe
--- known and no trainer's listing read, so every recipe the route learns at a trainer is a
--- guess, one learned with the profession guessed at 1. Its route is held for the session
--- alone. nil for a line LevelingOtherProfessions does not offer.
function BBB:LevelingPreviewModel(lineId, memo, carried)
    local line = bookLine(lineId)
    if line == nil or not M.startsAtOne(line) or ask(self.LevelingSkill, self, lineId) ~= nil then
        return nil
    end
    M.previewing = lineId
    local ok, vm = pcall(self.LevelingViewModel, self, lineId, memo, carried)
    M.previewing = nil
    if not ok or type(vm) ~= "table" then return nil end
    vm.preview = true
    return vm
end

--- Set the end of a preview's route (`nil` for its first rank). Answers whether it was
--- written; false for a line the book does not have or this character has learned.
function BBB:LevelingSetPreviewEnd(lineId, value)
    local line = bookLine(lineId)
    if line == nil or ask(self.LevelingSkill, self, lineId) ~= nil then return false end
    local n = 0
    if value ~= nil then
        n = whole(tonumber(value), 2, line.cap)
        if n == nil then return false end
        if n == defaultEnd(1, math.min(RANK_STEP, line.cap), line.cap) then n = 0 end
    end
    return ask(BBB.LevelingSetRouteOption, BBB, lineId, "previewEnd", n) == true
end

-- What the overview's turns hold: each line's row as last priced, and whether a turn waits.
M.over = { rows = {}, armed = false }

--- The token the Leveling tab's on-screen probe answers while it shows the overview.
BBB.LEVELING_OVERVIEW = "overview"

-- The end a learned line's route runs to, as LevelingViewModel takes it.
function M.endOf(lineId, line, skill, maxRank)
    local target = whole(tonumber((ask(BBB.LevelingTarget, BBB, lineId))), 1, line.cap)
    if target == nil or target <= skill then target = defaultEnd(skill, maxRank, line.cap) end
    return target
end

-- What an overview row is priced under (its rank, end, pricing and options: `shape`), and
-- with the skill, the recipes known and every change heard since, when it is owed again.
function M.overviewKeys(prof, line, memo)
    local target = M.endOf(prof.line, line, prof.skill, prof.maxRank)
    local mark = ask(BBB.LevelingRouteOptionsMark, BBB, prof.line)
    local shape = prof.maxRank .. ":" .. target .. ":" .. M.pricingOf(memo, line).mark .. "/"
        .. (type(mark) == "string" and mark or "")
    local lineName = lineNameOf(prof.line)
    local key = generation .. "|" .. prof.skill .. "|" .. (lineName and knownCount(lineName) or 0)
        .. "|" .. shape
    return key, shape, target
end

-- The page's headline for a walk and the figures it shows: routeModel's own rule.
function M.headline(eval, t, items)
    if type(t.net) ~= "number" then return nil end
    local stock = 0
    for item, st in pairs(eval.items or {}) do
        local it = items[item]
        if it ~= nil and type(st.fromStock) == "number" and st.fromStock > 0 then
            stock = stock + st.fromStock * it.own
        end
    end
    stock = roundHalf(stock)
    if type(t.spend) == "number" and stock > t.spend then stock = t.spend end
    local mean = type(t.mean) == "number" and t.mean or t.net
    local binds = stock > 0 or (tonumber(t.shortfall) or 0) > 0
    return (binds and t.net > 0 and mean > t.net * MEAN_OVER_NET) and mean or t.net
end

-- The oldest figure a walk reads: its items', and the recipe items, stations and tools its
-- steps and what they make first pay for.
function M.walkOldest(ctx, eval)
    local figures = {}
    for item in pairs(eval.items or {}) do
        if ctx.figures[item] ~= nil then figures[#figures + 1] = ctx.figures[item] end
    end
    local function recipe(spell)
        local info = ctx.info[spell]
        if info == nil then return end
        local learn = info.learn
        if learn ~= nil and not learn.held and learn.figure ~= nil then figures[#figures + 1] = learn.figure end
        if info.station ~= nil and info.station.figure ~= nil then
            figures[#figures + 1] = info.station.figure
        end
    end
    for _, step in ipairs(eval.steps or {}) do
        if step.recipe ~= nil then recipe(step.recipe) end
        for _, made in ipairs(step.makes or {}) do recipe(made.recipe) end
    end
    for _, entry in ipairs(eval.oneOffs or {}) do
        for _, tool in pairs(ctx.tools or {}) do
            if tool and tool.key == entry.key and tool.figure ~= nil then figures[#figures + 1] = tool.figure end
        end
    end
    return oldestOf(figures)
end

-- One learned profession's row priced: the route held for its end, pricing and options,
-- trimmed to the skill and walked quickly at these prices, as its own page walks it. Never a
-- solve; a line with no such route says so.
function M.overviewPrice(prof, line, memo, carried, lib, key, shape, target)
    local out = { key = key, shape = shape, state = "none" }
    local lineId, skill, maxRank = prof.line, prof.skill, prof.maxRank
    local lineName = lineNameOf(lineId)
    if skill >= line.cap then
        out.state = "at_cap"
        return out
    end
    if lineName == nil or not linesRead(lineName) then
        out.state = "unread"
        return out
    end
    local ctx = { lineId = lineId, line = line, skill = skill, maxRank = maxRank, lineName = lineName,
        target = target, targetDefault = defaultEnd(skill, maxRank, line.cap),
        pricing = M.pricingOf(memo, line), options = M.optionsOf(lineId) }
    local c = M.cacheFor(lineId, nil)
    local stored = heldSpans(c, lineId)
    if c.heldEnd ~= target or c.heldPricing ~= ctx.pricing.mark or c.heldOptions ~= ctx.options.mark then
        return out
    end
    local held = trimmed(stored, skill)
    if #held == 0 then return out end
    ctx.memo, ctx.carried = memo, carried
    ctx.known = (knownSpells(lineName))
    local check = ask(BBB.LevelingColourCheck, BBB, lineId)
    ctx.mismatched = type(check) == "table" and type(check.mismatched) == "table"
        and check.mismatched or {}
    ctx.level = characterLevel()
    ctx.priced = true
    ctx.ceilings = ceilingsOf(skill, target, maxRank)
    ctx.instance = buildInstance(ctx)
    -- The memo has read its figures now: one with none to show prices nothing.
    if not figuresUsable(memo) then return out end
    local spans = trimmed(held, skill, target)
    local sig, bagSig = signatures(ctx, ctx.instance)
    ctx.sig, ctx.bagSig = sig, bagSig
    local walkKey = sig .. "|" .. bagSig .. "|" .. skill .. "|"
        .. heldText(held, target, ctx.pricing.mark, ctx.options.mark)
    -- As the page shows it, from the walks its own paint keeps where they stand.
    local eval, inst = M.splitWalk(ctx, c, lib, held, walkKey)
    if eval == nil then
        eval, inst = M.wholeOf(ctx, c, lib, held, walkKey), ctx.instance
        if eval == nil then return out end
    end
    local totals = shownTotals(c, eval, M.spreadKey(c, inst, ctx.instance, walkKey), inst)
    -- As the page counts it: no tool an earlier step makes, and each rank's seen fee once.
    local made = M.madeFees(ctx, spans, eval)
    if made.total > 0 then totals = M.lessFees(totals, made.total) end
    out.cost = M.headline(eval, totals, ctx.instance.items)
    if out.cost == nil then return out end
    local ranks, ci = { fees = 0, books = 0, unseen = 0, figures = {} }, 1
    for _, span in ipairs(spans) do
        while ctx.ceilings[ci] ~= nil and span.from >= ctx.ceilings[ci] do
            M.rankInto(ctx, {}, ctx.ceilings[ci], true, ranks)
            ci = ci + 1
        end
    end
    out.cost = out.cost + ranks.fees + ranks.books
    ranks.figures[#ranks.figures + 1] = M.walkOldest(ctx, eval)
    out.oldest = oldestOf(ranks.figures)
    -- One item the walk read, which a later call reads to tell whether figures show at all.
    for item in pairs(eval.items or {}) do
        if ctx.figures[item] ~= nil and (out.probe == nil or item < out.probe) then out.probe = item end
    end
    out.state = "priced"
    return out
end

function M.overviewArm(delay)
    if M.over.armed then return end
    if M.after(delay or 0, M.overviewTurn) then M.over.armed = true end
end

-- One turn: the first profession whose row is owed, priced, and the tab told; another turn
-- follows while any is owed. None off screen; in combat the turn waits for the fight to end.
function M.overviewTurn()
    M.over.armed = false
    if not onScreen(BBB.LEVELING_OVERVIEW) then return end
    if inCombat() then
        M.overviewArm(1)
        return
    end
    local lib = solver()
    local memo = ask(BBB.LevelingQuoteMemo, BBB)
    if lib == nil or type(memo) ~= "table" then return end
    local profs = ask(BBB.LevelingProfessions, BBB)
    for _, prof in ipairs(type(profs) == "table" and profs or {}) do
        local line = bookLine(prof.line)
        if line ~= nil then
            local key, shape, target = M.overviewKeys(prof, line, memo)
            local row = M.over.rows[prof.line]
            if row == nil or row.key ~= key then
                local carried = ask(BBB.CraftCarried, BBB) or { byId = {} }
                -- A raise stands as no figure for this key, so it is not owed again every paint.
                local ok, priced = pcall(M.overviewPrice, prof, line, memo, carried, lib, key, shape, target)
                M.over.rows[prof.line] = ok and type(priced) == "table" and priced
                    or { key = key, shape = shape, state = "none" }
                notify("overview", prof.line)
                M.overviewArm()
                return
            end
        end
    end
end

--- Every profession this character has, in LevelingProfessions' order, as the overview
--- draws it: `{ line, name, skill, maxRank, cap, target, state, cost, oldest }`, `target`
--- the end its route runs to and `state` "priced" (`cost` the expected cost of the route
--- held for that end at this paint's prices, `oldest` the oldest figure behind it),
--- "at_cap", "unread", "none" (no route held for that end, pricing and options) or
--- "pending" (still to be priced). Nothing is priced or solved in the call: each held route
--- is re-priced in a turn of its own, one a frame while the tab shows the overview, and the
--- watchers hear "overview" as each lands. A memo that has read nothing yet reads one figure
--- of a priced row, to tell whether figures show at all.
function BBB:LevelingOverview(memo)
    S.line = BBB.LEVELING_OVERVIEW
    if type(memo) ~= "table" then memo = ask(self.LevelingQuoteMemo, self) or {} end
    local usable, probed = figuresUsable(memo), false
    local out, owed = {}, false
    local profs = ask(self.LevelingProfessions, self)
    for _, prof in ipairs(type(profs) == "table" and profs or {}) do
        local line = bookLine(prof.line)
        if line ~= nil then
            local key, shape, target = M.overviewKeys(prof, line, memo)
            local held = M.over.rows[prof.line]
            local row = { line = prof.line, name = prof.name, skill = prof.skill,
                maxRank = prof.maxRank, cap = line.cap, target = target, state = "pending" }
            if prof.skill >= line.cap then
                row.state = "at_cap"
            elseif held ~= nil and held.shape == shape then
                row.state = held.state
                if held.state == "priced" and not usable and not probed and held.probe ~= nil then
                    probed = true
                    quote(held.probe, memo)
                    usable = figuresUsable(memo)
                end
                if held.state == "priced" and not usable then row.state = "none" end
                if row.state == "priced" then row.cost, row.oldest = held.cost, held.oldest end
            end
            if held == nil or held.key ~= key then owed = true end
            out[#out + 1] = row
        end
    end
    if owed then M.overviewArm() end
    return out
end

--- The recipes of one profession (`line` a book skill line id) this character could learn
--- at its skill now, in the book's order, each `{ spell, recipe, state, from, learn }`:
--- `recipe` the book's own table (shared: read it only), `from` the skill it is learned
--- at, and `learn` a trainer's listing (`kind` "trainer", `seen` true, `skill`, `fee`,
--- `at`), a trainer recipe no trainer has shown (`kind` "trainer", `seen` false) or a
--- teaching item (`kind` "scroll", `item`, `held` where it is carried). Only a recipe with
--- a product, not learned with the profession and held back by nothing the route's rules
--- name. Teaching items are priced through `memo` (the profession window's basis where none
--- is given) and looked for in `carried`. An empty
--- list where nothing is left; nil for a line the book or this character does not have, or
--- whose known recipes were never read. `opts`, optional: `witness(spell)`, true where the
--- client says the character knows the spell (`M.learnKnown`); `all` lists every recipe of
--- the line instead, each by `M.bookEntry`, with items priced at any skill.
function BBB:LevelingLearnable(lineId, memo, carried, opts)
    local line = bookLine(lineId)
    if line == nil then return nil end
    local skill = whole((ask(BBB.LevelingSkill, BBB, lineId)), 0, SKILL_MAX)
    local lineName = lineNameOf(lineId)
    if skill == nil or lineName == nil then return nil end
    local known = M.learnKnown(line, lineName, opts)
    if known == nil then return nil end
    if type(memo) ~= "table" then
        memo = ask(self.CraftQuoteMemo, self, (ask(self.CraftOverlayBasis, self))) or {}
    end
    if type(carried) ~= "table" then carried = ask(BBB.CraftCarried, BBB) or { byId = {} } end
    local all = type(opts) == "table" and opts.all == true
    local _, _, full, top = ask(BBB.LevelingTrainerVisit, BBB, lineId)
    local ctx = { lineId = lineId, line = line, skill = skill, known = known,
        level = characterLevel(), visitFull = full == true, trainerTop = whole(tonumber(top), 0),
        mismatched = {}, priced = true, memo = memo, carried = carried,
        ceiling = not all and skill or nil }
    local out = {}
    for _, r in ipairs(line.recipes) do
        if all then
            out[#out + 1] = M.bookEntry(ctx, r)
        elseif r.output ~= nil and not r.auto then
            local state, from, _, learn = learnState(ctx, r)
            if M.learnable[state] and from ~= nil and from <= skill then
                out[#out + 1] = { spell = r.spell, recipe = r, state = state, from = from,
                    learn = learn }
            end
        end
    end
    return out
end

--- What holds a book recipe back from this character, read now: `{ kind = "side", side }` (its
--- recipe or recipe item is another side's) or `{ kind = "standing", faction, standing, name,
--- label }` (a reputation not met, with the client's own words for both); nil for a spell the
--- book does not hold or nothing of its side or reputation holds back.
function BBB:LevelingRecipeGate(spellId)
    local lineId = ask(BBB.LevelingBookLineOfSpell, BBB, spellId)
    local line = lineId and bookLine(lineId) or nil
    local r = line and type(line.bySpell) == "table" and line.bySpell[spellId] or nil
    if r == nil then return nil end
    return M.gateOf({}, r)
end

--- A tool category a book recipe names, as the route reads it: `{ item, bop, items }`, the
--- item bought for it and every item that counts as holding it, from the book
--- (`BBB:LevelingBookTool`; shared: read it only); nil for a category the book does not map.
function BBB:LevelingTool(category)
    return M.toolEntry(category)
end

--- Make the standing cheaper route, or else the leftover put first, the held one. Answers
--- whether one was standing. The queue and the shopping lists stay as they are.
function BBB:LevelingTakeOffer(lineId)
    local c = caches[lineId]
    -- A leftover put first is taken where no cheaper route stands on the page.
    local left = c ~= nil and (c.offer == nil or c.offerHidden) and M.leftoverShown(c) or nil
    local taken = left or (c ~= nil and c.offer) or nil
    if taken == nil then return false end
    hold(c, lineId, copySpans(taken.steps), taken.target, taken.pricing, taken.options)
    if left ~= nil then c.leftover = nil else c.offer, c.notice = nil, nil end
    -- What the route now held was worked out on, the next paint says.
    c.guesses = nil
    if not c.preview then ask(self.LevelingSetGuesses, self, lineId, nil) end
    markDirty("switched", lineId)
    return true
end

--- Keep the held route over the standing offer: that offer is not made again until the
--- route held, its end, its pricing, its options or a figure either route reads changes. A
--- leftover put first, where it is the offer on the page, until its holding, its recipe, the
--- end, the pricing, the options or such a figure changes. Answers whether one was standing.
function BBB:LevelingDeclineOffer(lineId)
    local c = caches[lineId]
    local left = c ~= nil and (c.offer == nil or c.offerHidden) and M.leftoverShown(c) or nil
    if left ~= nil and c.probeAt ~= nil then
        local d = M.declineOf(c.probeAt.ctx, left, c.probeAt.walk)
        d.left = left.item .. ":" .. left.recipe
        c.leftDeclined = d
        markDirty("declined", lineId)
        return true
    end
    local at = c and c.offerAt
    if c == nil or c.offer == nil or at == nil then return false end
    c.declined = M.declineOf(at.ctx, c.offer, at.held)
    markDirty("declined", lineId)
    return true
end

--- The page has drawn the notice that a trainer's fees changed the line's route: from here it goes with
--- the next point, as any other. Answers whether it was owed.
function BBB:LevelingNoticeDrawn(lineId)
    local c = caches[lineId]
    if c == nil or c.notice == nil or not c.notice.owed then return false end
    c.notice.owed, c.notice.at = nil, c.skill
    if c.guesses ~= nil then
        local list = {}
        for spell in pairs(c.guesses) do list[#list + 1] = spell end
        ask(self.LevelingSetGuesses, self, lineId, list)
    end
    return true
end

--- The step the page shows selected (its key, nil for none): its runner-up's walk is asked
--- first once the route owes nothing else. Nothing is walked here.
function BBB:LevelingStepSelected(lineId, key)
    local c = caches[lineId]
    if c == nil then return false end
    if type(key) ~= "string" then key = nil end
    if c.selected ~= key then
        c.selected = key
        M.schedule(c)
        arm()
    end
    return true
end

--- The page was left: each route's cost as last painted becomes the figure its next paint
--- is measured against, so a moved cost is said on the visit it is first seen and no other.
function BBB:LevelingCostSeen()
    for _, c in pairs(caches) do
        if c.cost ~= nil then
            c.costRef, c.moved = c.cost, nil
            if c.vm ~= nil then c.vm.moved = nil end
        end
    end
    return true
end

-- ── Hand-offs (each a player press; neither moves money) ────────────────────

-- How far Shop missing buys: the whole route, to the next rank ceiling it crosses, or the
-- current step with what it makes first. It changes only the list, never the route.
ask(BBB.LevelingRegisterRouteOption, BBB, "shop",
    { kind = "word", default = "route", words = { route = true, rank = true, step = true } })

-- The last display step Shop missing buys for under `word` ("rank": every step before the
-- next one that opens a rank; "step": the first step), or nil for the whole route, which a
-- span reaching the route's last step is.
function M.shopSpan(steps, word)
    if (word ~= "rank" and word ~= "step") or type(steps) ~= "table" then return nil end
    local first, last, final = nil, nil, nil
    for k, step in ipairs(steps) do
        if not step.gap then
            if first == nil then
                first = k
            elseif word == "rank" and last == nil and step.rank ~= nil then
                last = k - 1
            end
            final = k
        end
    end
    if first == nil then return nil end
    if word == "step" then last = first end
    if last == nil or last >= final then return nil end
    return last
end

-- What the bar says Shop missing adds: the materials' own figures for the whole route, else
-- the span's rows walked over the same bags; `want` is each row's count (M.listed). `step` is
-- the same for the current step alone, whatever span is kept, for the step's own Shop step.
function M.shopOf(ctx, c, vm)
    local word = ask(BBB.LevelingRouteOption, BBB, ctx.lineId, "shop")
    local shop = M.shopFor(ctx, c, vm, word)
    shop.step = M.shopFor(ctx, c, vm, "step")
    return shop
end

function M.shopFor(ctx, c, vm, word)
    local m = vm.materials
    local last = m ~= nil and M.shopSpan(vm.steps, word) or nil
    if last ~= nil then
        local items = ctx.instance.items
        m = M.materialsOf(M.rows(c, function(item) return items[item] and items[item].have or 0 end,
            ctx.carried, last).rows)
    end
    local shop = { short = m and m.list.count or 0, buy = m and m.buy or 0,
        merchant = m and m.list.merchant or 0, unpriced = m and m.list.unpriced or nil,
        span = last ~= nil and word or nil, want = {} }
    for _, row in ipairs(m and m.rows or {}) do
        if row.buy + row.spare > 0 and M.listed(row) then
            shop.want[row.item] = row.buy + row.spare
        end
    end
    return shop
end

-- What Shop missing would do to the list named `listName` for `want` (Bought.lua's one plan).
function M.listPlan(listName, want, rows)
    return BBB:BoughtListPlan(listName, want, rows)
end

-- An item by the client's own name, by its id until that has loaded.
function M.nameOf(item)
    local name = ask(BBB.CraftReagentName, BBB, { itemId = item })
    return type(name) == "string" and name ~= "" and name or tostring(item)
end

-- `with`: how many a merchant sells, or the item nothing prices.
local function shopRefusal(code, with)
    if code == "no_route" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NO_ROUTE",
            "There is no route to shop for yet.")
    elseif code == "no_figures" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NEEDS_PRICES",
            "The route needs prices first.")
    elseif code == "none" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_SHOP_NONE",
            "You hold everything the route needs.")
    elseif code == "unpriced" then
        local text = BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", M.nameOf(with)) .. "."
        return nil, code, ask(type(BBB.UI) == "table" and BBB.UI.OpenOnCapital or nil, text) or text
    elseif code == "merchant" and with == 1 then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_SHOP_MERCHANT_ONE",
            "Nothing to add: the 1 material still short is sold by a merchant.")
    elseif code == "merchant" then
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_SHOP_MERCHANT",
            "Nothing to add: the %d materials still short are sold by a merchant.", with)
    end
    return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NO_LISTS",
        "Your shopping lists cannot be changed right now. Type /reload, then try again.")
end

--- Bring the player's own list named `listName` to the route's material rows as the bags
--- stand now, each at what it still buys and its margin (`buy + spare`), over the span the
--- route's "shop" option names (the whole route by default; `span` "step", the step's own
--- Shop step: the current step alone, whatever the option holds, and it only adds, so no line
--- is lowered or removed), counting units bought and still
--- in the mail as held, with what the crafting menu's list holds for crafts of the route that
--- stand on the craft queue too (BBB:CraftShopShared): an item short of that on the list is added
--- or its line raised, with no max price, every row M.listed names; what this press put on a line
--- comes off it as less is needed (Bought.lua). Answers the list
--- id, the count added, how many short materials it left off (a merchant's, at a price that
--- says nothing of how many he had), the
--- count lowered and the count removed, or `nil, code, sentence`. Refused while the route has
--- no figure: which items it buys or makes is a choice made at prices. With `quietOnly` it runs
--- no build of the page's and refuses ("no_route") where the model it would read is not current.
function BBB:LevelingShopMissing(lineId, listName, quietOnly, span)
    local c = M.pressCache(lineId)
    if c == nil or c.vm == nil or c.vm.steps == nil or c.eval == nil then
        return shopRefusal("no_route")
    end
    if c.vm.figures ~= true then return shopRefusal("no_figures") end
    -- The route walked again over the bags as they stand, under the last paint's pricing:
    -- a bag change can move what a step makes first, so the list is the next paint's rows. A
    -- quiet build still current was made over these bags already.
    local carried = ask(self.CraftCarried, self) or { byId = {} }
    -- `quietOnly` (the step banner's press): never the page's build, only a model still current.
    if quietOnly == true then
        if not M.isCurrent(c, lineId) then return shopRefusal("no_route") end
    elseif not (c.quiet and M.isCurrent(c, lineId)) then
        local memo = ask(self.CraftQuoteMemo, self, c.memoBasis, c.memoFor)
        if type(memo) == "table" then
            ask(c.preview and self.LevelingPreviewModel or self.LevelingViewModel, self, lineId, memo,
                carried)
        end
        if c.quiet then c = M.pressCache(lineId) end
    end
    if c.vm == nil or c.vm.steps == nil or c.eval == nil then return shopRefusal("no_route") end
    if c.vm.figures ~= true then return shopRefusal("no_figures") end
    if not callable(self.ShoppingLocalAddItems) then return shopRefusal("no_lists") end
    local counted = {}
    local last = M.shopSpan(c.vm.steps, span == "step" and span
        or ask(self.LevelingRouteOption, self, lineId, "shop"))
    -- What the crafting menu's list holds for this route's crafts that stand on the queue too is as good
    -- as in the mail: no craft is shopped for twice.
    local theirs, theirList, left = ask(self.CraftShopShared, self, lineId)
    local walked = M.rows(c, function(item)
        if counted[item] == nil then counted[item] = haveOf(item, carried) end
        return counted[item]
    end, carried, last, function(item) return M.coming(item) + (theirs and theirs[item] or 0) end)
    local rows, want, merchant = {}, {}, 0
    for _, row in ipairs(walked.rows) do
        local qty = row.buy + row.spare
        if qty > 0 and M.listed(row) then
            rows[#rows + 1] = { itemId = row.item, qty = qty }
            want[row.item] = qty
        elseif qty > 0 and row.merchant then
            merchant = merchant + 1
        end
    end
    if #rows == 0 and (span ~= nil or #M.listPlan(listName, want, rows).lowers == 0) then
        ask(self.BoughtSetLeft, self, lineId, left or {})
        if theirs ~= nil then
            return nil, "listed", BBB.FormatLabel("CRAFT_LEVEL_SHOP_ALREADY", "Your list '%s' already has it all.",
                theirList)
        end
        local unpriced = M.materialsOf(walked.rows).list.unpriced
        if unpriced ~= nil then return shopRefusal("unpriced", unpriced) end
        if merchant > 0 then return shopRefusal("merchant", merchant) end
        return shopRefusal("none")
    end
    local listId, added, lowered, removed = self:BoughtListWrite(listName, want, rows, span ~= nil)
    if listId == nil then
        -- The list's own refusal, `lowered` its sentence, or a store it could not read.
        if added == "store_unreadable" and lowered == nil then return shopRefusal(added) end
        return nil, added, lowered
    end
    ask(self.BoughtSetLeft, self, lineId, left or {})
    return listId, added, merchant, lowered, removed
end

--- The name of the shopping list a route's Shop missing writes, by its profession's name.
function BBB:LevelingShopListName(name)
    return BBB.FormatLabel("CRAFT_LEVEL_SHOP_LIST", "%s route", name)
end

--- How many lines of the list named `listName` a Shop missing press would lower or remove
--- now, from the last paint's rows: the bar offers the press for them where nothing is short.
--- Read again only when the paint or a list moved; the press itself reads afresh.
function BBB:LevelingShopLowers(lineId, listName)
    local c = M.pressCache(lineId)
    local shop = c and c.vm and c.vm.shop
    if type(shop) ~= "table" or type(shop.want) ~= "table" then return 0 end
    local gen, held = ask(self.ShoppingLocalGeneration, self), c.lowers
    if gen ~= nil and held ~= nil and held.gen == gen and held.shop == shop and held.name == listName then
        return held.count
    end
    local count = #M.listPlan(listName, shop.want).lowers
    c.lowers = { gen = gen, shop = shop, name = listName, count = count }
    return count
end

--- How many lines of the list named `listName` the current step's Shop step would add or
--- raise now, from the last paint's rows: the detail offers it only for them. Read again only
--- when the paint or a list moved; the press itself reads afresh.
function BBB:LevelingShopStepAdds(lineId, listName)
    local c = M.pressCache(lineId)
    local shop = c and c.vm and type(c.vm.shop) == "table" and c.vm.shop.step or nil
    if type(shop) ~= "table" or type(shop.want) ~= "table" then return 0 end
    local gen, held = ask(self.ShoppingLocalGeneration, self), c.addsStep
    if gen ~= nil and held ~= nil and held.gen == gen and held.shop == shop and held.name == listName then
        return held.count
    end
    local rows = {}
    for item, qty in pairs(shop.want) do rows[#rows + 1] = { itemId = item, qty = qty } end
    local count = #M.listPlan(listName, shop.want, rows).adds
    c.addsStep = { gen = gen, shop = shop, name = listName, count = count }
    return count
end

-- The item of the first tool the step needs, its recipe's or a side craft's in the book line
-- `line`, that is neither carried nor worn, read at the press: a tool held at the last paint
-- may be gone since.
function M.missingTool(step, line)
    local bySpell = type(line) == "table" and type(line.bySpell) == "table" and line.bySpell or {}
    local spells = { step.recipe }
    for _, side in ipairs(step.sideCrafts or {}) do spells[#spells + 1] = side.recipe end
    local carried, worn
    for _, spell in ipairs(spells) do
        local r = bySpell[spell]
        for _, category in ipairs(type(r) == "table" and type(r.tools) == "table" and r.tools or {}) do
            local entry = M.toolEntry(category)
            if entry ~= nil then
                carried = carried or ask(BBB.CraftCarried, BBB) or { byId = {} }
                worn = worn or M.wornOf({})
                if M.toolHeldBy(entry, carried, worn) == nil then return entry.item end
            end
        end
    end
    return nil
end

local function queueRefusal(code, step, skill, lineId)
    if code == "no_route" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_QUEUE_NO_ROUTE",
            "There is no route yet.")
    elseif code == "no_figures" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NEEDS_PRICES",
            "The route needs prices first.")
    elseif code == "gap" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_QUEUE_GAP",
            "Nothing can be crafted for these points.")
    elseif code == "rank" then
        local other = ask(BBB.LevelingRankWords, BBB, lineId, skill)
        local raise = type(BBB.UI) == "table" and BBB.UI.OpenOnCapital or nil
        if other ~= nil then return nil, code, ask(raise, other) or other end
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_RANK",
            "Train the next rank to pass %d.", skill)
    elseif code == "learn" then
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_LEARN", "Learn %s first.",
            step and step.name or tostring(step and step.recipe))
    end
    return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_TOOL", "Get %s first.", M.nameOf(step and step.item))
end

--- The Craft press's batch on the craft queue: the row of `plan`'s recipe (BBB:LevelingCraftStep's
--- answer) topped up to `crafts`, and what that added kept as the press's own
--- (BBB:LevelingMarkQueued), so a batch cut short leaves none of it there. The rest of the step is
--- never queued: its materials stand on the route's own list alone. Answers how many it added.
function BBB:LevelingQueueCraft(plan, crafts)
    local n = type(plan) == "table" and whole(tonumber(crafts), 1, queueCap()) or nil
    local add = n ~= nil and callable(self.CraftQueueAdd) and n - queueQty(plan.recipe) or 0
    if add < 1 then return 0 end
    local key = "s:" .. plan.recipe
    local ok, total = pcall(self.CraftQueueAdd, self, key, add, plan.line)
    if not ok or total == nil then return 0 end
    ask(self.LevelingMarkQueued, self, plan.lineId, key, plan.stopAt, add, total)
    return add
end

-- The most crafts, up to `most`, whose crafts past the last of `points` points come to
-- M.BATCH_WASTE on average. `chanceAt(j)`: a craft's chance of a point once `j` of them are in.
M.BATCH_WASTE = 0.5
function M.batchOf(points, most, chanceAt)
    -- `at[j]`: the share of runs with j points in after n crafts; `done`: with all of them.
    local at, done, waste, n = { [0] = 1 }, 0, 0, 0
    while n < most and waste + done <= M.BATCH_WASTE + EPS do
        n, waste = n + 1, waste + done
        for j = points - 1, 0, -1 do
            local share = at[j] or 0
            if share > 0 then
                local up = share * chanceAt(j)
                at[j] = share - up
                if j + 1 == points then done = done + up else at[j + 1] = (at[j + 1] or 0) + up end
            end
        end
    end
    return n > 0 and n or 1
end

--- How many crafts of `recipe` (profession `lineId`'s) one press asks for at `skill`, for the
--- points up to `stopAt`, `most` at the most: an unlucky step takes few presses more and a lucky
--- one wastes half a craft on average. Where the points end at the rank trained (`maxRank`) a
--- craft more gives nothing, so no more than the points left. nil for no such recipe. The Working
--- Overtime perk is not counted, so a character with it can waste a little more.
function BBB:LevelingBatch(lineId, recipe, skill, stopAt, maxRank, most)
    local line = bookLine(lineId)
    local r = line ~= nil and type(line.bySpell) == "table" and line.bySpell[recipe] or nil
    if r == nil then return nil end
    local points = stopAt - skill
    if points < 1 then return 1 end
    if stopAt >= maxRank then return points < most and points or most end
    return M.batchOf(points, most, function(j) return chanceOf(skill + j, r) end)
end

-- That, worked out once a model and kept on its cache `c`: a paint asks again and again.
function M.batchFor(c, vm, recipe, stopAt, most)
    local held = c.batches
    if held == nil or held.vm ~= vm then
        held = { vm = vm }
        c.batches = held
    end
    local key = recipe .. ":" .. stopAt .. ":" .. most
    if held[key] == nil then
        held[key] = BBB:LevelingBatch(c.ctx.lineId, recipe, vm.skill, stopAt, vm.maxRank, most) or 1
    end
    return held[key]
end

--- What the Craft press makes for the held route's current step, by the bags (`carried`: a paint's
--- own BBB:CraftCarried(), read here without one): the first side craft the step still needs made,
--- in the step's order, that this character knows and the bags cover, else the step's own recipe
--- where they cover that; where they cover neither, the first side craft still needed, so the press
--- can say what it is short of. With it the crafts the route wants of it, the most of them one press
--- asks for (`limit`, M.batchFor's; none for a side craft that can give no point) and the skill the
--- step's points end at: its last point, the rank ceiling or the route's end, whichever comes first
--- (`stop` "step", "rank" or "end"). `stops` where a batch that got there early can be stopped
--- (BBB.LEVELING_CRAFT_STOP_ENABLED and a client that has the call and did not refuse it). Answers
--- `{ recipe, name, crafts, side, limit, stopAt, stop, stops, lineId, line, craftLine }` (`line` and
--- `craftLine` name the profession that crafts it, a side craft another profession makes in that
--- one's), or `nil, code, sentence` ("learn" also for a side craft the step needs that this character
--- does not know). A conversion is the game's own Use and is never the press's. Writes nothing.
function BBB:LevelingCraftStep(lineId, carried)
    local c = M.pressCache(lineId)
    local vm = c and c.vm or nil
    if vm == nil or vm.steps == nil or #vm.steps == 0 then return queueRefusal("no_route") end
    if vm.figures ~= true then return queueRefusal("no_figures") end
    local step = vm.steps[1]
    if step.gap then return queueRefusal("gap") end
    -- A preview's profession is not learned: nothing of it can be crafted yet.
    if c.preview then return queueRefusal("learn", step) end
    if vm.maxRank < vm.target and vm.skill >= vm.maxRank then
        return queueRefusal("rank", step, vm.skill, lineId)
    end
    local known = knownSpells(c.ctx.lineName)
    if not known[step.recipe] then return queueRefusal("learn", step) end
    local missing = M.missingTool(step, bookLine(c.ctx.lineId))
    if missing ~= nil then return queueRefusal("tool", { item = missing }) end
    local head, owed = nil, nil
    local knownIn = { [c.ctx.lineName] = known }
    local function knows(side)
        local where = side.lineName or c.ctx.lineName
        knownIn[where] = knownIn[where] or (knownSpells(where))
        return knownIn[where][side.recipe] == true
    end
    local function covers(recipe, craftLine)
        carried = carried or ask(self.CraftCarried, self) or { byId = {} }
        return self:LevelingPlanCovered({ recipe = recipe, craftLine = craftLine }, carried) ~= false
    end
    for _, side in ipairs(step.sideCrafts or {}) do
        if not side.convert and (side.queueCrafts or 0) > 0 then
            owed = owed or side
            if knows(side) and covers(side.recipe, side.line or lineId) then
                head = side
                break
            end
        end
    end
    if head == nil then head = (owed == nil or covers(step.recipe, lineId)) and step or owed end
    if head ~= step and not knows(head) then
        return nil, "learn", BBB.FormatLabel("CRAFT_LEVEL_QUEUE_LEARN_FIRST",
            "learn %s first.", head.name or tostring(head.recipe))
    end
    local stopAt, stop = M.stopOf(vm, step)
    local plan = { recipe = head.recipe, name = head.name, item = head.item or head.output,
        crafts = head.queueCrafts, side = head ~= step, stopAt = stopAt, stop = stop,
        lineId = lineId, line = head.lineName or c.ctx.lineName, craftLine = head.line or lineId }
    plan.stops = (BBB.LEVELING_CRAFT_STOP_ENABLED ~= false
        and ask(self.CraftCanStopBatch, self) == true
        and ask(self.LevelingStopRefused, self) ~= true) or nil
    -- A side craft of this profession gives points too until it is grey; another's never does.
    if plan.line == c.ctx.lineName then
        local book = bookLine(c.ctx.lineId)
        local r = book ~= nil and type(book.bySpell) == "table" and book.bySpell[head.recipe] or nil
        if r == nil then
            plan.limit = math.max(1, stopAt - vm.skill)
        elseif not plan.side or chanceOf(vm.skill, r) > 0 then
            plan.limit = M.batchFor(c, vm, head.recipe, stopAt, math.max(1, tonumber(plan.crafts) or 1))
        end
    end
    return plan
end

-- Whether what this character carries covers one craft of book recipe `r`, by the count the craft
-- press checks itself with; an item it is short of counts as held where `makers[item]` names a
-- recipe that is covered itself, `depth` deep. Answers true, or false and the first item short.
function M.covered(r, carried, makers, depth)
    for _, g in ipairs(r.reagents or {}) do
        local item = g.item or g[1]
        if haveOf(item, carried) < (g.qty or g[2]) then
            local maker = makers ~= nil and depth > 0 and makers[item] or nil
            if maker == nil or not M.covered(maker, carried, makers, depth - 1) then return false, item end
        end
    end
    return true
end

--- Whether what this character carries covers one craft of what the Craft press makes now (`plan`,
--- BBB:LevelingCraftStep's answer): true, or false and the item it is short of; nil where the book
--- does not say what it takes. `carried`: a paint's own BBB:CraftCarried(), read here without one.
function BBB:LevelingPlanCovered(plan, carried)
    local line = type(plan) == "table" and bookLine(plan.craftLine) or nil
    local r = line ~= nil and type(line.bySpell) == "table" and line.bySpell[plan.recipe] or nil
    if r == nil then return nil end
    return M.covered(r, carried or ask(self.CraftCarried, self) or { byId = {} })
end

--- The same for one craft of `recipe`, a step of profession `lineId`, its parts made first where
--- this character knows how: what the step banner asks while that profession's window is shut and
--- no model is built.
function BBB:LevelingStepCovered(lineId, recipe, carried)
    local line, name = bookLine(lineId), lineNameOf(lineId)
    local r = line ~= nil and type(line.bySpell) == "table" and line.bySpell[recipe] or nil
    if r == nil or name == nil then return nil end
    carried = carried or ask(self.CraftCarried, self) or { byId = {} }
    return M.covered(r, carried, M.keepMakers(line, lineId, (knownSpells(name))), M.KEEP_SIDE_DEPTH)
end

--- What the current step of profession `lineId` lacks most, by the last model built and the bags
--- (`carried`: a paint's own BBB:CraftCarried()), the banks a craft draws on and the mail as they
--- are now: `item, have, need`, `have` with what is in the mail, as the step's own line counts it.
--- `nil, true` where nothing is missing and the mail holds some of it; nil where the bags hold it
--- all, or no step stands to craft. A part put in the bags since that model takes what its making
--- would have taken off the need; one still in the mail does not, as on the page. Reads only.
function BBB:LevelingStepShort(lineId, carried)
    local c = M.pressCache(lineId)
    local plan = c ~= nil and c.vm ~= nil and type(c.plans) == "table" and c.plans[1] or nil
    if plan == nil then return nil end
    carried = carried or ask(self.CraftCarried, self) or { byId = {} }
    local bags, mail, given = {}, {}, {}
    local function atHand(item)
        if bags[item] == nil then bags[item], mail[item] = haveOf(item, carried), M.coming(item) end
        return bags[item] + mail[item]
    end
    local step = { needs = {}, sides = {} }
    for i, n in ipairs(plan.needs) do step.needs[i] = { item = n.item, qty = n.qty } end
    for _, side in ipairs(plan.sides) do
        if side.crafts > 0 and (side.yield or 0) > 0 then
            step.sides[#step.sides + 1] = { item = side.item, crafts = side.crafts, yield = side.yield,
                reagents = side.reagents }
        end
    end
    M.keepMade(step, function(item, most)
        atHand(item)
        local n = math.max(0, math.min(most, bags[item] - (plan.use[item] or 0) - (given[item] or 0)))
        given[item] = (given[item] or 0) + n
        return n
    end)
    local need, order = {}, {}
    for _, n in ipairs(step.needs) do
        if need[n.item] == nil then order[#order + 1] = n.item end
        need[n.item] = (need[n.item] or 0) + n.qty
    end
    local short, worst, waits = nil, 0, false
    for _, item in ipairs(order) do
        local lacks = need[item] - atHand(item)
        if lacks > worst then short, worst = item, lacks end
        waits = waits or need[item] > bags[item]
    end
    if short ~= nil then return short, atHand(short), need[short] end
    return nil, waits or nil
end

-- Where a batch of the route's current step stops: the step's last point, the route's end or
-- the rank ceiling, whichever comes first, and which ("step", "end" or "rank").
function M.stopOf(vm, step)
    local stopAt, stop = step.to, "step"
    if vm.target <= stopAt then stopAt, stop = vm.target, "end" end
    if vm.maxRank < vm.target and vm.maxRank <= stopAt then stopAt, stop = vm.maxRank, "rank" end
    return stopAt, stop
end

-- ── Listeners and events: each only marks the routes dirty ──────────────────

local EVENTS = {
    { "BAG_UPDATE_DELAYED", "bags" }, { "SKILL_LINES_CHANGED", "skill" },
    { "NEW_RECIPE_LEARNED", "recipes" }, { "TRADE_SKILL_LIST_UPDATE", "recipes" },
    { "MERCHANT_SHOW", "merchant" }, { "MERCHANT_CLOSED", "merchant" },
    { "PLAYER_LEVEL_UP", "level" }, { "PLAYER_EQUIPMENT_CHANGED", "bags" },
}

--- `fn()` answers the profession the Leveling tab shows, or nil while it shows none: a
--- solve runs its turns only while that is its profession.
function BBB:LevelingOnScreen(fn)
    if fn ~= nil and not callable(fn) then return false end
    S.probe = fn
    return true
end

--- Whether the Leveling page shows profession `lineId` on screen now, as the view answers.
function BBB:LevelingPageShows(lineId)
    return S.probe ~= nil and onScreen(lineId)
end

--- The job running now, a fresh solve or the full walk the route's figures wait for: its
--- profession, the work done, the work cap (a walk has none) and "solve" or "walk"; nil
--- when none, as while a walk of a forced span runs.
function BBB:LevelingSolving()
    local job = S.job
    if job == nil or job.kind == "probe" then return nil end
    if job.kind == "walk" then return job.line, job.work, nil, "walk" end
    local progress = progressOf(job.line)
    return job.line, progress.done, progress.total, "solve"
end

do
    local reasons = {}
    for _, pair in ipairs(EVENTS) do reasons[pair[1]] = pair[2] end
    local create = global("CreateFrame")
    local ok, frame = false, nil
    if create then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript)
        and callable(frame.RegisterEvent) then
        frame:SetScript("OnEvent", function(_, event, id)
            local reason = reasons[event]
            if event == "NEW_RECIPE_LEARNED" then M.keepLearned(id) end
            if reason ~= nil then
                markDirty(reason, nil)
            elseif event == "UPDATE_FACTION" then
                local mark = M.standingsMark()
                if mark ~= M.standings then
                    M.standings = mark
                    markDirty("standing", nil)
                end
            elseif event == "PLAYER_REGEN_ENABLED" and S.job ~= nil and S.job.combat then
                -- The fight that paused a job ended: it goes on where it stood.
                S.job.combat = false
                if S.job.kind == "solve" then notify("solving", S.job.line) end
                arm()
            end
        end)
        for _, pair in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, pair[1]) end
        pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
        pcall(frame.RegisterEvent, frame, "UPDATE_FACTION")
    end
    local function prices() markDirty("prices", nil) end
    if callable(BBB.RegisterPriceSourcesListener) then
        pcall(BBB.RegisterPriceSourcesListener, BBB, prices)
    end
    if callable(BBB.RegisterScanSnapshotListener) then
        pcall(BBB.RegisterScanSnapshotListener, BBB, prices)
    end
    if callable(BBB.RegisterLevelingListener) then
        pcall(BBB.RegisterLevelingListener, BBB, function(reason, lineId)
            markDirty(type(reason) == "string" and reason or "observed", lineId)
        end)
    end
    -- The route's pace and the green rule: choices that solve, so the held route moves too.
    if callable(BBB.LevelingRegisterRouteOption) then
        pcall(BBB.LevelingRegisterRouteOption, BBB, "pace", { kind = "word", default = "balanced",
            solves = true, words = { cheapest = true, balanced = true, fewest = true } })
        pcall(BBB.LevelingRegisterRouteOption, BBB, "noGreen", { kind = "flag", default = false,
            solves = true })
        -- Recipes a merchant sells for Merchant's Favor: learned at no gold, off until chosen.
        pcall(BBB.LevelingRegisterRouteOption, BBB, "favor", { kind = "flag", default = false,
            solves = true })
    end
    -- What is coming in the mail is held stock for the rows: a change re-prices, never solves.
    if callable(BBB.BoughtWatch) then
        pcall(BBB.BoughtWatch, BBB, function() markDirty("coming", nil) end)
    end
    -- A lock pressed or released moves nothing in the bags, yet changes what a material row's
    -- hover names.
    local C = BBB.Containers
    if type(C) == "table" and callable(C.onLockChange) then
        C.onLockChange(function() markDirty("bags", nil) end)
    end
end

-- ── What the held routes still need, for Needs.lua ─────────────────────────
--
-- No list that sells offers what a held route still needs (Needs.lua, with the craft queue and
-- the open quests). Read only from what is held already: the last paint's plans while they are
-- for the end in force, trimmed to the skill, else the stored spans' expected crafts times
-- their recipes' own reagents and those of their known makers. Never a solve, a walk or a
-- price. The crafts those needs are for are counted beside them, so a queued craft that is a
-- step of a route too counts once.

M.keep = { serial = 0 }
-- How deep the count before a paint follows a reagent to the reagents of its maker.
M.KEEP_SIDE_DEPTH = 3

-- `maybe`: how many of the `n` units only a recipe that makes one of the route's materials would
-- take, where nothing says yet whether the route makes it.
function M.keepAdd(need, item, n, lineId, name, maybe)
    if whole(item, 1) == nil or type(n) ~= "number" or n <= 0 then return end
    local entry = need[item]
    if entry == nil then
        entry = { count = 0, line = lineId, name = name }
        need[item] = entry
    elseif entry.line ~= lineId then
        entry.line, entry.name = nil, nil
    end
    entry.count, entry.maybe = entry.count + n, (entry.maybe or 0) + (maybe or 0)
end

function M.keepCrafts(crafts, spell, n)
    if spell ~= nil and n > 0 then crafts[spell] = (crafts[spell] or 0) + n end
end

-- The recipes the client called learned this session: with no profession window open a learn
-- joins no stored list, and the last paint knows none of it.
M.learnedNow = {}

function M.keepLearned(id)
    id = whole(tonumber(BBB.PlainValue(id)), 1)
    if id ~= nil then M.learnedNow[id] = true end
end

-- What the character knows of profession `name` now.
function M.keepKnown(name)
    local known = name ~= nil and linesRead(name) and knownSpells(name) or {}
    for id in pairs(M.learnedNow) do known[id] = true end
    return known
end

-- A recipe's own one-offs: its teaching item while it is not known and its camp station's
-- item, one each a route. `lacking`: with a tool the character has none of, too.
function M.keepOneOffs(line, spell, known, need, lineId, name, once, lacking)
    local r = type(line.bySpell) == "table" and line.bySpell[spell] or nil
    if r == nil then return end
    local items = {}
    if not known and type(r.scroll) == "table" then items[#items + 1] = r.scroll.item end
    if r.station ~= nil then
        local entry = ask(BBB.LevelingBookStation, BBB, r.station)
        if type(entry) == "table" then items[#items + 1] = entry.item end
    end
    for _, item in ipairs(items) do
        if item ~= nil and not once[item] then
            once[item] = true
            M.keepAdd(need, item, 1, lineId, name)
        end
    end
    M.keepTools(r, need, lineId, name, once, lacking)
end

-- The tools a recipe needs, one each a route, by the item the character carries for each (or with
-- `lacking` the one bought for it); a worn one holds its place and keeps nothing in the bags.
function M.keepTools(r, need, lineId, name, once, lacking)
    local ctx = M.keep.ctx
    for _, category in ipairs(ctx ~= nil and type(r.tools) == "table" and r.tools or {}) do
        local entry = M.toolEntry(category)
        if entry ~= nil then
            ctx.carried = ctx.carried or ask(BBB.CraftCarried, BBB) or { byId = {} }
            local worn = M.wornOf(ctx)
            local item = M.toolHeldBy(entry, ctx.carried, worn)
            if item == nil and lacking and not entry.bop then item = entry.item end
            if item ~= nil and not worn[item] and not once[item] then
                once[item] = true
                M.keepAdd(need, item, 1, lineId, name)
            end
        end
    end
end

-- What one count takes once the route's own earlier products are used first.
function M.keepTake(made, item, qty)
    local pool = made[item] or 0
    local fromMade = qty < pool and qty or pool
    made[item] = pool - fromMade
    return qty - fromMade
end

-- How much of a painted span is still ahead of `skill`: none once passed, all where the
-- paint began it, else its expected crafts left over its expected crafts.
function M.keepShare(line, span, skill)
    if span.gap or span.to <= skill then return 0 end
    if span.from >= skill then return 1 end
    local r = type(line.bySpell) == "table" and line.bySpell[span.recipe] or nil
    local all = r and stepCrafts(r, span.from, span.to) or 0
    if all <= 0 then return 1 end
    return stepCrafts(r, skill, span.to) / all
end

-- A painted step's parts made since the paint, `step` its `sides` and `needs` still ahead: units of
-- a part held past what the route draws of it (`spare(item, most)` hands them out once) are needed
-- themselves, and what their making would have taken no more, from the part nearest the step down.
function M.keepMade(step, spare)
    local idle = {}
    for i = #step.sides, 1, -1 do
        local side = step.sides[i]
        local makes = side.crafts * side.yield
        local held = spare(side.item, makes)
        local over = math.min(idle[side.item] or 0, makes - held)
        idle[side.item] = (idle[side.item] or 0) - over
        local cut = floor((held + over) / side.yield)
        side.crafts = side.crafts - cut
        for _, g in ipairs(cut > 0 and side.reagents or {}) do
            local item = g.item or g[1]
            idle[item] = (idle[item] or 0) + (g.qty or g[2]) * cut
        end
        if held > 0 then step.needs[#step.needs + 1] = { item = side.item, qty = held } end
    end
    for _, n in ipairs(step.needs) do
        local less = math.min(idle[n.item] or 0, n.qty)
        n.qty, idle[n.item] = n.qty - less, (idle[n.item] or 0) - less
    end
end

-- The last paint's own plans, as its material rows count them, with its steps' one-offs. A
-- point gained since only trims them, never drops them: a span passed is left out and the
-- one the skill stands in counts its share still ahead, needs rounded up, output down. What was
-- made since for its steps stands in those needs (M.keepMade), and a recipe learned since is known.
function M.keepPainted(c, line, lineId, name, skill, own)
    local made, once, steps, drawn = {}, {}, {}, {}
    for k, span in ipairs(c.display) do
        local plan = c.plans[k]
        local share = plan and M.keepShare(line, span, skill) or 0
        if share > 0 then
            M.keepCrafts(own.crafts, span.recipe, ceilOf(plan.shown * share))
            local step = { needs = {}, sides = {} }
            for _, side in ipairs(plan.sides) do
                local crafts, yield = ceilOf(side.crafts * share), tonumber(side.yield) or 0
                if crafts > 0 and yield > 0 then
                    step.sides[#step.sides + 1] = { recipe = side.recipe, item = side.item,
                        crafts = crafts, yield = yield, reagents = side.reagents }
                else
                    M.keepCrafts(own.crafts, side.recipe, crafts)
                end
            end
            for i, n in ipairs(plan.needs) do
                local qty = M.keepTake(made, n.item, ceilOf(n.qty * share))
                step.needs[i], drawn[n.item] = { item = n.item, qty = qty }, (drawn[n.item] or 0) + qty
            end
            steps[#steps + 1] = step
            if plan.output then
                made[plan.output.item] = (made[plan.output.item] or 0)
                    + floor(plan.output.qty * share + EPS)
            end
            for item, n in pairs(plan.left or {}) do
                made[item] = (made[item] or 0) + floor(n * share + EPS)
            end
        end
    end
    local ctx, past = M.keep.ctx, {}
    local function spare(item, most)
        if past[item] == nil then
            ctx.carried = ctx.carried or ask(BBB.CraftCarried, BBB) or { byId = {} }
            past[item] = math.max(0, haveOf(item, ctx.carried) - (drawn[item] or 0))
        end
        local n = floor(math.min(past[item], most))
        past[item] = past[item] - n
        return n
    end
    for _, step in ipairs(steps) do
        M.keepMade(step, spare)
        for _, side in ipairs(step.sides) do
            M.keepCrafts(own.crafts, side.recipe, side.crafts)
            own.makes[side.item] = (own.makes[side.item] or 0) + side.crafts * side.yield
        end
        for _, n in ipairs(step.needs) do M.keepAdd(own.need, n.item, n.qty, lineId, name) end
    end
    local known = M.keepKnown(name)
    for _, step in ipairs(c.vm.steps) do
        if not step.gap and step.to > skill then
            M.keepOneOffs(line, step.recipe, step.known or known[step.recipe], own.need, lineId, name, once)
            for _, side in ipairs(step.sideCrafts or {}) do
                M.keepOneOffs(line, side.recipe, side.known or known[side.recipe], own.need, lineId, name, once)
            end
        end
    end
end

-- What makes each item in the line with no solve: a recipe the character knows, not left out
-- of the route and not one whose product the player buys ready-made, the book's first; then,
-- for what none of the line's makes, a recipe another of its professions knows (the route's
-- makers from outside the line), never one of the game's conversions.
function M.keepMakers(line, lineId, known)
    local opts, makers = M.optionsOf(lineId), {}
    local reagents, seen = {}, {}
    for _, r in ipairs(type(line.recipes) == "table" and line.recipes or {}) do
        local item = r.output and (r.output.item or r.output[1]) or nil
        if item ~= nil and makers[item] == nil and known[r.spell] and not opts.struck[r.spell]
            and not opts.buy[item] then
            makers[item] = r
        end
        for _, g in ipairs(r.reagents or {}) do
            local id = g.item or g[1]
            if id ~= nil and not seen[id] then seen[id], reagents[#reagents + 1] = true, id end
        end
    end
    sort(reagents)
    for _, m in ipairs(M.makersFrom(lineId, lineNameOf(lineId), reagents, opts.buy,
        function(m) return not m.convert end)) do
        local item = m.r.output.item or m.r.output[1]
        if makers[item] == nil then makers[item] = m.r end
    end
    return makers
end

-- `count` crafts of a recipe's reagents; a reagent a maker can make keeps that maker's own reagents
-- too, a level at a time to `depth`, since only a solve says which of the two a route takes.
function M.keepReagents(r, count, makers, need, made, lineId, name, depth, crafts)
    M.keepCrafts(crafts, r.spell, count)
    for _, g in ipairs(r.reagents or {}) do
        local item = g.item or g[1]
        local n = M.keepTake(made, item, (g.qty or g[2]) * count)
        M.keepAdd(need, item, n, lineId, name, depth < M.KEEP_SIDE_DEPTH and n or nil)
        local maker = depth > 0 and n > 0 and makers[item] or nil
        local per = maker and (maker.output.qty or maker.output[2]) or nil
        if per ~= nil and per > 0 then
            M.keepReagents(maker, ceilOf(n / per), makers, need, made, lineId, name, depth - 1, crafts)
        end
    end
end

-- Before any paint: each stored span's expected crafts times its recipe's own reagents, and
-- the reagents of each of those a known recipe makes (M.keepReagents). A recipe whose known
-- state was never read keeps its teaching item.
function M.keepStored(line, lineId, name, spans, own)
    local need, known = own.need, M.keepKnown(name)
    local makers = M.keepMakers(line, lineId, known)
    local made, once = {}, {}
    for _, span in ipairs(spans) do
        local r = type(line.bySpell) == "table" and line.bySpell[span.recipe] or nil
        if r ~= nil then
            local shown = roundHalf(stepCrafts(r, span.from, span.to))
            if shown < span.to - span.from then shown = span.to - span.from end
            M.keepReagents(r, shown, makers, need, made, lineId, name, M.KEEP_SIDE_DEPTH, own.crafts)
            if r.output then
                local item = r.output.item or r.output[1]
                made[item] = (made[item] or 0) + (r.output.qty or r.output[2]) * shown
            end
            M.keepOneOffs(line, span.recipe, known[span.recipe], need, lineId, name, once)
        end
    end
end

-- The books the ranks on the way to `target` are learned from, where no trainer teaches them and a
-- route is held (`c` the line's cache, or nil).
function M.keepRankBooks(p, c, target, need)
    local held = c ~= nil and c.held or parseHeld(ask(BBB.LevelingHeld, BBB, p.line))
    if held == nil or #held == 0 then return end
    for _, at in ipairs(ceilingsOf(p.skill, target, p.maxRank) or {}) do
        local _, item = ask(BBB.LevelingRankSource, BBB, p.line, at)
        if item ~= nil then M.keepAdd(need, item, 1, p.line, p.name) end
    end
end

-- Whether the last paint stands for the route held at `skill`: never a preview's, only while
-- the route it drew is the one held, under the options in force and for the end in force,
-- and drawn at or below the skill.
function M.paintStands(c, lineId, skill, target)
    return c ~= nil and not c.preview and c.vm ~= nil and c.vm.steps ~= nil and c.plans ~= nil
        and c.display ~= nil and type(c.skill) == "number" and c.skill <= skill and c.target == target
        and c.paintHeld == c.heldText and c.options == M.optionsOf(lineId).mark
end

function M.keepLine(p, own)
    local lineId, skill, maxRank = p.line, p.skill, p.maxRank
    local line = bookLine(lineId)
    if line == nil or skill >= line.cap then return end
    local target = whole(tonumber((ask(BBB.LevelingTarget, BBB, lineId))), 1, line.cap)
    if target == nil or target <= skill then target = defaultEnd(skill, maxRank, line.cap) end
    local c = M.pressCache(lineId)
    if c ~= nil and c.preview then c = nil end
    M.keepRankBooks(p, c, target, own.need)
    if M.paintStands(c, lineId, skill, target) then
        M.keepPainted(c, line, lineId, p.name, skill, own)
        return
    end
    local spans = c ~= nil and c.held or nil
    if spans == nil then spans = parseHeld(ask(BBB.LevelingHeld, BBB, lineId)) end
    if spans ~= nil and #spans > 0 then
        M.keepStored(line, lineId, p.name, trimmed(spans, skill, target), own)
    end
end

-- The keep by item, `{ count, maybe, line, name }` (line and name only where one route alone needs
-- it), the crafts it is for by spell (`M.keep.crafts`) and what those make for its steps by item
-- (`M.keep.makes`), kept until a listener or a paint moves them.
function M.keepMap()
    local state = M.keep
    local fresh = state.map ~= nil and state.gen == generation
    if fresh then
        for _, list in ipairs(M.keepLists) do
            for lineId in pairs(list) do
                if state.vms[lineId] ~= M.keepVm(lineId) then fresh = false end
            end
        end
    end
    if fresh then return state.map end
    local need, vms, crafts, makes = {}, {}, {}, {}
    for _, list in ipairs(M.keepLists) do
        for lineId in pairs(list) do vms[lineId] = M.keepVm(lineId) end
    end
    -- Each profession's keep is counted apart: one that raises adds none of its half-summed
    -- count and keeps its last whole one until a change is heard.
    state.ctx = {}
    state.lines = state.lines or {}
    for _, p in ipairs(ask(BBB.LevelingProfessions, BBB) or {}) do
        local own = { need = {}, crafts = {}, makes = {} }
        if pcall(M.keepLine, p, own) then
            state.lines[p.line or 0] = own
        else
            own = state.lines[p.line or 0] or { need = {}, crafts = {}, makes = {} }
        end
        for item, entry in pairs(own.need) do
            M.keepAdd(need, item, entry.count, entry.line, entry.name, entry.maybe)
        end
        for spell, n in pairs(own.crafts) do M.keepCrafts(crafts, spell, n) end
        for item, n in pairs(own.makes) do makes[item] = (makes[item] or 0) + n end
    end
    state.ctx = nil
    local parts = {}
    for item, entry in pairs(need) do
        parts[#parts + 1] = item .. ":" .. entry.count .. ":" .. entry.maybe .. ":" .. tostring(entry.line)
    end
    for spell, n in pairs(crafts) do parts[#parts + 1] = "s" .. spell .. ":" .. n end
    sort(parts)
    local sig = concat(parts, ",")
    if sig ~= (state.sig or "") then state.serial = state.serial + 1 end
    state.map, state.crafts, state.gen, state.vms, state.sig = need, crafts, generation, vms, sig
    state.makes = makes
    return need
end

--- What this character's held leveling routes still need, for Needs.lua: `{ [itemId] = { count,
--- maybe, name } }` (`maybe`, how many of them only a recipe that makes one of the materials would
--- take, where no paint says yet that the route makes it; `name` the profession's where its route
--- alone needs the item), the crafts that is for, `{ [spellId] = crafts }`, a number that moves
--- when either does, and what the routes still make for their own steps, `{ [itemId] = units }`.
--- Read them only. Never starts a solve or a walk.
function BBB:LevelingRouteNeeds()
    local need = M.keepMap()
    return need, M.keep.crafts, M.keep.serial, M.keep.makes
end

--- The held routes one by one, for the craft queue's own Shop missing: `{ { line, list, crafts, makes } }`,
--- the profession, the name of the shopping list its press writes, and its crafts and what they make for
--- its steps, both as BBB:LevelingRouteNeeds has them. Read them only.
function BBB:LevelingRouteLists()
    M.keepMap()
    local out = {}
    for _, p in ipairs(ask(BBB.LevelingProfessions, BBB) or {}) do
        local own = M.keep.lines[p.line]
        if own ~= nil and p.name ~= nil and next(own.crafts) ~= nil then
            out[#out + 1] = { line = p.line, list = self:LevelingShopListName(p.name), crafts = own.crafts,
                makes = own.makes }
        end
    end
    return out
end

--- What the crafts `keys` ({ ["s:<spell>"] = true }) take beside their materials, one each:
--- `{ [itemId] = true }`, the camp station a recipe is made at and its tools, a tool by the item the
--- character carries for it, else the one bought for it, and none it wears. `carried`, a
--- BBB:CraftCarried reading, is taken where none is given.
function BBB:LevelingToolsOf(keys, carried)
    local need, once, was = {}, {}, M.keep.ctx
    M.keep.ctx = { carried = carried }
    for key in pairs(keys) do
        local spell = tonumber(key:match("^s:(%d+)$"))
        local lineId = spell and ask(BBB.LevelingBookLineOfSpell, BBB, spell)
        local line = lineId and bookLine(lineId)
        if line then pcall(M.keepOneOffs, line, spell, true, need, lineId, nil, once, true) end
    end
    M.keep.ctx = was
    return once
end

-- ── The step banner's own model ─────────────────────────────────────────────
-- While the step banner is shown and its route's profession window is open, the model its
-- Craft press reads is kept current with the page shut: the page's own build (M.viewModel) of
-- the route held for the end, the pricing and the options in force, trimmed to the skill and
-- walked quickly once, into a shadow of the line's cache. What the build writes lands on the
-- shadow and what it reads unwritten is the page's own, so the page's next paint reads what it
-- would have read with no banner: the build makes, meets and drops no job, holds no route in the
-- store and touches no offer, notice, decline or moved cost.

M.quiet, M.quietFailed, M.builds = {}, {}, 0

-- A shadow of the line's cache for a quiet build, which writes no route held on it: it reads the
-- page's, or where no page cache holds one, the store's, read for this build (a preview's cache
-- is no learned line's route). Every change of either goes through `hold`, which drops it.
function M.shadowOf(lineId)
    local c = caches[lineId]
    if c == nil or c.preview or c.held == nil then
        c = {}
        heldSpans(c, lineId)
    end
    return setmetatable({ quiet = true }, { __index = c })
end

-- The built model the presses, the keep and the banner read for a line: the page's last
-- paint, or the banner's last quiet build where that was made after it (an input can move
-- with no change heard, so not by generation) and at or under the skill now (a skill fallen
-- under it, the profession dropped and learned again, leaves the page's); nil where neither
-- exists.
function M.pressCache(lineId)
    local c, q = caches[lineId], M.quiet[lineId]
    if q ~= nil and (c == nil or c.vm == nil or (q.built or 0) > (c.built or 0))
        and M.quietUnder(q, lineId) then
        return q
    end
    return c
end

function M.quietUnder(q, lineId)
    local skill = whole((ask(BBB.LevelingSkill, BBB, lineId)), 0, SKILL_MAX)
    return skill ~= nil and type(q.skill) == "number" and q.skill <= skill
end

M.keepLists = { caches, M.quiet }

function M.keepVm(lineId)
    local x = M.pressCache(lineId)
    return x and x.vm
end

-- Whether a built model is still the one the Craft press reads: built since the last change
-- anything the route reads was heard, at the skill, rank and end in force, for the route held
-- under the options and the pricing in force.
function M.modelCurrent(x, lineId, skill, maxRank, target)
    return M.paintStands(x, lineId, skill, target) and x.gen == generation and x.skill == skill
        and x.maxRank == maxRank and x.bagAt == (M.bagMark or 0) and M.knownStands(x)
        and x.pricing == M.pricingNow(bookLine(lineId))
end

-- The pricing mark a route of book line `line` is built under now, as the page's memo
-- (BBB:LevelingQuoteMemo) carries the player's pricing. Its writers hear no event, so it is read.
function M.pricingNow(line)
    local all, _, items = ask(BBB.LevelingBasis, BBB)
    return M.pricingOf({ basis = all ~= "buyout" and "market" or nil, basisFor = items }, line).mark
end

-- The recipe index ends its paced walk with no event, so the counts the build read are asked
-- again, as the page's own cache does.
function M.knownStands(x)
    local name = x.lineName
    return name ~= nil and x.knownCount == knownCount(name) and x.otherKnown == M.otherKnownMark(name)
end

-- M.modelCurrent at the skill, rank and end in force now.
function M.isCurrent(x, lineId)
    local line = bookLine(lineId)
    if x == nil or line == nil then return false end
    local skill, maxRank = ask(BBB.LevelingSkill, BBB, lineId)
    skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
    if skill == nil or maxRank == nil then return false end
    return M.modelCurrent(x, lineId, skill, maxRank, M.endOf(lineId, line, skill, maxRank))
end

--- Whether the model the Craft press reads for profession `lineId` (BBB:LevelingCraftStep) is
--- still current: built since the last change the route reads was heard, at the skill, rank,
--- end and bags in force, for the route held under the options in force. Reads only.
function BBB:LevelingCraftCurrent(lineId)
    return M.isCurrent(M.pressCache(lineId), lineId)
end

-- What a failed quiet build is kept under: it is not tried again until one of these moves.
function M.quietStamp(lineId, skill, maxRank, target)
    local name = lineNameOf(lineId)
    return generation .. "|" .. skill .. "|" .. maxRank .. "|" .. target .. "|"
        .. M.optionsOf(lineId).mark .. "|" .. (name and knownCount(name) or 0) .. "|"
        .. (name and M.otherKnownMark(name) or "") .. "|" .. M.pricingNow(bookLine(lineId))
end

--- Keep the model the step banner's Craft press reads current for profession `lineId`: where
--- neither the page's last paint nor the last quiet build is current (M.modelCurrent), one
--- quiet build. Only while that profession's window, or the one its current step crafts in, is
--- open, or, with `anyWindow` true, for
--- Shop missing's own click whatever the window; never in a fight or while a batch is
--- watched. Answers "built" or "current", or nil where none stands: no route held for the end,
--- the pricing and the options in force, one that cannot be walked or has no step to craft,
--- no usable figures, or not now. One that answered nothing is not built again until
--- something the route reads changes.
function BBB:LevelingBannerRefresh(lineId, anyWindow)
    local line = bookLine(lineId)
    if line == nil or inCombat() or ask(BBB.CraftObserve, BBB) == "pending" then return nil end
    local skill, maxRank = ask(self.LevelingSkill, self, lineId)
    skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
    local lineName = lineNameOf(lineId)
    if skill == nil or maxRank == nil or skill >= line.cap or lineName == nil then return nil end
    if anyWindow ~= true then
        local open, child = ask(BBB.CraftOpenLineNames, BBB)
        if open == nil and child == nil then return nil end
        if open ~= lineName and child ~= lineName then
            -- The window the current step crafts in is as good as the line's own: a side craft
            -- in another profession's window.
            local plan = ask(self.LevelingCraftStep, self, lineId)
            local craftsIn = type(plan) == "table" and plan.line or nil
            if craftsIn == nil or (open ~= craftsIn and child ~= craftsIn) then return nil end
        end
    end
    local target = M.endOf(lineId, line, skill, maxRank)
    local x = M.pressCache(lineId)
    if x ~= nil and M.modelCurrent(x, lineId, skill, maxRank, target) then return "current" end
    local stamp = M.quietStamp(lineId, skill, maxRank, target)
    if M.quietFailed[lineId] == stamp then return nil end
    local ok, vm, q = pcall(M.viewModel, self, lineId, nil, nil, true)
    if ok and type(vm) == "table" and type(q) == "table" and q.quiet
        and M.modelCurrent(q, lineId, skill, maxRank, target) then
        M.quiet[lineId], M.quietFailed[lineId] = q, nil
        return "built"
    end
    M.quietFailed[lineId] = stamp
    return nil
end

-- ── The route held, at an open trainer ──────────────────────────────────────

--- The page's model of the route held for profession `lineId`, as it stands once a solve has met
--- every fee it was a guess of (LevelingObserve.lua's LevelingGuesses, whichever session held it):
--- the page's own build and its solve in the same turns, with the page shut. A route nothing says
--- what it was worked out on waits for one solve too. `nil, "solving"` while that solve runs, one the
--- route waits for does, or the page's own job goes first; nil where the character holds no route
--- there, none can be followed, or no solve can run to check its guesses (no prices). Asked again at
--- each change the watchers hear; a nil `lineId`, once the window closes, ends it.
function BBB:LevelingAtTrainer(lineId)
    S.trainer, S.waits = nil, false
    -- A profession not learned keeps its preview's cache.
    if bookLine(lineId) == nil or ask(self.LevelingSkill, self, lineId) == nil
        or #heldSpans(M.cacheFor(lineId, nil), lineId) == 0 then
        return nil
    end
    local job = S.job
    if job ~= nil and job.line ~= lineId and onScreen(job.line) then
        S.waits = true
        return nil, "solving"
    end
    S.trainer = lineId
    local shown = S.line
    local vm, c = M.viewModel(self, lineId)
    S.line = shown
    job = S.job
    local route = vm ~= nil and vm.state == "route"
    local unmet = route and (M.guessesOf(c, lineId) == nil
        or M.guessShown(c, lineId, trimmed(c.held, vm.skill), c.shown or c.eval))
    if job ~= nil and job.kind == "solve" and job.line == lineId and (not route or unmet) then
        return nil, "solving"
    end
    S.trainer = nil
    return route and not unmet and vm or nil
end

-- ── The route held, for the step banner ─────────────────────────────────────
-- What the banner beside the game draws, read only from what is held: the steps of the last
-- model built (the page's paint or the banner's quiet build) while it stands for the route
-- held, trimmed to the skill, else the stored spans with the book's expected crafts. Never a
-- solve, a walk, a price or a view model, so no job is made for it.

-- A painted step the skill now stands inside: from the skill, its crafts the book's for the
-- points left, never under them; a gap from the skill too.
function M.bannerFrom(step, skill, line, first)
    if step.from >= skill and (step.current or not first) then return step end
    local out = {}
    for k, v in pairs(step) do out[k] = v end
    out.current = first or nil
    if step.from < skill and step.gap then
        out.from = skill
    elseif step.from < skill then
        local r = type(line.bySpell) == "table" and line.bySpell[step.recipe] or nil
        local shown = r and roundHalf(stepCrafts(r, skill, step.to)) or 0
        if shown < step.to - skill then shown = step.to - skill end
        out.from, out.craftsShown, out.made, out.covers = skill, shown, nil, nil
    end
    return out
end

-- A painted step without what the character got since the paint: its recipe (by `known`, nil where
-- none was learned), its rank, and of the current step (`first`) the tool, the next one missing in its
-- place.
function M.sincePaint(step, known, maxRank, line, first)
    local recipe = known ~= nil and not step.gap and not step.known and known[step.recipe] == true
    local rank = type(step.rank) == "table" and step.rank.at < maxRank
    local owed = first and type(step.tools) == "table" and step.tools[1] or nil
    local missing = owed ~= nil and M.missingTool(step, line) or nil
    local tool = owed ~= nil and missing ~= owed.item
    if not (recipe or rank or tool) then return step end
    local out = {}
    for k, v in pairs(step) do out[k] = v end
    out.marks = {}
    if recipe then out.known, out.learn = true, nil end
    if rank then out.rank = nil end
    if tool then out.tools = missing ~= nil and { { item = missing } } or nil end
    for _, mark in ipairs(step.marks or {}) do
        local done = recipe and (mark == "learn" or mark == "scroll") or rank and mark == "rank"
            or tool and missing == nil and mark == "tool"
        if not done then out.marks[#out.marks + 1] = mark end
    end
    return out
end

-- The stored spans as the page splits them, each with what the book and the character's own
-- reads say of it without a walk: its recipe, its points, its expected crafts, the rank it
-- opens, whether it is known, and how it is learned.
function M.bannerStored(lineId, line, lineName, skill, maxRank, target, spans)
    local ceilings = ceilingsOf(skill, target, maxRank)
    local display = displaySpans(trimmed(spans, skill, target), skill, target, ceilings)
    local read = lineName ~= nil and linesRead(lineName)
    local known = read and knownSpells(lineName) or {}
    local carried = nil
    local steps, ci, learned = {}, 1, {}
    for _, span in ipairs(display) do
        local step
        if span.gap then
            step = { key = "gap:" .. span.to, gap = true, from = span.from, to = span.to }
        else
            local r = type(line.bySpell) == "table" and line.bySpell[span.recipe] or nil
            local shown = r and roundHalf(stepCrafts(r, span.from, span.to)) or 0
            if shown < span.to - span.from then shown = span.to - span.from end
            step = { key = "s:" .. span.recipe .. ":" .. span.to, recipe = span.recipe,
                from = span.from, to = span.to, name = spellName(span.recipe),
                output = r and r.output and (r.output.item or r.output[1]) or nil,
                craftsShown = shown, known = read and known[span.recipe] == true, marks = {} }
            while ceilings[ci] ~= nil and span.from >= ceilings[ci] do
                if step.rank == nil then step.rank = { at = ceilings[ci] } end
                ci = ci + 1
            end
            if read and not step.known and r ~= nil and not learned[span.recipe] then
                learned[span.recipe] = true
                local scroll = type(r.scroll) == "table" and r.scroll or nil
                if scroll ~= nil then
                    carried = carried or ask(BBB.CraftCarried, BBB) or { byId = {} }
                    step.learn = { kind = "scroll", item = scroll.item,
                        held = haveOf(scroll.item, carried) > 0 }
                else
                    step.learn = { kind = "trainer" }
                end
                step.marks[1] = "learn"
            end
            -- A tool held nowhere, for the current step alone: a later one may be made on the way.
            local missing = #steps == 0 and r ~= nil and M.missingTool(step, line) or nil
            if missing ~= nil then step.tools = { { item = missing } } end
        end
        if #steps == 0 then step.current = true end
        steps[#steps + 1] = step
    end
    return steps
end

-- Whether the next rank is what comes next: the skill at the rank trained, no end of the player's
-- own, and that rank seen at a trainer, who asks no higher level than this character's.
function M.rankNext(lineId, line, skill, maxRank)
    if skill < maxRank or maxRank >= line.cap or ask(BBB.LevelingTarget, BBB, lineId) ~= nil then return false end
    local fee, level = ask(BBB.LevelingRankFact, BBB, lineId, floor(maxRank / RANK_STEP) + 1)
    return fee ~= nil and (level == nil or level <= characterLevel())
end

-- Whether the route offered on the page still crafts something else than the one held somewhere from
-- `skill` to `target`: once its points are behind, the offer says nothing.
function M.offerAhead(page, skill, target)
    local function at(spans, point)
        for _, span in ipairs(spans) do
            if span.from <= point and point < span.to then return span.recipe end
        end
        return nil
    end
    for point = skill, target - 1 do
        if at(page.offer.steps, point) ~= at(page.held or {}, point) then return true end
    end
    return false
end

--- The route held for profession `lineId`, for the step banner: `{ line, name, skill, maxRank,
--- target, cap, state, steps, painted, craft, vm, unbuilt }`. `state` is "route", "no_route",
--- "at_cap" or "unread"; `steps` run from the skill to the route's end, the first the current
--- one, each the page's own step fields; `painted` where they are a built model's (the page's
--- last paint, or the banner's last quiet build where that is the newer), `vm`; `craft` where
--- that model is still the one the Craft press reads (BBB:LevelingCraftStep, M.modelCurrent);
--- `unbuilt` where a quiet build since the last change the route reads gave none; `done` where the
--- route last held ends at or under the skill, or the skill is the cap; `rankNext` where such a
--- route waits on nothing but the next rank (M.rankNext); `offer` while the page
--- offers a better route than the one held and it still differs from the skill on. nil where the
--- book has no such profession or the character has none of it. Reads only; never starts a
--- solve, a walk or a price read.
function BBB:LevelingBannerRoute(lineId)
    local line = bookLine(lineId)
    if line == nil then return nil end
    local skill, maxRank = ask(self.LevelingSkill, self, lineId)
    skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
    if skill == nil or maxRank == nil then return nil end
    local target = whole(tonumber((ask(self.LevelingTarget, self, lineId))), 1, line.cap)
    if target == nil or target <= skill then target = defaultEnd(skill, maxRank, line.cap) end
    local lineName = lineNameOf(lineId)
    local out = { line = lineId, name = lineName, skill = skill, maxRank = maxRank,
        target = target, cap = line.cap, state = "route", steps = {} }
    if skill >= line.cap then
        out.state, out.done = "at_cap", true
        return out
    end
    local page = caches[lineId]
    out.offer = (page ~= nil and not page.preview and page.offer ~= nil and not page.offerHidden
        and page.heldEnd == target and M.offerAhead(page, skill, target)) or nil
    local c, ended = M.pressCache(lineId), nil
    if c ~= nil and c.preview then c = nil end
    if M.paintStands(c, lineId, skill, target) then
        local first = true
        local learned = lineName ~= nil and c.knownCount ~= knownCount(lineName) and knownSpells(lineName) or nil
        for _, step in ipairs(c.vm.steps) do
            if step.to > skill then
                out.steps[#out.steps + 1] = M.bannerFrom(M.sincePaint(step, learned, maxRank, line, first), skill,
                    line, first)
                first = false
            end
        end
        out.painted, out.vm = true, c.vm
        out.craft = M.modelCurrent(c, lineId, skill, maxRank, target) and c.vm.steps[1] ~= nil
            and out.steps[1] ~= nil and c.vm.steps[1].key == out.steps[1].key
    else
        local spans, endSkill, pricing, options
        if c ~= nil and c.held ~= nil then
            spans, endSkill, pricing, options = c.held, c.heldEnd, c.heldPricing, c.heldOptions
        else
            spans, endSkill, pricing, options = parseHeld(ask(self.LevelingHeld, self, lineId))
        end
        ended = endSkill
        -- Only a route the page would follow: for the end, the pricing and the options in force.
        if spans ~= nil and #spans > 0 and endSkill == target and pricing == M.pricingNow(line)
            and (options or "") == M.optionsOf(lineId).mark then
            out.steps = M.bannerStored(lineId, line, lineName, skill, maxRank, target, spans)
        end
    end
    if #out.steps == 0 then
        out.state = (lineName == nil or not linesRead(lineName)) and "unread" or "no_route"
        out.done = (type(ended) == "number" and ended <= skill) or nil
        out.rankNext = out.done and M.rankNext(lineId, line, skill, maxRank) or nil
    end
    out.unbuilt = not out.craft
        and M.quietFailed[lineId] == M.quietStamp(lineId, skill, maxRank, target)
    return out
end
