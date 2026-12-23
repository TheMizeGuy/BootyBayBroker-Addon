-- CraftOverlayNext.lua — Retail and WoW Forever: what the game's own profession window leads on
-- to. For the overlay's block, strip and rows (CraftOverlay.lua draws them, its adapter
-- CraftOverlayModern.lua places them) it answers the craft that comes next (the queue's, else
-- the Leveling route's step), how many recipes are left to learn, what the recipe on show still
-- needs bought, and the chance of a skill point; and it opens this addon's own window where a
-- press asks for it.
-- Read-only toward Blizzard: a press here opens this addon's window or changes its own queue and
-- shopping list. No price is read: what a point costs is worked from the paint's own figures.

local _, BBB = ...

local label = BBB.LocaleLabel

local function callable(value) return type(value) == "function" end

local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
    return nil
end

-- This file's private helpers and what they hold. `bags` moves with the bags, the locks, goods bought
-- and still in the mail, a skill and a recipe learned, `route` with anything the Leveling route
-- reads, `visit` with each time the window comes up: an answer is kept while what it was read under
-- stands.
local N = { bags = 0, route = 0, visit = 0, next = {}, step = {}, learn = {}, buy = {} }

local function ui() return type(BBB.UI) == "table" and BBB.UI or {} end

-- Whether a press can bring this addon's section up: one the player hid leads nowhere, and what
-- would open it is not drawn.
local function reaches(section)
    return ask(ui().SectionReachable, section) == true
end

-- ── What moves the answers ──────────────────────────────────────────────────
-- Heard from the first time the window is painted, never before. A change repaints the block and
-- the strip a frame on where the window is up, and with `rows` the recipe rows too: what a skill,
-- a recipe learned or a colour read moves is what each row can still teach, and new prices its figure.

function N.changed(rows)
    N.rows = N.rows or rows == true
    if N.due then return end
    N.due = true
    local function run()
        local part = not N.rows and "form" or nil
        N.due, N.rows = false, false
        if callable(BBB.CraftOverlayRepaint) then pcall(BBB.CraftOverlayRepaint, BBB, part) end
    end
    if not BBB.ClientAfter(0, run) then run() end
end

function N.moved()
    N.bags = N.bags + 1
    N.changed()
end

function N.rerouted(rows)
    N.route = N.route + 1
    N.changed(rows)
end

N.EVENTS = { "BAG_UPDATE_DELAYED", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED" }

function N.listen()
    if N.heard then return end
    N.heard = true
    local ok, frame = pcall(rawget(_G, "CreateFrame") or error, "Frame")
    if ok and type(frame) == "table" and callable(frame.SetScript) then
        pcall(frame.SetScript, frame, "OnEvent", function(_, event)
            N.bags = N.bags + 1
            N.changed(event ~= "BAG_UPDATE_DELAYED")
        end)
        for _, event in ipairs(N.EVENTS) do pcall(frame.RegisterEvent, frame, event) end
    end
    if type(BBB.Containers) == "table" then ask(BBB.Containers.onLockChange, N.moved) end
    -- What was bought and waits in the mail counts as held, and moves no bag.
    ask(BBB.BoughtWatch, BBB, N.moved)
    ask(BBB.LevelingWatch, BBB, function(reason)
        -- The bags are heard above, and move no step.
        if reason == "bags" or reason == "solving" then return end
        -- The page holds a route just solved at its own repaint, a frame on, and tells nobody.
        if reason == "solved" and BBB.ClientAfter(0, N.rerouted) then return end
        N.rerouted(reason == "colour" or reason == "prices")
    end)
end

--- What the block or the strip says was written elsewhere, the craft queue or a recipe put away on this
--- addon's own page: both are painted again a frame on, once the window was ever painted.
function BBB:CraftOverlayChanged()
    if N.heard then N.changed() end
end

--- The window came up, or shows another profession: the recipes left to learn are counted anew.
function BBB:CraftOverlayVisit()
    N.listen()
    N.visit = N.visit + 1
end

-- ── The open profession ─────────────────────────────────────────────────────

-- The open window's line in the recipe book, by the client's own ids for it.
function N.bookId()
    local api = rawget(_G, "C_TradeSkillUI")
    if type(api) ~= "table" or not callable(BBB.LevelingBookLine) then return nil end
    local child, base = BBB.ClientCall(api.GetChildProfessionInfo), BBB.ClientCall(api.GetBaseProfessionInfo)
    child, base = type(child) == "table" and child or {}, type(base) == "table" and base or {}
    for _, field in ipairs({ { child, "parentProfessionID" }, { base, "professionID" }, { child, "professionID" } }) do
        local id = tonumber(BBB.PlainValue(field[1][field[2]]))
        if id ~= nil and id > 0 and ask(BBB.LevelingBookLine, BBB, id) ~= nil then return id end
    end
    return nil
end

--- The profession the open window shows: `{ name, id?, book?, skill?, trained? }`, the last four
--- on WoW Forever, where the shipped recipe book holds it; nil where the window names none.
function N.line()
    local name = ask(BBB.CraftOpenLine, BBB)
    if type(name) ~= "string" or name == "" then return nil end
    local out = { name = name }
    local id = N.bookId()
    if id ~= nil then
        local skill, trained = ask(BBB.LevelingSkill, BBB, id)
        if type(skill) == "number" and type(trained) == "number" then
            out.id, out.book, out.skill, out.trained = id, ask(BBB.LevelingBookLine, BBB, id), skill, trained
        end
    end
    return out
end

-- Whether a craft can still win this character a point there: none is won at the rank trained.
local function rises(line) return line.id ~= nil and line.skill < line.trained end

-- ── The chance of a skill point ─────────────────────────────────────────────

-- The client's own colour for a recipe's difficulty (Enum.TradeskillRelativeDifficulty: optimal,
-- medium, easy; the fourth, trivial, teaches nothing), by the name it publishes it under.
N.DIFFICULTY = {
    [0] = { "DIFFICULT_DIFFICULTY_COLOR", 1, 0.5, 0.25 },
    [1] = { "FAIR_DIFFICULTY_COLOR", 1, 0.82, 0 },
    [2] = { "EASY_DIFFICULTY_COLOR", 0.25, 0.75, 0.25 },
}

local function difficultyColor(difficulty)
    local spec = N.DIFFICULTY[difficulty]
    if spec == nil then return nil end
    local color = rawget(_G, spec[1])
    if type(color) == "table" and callable(color.GetRGB) then
        local ok, r, g, b = pcall(color.GetRGB, color)
        r, g, b = BBB.PlainValue(r), BBB.PlainValue(g), BBB.PlainValue(b)
        if ok and type(r) == "number" and type(g) == "number" and type(b) == "number" then return r, g, b end
    end
    return spec[2], spec[3], spec[4]
end

local Teach = {}
Teach.__index = Teach

--- What the open window's recipes can still teach, for one paint of its rows; nil where its
--- profession is in no book or this character wins no point there. `Chance` answers a recipe's.
function BBB:CraftOverlayTeaching()
    local line = N.line()
    if line == nil or not rises(line) then return nil end
    local solver = self.LevelingSolver
    if type(solver) ~= "table" or not callable(solver.chance) then return nil end
    local check = ask(self.LevelingColourCheck, self, line.id)
    return setmetatable({ line = line, solver = solver,
        mismatched = type(check) == "table" and check.mismatched or {} }, Teach)
end

--- The chance that one craft of `recipeID` wins a point, by the Leveling route's own curve, as
--- `{ p, text, r, g, b }` in the colour the client gives its `difficulty`; nil for a recipe that
--- teaches nothing, or one whose colour the book does not agree with.
function Teach:Chance(recipeID, difficulty)
    difficulty = tonumber(BBB.PlainValue(difficulty))
    local recipe = recipeID ~= nil and self.line.book.bySpell[recipeID] or nil
    if recipe == nil or self.mismatched[recipeID] then return nil end
    local r, g, b = difficultyColor(difficulty)
    -- Orange ends where the book says yellow begins, or the book is not to be trusted here.
    if r == nil or (difficulty == 0) ~= (self.line.skill < recipe.yellow) then return nil end
    local p = ask(self.solver.chance, self.line.skill, recipe.yellow, recipe.grey, 0)
    if type(p) ~= "number" or p <= 0 then return nil end
    -- 100% is said of a sure point alone.
    local percent = p >= 1 and 100 or math.max(1, math.min(99, math.floor(p * 100 + 0.5)))
    return { p = p, text = BBB.FormatLabel("CRAFT_LEVEL_CHANCE", "%d%%", percent), r = r, g = g, b = b }
end

--- What one skill point costs through this recipe: a craft's materials at the paint's prices
--- (`result`, a `paint:Math` answer) less what a vendor pays for what it makes, over the chance
--- `p`; nil while either is unknown. Never under nothing. The second answer is whether a vendor
--- pays anything for it.
function BBB:CraftOverlayPointCost(result, p)
    if type(result) ~= "table" or type(result.cost) ~= "number" or type(p) ~= "number" or p <= 0 then return nil end
    local back = result.vendor
    if result.produces == "target" then back = 0 end
    if type(back) ~= "number" then return nil end
    return math.floor(math.max(0, result.cost - back) / p + 0.5), back > 0
end

-- ── The craft that comes next ───────────────────────────────────────────────

-- Whether this character has to wait before making the recipe `key` again.
local function cooling(key) return ask(BBB.CooldownEnd, BBB, key) ~= nil end

-- The queue as text: what was read of it stands while this does. A row's part says too what the game
-- still asks for it beside its materials, since a station the character walks up to, or away from,
-- moves nothing else.
local function queueMark()
    local rows = ask(BBB.CraftQueueLocalRows, BBB)
    local out = {}
    for index, row in ipairs(type(rows) == "table" and rows or {}) do
        out[index] = table.concat({ row.key, row.qty, cooling(row.key) and "c" or "",
            ask(BBB.CraftNeedText, BBB, row.key) or "" }, ":")
    end
    return table.concat(out, ",")
end

-- The player's own queued craft of the open profession that comes next: the first the bags cover
-- a craft of (the one Craft next takes), and the first of them whatever it lacks. A recipe on
-- cooldown is neither.
local function queued(line)
    local mark = line.name .. "|" .. N.bags .. "|" .. queueMark()
    if N.next.mark ~= mark then
        local ready, first = nil, nil
        local rows = mark:sub(-1) ~= "|" and ask(BBB.CraftQueueViewRows, BBB, nil, nil, {}) or nil
        for _, row in ipairs(type(rows) == "table" and rows or {}) do
            if row.origin == "local" and row.professionLine == line.name
                and (tonumber(row.remaining) or 0) >= 1 and not cooling(row.recipeKey) then
                first = first or row
                -- An enchant is cast here, by hand, so its bags alone say whether it can start.
                if (row.status == "ready" or row.status == "elsewhere") and (tonumber(row.covered) or 0) >= 1 then
                    ready = ready or row
                end
            end
        end
        N.next = { mark = mark, ready = ready, first = first }
    end
    return N.next.ready, N.next.first
end

-- What stands at the end of a queued craft's line: where it comes from, or for one the bags cover none
-- of, what keeps it, in the Queue tab's own words.
local function queueNote(row)
    local short = (tonumber(row.short) or 0) + (tonumber(row.lacking) or 0)
    if (tonumber(row.covered) or 0) < 1 and short > 0 then
        return ask(BBB.CraftRowStatusText, BBB, row.status == "parts" and "parts" or "short", short)
    end
    return label("CRAFT_TAB_QUEUE", "Queue")
end

local function queueLine(row)
    if row == nil then return nil end
    local name = ask(BBB.CraftBomRecipeName, BBB, row)
    if type(name) ~= "string" or name == "" then return nil end
    return { kind = "queue", go = "queue", key = row.key, recipe = tonumber(tostring(row.recipeKey):match("^s:(%d+)$")),
        name = BBB.FormatLabel("CRAFT_OVERLAY_NEXT", "%s × %d", name, row.remaining), note = queueNote(row) }
end

-- The step banner on the screen says this profession's step already.
local function bannerSays(lineId)
    local kit = ui()
    local frame = ask(kit.LevelingBannerFrame)
    if type(frame) ~= "table" or BBB.PlainValue(ask(frame.IsVisible, frame)) ~= true then return false end
    local shows = ask(kit.LevelingBannerShows)
    return shows == nil or shows == lineId
end

-- The route held for the open profession and its current step, read from what is held alone
-- (BBB:LevelingBannerRoute): `line, wanted`, the step's line, or where no route is held yet
-- (`wanted`) the way in to one. Kept under all it rests on, `known`, how many of the profession's
-- recipes the addon has read, among it: the read that finds them, the page that holds a route and the
-- choice of its end tell nobody.
local function routed(line, known)
    if not rises(line) or not callable(BBB.LevelingBannerRoute) or not reaches("leveling") then return nil end
    local mark = table.concat({ line.id, line.skill, line.trained, known, N.bags, N.route, N.visit,
        tostring(ask(BBB.LevelingHeld, BBB, line.id)), tostring(ask(BBB.LevelingTarget, BBB, line.id)) }, "|")
    if N.step.mark ~= mark then
        local route = ask(BBB.LevelingBannerRoute, BBB, line.id)
        local out = { mark = mark }
        if type(route) == "table" then
            local step = type(route.steps) == "table" and route.steps[1] or nil
            if route.state == "route" and step ~= nil and not step.gap and type(step.name) == "string" then
                -- The game's list has no row for a recipe not learned yet, so the line says what the
                -- step asks first.
                out.step = { kind = "route", go = "route", key = line.id, recipe = step.recipe, name = BBB.FormatLabel(
                    "CRAFT_OVERLAY_ROUTE", "To %d: %s × %d", step.to, step.name, step.craftsShown or 1),
                    note = ask(BBB.LevelingStepWord, BBB, route, step) }
            elseif route.state == "no_route" and type(route.target) == "number" then
                out.way = { kind = "way", go = "route", key = line.id, name = BBB.FormatLabel(
                    "CRAFT_OVERLAY_ROUTE_NONE", "Cheapest route to %d", route.target) }
            end
        end
        N.step = out
    end
    return N.step.step, N.step.way
end

-- ── The recipes left to learn ───────────────────────────────────────────────

-- Whether the book holds a recipe the To learn list leaves out, as one that makes no item: a
-- count of the list would then be no count of the recipes.
local function leavesOut(book)
    if N.leaves == nil then N.leaves = setmetatable({}, { __mode = "k" }) end
    local held = N.leaves[book]
    if held == nil then
        held = false
        for _, recipe in ipairs(book.recipes) do
            if recipe.output == nil then held = true end
        end
        N.leaves[book] = held
    end
    return held
end

-- As many as the page lists behind the press: the recipes the player put away there are in neither.
local function countLearn(line)
    local list = ask(BBB.LevelingLearnable, BBB, line.id)
    -- A profession whose recipes were never read lists none, and says nothing.
    if type(list) ~= "table" then return nil end
    if leavesOut(line.book) then return label("CRAFT_LEARN_TO_LEARN", "To learn") end
    local away, count = ask(BBB.CraftLearnPutAway, BBB) or {}, 0
    for _, entry in ipairs(list) do
        if not away["s:" .. entry.spell] then count = count + 1 end
    end
    if count == 0 then return nil end
    if count == 1 then return label("CRAFT_LEARN_FOOTER_ONE", "1 to learn") end
    return BBB.FormatLabel("CRAFT_LEARN_FOOTER", "%d to learn", count)
end

-- The press to the recipes left to learn, WoW Forever's alone: Retail's own window lists them.
-- They are counted a frame after the window came up, a point won, a recipe learned or one put away,
-- never in a paint: the list prices every item that teaches one. A book whose list leaves recipes
-- out leads to the view of all of them.
local function toLearn(line, known)
    if line.id == nil or ask(BBB.CraftLearnBookOffered, BBB) ~= true or not reaches("crafting") then return nil end
    local _, away = ask(BBB.CraftLearnPutAway, BBB)
    local mark = table.concat({ line.id, line.skill, known, away or 0, N.visit }, "|")
    if N.learn.mark ~= mark and N.learnDue ~= mark then
        N.learnDue = mark
        local function count()
            if N.learnDue ~= mark then return end
            N.learnDue = nil
            N.learn = { mark = mark, id = line.id, text = countLearn(line) }
            N.changed()
        end
        if not BBB.ClientAfter(0, count) then count() end
    end
    if N.learn.id ~= line.id or N.learn.text == nil then return nil end
    return { text = N.learn.text, go = leavesOut(line.book) and "all" or "learn", key = line.name }
end

--- What the strip under the selected recipe's block leads on to, besides the recipes that pay
--- most: `next`, one craft (the queue's next that the bags cover, else the Leveling route's step,
--- else a queued craft still short of something), its `recipe` the recipe's id, `way`, the way in to
--- a route where none is held, and `learn`, the recipes left to learn. Each is nil where there is
--- none.
function BBB:CraftOverlayLeads()
    N.listen()
    local line = N.line()
    if line == nil then return {} end
    if N.shown ~= line.name then
        N.shown = line.name
        N.visit = N.visit + 1
    end
    local list = ask(self.CraftKnownRecipes, self, line.name)
    local known = type(list) == "table" and #list or 0
    local out = { learn = toLearn(line, known) }
    local ready, first = nil, nil
    if callable(self.CraftQueueViewRows) and reaches("crafting") then ready, first = queued(line) end
    local step, way = routed(line, known)
    if (step or way) ~= nil and bannerSays(line.id) then step, way = nil, nil end
    out.next = queueLine(ready) or step or queueLine(first)
    out.way = way
    return out
end

-- ── Shopping for the recipe on show ─────────────────────────────────────────

-- What the whole queue is short of, by the count the Materials tab makes and the shopping list is
-- written from, as a set of items; the queue's rows it was counted from, and the bags. nil where it
-- could not be counted.
local function shortfall()
    local carried = ask(BBB.CraftCarried, BBB)
    local memo = ask(BBB.CraftQuoteMemo, BBB, ask(BBB.CraftOverlayBasis, BBB), nil, true)
    local queue = ask(BBB.CraftQueueViewRows, BBB, carried, memo)
    local rows = ask(BBB.CraftNeedsRows, BBB, carried, memo, queue)
    if type(rows) ~= "table" then return nil, {} end
    local short = {}
    for _, row in ipairs(rows) do
        if (tonumber(row.short) or 0) > 0 then short[row.pricedId or row.itemId] = true end
    end
    return short, type(queue) == "table" and queue or {}, carried
end

-- Every item the recipe's making draws on, `record`'s own and that of each row of `queue` that makes
-- one of them, the player's or a part worked out from them (`part`): what each takes, and the station
-- and the tools it lacks.
local function drawsOn(record, queue, carried)
    local mine, followed = {}, {}
    local function follow(key, reagents)
        for _, reagent in ipairs(type(reagents) == "table" and reagents or {}) do
            if reagent.itemId ~= nil then mine[reagent.itemId] = true end
            for _, other in ipairs(type(reagent.alternatives) == "table" and reagent.alternatives or {}) do
                mine[other] = true
            end
        end
        for _, need in ipairs(ask(BBB.CraftLacks, BBB, key, carried) or {}) do mine[need.itemId] = true end
    end
    follow(record.key, record.reagents)
    local more = true
    while more do
        more = false
        for index, row in ipairs(queue) do
            local part = type(row.part) == "table" and row.part or nil
            local makes = part ~= nil and part.itemId or row.outputItemId
            if row.origin == "local" and not followed[index] and makes ~= nil and mine[makes] then
                followed[index], more = true, true
                follow(row.recipeKey, part ~= nil and part.reagents or row.reagents)
            end
        end
    end
    return mine
end

-- How many things the queue is short of for the recipe's making.
local function toBuy(record)
    local mark = record.key .. "|" .. N.bags .. "|" .. queueMark()
    if N.buy.mark ~= mark then
        local short, queue, carried = shortfall()
        local mine, count = short ~= nil and drawsOn(record, queue, carried) or {}, 0
        for item in pairs(short or {}) do
            if mine[item] then count = count + 1 end
        end
        N.buy = { mark = mark, count = short ~= nil and count or nil }
    end
    return N.buy.count
end

--- The press under the cost of one of this character's recipes (`record`, a CraftReadRecipe
--- answer): `{ key, words, hint }`. "Shop this" until the recipe is on the queue, then how many of
--- its materials are still to buy. nil where the game did not list what it takes, or nothing here
--- writes the shopping list (BBB:CraftShopQueue).
function BBB:CraftOverlayShop(record)
    if not callable(self.CraftQueueSet) or not callable(self.CraftShopQueue) then return nil end
    if type(record) ~= "table" or record.learned ~= true or record.readable == false
        or type(record.key) ~= "string" or not record.key:find("^[si]:%d+$")
        or type(record.reagents) ~= "table" or #record.reagents == 0 then
        return nil
    end
    N.listen()
    local qty = tonumber((ask(self.CraftQueueQty, self, record.key))) or 0
    if qty < 1 then
        return { key = record.key, words = label("CRAFT_OVERLAY_SHOP", "Shop this"),
            hint = label("CRAFT_OVERLAY_SHOP_HINT",
                "Queues it and puts the materials you lack on your shopping list.") }
    end
    -- A count that could not be made says nothing of what is left to buy.
    local count, words = toBuy(record), label("CRAFT_OVERLAY_SHOP", "Shop this")
    if count == 0 then
        words = label("CRAFT_OVERLAY_SHOP_NONE", "Nothing to buy")
    elseif count == 1 then
        words = label("CRAFT_OVERLAY_SHOP_ONE", "1 material to buy")
    elseif count ~= nil then
        words = BBB.FormatLabel("CRAFT_OVERLAY_SHOP_MANY", "%d materials to buy", count)
    end
    return { key = record.key, words = words, hint = BBB.FormatLabel(
        "CRAFT_OVERLAY_SHOP_QUEUED", "%d on your queue. Click to change it; 0 takes it off.", qty) }
end

--- Set how many of `record` the queue holds (0 takes it off) and put what its crafts are then short of
--- on the shopping list. Answers true, or nil and the sentence that says why not, where
--- the store that refused has one.
function BBB:CraftOverlayShopSet(record, count)
    count = tonumber(count)
    if type(record) ~= "table" or count == nil or count ~= count then return nil end
    count = math.max(0, math.floor(count))
    local held = tonumber((ask(self.CraftQueueQty, self, record.key))) or 0
    if count == 0 and held == 0 then return true end
    local done, code, said
    if count == 0 then
        done, code, said = self:CraftQueueRemove(record.key)
    elseif held > 0 then
        done, code, said = self:CraftQueueSet(record.key, count)
    else
        done, code, said = self:CraftQueueAdd(record.key, count, (ask(self.CraftOpenLine, self)))
    end
    if done == nil then return nil, said or self:CraftQueueRefusalText(code) end
    local listed, refused, why = self:CraftShopQueue(record.key)
    N.bags = N.bags + 1
    if callable(self.RefreshCraftingSection) then pcall(self.RefreshCraftingSection, self) end
    -- No list and a count is a queue short of nothing; no list and a code is the list's refusal.
    if listed == nil and type(refused) == "string" then return nil, type(why) == "string" and why or nil end
    return true
end

-- ── The way to this addon's window ──────────────────────────────────────────

--- A press of the strip: this addon's window on the page it leads to, `where` "recipe" (`key` the
--- recipe's id), "learn" or "all" (`key` the profession, on what is left to learn or on its whole
--- book), "queue" (`key` the queue's row) or "route" (`key` the profession's line), stood off
--- `hosts`, the game's frames it was pressed in, as far as the screen allows. Nothing of the game's
--- is called. Answers whether the page came up.
function BBB:CraftOverlayGo(where, key, hosts)
    local done = false
    if where == "route" then
        ask(self.SelectLevelingProfession, self, key)
        done = ask(self.ShowUIWindow, self) == true and ask(ui().ShowSection, "leveling") == true
    elseif where == "recipe" then
        done = ask(self.OpenCraftRecipes, self, ask(self.CraftOpenLine, self), "s:" .. tostring(key)) == true
    elseif where == "learn" or where == "all" then
        done = ask(self.OpenCraftRecipes, self, key, nil, where == "all") == true
    elseif where == "queue" then
        done = ask(self.ShowUIWindow, self) == true and ask(ui().ShowSection, "crafting") == true
            and ask(self.SelectCraftingTab, self, "queue") == true
            and ask(self.SelectCraftRow, self, key) == true
    end
    for _, host in ipairs(done and type(hosts) == "table" and hosts or {}) do
        ask(ui().SlideWindowOff, host)
    end
    return done
end
