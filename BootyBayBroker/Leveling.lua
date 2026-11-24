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
-- lists only inside LevelingShopMissing and LevelingQueueNext. The view model holds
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
local CAST_COPPER = 60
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
-- end and the pricing it was solved for, is not followed.
local HELD_RULE = "4;"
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

local USABLE = {
    known = true, trainer = true, scroll_held = true, scroll = true, unseen = true,
}

-- The route's pricing and its material rows, kept off the file's locals; `reads` holds each
-- book line's items by the line's own table.
local M = { auction = { buyout = true, market = true }, reads = setmetatable({}, { __mode = "k" }),
    learnable = { trainer = true, scroll = true, scroll_held = true, scroll_unpriced = true,
        unseen = true } }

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

local function secondsOf(totals)
    return floor((tonumber(totals.effort) or 0) / CAST_COPPER + 0.5)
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
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    local legacy = global("GetSpellInfo")
    if legacy then
        local ok, name = pcall(legacy, spellId)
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
-- recipe items and the station items. Built once a line.
function M.readsOf(line)
    local reads = M.reads[line]
    if reads ~= nil then return reads end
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
    end
    M.reads[line] = reads
    return reads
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
    return { all = all, changed = #ids, except = except, mark = mark }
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

-- The stored text: the mark, the end the route was solved for and the pricing it was
-- solved under (`@<end>:<pricing>`), then its spans. Answers the spans, that end and that
-- pricing, or nil for anything else.
local function parseHeld(text)
    if type(text) ~= "string" or text:sub(1, #HELD_RULE) ~= HELD_RULE then return nil end
    local spans, last, endSkill, pricing = {}, nil, nil, nil
    for cell in text:sub(#HELD_RULE + 1):gmatch("[^,]+") do
        if endSkill == nil then
            local at, mark = cell:match("^@(%d+):(.+)$")
            endSkill = whole(tonumber(at), 1, SKILL_MAX)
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
    return spans, endSkill, pricing
end

local function heldText(spans, endSkill, pricing)
    local parts = { "@" .. tostring(endSkill) .. ":" .. tostring(pricing) }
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

-- Hold `spans` for the line, followed to `endSkill` under `pricing`: in the session always,
-- in the store with that end and pricing while it fits.
local function hold(c, lineId, spans, endSkill, pricing)
    c.held, c.heldEnd, c.heldPricing = spans, endSkill, pricing
    local text = heldText(spans, endSkill, pricing)
    if text == c.heldText then return end
    c.heldText = text
    if callable(BBB.LevelingSetHeld) then
        local ok, written = false, false
        if #spans > 0 then ok, written = pcall(BBB.LevelingSetHeld, BBB, lineId, text) end
        -- Too long to store: an older route must not come back after a reload.
        if not (ok and written == true) then pcall(BBB.LevelingSetHeld, BBB, lineId, nil) end
    end
end

-- The held spans, read from the store with the end and the pricing they were solved for
-- (`c.heldEnd`, `c.heldPricing`) at a session's first paint.
local function heldSpans(c, lineId)
    if c.held == nil then
        local text = ask(BBB.LevelingHeld, BBB, lineId)
        local spans, endSkill, pricing = parseHeld(text)
        c.held, c.heldEnd, c.heldPricing = spans or {}, endSkill, pricing
        c.heldText = type(text) == "string" and text or nil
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
    return tonumber(level) or 0
end

local function pairCopy(g)
    local item, qty = g.item or g[1], g.qty or g[2]
    return { item = item, qty = qty }
end

-- How one book recipe may be learned: its state, and for one that can be its first skill,
-- its fee and what the view says about learning it. With `ctx.ceiling`, an item learned
-- above it answers "above" before its price is read.
local function learnState(ctx, r)
    local spell = r.spell
    local skill = ctx.skill
    if ctx.known[spell] then return "known", skill > 1 and skill or 1, 0 end
    local tSkill, tFee, tAt = ask(BBB.LevelingTrainerFact, BBB, spell)
    tSkill, tFee = whole(tonumber(tSkill), 0), whole(tonumber(tFee), 0)
    if tSkill ~= nil and tFee ~= nil then
        return "trainer", tSkill > 1 and tSkill or 1, ctx.priced and tFee or 0,
            { kind = "trainer", seen = true, skill = tSkill, fee = tFee, at = tAt }
    end
    -- No item the game still has teaches it: only a trainer's listing brings it in.
    if r.orphan then return "no_source" end
    local scroll = r.scroll
    if type(scroll) == "table" then
        local from = scroll.skill > 1 and scroll.skill or 1
        local learn = { kind = "scroll", item = scroll.item, bop = scroll.bop == true,
            rep = scroll.rep == true, level = scroll.level }
        -- The gates first: holding the item proves none of them.
        if scroll.rep or (scroll.spec ~= nil and not specKnown(scroll.spec))
            or (scroll.level ~= nil and scroll.level > ctx.level) then
            return "scroll_gated"
        end
        if ctx.ceiling ~= nil and from > ctx.ceiling then return "above" end
        local figure = quote(scroll.item, ctx.memo)
        -- Held or not, a fresh solve reads the item's price alone: buying it is a bag change.
        learn.sig = "scroll:" .. tostring(ctx.priced and figure and figure.copper or "-")
        if carriedOf(ctx.carried, scroll.item) > 0 then
            learn.held = true
            return "scroll_held", from, 0, learn
        end
        if not ctx.priced then return "scroll", from, 0, learn end
        if figure == nil then return "scroll_unpriced", from, 0, learn end
        learn.figure = figure
        return "scroll", from, figure.copper, learn
    end
    local guess = r.minSkill or r.yellow
    local from = guess > 1 and guess or 1
    -- A trainer window that listed every service, up to a skill past this guess, and not
    -- this recipe: that trainer does not teach it.
    if ctx.visitFull and ctx.trainerTop ~= nil and from <= ctx.trainerTop then
        return "not_at_trainer"
    end
    return "unseen", from, 0, { kind = "trainer", seen = false, skill = from }
end

-- How one book recipe may be used (model-spec section 2): the route's own checks, then how
-- it is learned.
local function recipeState(ctx, r)
    if r.cooldown ~= nil then return "cooldown" end
    if r.place ~= nil then return "place" end
    if ctx.mismatched[r.spell] then return "mismatch" end
    return learnState(ctx, r)
end

-- A camp station: free when its item is in the bags, else that item's figure; nil when
-- the book names no item or nothing prices it.
local function stationOf(ctx, key)
    local cached = ctx.stations[key]
    if cached ~= nil then return cached or nil end
    local entry = ask(BBB.LevelingBookStation, BBB, key)
    local item = type(entry) == "table" and entry.item or nil
    local st = false
    if item ~= nil then
        local figure = quote(item, ctx.memo)
        local sig = tostring(ctx.priced and figure and figure.copper or "-")
        if carriedOf(ctx.carried, item) > 0 then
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
    ctx.visitFull, ctx.trainerTop = full == true, whole(tonumber(top), 0)
    ctx.info, ctx.stations, ctx.figures, ctx.itemIds, ctx.oneOffSig = {}, {}, {}, {}, {}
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
                effort = (tonumber(r.cast) or 0) * CAST_COPPER,
                reagents = {}, state = state, tentative = state == "unseen" or nil }
            for i, g in ipairs(r.reagents) do rec.reagents[i] = pairCopy(g) end
            if r.output then rec.output = pairCopy(r.output) end
            if station ~= nil then
                rec.needs = { r.station }
                oneOffs[r.station] = { fee = station.fee }
                ctx.oneOffSig[r.station] = station.sig
            end
            recipes[#recipes + 1] = rec
            ctx.info[r.spell] = { state = state, from = from, fee = fee, learn = learn,
                station = station, book = r, effort = rec.effort }
        end
    end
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
    local keep = KEEP
    for _, rec in ipairs(recipes) do
        local out = rec.output
        local vend = out and items[out.item] and out.qty * items[out.item].sell or 0
        if vend > 0 and keep * vend > KEEP_OF_EFFORT * rec.effort then
            keep = KEEP_OF_EFFORT * rec.effort / vend
        end
    end
    return { skill = ctx.skill, target = ctx.target, boost = 0, recipes = recipes, items = items,
        oneOffs = oneOffs, states = states, keep = keep,
        tidy = { step = TIDY.step, tentative = TIDY.tentative, total = TIDY.total } }
end

-- What a fresh solve depends on, and the bags, as two strings. The skill and the bags are
-- not in the first: a point gained or a material bought only trims and re-prices the held
-- route, so a known recipe's first skill (the skill itself) is left out with them, and
-- whether a recipe item or a station item is held is in the second. The pricing is in the
-- first, as the end is.
local function signatures(ctx, instance)
    local parts = { ctx.maxRank .. ":" .. ctx.target .. ":" .. ctx.pricing.mark }
    local bags = {}
    for _, rec in ipairs(instance.recipes) do
        local from = rec.state == "known" and "" or rec.from
        local learn = ctx.info[rec.id] and ctx.info[rec.id].learn
        local how = learn and learn.sig or (rec.state .. ":" .. rec.fee)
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

local S = { job = nil, armed = false, line = nil, probe = nil, inline = false }

local function clockMs()
    local ms = ask(global("debugprofilestop"))
    if type(ms) == "number" and ms == ms then return ms end
    return nil
end

local function inCombat()
    return ask(global("InCombatLockdown")) and true or false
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

-- The job's own copy of the instance, its tick yielding the turn.
local function jobInstance(job, instance)
    local inst = {}
    for k, v in pairs(instance) do inst[k] = v end
    inst.tick = function(work)
        job.work = work
        if job.t0 == nil or coroutine.running() ~= job.co then return end
        if job.t0 then
            local now = clockMs()
            -- Another addon may restart the shared clock: one that went back ends the turn.
            if now == nil or now < job.t0 or now - job.t0 >= TURN_MS then coroutine.yield() end
        elseif work - job.w0 >= TURN_WORK then
            coroutine.yield()
        end
    end
    return inst
end

local function newJob(lib, instance, lineId, key, sig, bagSig, skill, pricing)
    local job = { kind = "solve", line = lineId, key = key, sig = sig, bagSig = bagSig,
        skill = skill, pricing = pricing, work = 0, total = WORK_CAP,
        recipes = #instance.recipes, turns = 0 }
    local inst = jobInstance(job, instance)
    inst.workCap = WORK_CAP
    job.co = coroutine.create(function() job.route = lib.solve(inst) end)
    return job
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
        c.freshPricing, c.freshNew, c.failed = job.pricing, true, nil
    else
        c.failed = job.key
    end
    markDirty("solved", job.line)
    return false
end

local turn

local function arm()
    local job = S.job
    if job == nil or S.armed or S.inline then return end
    if not onScreen(job.line) then return end
    if inCombat() then
        job.combat = true
        return
    end
    local after = BBB.ClientAfter
    if callable(after) and after(0, turn) then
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
    if not onScreen(job.line) then return end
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
    S.job = newJob(lib, ctx.instance, ctx.lineId, key, sig, bagSig, ctx.skill, ctx.pricing.mark)
end

-- The full walk a paint owes for walk key `key`, asked only where the line owes no solve:
-- the running one when it is that, else a new one in the place of any other job.
local function ensureWalk(lib, ctx, key, spans)
    local job = S.job
    if job ~= nil and job.kind == "walk" and job.line == ctx.lineId and job.key == key then return end
    S.job = newWalk(lib, ctx.instance, ctx.lineId, key, spans)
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
                out[m.k] = { cost = cost, sides = sides, step = es, last = i == #members }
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

-- What one display span takes from the bags or buys, in expected units: the recipe's own
-- reagents, less what its side crafts make of them, plus what those side crafts take (the
-- deepest maker last in the solver's order, so it is undone first). `{ { item, qty } }` in
-- the recipe's order, then the side crafts' new items; nothing for an item made in full.
local function rawNeeds(ctx, r, crafts, sides)
    local qty, order = {}, {}
    local function add(item, n)
        if qty[item] == nil then
            qty[item] = 0
            order[#order + 1] = item
        end
        qty[item] = qty[item] + n
    end
    for _, g in ipairs(r.reagents) do add(g.item or g[1], (g.qty or g[2]) * crafts) end
    local bySpell = type(ctx.line.bySpell) == "table" and ctx.line.bySpell or {}
    for i = #(sides or {}), 1, -1 do
        local side = sides[i]
        local maker = bySpell[side.recipe]
        if maker and maker.output then
            add(maker.output.item or maker.output[1], -(maker.output.qty or maker.output[2]) * side.crafts)
            for _, g in ipairs(maker.reagents) do add(g.item or g[1], (g.qty or g[2]) * side.crafts) end
        end
    end
    local out = {}
    for _, item in ipairs(order) do
        if qty[item] > EPS then out[#out + 1] = { item = item, qty = qty[item] } end
    end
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
-- steps take from the bags or buy, then one for each unheld recipe item and station item
-- the route pays for, never one that binds when picked up. A line draws on the units an
-- earlier step made before the bags, as the walk does, so a row's `have` is the bag units
-- the route takes and its `buy` the lines' shorts; its margin is the walk's own for the item
-- at nine runs in ten, which the bags past the route's need cover first. The page's rows and
-- Shop missing's list are both this.
function M.rows(c, haveFor, carried)
    local start, bag, made, used, buy, order, lines = {}, {}, {}, {}, {}, {}, {}
    local function held(item)
        if start[item] == nil then
            local n = floor((tonumber(haveFor(item)) or 0) + EPS)
            start[item] = n > 0 and n or 0
            bag[item] = start[item]
        end
        return bag[item]
    end
    for k in ipairs(c.display or {}) do
        local plan = c.plans and c.plans[k]
        if plan then
            local out = {}
            for i, need in ipairs(plan.needs) do
                local item, count = need.item, need.qty
                local fromBag, pool = held(item), made[item] or 0
                local have = fromBag + pool
                local fromMade = count < pool and count or pool
                if fromBag > count - fromMade then fromBag = count - fromMade end
                local short = count - fromBag - fromMade
                bag[item], made[item] = bag[item] - fromBag, pool - fromMade
                if used[item] == nil then
                    used[item], buy[item] = 0, 0
                    order[#order + 1] = item
                end
                used[item], buy[item] = used[item] + fromBag, buy[item] + short
                out[i] = { item = item, need = count, have = have, short = short }
            end
            lines[k] = out
            if plan.output then
                made[plan.output.item] = (made[plan.output.item] or 0) + plan.output.qty
            end
        end
    end
    local rows, seen = {}, {}
    local walked = c.eval and c.eval.items or {}
    for _, item in ipairs(order) do
        if used[item] + buy[item] > 0 then
            seen[item] = true
            local var = tonumber(walked[item] and walked[item].boughtVar) or 0
            local margin = var > 0 and ceilOf(Z90 * sqrt(var)) or 0
            local spare = used[item] + buy[item] + margin - start[item]
            spare = (spare > 0 and spare or 0) - buy[item]
            local row = M.row(c, item, used[item], buy[item], spare > 0 and spare or 0)
            local locked = M.lockedOf(carried, item)
            if locked > 0 then row.locked = locked end
            rows[#rows + 1] = row
        end
    end
    -- A one-off the route pays for is a row unless the player holds one where the craft press
    -- counts (the bags; the bank too on the modern family): the page and Shop missing ask the
    -- same count, so neither says to buy one already owned.
    for _, extra in ipairs(c.extras or {}) do
        if not seen[extra.item] and not extra.bop and haveOf(extra.item, carried) <= 0 then
            seen[extra.item] = true
            local row = M.row(c, extra.item, 0, 1, 0, extra.figure)
            row.oneOff = extra.kind
            rows[#rows + 1] = row
        end
    end
    sort(rows, M.rowBefore)
    return { rows = rows, lines = lines }
end

-- The route's materials for the view model: its rows, what buying them costs, and how many
-- go on the auction list and how many a merchant sells.
function M.materialsOf(rows)
    local buy, count, merchant = 0, 0, 0
    for _, row in ipairs(rows) do
        buy = buy + (row.total or 0)
        if row.buy + row.spare > 0 then
            if row.merchant then
                merchant = merchant + 1
            elseif M.auction[row.basis] then
                count = count + 1
            end
        end
    end
    return { rows = rows, buy = buy, list = { count = count, merchant = merchant } }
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
        local merchant = row.basis == "vendor"
        if merchant or M.auction[row.basis] then
            local other = ask(BBB.CraftQuote, BBB, row.item, memo, merchant)
            if figureCopper(other) ~= nil and M.auction[other.basis] and other.basis ~= row.basis
                and other.copper ~= row.figure.copper then
                row.alt = other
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
        state = state, figures = false, tally = tallyOf(ctx.lineId), queued = 0,
        basis = { all = ctx.pricing.all, changed = ctx.pricing.changed },
    }
end

-- Why no step serves a gap: veins on Mining, a recipe left out for a price where one would
-- have served it, else no recipe at all.
local function gapWhyOf(ctx, from, to)
    if ctx.lineId == VEINS_LINE then return "veins" end
    for _, band in ipairs(ctx.unpriced or {}) do
        if band.from < to and band.grey > from then return "unpriced" end
    end
    return "none"
end

-- One display span's whole counts: the crafts the page says it takes (its expected crafts
-- rounded, never under its points), the whole side crafts those need, rounded up, and what
-- all of them take from the bags or buy, each rounded up to whole units (`needs` in
-- rawNeeds' order, `use` by item). The step's lines and the stock carried past it are these.
local function planOf(ctx, span, piece)
    local r = ctx.info[span.recipe].book
    local crafts, var = stepCrafts(r, span.from, span.to)
    local shown = roundHalf(crafts)
    if shown < span.to - span.from then shown = span.to - span.from end
    local scale = crafts > 0 and shown / crafts or 1
    local sides = {}
    for i, side in ipairs(piece.sides) do
        local n = ceilOf(side.crafts * scale)
        sides[i] = { recipe = side.recipe, item = side.item, crafts = n < 1 and 1 or n }
    end
    local needs, use = {}, {}
    for i, need in ipairs(rawNeeds(ctx, r, shown, sides)) do
        local n = ceilOf(need.qty)
        needs[i], use[need.item] = { item = need.item, qty = n }, n
    end
    local output = r.output and { item = r.output.item or r.output[1],
        qty = (r.output.qty or r.output[2]) * shown } or nil
    return { crafts = crafts, var = var, shown = shown, sides = sides, needs = needs, use = use,
        output = output }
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
    local plans = {}
    for k, span in ipairs(spans) do
        if not span.gap then plans[k] = planOf(ctx, span, pieces[k] or { sides = {} }) end
    end
    c.plans = plans
    local steps, learned, stationed = {}, {}, {}
    local figures, extras = {}, {}
    local tentative, unseenFees, current = 0, {}, nil
    local ci, ceilings = 1, ctx.ceilings or {}
    for k, span in ipairs(spans) do
        local step
        if span.gap then
            step = { key = "gap:" .. span.to, gap = true, from = span.from, to = span.to,
                gapWhy = gapWhyOf(ctx, span.from, span.to) }
            if vm.firstGap == nil then
                vm.firstGap = { from = span.from, to = span.to, why = step.gapWhy }
            end
        else
            local piece, plan = pieces[k] or { sides = {} }, plans[k]
            local info = ctx.info[span.recipe]
            local r = info.book
            -- The whole crafts the page says the step takes: every count in the step's
            -- detail is this many crafts' worth, so its lines multiply out.
            local crafts, var, shown = plan.crafts, plan.var, plan.shown
            local points = span.to - span.from
            local crafts90 = ceilOf(crafts + Z90 * sqrt(var))
            if crafts90 < points then crafts90 = points end
            local cFrom, cTo = chanceOf(span.from, r), chanceOf(span.to - 1, r)
            local queue
            if var <= 0 then
                queue = points
            else
                queue = roundHalf(crafts)
                if queue > crafts90 then queue = crafts90 end
                if queue < 1 then queue = 1 end
            end
            if queue > queueCap() then queue = queueCap() end
            step = {
                key = "s:" .. span.recipe .. ":" .. span.to, from = span.from, to = span.to,
                recipe = span.recipe, output = r.output and (r.output.item or r.output[1]) or nil,
                name = spellName(span.recipe), crafts = crafts, crafts90 = crafts90,
                craftsShown = shown, queueCrafts = queue, chanceFrom = cFrom, chanceTo = cTo,
                longShot = cTo <= LEVELING_LONG_SHOT, known = info.state == "known",
                cost = priced and piece.cost or nil, marks = {},
            }
            if step.longShot and cTo > 0 then step.longShotCrafts = roundHalf(1 / cTo) end
            if current == nil then
                current = step
                step.current = true
            end
            -- The first step at or past each ceiling owes the rank it opens; a gap that
            -- crosses several leaves the earliest owed on the step after it.
            while ceilings[ci] ~= nil and span.from >= ceilings[ci] do
                if step.rank == nil then
                    step.rank = { at = ceilings[ci] }
                    step.marks[#step.marks + 1] = "rank"
                end
                ci = ci + 1
            end
            local learn = info.learn
            if not step.known and learn ~= nil and not learned[span.recipe] then
                learned[span.recipe] = true
                if learn.kind == "trainer" then
                    step.learn = { kind = "trainer", seen = learn.seen, skill = learn.skill,
                        fee = priced and learn.fee or nil, at = learn.at }
                    step.marks[#step.marks + 1] = "learn"
                    if not learn.seen then
                        unseenFees[span.recipe] = true
                        tentative = tentative + 1
                    end
                else
                    step.learn = { kind = "scroll", item = learn.item, held = learn.held,
                        figure = priced and learn.figure or nil, bop = learn.bop, rep = learn.rep,
                        level = learn.level }
                    step.marks[#step.marks + 1] = learn.held and "learn" or "scroll"
                    if not learn.held then
                        extras[#extras + 1] = { item = learn.item, bop = learn.bop, kind = "recipe",
                            figure = priced and learn.figure or nil }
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
                    figure = priced and station.figure or nil }
                if station.figure then figures[#figures + 1] = station.figure end
            end
            -- What to make first for this step, in the order to make it: whole crafts,
            -- enough for the crafts shown.
            if #piece.sides > 0 then
                step.sideCrafts = {}
                for i, side in ipairs(piece.sides) do
                    local sideInfo = ctx.info[side.recipe]
                    local n = plan.sides[i].crafts
                    if n > queueCap() then n = queueCap() end
                    step.sideCrafts[#step.sideCrafts + 1] = { recipe = side.recipe, item = side.item,
                        name = spellName(side.recipe), crafts = side.crafts, queueCrafts = n,
                        known = sideInfo ~= nil and sideInfo.state == "known" }
                    -- A side craft's own recipe item is bought like a step's, and its fee
                    -- at a trainer not seen yet is counted like one.
                    local sideLearn = sideInfo and sideInfo.learn
                    if sideLearn and sideLearn.kind == "scroll" and not sideLearn.held
                        and sideInfo.state ~= "known" and not learned[side.recipe] then
                        learned[side.recipe] = true
                        extras[#extras + 1] = { item = sideLearn.item, bop = sideLearn.bop,
                            kind = "recipe", figure = priced and sideLearn.figure or nil }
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
                local later = 0
                for j = k + 1, #spans do
                    if plans[j] and plans[j].use[item] then later = later + plans[j].use[item] end
                end
                if later > made then later = made end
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
    c.extras, c.figures, c.except = extras, ctx.figures, ctx.pricing.except
    local walked = M.rows(c, function(item) return items[item] and items[item].have or 0 end,
        ctx.carried)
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
        end
    end
    if priced then vm.materials = M.materialsOf(walked.rows) end
    vm.steps = steps
    vm.tentative = tentative
    local fees = 0
    for _ in pairs(unseenFees) do fees = fees + 1 end
    vm.feesUnseen = fees
    local t = totals or eval.totals
    vm.totals = { crafts = t.crafts, points = t.points, seconds = secondsOf(t) }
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
    end
    return vm
end

-- The recipes left out for a material no price reaches, that could have given points,
-- the items holding back the most of them, and the recipes left out until a trainer lists
-- them (none teaches them, or the trainer's whole list left them out).
local function leftOutOf(ctx, fresh)
    local count, byItem, order = 0, {}, {}
    local trainer, bands = 0, {}
    for _, r in ipairs(ctx.line.recipes) do
        -- A recipe first usable at or past the route's end could not serve it.
        local start = (type(r.scroll) == "table" and r.scroll.skill) or r.minSkill or r.yellow
        local state = start < ctx.target and ctx.instance.states[r.spell] or nil
        if (state == "no_source" or state == "not_at_trainer") and r.grey > ctx.skill then
            trainer = trainer + 1
        elseif (state == "scroll_unpriced" or state == "station_unpriced") and r.grey > ctx.skill then
            -- Its recipe item or station has no price: the gap it would serve says so.
            local from = r.scroll and r.scroll.skill or r.yellow
            bands[#bands + 1] = { from = from > 1 and from or 1, grey = r.grey }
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
    return { count = count, items = items, trainer = trainer, bands = bands }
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
local function offerOf(held, fresh)
    local better = objectiveOf(held) - objectiveOf(fresh)
    if better < OFFER_FLOOR or better < OFFER_SHARE * objectiveOf(held) then return nil end
    local saving = held.net - fresh.net
    local quicker = secondsOf(held) - secondsOf(fresh)
    if saving <= 0 and quicker < OFFER_SECONDS then return nil end
    return { saving = saving, quicker = quicker }
end

-- Whether held stock may run out part of the time: a run that needs more than is held buys
-- the rest, so the cost bends where the stock ends, which only the simulated spread sees.
-- Stock that covers nine runs in ten, or that every run outlasts, bends nothing worth a
-- full walk: the expected counts' figures stand there.
local function stockBinds(walked, items)
    for item, st in pairs(walked.items or {}) do
        if (tonumber(st.fromStock) or 0) > EPS then
            local have = type(items[item]) == "table" and tonumber(items[item].have) or 0
            local need = st.fromStock + (tonumber(st.bought) or 0)
            local sd = sqrt(tonumber(st.boughtVar) or 0)
            if have < need + Z90 * sd and have > need - 2 * sd then return true end
        end
    end
    return false
end

-- The walk a paint shows for `spans`: the quick one, whose figures are the expected
-- counts' (the cost is linear in them where held stock bends nothing, and a full walk is
-- too dear for any paint). A fresh solve's own full walk (`walked`, `own`) stands for it
-- where held stock may run out, since its spread is the one `shownTotals` would wait for.
local function paintWalk(lib, instance, spans, walked, own)
    if walked ~= nil and (not own or stockBinds(walked, instance.items or {})) then return walked end
    local quick = lib.evaluate(instance, spans, true)
    if type(quick) == "table" then return quick end
    return walked
end

-- The figures a paint shows for `eval` at walk key `key`, and whether a full walk is owed for
-- them. Where held stock may run out part of the time, the mean, the nine-in-ten figure and
-- the shortfall are the full walk's: the spread held for this key; until its walk ends, the
-- last spread's distance from its own net carried onto this net (a nine-in-ten figure it did
-- not have stays absent); with none in hand, the quick walk's. Elsewhere the quick walk's.
local function shownTotals(c, eval, key, items)
    local t = eval.totals
    if not stockBinds(eval, items) then return t, false end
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

-- A finished fresh solve met at this paint, with the walk of the route held for this same
-- end (`eval`, nil when it cannot be followed, `kind` and `detail` its refusal): held when
-- the held one reaches less far or the fresh one fills a gap the held one has, else
-- offered past the margins. Both are compared under this paint's instance. Answers the
-- held spans, their walk and whether the fresh solve's own full walk is theirs at this
-- paint, or nil when the fresh route cannot be walked here either.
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
        local offer = offerOf(eval.totals, freshEval.totals)
        if offer ~= nil then
            offer.steps, offer.fresh, offer.held, offer.target = spans, freshEval, held, ctx.target
            offer.pricing = ctx.pricing.mark
            c.offer = offer
        end
        return held, eval, own
            and heldText(held, ctx.target, ctx.pricing.mark) == heldText(spans, ctx.target, ctx.pricing.mark)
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
    local mark = ctx.pricing.mark
    local sig, bagSig = signatures(ctx, instance)
    local stored = heldSpans(c, ctx.lineId)
    local followed = c.heldEnd == ctx.target and c.heldPricing == mark
    if not followed then c.offer, c.notice = nil, nil end
    local held = followed and trimmed(stored, ctx.skill) or {}
    local eval, kind, detail
    if followed then
        -- The same spans over the same inputs walk the same: the last walk stands.
        local walkKey = sig .. "|" .. bagSig .. "|" .. ctx.skill .. "|" .. heldText(held, ctx.target, mark)
        if c.walkKey == walkKey and c.eval ~= nil then
            eval = c.eval
        elseif #held > 0 or c.freshSig == sig then
            eval, kind, detail = lib.evaluate(instance, trimmed(held, ctx.skill, ctx.target), true)
            if type(eval) ~= "table" then eval = nil end
        end
    end
    local metNow, own = false, false
    if c.fresh ~= nil and c.freshSig == sig and (c.freshNew or not followed) then
        local spans, walked, mine
        if followed then
            spans, walked, mine = meetFresh(ctx, c, lib, held, eval, kind, detail, bagSig)
        else
            spans, walked, mine = adoptFresh(ctx, c, lib, bagSig)
        end
        if spans ~= nil then
            held, eval, metNow, own = spans, walked, true, mine == true
        end
    end
    -- A fresh solve is owed for inputs no solve has seen, or for a held route that cannot
    -- be followed; then the key names the bags and the skill too, so it is not the last one.
    local key = nil
    if c.freshSig ~= sig then
        key = sig
    elseif eval == nil then
        key = sig .. "|" .. bagSig .. "|" .. ctx.skill
    end
    local solving = key ~= nil and c.failed ~= key
    if solving then ensureJob(lib, ctx, key, sig, bagSig) end
    if eval == nil then return nil end
    hold(c, ctx.lineId, held, ctx.target, mark)
    -- A standing offer, re-priced here too: it goes once it no longer saves past the margins.
    if c.offer and not metNow then
        local spans = trimmed(c.offer.steps, ctx.skill)
        local freshEval = lib.evaluate(instance, trimmed(spans, ctx.skill, ctx.target), true)
        local offer = type(freshEval) == "table" and offerOf(eval.totals, freshEval.totals) or nil
        if offer ~= nil then
            offer.steps, offer.fresh, offer.held, offer.target = spans, freshEval, held, ctx.target
            offer.pricing = mark
        end
        c.offer = offer
    end
    if c.notice and c.notice.kind == "replaced" and c.notice.at ~= ctx.skill then c.notice = nil end
    c.walkKey = sig .. "|" .. bagSig .. "|" .. ctx.skill .. "|" .. heldText(held, ctx.target, mark)
    -- A fresh solve's own full walk of the route now held is that route's spread here.
    if own then
        local t = c.fresh.totals
        c.spread = { key = c.walkKey, net = t.net, mean = t.mean, p90 = t.p90, shortfall = t.shortfall }
    end
    local totals, owed = shownTotals(c, eval, c.walkKey, instance.items)
    -- The solve goes first: a walk for this route waits for what it answers.
    if not solving and owed then
        ensureWalk(lib, ctx, c.walkKey, trimmed(held, ctx.skill, ctx.target))
    elseif not solving then
        dropJob(ctx.lineId)
    end
    return eval, totals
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
    return probe
end

local function figuresUsable(memo)
    return ask(BBB.CraftQuotesUsable, BBB, memo) == true
end

-- The route with no figure: the spans held for this end and pricing walked with every item
-- free, for the counts. No route is held for another end or pricing, and none can be
-- solved without figures.
local function unpricedModel(ctx, c, lib)
    local stored = heldSpans(c, ctx.lineId)
    if c.heldEnd ~= ctx.target or c.heldPricing ~= ctx.pricing.mark then
        return baseModel(ctx, "no_prices")
    end
    local held = trimmed(stored, ctx.skill)
    if #held == 0 then return baseModel(ctx, "no_prices") end
    ctx.priced = false
    ctx.instance = buildInstance(ctx)
    local eval = lib.evaluate(ctx.instance, trimmed(held, ctx.skill, ctx.target), true)
    if type(eval) ~= "table" then return baseModel(ctx, "no_prices") end
    c.display = displaySpans(held, ctx.skill, ctx.target, ctx.ceilings)
    c.eval, c.walkKey = eval, nil
    local vm = routeModel(ctx, c, eval)
    vm.leftOut = { count = 0, items = {}, trainer = 0 }
    return vm
end

local function routeState(vm)
    for _, step in ipairs(vm.steps or {}) do
        if not step.gap then return "route" end
    end
    if vm.leftOut and vm.leftOut.count > 0 then return "nothing_priced" end
    return "gap_only"
end

-- The notice the view is handed, the same table for as long as it says the same thing,
-- so a repaint never reads a standing replacement as a new one.
local function noticeOf(c)
    local notice = nil
    if c.offer then
        notice = offerNotice(c.offer)
    elseif c.notice then
        notice = { kind = c.notice.kind, why = c.notice.why, item = c.notice.item,
            name = c.notice.name, skill = c.notice.skill }
    end
    if notice == nil then
        c.noticeVm, c.noticeSig = nil, nil
        return nil
    end
    local parts = { notice.kind, tostring(notice.why), tostring(notice.item), tostring(notice.name),
        tostring(notice.skill), tostring(notice.saves), tostring(notice.quicker),
        tostring(notice.changed) }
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
    if heldText(c.held or {}, c.heldEnd, c.heldPricing)
        ~= heldText(trimmed(spansOf(c.fresh), c.heldSkill or 0), c.fresh.target, c.freshPricing) then
        return nil
    end
    return { steps = t.steps, cost = t.cost }
end

local function buildModel(ctx, c, lib)
    ctx.priced = true
    ctx.ceilings = ceilingsOf(ctx.skill, ctx.target, ctx.maxRank)
    ctx.instance = buildInstance(ctx)
    if not figuresUsable(ctx.memo) then
        dropJob(ctx.lineId)
        local vm = unpricedModel(ctx, c, lib)
        c.probe, c.usable = probeOf(ctx, c.eval), false
        return vm
    end
    local eval, totals = solveOrReprice(ctx, c, lib)
    c.leftOut = c.fresh and leftOutOf(ctx, c.fresh) or nil
    if eval == nil then
        -- Also where this end's solve failed and none runs: no other state's words are true
        -- of it, and the next change of what it reads solves again.
        local vm = baseModel(ctx, "solving")
        vm.solving = progressOf(ctx.lineId)
        c.probe, c.usable = probeOf(ctx, nil), true
        return vm
    end
    ctx.unpriced = c.leftOut and c.leftOut.bands or nil
    c.heldSkill = ctx.skill
    c.display = displaySpans(c.held, ctx.skill, ctx.target, ctx.ceilings)
    c.eval = eval
    local vm = routeModel(ctx, c, eval, totals)
    vm.solving = progressOf(ctx.lineId)
    local out = c.leftOut or {}
    vm.leftOut = { count = out.count or 0, items = out.items or {}, trainer = out.trainer or 0 }
    vm.state = routeState(vm)
    if vm.state ~= "route" then
        vm.steps, vm.totals, vm.materials = nil, nil, nil
    end
    vm.notice = noticeOf(c)
    if vm.state == "route" then vm.tidied = tidiedOf(c) end
    local m = vm.materials
    if m ~= nil then M.alternate(ctx, m.rows) end
    vm.shop = { short = m and m.list.count or 0, buy = m and m.buy or 0,
        merchant = m and m.list.merchant or 0 }
    c.probe, c.usable = probeOf(ctx, eval), true
    return vm
end

local function queueQty(recipe)
    return tonumber((ask(BBB.CraftQueueQty, BBB, "s:" .. recipe))) or 0
end

-- The current step's crafts on the queue, and how many of its known side crafts the queue
-- still holds fewer of than the step needs.
local function currentQueued(vm)
    for _, step in ipairs(vm.steps or {}) do
        if not step.gap then
            local owed = 0
            for _, side in ipairs(step.sideCrafts or {}) do
                if side.known and queueQty(side.recipe) < side.queueCrafts then owed = owed + 1 end
            end
            return queueQty(step.recipe), owed
        end
    end
    return 0, 0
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
    local line = bookLine(lineId)
    if line == nil then return nil end
    local skill, maxRank = self:LevelingSkill(lineId)
    skill, maxRank = whole(skill, 0, SKILL_MAX), whole(maxRank, 0, SKILL_MAX)
    if skill == nil or maxRank == nil then return nil end
    local lib = solver()
    -- The route's end: the player's own target while it lies above the skill, else the
    -- rank trained.
    local targetDefault = defaultEnd(skill, maxRank, line.cap)
    local target = whole(tonumber((ask(BBB.LevelingTarget, BBB, lineId))), 1, line.cap)
    if target == nil or target <= skill then target = targetDefault end
    if type(memo) ~= "table" then memo = self:LevelingQuoteMemo() end
    local ctx = { lineId = lineId, line = line, skill = skill, maxRank = maxRank,
        lineName = lineNameOf(lineId), target = target, targetDefault = targetDefault,
        pricing = M.pricingOf(memo, line) }
    if skill >= line.cap then return baseModel(ctx, "at_cap") end
    if ctx.lineName == nil or not linesRead(ctx.lineName) then return baseModel(ctx, "unread") end
    if lib == nil then return nil end
    if type(carried) ~= "table" then carried = ask(BBB.CraftCarried, BBB) or { byId = {} } end
    local c = cacheOf(lineId)
    S.line = lineId
    c.memoBasis, c.memoFor = memo.basis, memo.basisFor
    if c.vm ~= nil and c.gen == generation and c.skill == skill and c.target == target
        and c.pricing == ctx.pricing.mark
        and c.maxRank == maxRank and c.lineName == ctx.lineName
        and c.knownCount == knownCount(ctx.lineName) then
        local same = sameFigures(c, memo)
        if same and figuresUsable(memo) == c.usable then
            c.vm.queued, c.vm.sidesOwed = currentQueued(c.vm)
            arm()
            progressInto(c.vm, lineId)
            return c.vm
        end
    end
    ctx.memo, ctx.carried = memo, carried
    local known, count = knownSpells(ctx.lineName)
    ctx.known = known
    local check = ask(BBB.LevelingColourCheck, BBB, lineId)
    ctx.mismatched = type(check) == "table" and type(check.mismatched) == "table"
        and check.mismatched or {}
    ctx.level = characterLevel()
    local vm = buildModel(ctx, c, lib)
    if vm == nil then return nil end
    vm.queued, vm.sidesOwed = currentQueued(vm)
    arm()
    progressInto(vm, lineId)
    c.vm, c.gen, c.skill, c.maxRank, c.lineName = vm, generation, skill, maxRank, ctx.lineName
    c.knownCount, c.target, c.pricing = count, target, ctx.pricing.mark
    c.ctx = { lineId = lineId, lineName = ctx.lineName, skill = skill, maxRank = maxRank,
        cap = line.cap, target = target }
    return vm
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
--- whose known recipes were never read.
function BBB:LevelingLearnable(lineId, memo, carried)
    local line = bookLine(lineId)
    if line == nil then return nil end
    local skill = whole((ask(BBB.LevelingSkill, BBB, lineId)), 0, SKILL_MAX)
    local lineName = lineNameOf(lineId)
    if skill == nil or lineName == nil or not linesRead(lineName) then return nil end
    if type(memo) ~= "table" then
        memo = ask(self.CraftQuoteMemo, self, (ask(self.CraftOverlayBasis, self))) or {}
    end
    if type(carried) ~= "table" then carried = ask(BBB.CraftCarried, BBB) or { byId = {} } end
    local _, _, full, top = ask(BBB.LevelingTrainerVisit, BBB, lineId)
    local ctx = { lineId = lineId, line = line, skill = skill, known = (knownSpells(lineName)),
        level = characterLevel(), visitFull = full == true, trainerTop = whole(tonumber(top), 0),
        mismatched = {}, priced = true, memo = memo, carried = carried, ceiling = skill }
    local out = {}
    for _, r in ipairs(line.recipes) do
        if r.output ~= nil and not r.auto then
            local state, from, _, learn = learnState(ctx, r)
            if M.learnable[state] and from ~= nil and from <= skill then
                out[#out + 1] = { spell = r.spell, recipe = r, state = state, from = from,
                    learn = learn }
            end
        end
    end
    return out
end

--- Make the standing cheaper route the held one. Answers whether one was standing. The
--- queue and the shopping lists stay as they are.
function BBB:LevelingTakeOffer(lineId)
    local c = caches[lineId]
    if c == nil or c.offer == nil then return false end
    hold(c, lineId, copySpans(c.offer.steps), c.offer.target, c.offer.pricing)
    c.offer, c.notice = nil, nil
    markDirty("switched", lineId)
    return true
end

-- ── Hand-offs (each a player press; neither moves money) ────────────────────

local function shopRefusal(code, merchant)
    if code == "no_route" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NO_ROUTE",
            "There is no route to shop for yet.")
    elseif code == "no_figures" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NEEDS_PRICES",
            "The route needs prices first.")
    elseif code == "none" then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_SHOP_NONE",
            "You hold everything the route needs.")
    elseif code == "merchant" and merchant == 1 then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_SHOP_MERCHANT_ONE",
            "Nothing to add: the 1 material still short is sold by a merchant.")
    elseif code == "merchant" then
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_SHOP_MERCHANT",
            "Nothing to add: the %d materials still short are sold by a merchant.", merchant)
    end
    return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_NO_LISTS",
        "Your shopping lists cannot be changed right now. Type /reload, then try again.")
end

--- Put the route's material rows as the bags stand now, each at what it still buys and its
--- margin (`buy + spare`), on the player's own list named `listName`, topped up to what
--- that list already holds, with no max price: every row an auction figure prices. Answers
--- the list id, the count added and how many short materials a merchant sells (left off
--- the list), or `nil, code, sentence`. Refused while the route has no figure: which items
--- it buys or makes is a choice made at prices.
function BBB:LevelingShopMissing(lineId, listName)
    local c = caches[lineId]
    if c == nil or c.vm == nil or c.vm.steps == nil or c.eval == nil then
        return shopRefusal("no_route")
    end
    if c.vm.figures ~= true then return shopRefusal("no_figures") end
    -- The route walked again over the bags as they stand, under the last paint's pricing:
    -- a bag change can move what a step makes first, so the list is the next paint's rows.
    local carried = ask(self.CraftCarried, self) or { byId = {} }
    local memo = ask(self.CraftQuoteMemo, self, c.memoBasis, c.memoFor)
    if type(memo) == "table" then ask(self.LevelingViewModel, self, lineId, memo, carried) end
    if c.vm == nil or c.vm.steps == nil or c.eval == nil then return shopRefusal("no_route") end
    if c.vm.figures ~= true then return shopRefusal("no_figures") end
    if not callable(self.ShoppingLocalAddItems) then return shopRefusal("no_lists") end
    local counted = {}
    local walked = M.rows(c, function(item)
        if counted[item] == nil then counted[item] = haveOf(item, carried) end
        return counted[item]
    end, carried)
    local rows, merchant = {}, 0
    for _, row in ipairs(walked.rows) do
        local qty = row.buy + row.spare
        if qty > 0 and row.merchant then
            merchant = merchant + 1
        elseif qty > 0 and M.auction[row.basis] then
            rows[#rows + 1] = { itemId = row.item, qty = qty }
        end
    end
    if #rows == 0 and merchant > 0 then return shopRefusal("merchant", merchant) end
    if #rows == 0 then return shopRefusal("none") end
    local onList = {}
    local lists = ask(self.ShoppingLocalLists, self)
    local listId
    if type(listName) == "string" then
        for _, list in ipairs(type(lists) == "table" and lists or {}) do
            if type(list) == "table" and type(list.name) == "string"
                and list.name:lower() == listName:lower() then
                listId = list.id
                for _, entry in ipairs(type(list.lines) == "table" and list.lines or {}) do
                    local id = whole(entry.itemId, 1)
                    local left = tonumber(entry.remaining) or tonumber(entry.qty) or 0
                    if id ~= nil then onList[id] = (onList[id] or 0) + left end
                end
            end
        end
    end
    local wanted = {}
    for _, row in ipairs(rows) do
        local qty = row.qty - (onList[row.itemId] or 0)
        if qty > 0 then wanted[#wanted + 1] = { itemId = row.itemId, qty = qty } end
    end
    if #wanted == 0 then return listId, 0, merchant end
    local ok, id, count, sentence = pcall(self.ShoppingLocalAddItems, self, listName, wanted)
    if not ok then return shopRefusal("store_unreadable") end
    if id == nil then return nil, count, sentence end
    return id, count, merchant
end

local function queueRefusal(code, step, skill)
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
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_RANK",
            "Train the next rank to pass %d.", skill)
    elseif code == "learn" then
        return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_LEARN", "Learn %s first.",
            step and step.name or tostring(step and step.recipe))
    end
    local queued = step and step.queued or 0
    if queued == 1 then
        return nil, code, BBB.LocaleLabel("CRAFT_LEVEL_REFUSE_QUEUE_ALREADY_ONE",
            "1 craft of it is already on your queue.")
    end
    return nil, code, BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_ALREADY",
        "%s crafts of it are already on your queue.", tostring(queued))
end

--- Queue the held route's current step: first the side crafts it needs that this
--- character knows, each less what the queue already holds of it, then its own crafts
--- (`queueCrafts`) less what the queue holds, only for a recipe this character knows, while
--- the route has figures. Answers the step's own crafts queued, the queue's total of its
--- recipe and `{ added = { { recipe, name, item, crafts } }, unknown = { same } }` for its
--- side crafts, or `nil, code, sentence`.
function BBB:LevelingQueueNext(lineId)
    local c = caches[lineId]
    local vm = c and c.vm or nil
    if vm == nil or vm.steps == nil or #vm.steps == 0 then return queueRefusal("no_route") end
    if vm.figures ~= true then return queueRefusal("no_figures") end
    local step = vm.steps[1]
    if step.gap then return queueRefusal("gap") end
    if vm.maxRank < vm.target and vm.skill >= vm.maxRank then
        return queueRefusal("rank", step, vm.skill)
    end
    local known = knownSpells(c.ctx.lineName)
    if not known[step.recipe] then return queueRefusal("learn", step) end
    local queued = queueQty(step.recipe)
    local sides, owed = { added = {}, unknown = {} }, {}
    for _, side in ipairs(step.sideCrafts or {}) do
        local entry = { recipe = side.recipe, name = side.name, item = side.item }
        if known[side.recipe] then
            local have = queueQty(side.recipe)
            if have < side.queueCrafts then
                entry.crafts = side.queueCrafts - have
                owed[#owed + 1] = entry
            end
        else
            sides.unknown[#sides.unknown + 1] = entry
        end
    end
    if queued >= step.queueCrafts and #owed == 0 then
        return queueRefusal("already", { queued = queued })
    end
    if not callable(self.CraftQueueAdd) then return queueRefusal("no_route") end
    for _, entry in ipairs(owed) do
        local ok, total, code, sentence = pcall(self.CraftQueueAdd, self, "s:" .. entry.recipe,
            entry.crafts, c.ctx.lineName)
        if not ok then return queueRefusal("no_route") end
        if total == nil then return nil, code, sentence end
        sides.added[#sides.added + 1] = entry
    end
    local add, total = 0, queued
    if queued < step.queueCrafts then
        add = step.queueCrafts - queued
        local ok, sum, code, sentence = pcall(self.CraftQueueAdd, self, "s:" .. step.recipe, add,
            c.ctx.lineName)
        if not ok then return queueRefusal("no_route") end
        if sum == nil then return nil, code, sentence end
        total = sum
    end
    vm.queued, vm.sidesOwed = total, 0
    return add, total, sides
end

-- ── Listeners and events: each only marks the routes dirty ──────────────────

local EVENTS = {
    { "BAG_UPDATE_DELAYED", "bags" }, { "SKILL_LINES_CHANGED", "skill" },
    { "NEW_RECIPE_LEARNED", "recipes" }, { "TRADE_SKILL_LIST_UPDATE", "recipes" },
    { "MERCHANT_SHOW", "merchant" }, { "MERCHANT_CLOSED", "merchant" },
    { "PLAYER_LEVEL_UP", "level" },
}

--- `fn()` answers the profession the Leveling tab shows, or nil while it shows none: a
--- solve runs its turns only while that is its profession.
function BBB:LevelingOnScreen(fn)
    if fn ~= nil and not callable(fn) then return false end
    S.probe = fn
    return true
end

--- The job running now, a fresh solve or the full walk the route's figures wait for: its
--- profession, the work done, the work cap (a walk has none) and "solve" or "walk"; nil
--- when none.
function BBB:LevelingSolving()
    local job = S.job
    if job == nil then return nil end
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
        frame:SetScript("OnEvent", function(_, event)
            local reason = reasons[event]
            if reason ~= nil then
                markDirty(reason, nil)
            elseif event == "PLAYER_REGEN_ENABLED" and S.job ~= nil and S.job.combat then
                -- The fight that paused a job ended: it goes on where it stood.
                S.job.combat = false
                if S.job.kind == "solve" then notify("solving", S.job.line) end
                arm()
            end
        end)
        for _, pair in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, pair[1]) end
        pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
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
    -- A lock pressed or released moves nothing in the bags, yet changes what a material row's
    -- hover names.
    local C = BBB.Containers
    if type(C) == "table" and callable(C.onLockChange) then
        C.onLockChange(function() markDirty("bags", nil) end)
    end
end
