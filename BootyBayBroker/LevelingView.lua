-- LevelingView.lua — WoW Forever's Leveling section, the window's sidebar row under
-- Crafting: the cheapest route found from this character's skill to the skill the player
-- chose (the cap until they choose one), one row per step in skill order, the route's
-- materials beneath (or the selected step's detail), and two plain presses (Shop missing,
-- Queue next step) that
-- hand off to the shopping list and the craft queue. It draws what Leveling.lua's view
-- model holds and nothing else: no price read and no client write; its one store write is
-- the player's target, through LevelingObserve.lua. Every figure is a figure of that
-- model, priced through the paint's own memo; one stamp (the oldest price) names the
-- derived figures, and the detail names each unit figure's own source and age. Loaded on
-- WoW Forever alone, after Crafting.lua, whose kit (`BBB:CraftPaneKit`) draws its pane
-- like the Recipes detail.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as functions: this file loads before Locales\enUS.lua.
local label = BBB.LocaleLabel

-- Everything this view holds between paints. The model owns the route; this holds
-- only which profession and step are on screen and what the last press said.
local V = {
    line = nil, selected = nil, reveal = true, said = nil, shown = false, drawn = false,
    mode = "two", vm = nil, filled = nil, filledFigures = nil, tight = false, where = {},
}

-- The pane's measures, from Crafting's own (PANE, DETAIL) and the theme's tokens.
local M = {
    HEAD = 22, LINE = 18, PITCH = 20, PAD = 8, GAP = 2, COLUMN_GAP = 16, MD = 8,
    BAR_WIDTH = 120, BAR_HEIGHT = 8, CHOOSER_MIN = 120, CHOOSER_MAX = 200,
    CHOOSER_POPUP = 200, NOTICE = 22, MARK = 14, HEADER = 22, ROW = 20,
    ROOMY_ROWS = 5, SHORT_ROWS = 3, DETAIL_LINES = 14, MATERIALS = 8, NAME_GAP = 8,
    BAR_ROOMY = 40, BAR_NARROW = 30, NAME_BYTES = 40, STEPPER = 84, STEP_GAP = 4, STEP = 5,
    BODY_MIN = 120, MAT_ROWS = 8, MAT_LEAST = 3, LIST_GAP = 4,
}

local function callable(value) return type(value) == "function" end

local function call(object, method, ...)
    if type(object) ~= "table" then return nil end
    local fn = object[method]
    if not callable(fn) then return nil end
    local ok, result = pcall(fn, object, ...)
    if not ok then return nil end
    return result
end

local function setShown(frame, shown)
    if type(frame) ~= "table" then return end
    if shown then call(frame, "Show") else call(frame, "Hide") end
end

local function whole(n)
    n = tonumber(n) or 0
    return math.floor(n + 0.5)
end

local function count(n)
    local text = tostring(whole(n))
    if callable(BBB.GroupDigits) then return BBB.GroupDigits(text) end
    return text
end

local function widthOf(region)
    if region == nil or not callable(UI.TextWidth) then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    return ok and tonumber(width) or 0
end

-- The client's word (a profession, a recipe, an item), sanitized once.
local function safe(text, bytes)
    if type(text) ~= "string" or text == "" then return nil end
    if callable(BBB.SafeEcho) then return BBB.SafeEcho(text, bytes or 480) end
    return text
end

local function itemName(id)
    if id == nil or not callable(BBB.CraftReagentName) then return "" end
    local ok, name = pcall(BBB.CraftReagentName, BBB, { itemId = id })
    return ok and safe(name) or ""
end

-- Money inside a sentence, in the small face's coins (never over the number face's);
-- an amount that comes out ahead carries its minus.
local function inlineMoney(copper)
    if type(copper) ~= "number" or not callable(BBB.FormatMoneyIcons)
        or not callable(UI.CompactMoney) then
        return nil
    end
    local ok, line = pcall(BBB.FormatMoneyIcons, BBB, copper < 0 and -copper or copper)
    if not ok or type(line) ~= "string" then return nil end
    local size = callable(UI.CoinSize) and UI.CoinSize(11) or 11
    local text = UI.CompactMoney(line, size, nil, V.tight)
    if copper < 0 and type(text) == "string" then return "-" .. text end
    return text
end

-- A figure line's money, signed where the amount is below zero.
local function signedValue(region, copper)
    if type(copper) == "number" and copper < 0 and callable(region.SetSignedCopper) then
        region:SetSignedCopper(copper)
    end
end

local function warnGlyph()
    local theme = UI.Theme
    if type(theme) == "table" and callable(theme.state) then
        local ok, state = pcall(theme.state, "warn")
        if ok and type(state) == "table" and type(state.glyphText) == "string" then
            return state.glyphText
        end
    end
    return "!"
end

local function paintInk(region, token)
    local theme = UI.Theme
    if type(region) ~= "table" or type(theme) ~= "table" then return end
    local r, g, b
    if (token == "warn" or token == "info") and callable(theme.state) then
        local ok, state = pcall(theme.state, token)
        if ok and type(state) == "table" then r, g, b = state.r, state.g, state.b end
    elseif callable(theme.color) then
        local ok, cr, cg, cb = pcall(theme.color, token)
        if ok then r, g, b = cr, cg, cb end
    end
    if r ~= nil then call(region, "SetTextColor", r, g, b) end
end

-- ── The model, asked at call time ───────────────────────────────────────────
-- Leveling.lua is another file; a build without it, or a call that raises, shows the
-- no-profession state rather than a half-drawn tab.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c
end

-- ── Words ───────────────────────────────────────────────────────────────────

local W = {}

function W.span(from, to)
    return BBB.FormatLabel("CRAFT_LEVEL_SPAN", "%d – %d", whole(from), whole(to))
end

-- Expected crafts to the nearest whole, never under the step's points: the model's own
-- count, which every line of the step's detail is worked from.
function W.crafts(step)
    if tonumber(step.craftsShown) ~= nil then return whole(step.craftsShown) end
    local n = whole(step.crafts)
    local points = (tonumber(step.to) or 0) - (tonumber(step.from) or 0)
    if n < points then n = points end
    return n
end

-- One material line's words: held over needed, behind the warn glyph where the bags hold
-- too few. Answers the text and whether short.
function W.material(name, have, need)
    have, need = whole(have), whole(need)
    local text = BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d", name, have, need)
    if need <= have then return text, false end
    return warnGlyph() .. " " .. text, true
end

-- A material's unit price before its source and age: "5s 68c each · updated 3 m ago";
-- `named` puts the figure's own name before its age ("each · min buyout · updated …").
function W.each(figure, named)
    local each = safe(V.kit.eachText(BBB, figure)) or ""
    local word = named and W.figureWord(figure.basis) or nil
    if word ~= nil then
        local age = safe(BBB:CraftFigureText(figure, true))
        each = BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s",
            age ~= nil and (word .. " · " .. age) or word)
    end
    local unit = inlineMoney(figure.copper)
    if unit == nil then return each end
    return unit .. " " .. each
end

-- What priced a figure, in the source words the tooltip uses.
function W.figureWord(basis)
    if basis == "market" then return label("UI_SOURCE_MARKET", "market value") end
    if basis == "buyout" then return label("UI_SOURCE_MIN_BUYOUT", "min buyout") end
    if basis == "vendor" then return label("CRAFT_FIGURE_VENDOR", "vendor") end
    return nil
end

-- The same as a hover's label beside the figure.
function W.figureName(basis)
    if basis == "market" then return label("MARKET_COL_MARKET", "Market value") end
    if basis == "buyout" then return label("MARKET_COL_BUYOUT", "Min buyout") end
    return label("CRAFT_LEVEL_HOVER_VENDOR", "Vendor")
end

-- Whether a step's material is priced by the other auction figure than the page's rule
-- (an exception the player set, or a figure the rule fell back to).
function W.otherFigure(vm, entry)
    local all = type(vm.basis) == "table" and vm.basis.all or nil
    local basis = entry.basis or (type(entry.figure) == "table" and entry.figure.basis) or nil
    return all ~= nil and (basis == "market" or basis == "buyout") and basis ~= all
end

-- A figure's source and age for the materials' Updated column, in the bare form the
-- Market's Updated column takes ("19 m ago", "your scan · 19 m ago", a named player's scan);
-- a merchant's price by its visit's bare age. None where it has no stamp.
function W.age(figure)
    if figure.basis ~= "vendor" then
        if type(figure.quote) ~= "table" or not callable(BBB.PriceAgeText) then return nil end
        local ok, text = pcall(BBB.PriceAgeText, BBB, figure.quote,
            figure.basis == "market" and "market" or nil, true, true)
        return ok and type(text) == "string" and text ~= "" and text or nil
    end
    if not (callable(BBB.CraftFigureStamp) and callable(BBB.AgeAgoText) and callable(BBB.ServerNow)) then
        return nil
    end
    local at, now = BBB:CraftFigureStamp(figure), BBB:ServerNow()
    if type(at) ~= "number" or type(now) ~= "number" or at <= 0 or now < at then return nil end
    local ok, text = pcall(BBB.AgeAgoText, now - at)
    return ok and type(text) == "string" and text ~= "" and text or nil
end

function W.percent(p) return math.floor((tonumber(p) or 0) * 100 + 0.5) end

function W.chance(step)
    local first, last = W.percent(step.chanceFrom), W.percent(step.chanceTo)
    if first == last then return BBB.FormatLabel("CRAFT_LEVEL_CHANCE", "%d%%", first) end
    return BBB.FormatLabel("CRAFT_LEVEL_CHANCE_RANGE", "%d – %d%%", first, last)
end

function W.aboutCrafts(n)
    n = whole(n)
    if n == 1 then return label("CRAFT_LEVEL_CRAFTS_ONE", "about 1 craft") end
    return BBB.FormatLabel("CRAFT_LEVEL_CRAFTS", "about %s crafts", count(n))
end

function W.steps(n)
    if n == 1 then return label("CRAFT_LEVEL_STEPS_ONE", "1 step") end
    return BBB.FormatLabel("CRAFT_LEVEL_STEPS", "%s steps", count(n))
end

-- Seconds of casting as a span ("3 h 27 m"), a minute at least; nil for none.
function W.casting(seconds)
    seconds = tonumber(seconds)
    if seconds == nil or seconds ~= seconds or seconds <= 0 or not callable(BBB.AgeSpanText) then
        return nil
    end
    local ok, text = pcall(BBB.AgeSpanText, seconds < 60 and 60 or seconds, { units = 2 })
    return ok and type(text) == "string" and text ~= "" and text or nil
end

function W.nCrafts(n)
    if whole(n) == 1 then return label("CRAFT_LEVEL_N_CRAFTS_ONE", "1 craft") end
    return BBB.FormatLabel("CRAFT_LEVEL_N_CRAFTS", "%s crafts", count(n))
end

function W.nPoints(n)
    if whole(n) == 1 then return label("CRAFT_LEVEL_N_POINTS_ONE", "1 point") end
    return BBB.FormatLabel("CRAFT_LEVEL_N_POINTS", "%s points", count(n))
end

-- Two or three names in one phrase; never a catalogue.
function W.names(ids)
    local names = {}
    for index = 1, math.min(3, #(ids or {})) do names[index] = itemName(ids[index]) end
    if #names == 1 then return names[1] end
    if #names == 2 then return BBB.FormatLabel("CRAFT_LEVEL_NAMES_TWO", "%s and %s", names[1], names[2]) end
    if #names >= 3 then
        return BBB.FormatLabel("CRAFT_LEVEL_NAMES_THREE", "%s, %s and %s", names[1], names[2], names[3])
    end
    return nil
end

function W.gap(gap)
    if type(gap) ~= "table" then return nil end
    local why = gap.why or gap.gapWhy
    if why == "veins" then
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_VEINS", "Points %d to %d come from mining veins.",
            whole(gap.from), whole(gap.to))
    elseif why == "unpriced" then
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_UNPRICED", "No recipe with a price gives points %d"
            .. " to %d.", whole(gap.from), whole(gap.to))
    end
    return BBB.FormatLabel("CRAFT_LEVEL_GAP_NONE", "No recipe gives points %d to %d.", whole(gap.from),
        whole(gap.to))
end

-- Where a trainer's fee was seen, and how long ago.
function W.seen(at)
    local age = nil
    if callable(BBB.ScanAgeText) then
        local ok, text = pcall(BBB.ScanAgeText, BBB, at)
        if ok and type(text) == "string" and text ~= "" then age = text end
    end
    if age == nil then return nil end
    return BBB.FormatLabel("CRAFT_LEVEL_SEEN_AT_TRAINER", "seen at a trainer · %s", age)
end

function W.profession(vm)
    return safe(vm and vm.name, M.NAME_BYTES) or ""
end

function W.recipe(step)
    local name = safe(step and step.name, M.NAME_BYTES * 2)
    if name == nil and step ~= nil and step.output ~= nil then
        name = safe(itemName(step.output), M.NAME_BYTES * 2)
    end
    return name or ""
end

-- The line under the heading, drawn only to warn of what the page does not show: with no
-- figures, that the route is kept and why; otherwise the first two of the rank ceiling,
-- the first gap and what is left out for a missing price. A guessed step says so on its
-- own mark and hover and on the card's fee line, and recipes waiting for a trainer on the
-- card's hover. Nothing to warn about draws nothing.
function W.banner(vm)
    if not vm.figures then
        return label("CRAFT_LEVEL_BANNER_NO_FIGURES", "Route kept from your last prices.") .. " "
            .. W.noPrices()
    end
    local parts = {}
    if (tonumber(vm.maxRank) or 0) < (tonumber(vm.target) or 0)
        and (tonumber(vm.skill) or 0) >= (tonumber(vm.maxRank) or 0) then
        parts[#parts + 1] = BBB.FormatLabel("CRAFT_LEVEL_RANK_CEILING", "Train the next rank to pass %d.",
            whole(vm.skill))
    end
    if vm.firstGap ~= nil then parts[#parts + 1] = W.gap(vm.firstGap) end
    if #parts < 2 then parts[#parts + 1] = W.leftOut(vm.leftOut) end
    if #parts == 0 then return nil end
    return table.concat(parts, " ", 1, math.min(2, #parts))
end

-- The recipes no trainer has listed yet, for the card's hover; nil for none.
function W.trainerWait(vm)
    local out = vm.leftOut
    local trainer = type(out) == "table" and whole(out.trainer) or 0
    if trainer == 1 then
        return label("CRAFT_LEVEL_LEFT_OUT_TRAINER_ONE", "1 recipe is left out until a trainer lists it.")
    elseif trainer > 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_LEFT_OUT_TRAINER",
            "%s recipes are left out until a trainer lists them.", count(trainer))
    end
    return nil
end

-- The recipes left out because a material has no price, naming what has none.
function W.leftOut(out)
    if type(out) ~= "table" or (tonumber(out.count) or 0) <= 0 then return nil end
    local names = W.names(out.items)
    if names == nil then return nil end
    if whole(out.count) == 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_LEFT_OUT_ONE", "1 recipe left out: no price for %s.", names)
    end
    return BBB.FormatLabel("CRAFT_LEVEL_LEFT_OUT", "%s recipes left out: no price for %s.",
        count(out.count), names)
end

-- The list state's title, and a clause only where the title alone does not say what
-- keeps the route away.
function W.state(vm, state)
    local name = W.profession(vm)
    if state == "unread" then
        return BBB.FormatLabel("CRAFT_LEVEL_UNREAD_TITLE", "Open %s once", name), nil
    elseif state == "no_prices" then
        return label("CRAFT_LEVEL_NO_PRICES_TITLE", "No prices for a route yet"), W.noPrices()
    elseif state == "solving" then
        local solving = type(vm.solving) == "table" and vm.solving or {}
        return label("CRAFT_LEVEL_SOLVING_TITLE", "Working out your route"),
            solving.combat and label("CRAFT_LEVEL_SOLVING_COMBAT", "Paused in combat.") or nil
    elseif state == "gap_only" then
        -- "None" restates the title; veins and a missing price say why.
        local gap = vm.firstGap
        local why = type(gap) == "table" and (gap.why or gap.gapWhy) or nil
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_TITLE", "Nothing to craft from %d", whole(vm.skill)),
            (why == "veins" or why == "unpriced") and W.gap(gap) or nil
    elseif state == "at_cap" then
        -- The head already says the profession and its skill at the cap.
        return label("CRAFT_LEVEL_AT_CAP_TITLE", "Nothing left to level"), nil
    elseif state == "nothing_priced" then
        local names = W.names(vm.leftOut and vm.leftOut.items)
        if names ~= nil then
            return label("CRAFT_LEVEL_NOTHING_TITLE", "No route yet"),
                BBB.FormatLabel("CRAFT_LEVEL_NOTHING", "No price yet for %s.", names)
        end
        return label("CRAFT_LEVEL_NOTHING_TITLE", "No route yet"),
            BBB.FormatLabel("CRAFT_LEVEL_NOTHING_BARE",
                "No recipe from %d has a price for every material yet.", whole(vm.skill))
    end
    return label("CRAFT_LEVEL_NONE_TITLE", "Nothing to level by crafting"), nil
end

-- What keeps the prices away, or what brings them.
function W.noPrices()
    local cause = nil
    if callable(BBB.CraftNoFiguresLapsedCause) then
        local ok, word = pcall(BBB.CraftNoFiguresLapsedCause, BBB)
        if ok then cause = word end
    end
    if cause == "off" then
        return label("CRAFT_LEVEL_NO_PRICES_OFF", "Prices are switched off in the addon.")
    elseif cause == "identity" and callable(BBB.IdentityNoFiguresText) then
        return BBB:IdentityNoFiguresText()
    elseif cause == "no_pool" then
        return label("CRAFT_LEVEL_NO_PRICES_NO_POOL", "This realm has no market prices.")
    elseif cause == "lapsed" then
        return label("CRAFT_LEVEL_NO_PRICES_ENDED",
            "Your prices expired; the desktop app brings new ones.")
    elseif cause == "lapsed_scan" then
        return label("CRAFT_LEVEL_NO_PRICES_ENDED_SCAN",
            "Your prices expired; scan the auction house again.")
    elseif cause == "delivered" or cause == "no_scan" then
        return label("CRAFT_LEVEL_NO_PRICES_DELIVERY", "Prices arrive from the desktop app.")
    end
    return label("CRAFT_LEVEL_NO_PRICES_SCAN", "Scan the auction house.")
end

-- ── The Status marks ────────────────────────────────────────────────────────
-- One per row, the first that applies: Train rank, Learn (seen, or a guess), Buy recipe,
-- Place station, Known; a gap row's muted mark has no word. "Ready" is the Queue tab's word
-- for a craft the bags cover, so a known step here says Known, the current one included.
local MARK = {
    rank = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_RANK", "Train rank") end },
    learn = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_LEARN", "Learn") end },
    unseen = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_LEARN", "Learn") end },
    scroll = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_RECIPE", "Buy recipe") end },
    station = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_STATION", "Place station") end },
    known = { state = "muted",
        word = function() return label("CRAFT_LEVEL_MARK_KNOWN", "Known") end },
}

local function atRankCeiling(vm)
    local skill, rank, target = tonumber(vm.skill) or 0, tonumber(vm.maxRank) or 0,
        tonumber(vm.target) or 0
    return rank < target and skill >= rank
end

local function markOf(vm, step)
    if step.gap then return "gap" end
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then return "rank" end
    for _, mark in ipairs(type(step.marks) == "table" and step.marks or {}) do
        if mark == "learn" then
            local learn = step.learn
            -- A recipe item already in the bags is learned, not bought.
            if type(learn) == "table" and learn.kind == "scroll" and not learn.held then
                return "scroll"
            end
            if type(learn) == "table" and learn.seen == false then return "unseen" end
            return "learn"
        elseif mark == "scroll" or mark == "station" then
            return mark
        end
    end
    if step.known then return "known" end
    return "unseen"
end

-- ── The list's columns ──────────────────────────────────────────────────────
-- One order, the route's own: nothing sorts. Chance drops first, then Crafts, then
-- Status, then Cost; Skill and Recipe never drop. A paint with no figures lays the set
-- without Cost.
local LEVEL_COLUMNS = {
    { key = "span", titleKey = "CRAFT_LEVEL_COL_SKILL", titleFallback = "Skill", cell = "text",
        width = 60, sample = "300 – 300", justify = "RIGHT", sortable = false },
    { key = "recipe", titleId = "RECIPE", cell = "item", flex = true, min = 130,
        sortable = false },
    { key = "crafts", titleKey = "CRAFT_LEVEL_COL_CRAFTS", titleFallback = "Crafts",
        cell = "num", width = 52, justify = "RIGHT", priority = 4, sortable = false },
    { key = "chance", titleKey = "CRAFT_LEVEL_COL_CHANCE", titleFallback = "Chance",
        cell = "badge", width = 76, sample = "! 100 – 100%", priority = 5, sortable = false },
    { key = "cost", titleKey = "CRAFT_LEVEL_COL_COST", titleFallback = "Cost", cell = "money",
        priority = 2, sortable = false },
    { key = "status", titleId = "STATUS", cell = "badge", width = 80, priority = 3,
        lead = true, sortable = false },
}
BBB.CRAFT_LEVEL_COLUMNS = LEVEL_COLUMNS

-- The set one fill hands the list: Cost only while it has figures, and each badge
-- column widened to its widest word. Memoized, so a fill that moves nothing hands the
-- list the set it holds.
local laidSets = {}

-- The recipe's floor rises to its longest name (past the row's icon), up to RECIPE_MAX, so
-- a narrow list gives up Chance, then Crafts, before it cuts a step's name.
local RECIPE_MAX = 220

local function columnsFor(figures, chanceWidth, statusWidth, nameWidth)
    local key = (figures and "f" or "n") .. ":" .. tostring(chanceWidth) .. ":"
        .. tostring(statusWidth) .. ":" .. tostring(nameWidth)
    local held = laidSets[key]
    if held ~= nil then return held end
    local out = {}
    for index = 1, #LEVEL_COLUMNS do
        local column = LEVEL_COLUMNS[index]
        if figures or column.key ~= "cost" then
            local wanted = (column.key == "chance" and chanceWidth)
                or (column.key == "status" and statusWidth) or nil
            if wanted ~= nil and wanted > column.width then
                local wider = {}
                for k, value in pairs(column) do wider[k] = value end
                wider.width = math.min(wanted, 2 * column.width)
                column = wider
            elseif column.key == "recipe" and nameWidth ~= nil and nameWidth > column.min then
                local wider = {}
                for k, value in pairs(column) do wider[k] = value end
                wider.min = math.min(nameWidth, RECIPE_MAX)
                column = wider
            end
            out[#out + 1] = column
        end
    end
    laidSets[key] = out
    return out
end

-- ── The provider ────────────────────────────────────────────────────────────
-- Every string a bind reads is written at the fill; `bind` only binds, and a hover
-- writes lines formatted then too.
local function makeProvider()
    local provider = {
        columns = LEVEL_COLUMNS,
        cache = UI.RowCache(LEVEL_COLUMNS),
        rows = {}, index = {}, money = {}, crafts = {},
        chanceTone = {}, chanceWord = {}, mark = {}, markWord = {}, hover = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache, step = self.cache, self.rows[id]
        local cell = cells.span
        if cell ~= nil then cell:SetUntrusted(cache:Get(id, "span")) end
        cell = cells.recipe
        if cell ~= nil then
            if step.gap or step.output == nil then
                if callable(cell.SetItem) then cell:SetItem(nil, nil, cache:Get(id, "recipe"), true) end
            elseif callable(cell.BindItem) then
                cell:BindItem(step.output, cache:Get(id, "recipe"))
            end
        end
        cell = cells.crafts
        if cell ~= nil then
            if step.gap then cell:SetUntrusted(nil) else cell:BindCount(self.crafts[id]) end
        end
        -- A badge takes its tone with no word, then the word's resolver built at the
        -- fill: a bind that formats nothing.
        cell = cells.chance
        if cell ~= nil then
            local tone = self.chanceTone[id]
            cell:SetState(tone or "muted")
            if tone == nil then
                -- No mark where the chance is not a long shot: every word starts at one
                -- x past the empty slot.
                if cell.glyph then cell.glyph:Clear() end
                call(cell.glyphMark, "Hide")
            end
            if not step.gap and cell.text then cell.text:SetResolver(self.chanceWord[id]) end
        end
        cell = cells.cost
        if cell ~= nil then
            local value = self.money[id]
            -- A step that comes out ahead (held stock charged at what a vendor pays,
            -- its product sold back for more) is signed, never the missing mark.
            if type(value) == "number" and value < 0 and callable(cell.SetSignedCopper) then
                cell:SetSignedCopper(value)
            elseif type(value) == "number" then
                cell:BindCopper(value)
            elseif value == false then
                cell:SetCopper(nil)
            else
                cell:SetUntrusted(nil)
            end
        end
        cell = cells.status
        if cell ~= nil then
            local spec = MARK[self.mark[id]]
            if spec == nil then
                cell:SetState("muted")
            else
                cell:SetState(spec.state, nil, nil, spec.status)
                if cell.text then cell.text:SetResolver(spec.word) end
            end
        end
    end

    function provider:hoverLines(id, _, write)
        local lines = self.hover[id]
        if lines == nil then return end
        for index = 1, #lines, 3 do
            local kind = lines[index]
            if kind == "pair" then
                write:Pair(lines[index + 1], lines[index + 2])
            elseif kind == "age" then
                write:Age(lines[index + 1])
            else
                write:Text(lines[index + 1])
            end
        end
    end

    function provider:RowAtOrdinal(i) return self.rows[tonumber(i) or 0] end

    function provider:OrdinalFor(key)
        if key == nil then return nil end
        for i = 1, #self.rows do
            if self.rows[i].key == key then return i end
        end
        return nil
    end

    function provider:indexOfId(id)
        for i = 1, #self.index do
            if self.index[i] == id then return i end
        end
        return nil
    end

    return provider
end

-- The oldest of the figures a step's own cost is worked from (its materials, the recipe
-- item it buys, its station), in the card's stamp words; nil for none.
function W.stepStamp(step)
    if not callable(BBB.CraftOldestText) then return nil end
    local parts = {}
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        if type(entry.figure) == "table" then parts[#parts + 1] = { figure = entry.figure } end
    end
    local learn, station = step.learn, step.station
    if type(learn) == "table" and not learn.held and type(learn.figure) == "table" then
        parts[#parts + 1] = { figure = learn.figure }
    end
    if type(station) == "table" and type(station.figure) == "table" then
        parts[#parts + 1] = { figure = station.figure }
    end
    if #parts == 0 then return nil end
    local ok, text = pcall(BBB.CraftOldestText, BBB, { parts = parts }, true)
    return ok and text or nil
end

-- The hover lines of one row, as flat triples (kind, text, figure).
local function hoverFor(vm, step)
    local out = {}
    local function put(kind, a, b)
        if type(a) ~= "string" or a == "" then return end
        out[#out + 1], out[#out + 2], out[#out + 3] = kind, a, b or false
    end
    if step.gap then
        put("text", W.gap({ from = step.from, to = step.to, why = step.gapWhy }))
        return out
    end
    local name = W.profession(vm)
    put("pair", label("CRAFT_LEVEL_COL_SKILL", "Skill"), W.span(step.from, step.to))
    put("pair", label("CRAFT_LEVEL_COL_CRAFTS", "Crafts"),
        BBB.FormatLabel("CRAFT_LEVEL_HOVER_CRAFTS", "about %s; up to %s if unlucky",
            count(W.crafts(step)), count(step.crafts90)))
    put("pair", label("CRAFT_LEVEL_COL_CHANCE", "Chance"), W.chance(step))
    if vm.figures and type(step.cost) == "number" then
        put("pair", label("CRAFT_LEVEL_COL_COST", "Cost"), inlineMoney(step.cost))
        put("age", W.stepStamp(step))
    end
    if step.longShot then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_LONG_SHOT", "Slow step: near %d, each"
            .. " point takes about %d crafts.", whole(step.to), whole(step.longShotCrafts)))
    end
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then
        local at = type(step.rank) == "table" and step.rank.at or vm.maxRank
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", whole(at)))
    end
    local learn = step.learn
    if type(learn) == "table" and learn.kind == "trainer" and learn.seen then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_TRAINER", "Learn it from a %s trainer from skill %d.",
            name, whole(learn.skill)))
        -- A fee is shown only beside where it was seen.
        local seen = W.seen(learn.at)
        if vm.figures and type(learn.fee) == "number" and seen ~= nil then
            put("pair", label("CRAFT_LEVEL_FEE", "Fee"), inlineMoney(learn.fee))
            put("age", seen)
        end
    elseif type(learn) == "table" and learn.kind == "trainer" then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_UNSEEN",
            "No trainer has shown you this yet: skill %d is a guess and"
            .. " its fee is not counted.", whole(learn.skill)))
    elseif type(learn) == "table" and learn.kind == "scroll" and learn.held then
        -- In the bags: learned, not bought, as the detail says.
        local scroll = itemName(learn.item)
        put("text", BBB.FormatLabel("CRAFT_LEVEL_USE_RECIPE", "Use %s from your bags", scroll))
        if tonumber(learn.level) ~= nil then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_LEVEL", "%s needs character level %d.", scroll,
                whole(learn.level)))
        end
    elseif type(learn) == "table" and learn.kind == "scroll" then
        local scroll = itemName(learn.item)
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_RECIPE", "Learn it from %s.", scroll))
        if learn.bop then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_BOUND",
                "%s binds when picked up: no auction price.", scroll))
        elseif vm.figures and type(learn.figure) == "table" then
            put("pair", scroll, inlineMoney(learn.figure.copper))
            put("age", BBB:CraftFigureText(learn.figure, true))
        end
        if learn.rep then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_REPUTATION",
                "%s needs a reputation with its seller.", scroll))
        end
        if tonumber(learn.level) ~= nil then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_LEVEL", "%s needs character level %d.", scroll,
                whole(learn.level)))
        end
    end
    if type(step.station) == "table" then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_STATION", "Crafted at a station: place %s first.",
            itemName(step.station.item)))
    end
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        local text = W.material(itemName(entry.item), entry.have, entry.need)
        if vm.figures and type(entry.figure) == "table" and V.kit then
            put("pair", text, inlineMoney(entry.total))
            put("age", W.each(entry.figure, W.otherFigure(vm, entry)))
        else
            put("text", text)
        end
    end
    local runner = step.runnerUp
    if type(runner) == "table" then
        local next = BBB.FormatLabel("CRAFT_LEVEL_NEXT_BEST", "Next best: %s",
            safe(runner.name, M.NAME_BYTES * 2) or "")
        if vm.figures and type(runner.extra) == "number" and runner.extra > 0 then
            put("pair", next, inlineMoney(runner.extra))
            put("age", label("CRAFT_LEVEL_NEXT_BEST_MORE", "more for these points"))
        elseif vm.figures and type(runner.extra) == "number" and runner.extra < 0 and runner.slower then
            put("pair", next, inlineMoney(-runner.extra))
            put("age", label("CRAFT_LEVEL_NEXT_BEST_LESS", "less for these points, but slower"))
        elseif vm.figures and runner.extra == 0 then
            put("text", next)
            put("age", label("CRAFT_LEVEL_NEXT_BEST_SAME", "costs the same for these points"))
        else
            put("text", next)
        end
    end
    return out
end

-- Fill the provider from one view model: every string once, here.
local function fillProvider(provider, vm)
    local steps = vm ~= nil and vm.state == "route" and type(vm.steps) == "table" and vm.steps
        or {}
    provider.rows = steps
    provider.money, provider.crafts, provider.hover = {}, {}, {}
    provider.chanceTone, provider.chanceWord, provider.mark = {}, {}, {}
    local cache = provider.cache
    cache:InvalidateAll()
    local figures = vm ~= nil and vm.figures == true
    local chanceWords, markWords = {}, {}
    for i = 1, #steps do
        local step = steps[i]
        cache:Set(i, "span", W.span(step.from, step.to))
        if step.gap then
            local gapRow = label("CRAFT_LEVEL_GAP_ROW", "No recipe gives these points")
            if step.gapWhy == "veins" then
                gapRow = label("CRAFT_LEVEL_GAP_ROW_VEINS", "Mining veins: nothing to craft")
            elseif step.gapWhy == "unpriced" then
                gapRow = label("CRAFT_LEVEL_GAP_ROW_UNPRICED", "No recipe with a price gives these points")
            end
            cache:Set(i, "recipe", gapRow)
        else
            cache:Set(i, "recipe", W.recipe(step))
            provider.crafts[i] = W.crafts(step)
            local chance = W.chance(step)
            provider.chanceWord[i] = function() return chance end
            provider.chanceTone[i] = step.longShot and "warn" or nil
            chanceWords[#chanceWords + 1] = (step.longShot and (warnGlyph() .. " ") or "") .. chance
            if figures then
                provider.money[i] = type(step.cost) == "number" and step.cost or false
            end
        end
        local mark = markOf(vm, step)
        provider.mark[i] = mark
        if MARK[mark] ~= nil then markWords[#markWords + 1] = MARK[mark].word() end
        provider.hover[i] = hoverFor(vm, step)
        provider.index[i] = i
    end
    for i = #steps + 1, #provider.index do provider.index[i] = nil end
    local kit = V.kit
    local chanceWidth = kit and kit.badgeWidth(BBB, chanceWords) or nil
    -- Status at its own words only: the materials' Priced by takes its width where its
    -- words fit, never the other way, so the alignment never costs the steps a column.
    local statusWidth = kit and kit.badgeWidth(BBB, markWords) or nil
    -- The longest name, measured in the cells' face past the row's icon and its gap.
    local nameWidth, probe = nil, V.probe
    if probe ~= nil and #steps > 0 then
        local widest = 0
        for i = 1, #steps do
            probe:SetUntrusted(cache:Get(i, "recipe"))
            local w = widthOf(probe)
            if w > widest then widest = w end
        end
        probe:Clear()
        if widest > 0 then nameWidth = math.ceil(widest) + M.ROW + 4 end
    end
    provider.columns = columnsFor(figures, chanceWidth, statusWidth, nameWidth)
end

-- ── The route's materials ───────────────────────────────────────────────────
-- One row per item the route buys or takes from the bags, in the model's order: nothing
-- sorts. Updated drops first, then Priced by; the figures a row multiplies out from (held
-- over needed, spare, each, total) never drop, and the two counts are never cut: where the
-- window is too narrow their captions give way, then the item's name. Priced by stands last, as
-- Status does in the steps above, so Total ends where their Cost does wherever Priced by's
-- words fit Status.
V.MAT_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 120, sortable = false },
    { key = "have", titleKey = "CRAFT_LEVEL_COL_HAVE_NEED", titleFallback = "Have / Need",
        cell = "text", width = 64, sample = "999 / 999", figure = true, sortable = false },
    { key = "spare", titleKey = "CRAFT_LEVEL_COL_SPARE", titleFallback = "Spare", cell = "text",
        width = 36, sample = "+999", justify = "RIGHT", figure = true, sortable = false },
    { key = "each", titleKey = "CRAFT_COL_UNIT", titleFallback = "Each", cell = "money",
        sortable = false },
    { key = "age", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated", cell = "text",
        width = 52, sample = "59 m ago", priority = 3, color = "text.low", sortable = false },
    { key = "total", titleKey = "SHOP_COL_TOTAL", titleFallback = "Total", cell = "money",
        sortable = false },
    { key = "basis", titleKey = "CRAFT_LEVEL_COL_PRICED_BY", titleFallback = "Priced by",
        cell = "text", width = 64, sample = "min buyout", priority = 2, color = "text.mid",
        sortable = false },
}
V.CHIP_IDS = { "market", "buyout" }
V.BASES = { "market", "buyout", "vendor" }
V.MERCHANT_FIRST = { "vendor", "market", "buyout" }
V.matSets = {}

-- The widest of Priced by's three words in the cells' face: the column keeps one width
-- whichever figures price the rows, so a press never moves it.
function V.basisNeed()
    local probe = V.probe
    if probe == nil then return nil end
    local widest = 0
    for _, basis in ipairs(V.BASES) do
        probe:SetUntrusted(W.figureWord(basis))
        local w = widthOf(probe)
        if w > widest then widest = w end
    end
    probe:Clear()
    return widest > 0 and (math.ceil(widest) + 2) or nil
end

-- The set one fill hands the list: Have / Need and Updated at their widest words, Priced by
-- at its widest word or the steps' Status less the panel's inset, each money column fitted
-- to its largest figure, the item at its longest name. Memoized like the steps' sets.
function V.matColumnsFor(haveWidth, basisWidth, most, nameWidth, ageWidth, spareWidth)
    local status = nil
    for _, column in ipairs(V.provider and V.provider.columns or {}) do
        if column.key == "status" then status = column.width end
    end
    local key = tostring(haveWidth) .. ":" .. tostring(basisWidth) .. ":" .. tostring(most.each)
        .. ":" .. tostring(most.total) .. ":" .. tostring(status) .. ":" .. tostring(nameWidth)
        .. ":" .. tostring(ageWidth) .. ":" .. tostring(spareWidth)
    local held = V.matSets[key]
    if held ~= nil then return held end
    local out = {}
    for index = 1, #V.MAT_COLUMNS do
        local column, wider = V.MAT_COLUMNS[index], {}
        for k, value in pairs(column) do wider[k] = value end
        if column.key == "item" and nameWidth ~= nil and nameWidth > column.min then
            -- The longest name's floor, as the steps' recipe keeps: Updated, then Priced by,
            -- give way before a name is cut.
            wider.min = math.min(nameWidth, RECIPE_MAX)
        elseif column.key == "have" and haveWidth ~= nil then
            -- The counts' own width is the least the column is ever cut to.
            wider.figure = haveWidth
            if haveWidth > column.width then wider.width = haveWidth end
        elseif column.key == "spare" and haveWidth ~= nil then
            -- Measured rows: the widest margin drawn, or none, when nothing holds the column.
            wider.figure = spareWidth
            if spareWidth ~= nil and spareWidth > column.width then wider.width = spareWidth end
        elseif column.key == "age" and ageWidth ~= nil and ageWidth > column.width then
            wider.width = ageWidth
        elseif column.key == "basis" then
            local want = math.max(basisWidth or 0, (status or 0) - M.PAD)
            if want > column.width then wider.width = want end
        elseif column.key == "each" and most.each > 0 then
            wider.figures = function() return most.each end
        elseif column.key == "total" and most.total > 0 then
            wider.figures = function() return most.total end
        end
        out[#out + 1] = wider
    end
    V.matSets[key] = out
    return out
end

-- A row's id is its item, which a re-price that reorders the rows keeps.
function V.makeMatProvider()
    local provider = {
        columns = V.MAT_COLUMNS,
        cache = UI.RowCache(V.MAT_COLUMNS),
        rows = {}, byId = {}, at = {}, index = {}, each = {}, total = {}, covered = {},
        changed = {}, hover = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:indexOfId(id) return self.at[id] end

    -- A pooled cell takes its row's ink on every bind (rule L1 lifts the muted one).
    local function ink(cell, token)
        if callable(cell.SetInk) then cell:SetInk(token) else paintInk(cell, token) end
    end

    local function money(cell, value)
        if type(value) == "number" then
            cell:BindCopper(value)
        elseif value == false then
            cell:SetCopper(nil)
        else
            cell:SetUntrusted(nil)
        end
    end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache, entry = self.cache, self.byId[id]
        -- A row the bags fully cover recedes into the muted ink.
        local low = self.covered[id]
        local cell = cells.item
        if cell ~= nil and callable(cell.BindItem) then cell:BindItem(entry.item, cache:Get(id, "item")) end
        cell = cells.basis
        if cell ~= nil then
            cell:SetUntrusted(cache:Get(id, "basis"))
            -- An item priced apart from the rest stands out in the info hue.
            if self.changed[id] then
                ink(cell, "text.mid")
                paintInk(cell, "info")
            else
                ink(cell, low and "text.low" or "text.mid")
            end
        end
        cell = cells.have
        if cell ~= nil then
            cell:SetUntrusted(cache:Get(id, "have"))
            ink(cell, low and "text.low" or "text.hi")
        end
        cell = cells.spare
        if cell ~= nil then
            cell:SetUntrusted(cache:Get(id, "spare"))
            ink(cell, low and "text.low" or "text.hi")
        end
        cell = cells.each
        if cell ~= nil then
            money(cell, self.each[id])
            ink(cell, low and "text.low" or "text.hi")
        end
        cell = cells.age
        if cell ~= nil then cell:SetUntrusted(cache:Get(id, "age")) end
        cell = cells.total
        if cell ~= nil then money(cell, self.total[id]) end
    end

    function provider:hoverLines(id, _, write)
        local lines = self.hover[id]
        if lines == nil then return end
        for index = 1, #lines, 3 do
            local kind = lines[index]
            if kind == "pair" then
                write:Pair(lines[index + 1], lines[index + 2])
            elseif kind == "age" then
                write:Age(lines[index + 1])
            else
                write:Text(lines[index + 1])
            end
        end
    end

    function provider:RowAtOrdinal(id) return id ~= nil and self.byId[id] or nil end

    function provider:OrdinalFor(item)
        if item == nil or self.byId[item] == nil then return nil end
        return item
    end

    return provider
end

-- One row's hover: each auction figure it holds (market value, then min buyout, the
-- switch's own order), or its merchant's price first and then the auction figure the
-- other rule would take, each with its source and age, and what its spare is for.
function V.matHover(row)
    local out = {}
    local function put(kind, a, b)
        if type(a) ~= "string" or a == "" then return end
        out[#out + 1], out[#out + 2], out[#out + 3] = kind, a, b or false
    end
    local held = { row.figure, row.alt }
    for _, basis in ipairs(row.basis == "vendor" and V.MERCHANT_FIRST or V.BASES) do
        for index = 1, 2 do
            local figure = held[index]
            if type(figure) == "table" and figure.basis == basis then
                put("pair", W.figureName(basis), inlineMoney(figure.copper))
                put("age", safe(BBB:CraftFigureText(figure, true)))
            end
        end
    end
    if whole(row.spare) > 0 then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_SPARE_HOVER",
            "%s spare for bad luck: enough in nine runs in ten.", count(row.spare)))
    end
    -- The units in carried stacks the player locked: held, so counted in Have, but no stock
    -- the Craft press takes.
    if whole(row.locked) > 0 then
        local words = label("ITEM_LOCK_REASON", "Locked")
        if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
        put("text", BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, whole(row.locked)))
    end
    return out
end

-- Fill the materials' provider from one view model (its rows, or none): every string once.
function V.fillMaterials(provider, vm)
    local mats = type(vm) == "table" and vm.figures == true and type(vm.materials) == "table"
        and vm.materials or nil
    local rows = mats ~= nil and type(mats.rows) == "table" and mats.rows or {}
    provider.rows = rows
    provider.each, provider.total, provider.covered, provider.changed = {}, {}, {}, {}
    provider.hover, provider.byId, provider.at = {}, {}, {}
    local cache = provider.cache
    cache:InvalidateAll()
    local most = { each = 0, total = 0 }
    for i = 1, #rows do
        local row = rows[i]
        local id = row.item
        local name = itemName(row.item)
        if row.oneOff == "recipe" then
            name = BBB.FormatLabel("CRAFT_LEVEL_BUY_RECIPE", "Buy %s", name)
        elseif row.oneOff == "station" then
            name = BBB.FormatLabel("CRAFT_LEVEL_PLACE_STATION", "Place %s", name)
        end
        cache:Set(id, "item", name)
        cache:Set(id, "have", BBB.FormatLabel("CRAFT_LEVEL_HAVE_NEED", "%s / %s", count(row.have),
            count(row.need)))
        provider.covered[id] = whole(row.buy) + whole(row.spare) == 0 or nil
        if whole(row.spare) > 0 then
            cache:Set(id, "spare", BBB.FormatLabel("CRAFT_LEVEL_SPARE_CELL", "+%s", count(row.spare)))
        end
        local figure = type(row.figure) == "table" and row.figure or nil
        provider.each[id] = figure ~= nil and figure.copper or false
        if figure ~= nil and figure.copper > most.each then most.each = figure.copper end
        local wanted = whole(row.buy) + whole(row.spare) > 0
        if type(row.total) == "number" then
            provider.total[id] = row.total
            if row.total > most.total then most.total = row.total end
        elseif wanted then
            provider.total[id] = false
        end
        local age = figure ~= nil and W.age(figure) or nil
        if age ~= nil then cache:Set(id, "age", age) end
        local word = figure ~= nil and W.figureWord(figure.basis) or nil
        if word ~= nil then cache:Set(id, "basis", word) end
        provider.changed[id] = row.changed == true or nil
        provider.hover[id] = V.matHover(row)
        provider.index[i], provider.byId[id], provider.at[id] = id, row, i
    end
    for i = #rows + 1, #provider.index do provider.index[i] = nil end
    -- The words in the cells' face, as the steps measure their names.
    local nameWidth, haveWidth, ageWidth, spareWidth, probe = nil, nil, nil, nil, V.probe
    if probe ~= nil and #rows > 0 then
        local longest, widest, oldest, margin = 0, 0, 0, 0
        for index = 1, #rows do
            local id = rows[index].item
            probe:SetUntrusted(cache:Get(id, "item"))
            local w = widthOf(probe)
            if w > longest then longest = w end
            probe:SetUntrusted(cache:Get(id, "have"))
            w = widthOf(probe)
            if w > widest then widest = w end
            local age = cache:Get(id, "age")
            if age ~= nil then
                probe:SetUntrusted(age)
                w = widthOf(probe)
                if w > oldest then oldest = w end
            end
            local spare = cache:Get(id, "spare")
            if spare ~= nil then
                probe:SetUntrusted(spare)
                w = widthOf(probe)
                if w > margin then margin = w end
            end
        end
        probe:Clear()
        if longest > 0 then nameWidth = math.ceil(longest) + M.ROW + 4 end
        if widest > 0 then haveWidth = math.ceil(widest) + 2 end
        if oldest > 0 then ageWidth = math.ceil(oldest) + 2 end
        if margin > 0 then spareWidth = math.ceil(margin) + 2 end
    end
    provider.columns = V.matColumnsFor(haveWidth, V.basisNeed(), most, nameWidth, ageWidth, spareWidth)
    V.matCount = #rows
end

-- ── Small tooltips of the view's own ────────────────────────────────────────

local function hideTip(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(tip.Hide) then return end
    if callable(tip.GetOwner) then
        local ok, current = pcall(tip.GetOwner, tip)
        if ok and current ~= nil and current ~= owner then return end
    end
    pcall(tip.Hide, tip)
end

-- A hover over `frame` writing `lines` (flat triples, as a row's) under `title`.
local function hoverOn(frame, title, linesFn)
    if type(frame) ~= "table" then return end
    local wire = frame.HookScript or frame.SetScript
    if not callable(wire) then return end
    pcall(wire, frame, "OnEnter", function(self)
        local lines = linesFn()
        if lines == nil or #lines == 0 then return end
        local tip = rawget(_G, "GameTooltip")
        if type(tip) ~= "table" or not callable(tip.SetOwner) or not callable(tip.Show)
            or not callable(UI.TooltipLine) then
            return
        end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        local head = type(title) == "function" and title() or nil
        if head ~= nil then UI.TooltipLine(tip, "title", head) end
        for index = 1, #lines, 3 do
            local kind = lines[index]
            if kind == "pair" then
                UI.TooltipLine(tip, "pair", lines[index + 1], lines[index + 2] or nil)
            elseif kind == "age" then
                UI.TooltipLine(tip, "note", lines[index + 1], nil, true)
            else
                UI.TooltipLine(tip, "line", lines[index + 1])
            end
        end
        pcall(tip.Show, tip)
    end)
    pcall(wire, frame, "OnLeave", hideTip)
end

-- ── Building ────────────────────────────────────────────────────────────────

-- One figure line, its regions hung on `owner` under `prefix` so the frame walk reads it.
local function figureRow(kit, owner, host, prefix)
    local row = kit.figureLine(host, kit.PANE.MONEY_HEIGHT, kit.PANE.NAME_WIDTH)
    owner[prefix .. "Line"] = row.line
    owner[prefix .. "Name"], owner[prefix .. "Value"], owner[prefix .. "Source"] =
        row.name, row.value, row.source
    setShown(row.line, false)
    return row
end

-- Lay figure rows at one name width and one money width: the money column's right
-- edge is one x down a column. Latched per row.
local function layRows(rows, nameWidth, valueWidth)
    local gap = M.NAME_GAP
    for _, row in ipairs(rows) do
        if row.nameWidth ~= nameWidth or row.valueLaid ~= valueWidth or row.spanLaid ~= row.spans then
            row.nameWidth, row.valueLaid, row.spanLaid = nameWidth, valueWidth, row.spans
            local line = row.line
            call(row.name, "ClearAllPoints")
            call(row.name, "SetPoint", "LEFT", line, "LEFT", 0, 0)
            if row.spans then
                call(row.name, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
            else
                call(row.name, "SetWidth", nameWidth)
            end
            call(row.value, "ClearAllPoints")
            call(row.value, "SetPoint", "LEFT", line, "LEFT", nameWidth + gap, 0)
            call(row.value, "SetWidth", valueWidth)
            call(row.source, "ClearAllPoints")
            call(row.source, "SetPoint", "LEFT", line, "LEFT", nameWidth + 2 * gap + valueWidth, 0)
            call(row.source, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
        end
    end
end

-- The widest name a set of shown rows carries, as the column lays it.
local function measureRows(rows)
    local names = 0
    for _, row in ipairs(rows) do
        if row.shown and not row.spans then
            local w = widthOf(row.name)
            if w > names then names = w end
        end
    end
    return math.ceil(names) + 4
end

-- The card the chosen tab opens into: the card's own ground, lit from above, square on
-- top with no lip and rounded at its foot, as a list's header band with a tab row on it
-- is, so the tab and the card are one surface with no light seam between them.
local function cardGround(host)
    local material, theme = UI.Material, UI.Theme
    local recipe = type(theme) == "table" and callable(theme.material) and theme.material("card")
        or nil
    if type(material) ~= "table" or not callable(material.fill) or type(recipe) ~= "table" then
        return UI.Frame(host, { bg = "bg.card" })
    end
    local frame = UI.Frame(host, {})
    if frame == nil then return nil end
    local ok, fill = pcall(material.fill, frame, { token = recipe.ground or "bg.card",
        radius = recipe.radius, corners = "bottom", lit = recipe.lit, lift = recipe.lift })
    frame.ground = ok and fill or nil
    return frame
end

local function buildSummary(kit, pane, host)
    local summary = cardGround(host)
    if summary == nil then return nil end
    kit.pinAcross(summary, host, M.HEAD + 2 * M.PAD)
    summary.stack = UI.Stack(summary, { padding = M.PAD, gap = M.GAP,
        point = { { "TOPLEFT", summary, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", summary, "BOTTOMRIGHT", 0, 0 } } })
    local stack = summary.stack
    if stack == nil then return nil end
    local sh = stack:Host()

    -- The head: the profession (a chooser where there are two or more), and from the
    -- right edge the skill bar, the skill and the rank's ceiling.
    local head = UI.Frame(sh, { height = M.HEAD })
    summary.head = head
    stack:Add(head, { height = M.HEAD })
    if callable(UI.Dropdown) then
        summary.chooser = UI.Dropdown(head, {
            dynamic = true, width = 150, popupWidth = M.CHOOSER_POPUP, height = M.HEAD,
            point = { "LEFT", head, "LEFT", 0, 0 },
            onSelect = function(id) BBB:SelectLevelingProfession(id) end,
        })
        if summary.chooser ~= nil then
            summary.chooser._hintFn = function()
                return label("CRAFT_LEVEL_CHOOSER_HINT", "Choose which profession's route to show.")
            end
            summary.chooserPopup = summary.chooser.popup
            setShown(summary.chooser, false)
        end
    end
    summary.name = UI.Label(head, { font = "head", color = "text.head",
        point = { "LEFT", head, "LEFT", 0, 0 } })
    summary.bar = callable(UI.ProgressBar) and UI.ProgressBar(head, { width = M.BAR_WIDTH,
        height = M.BAR_HEIGHT, color = "accent", point = { "RIGHT", head, "RIGHT", 0, 0 } })
        or nil
    summary.skill = UI.Label(head, { font = "num", color = "text.hi", justify = "RIGHT",
        point = { "RIGHT", head, "RIGHT", -(M.BAR_WIDTH + M.MD), 0 } })
    -- The skill the route ends at, where "/ cap" stood: typed, or stepped to the next
    -- multiple of five.
    summary.target = callable(UI.Stepper) and UI.Stepper(head, {
        min = 1, max = 300, step = M.STEP, snap = true, fit = true, value = 300,
        width = M.STEPPER, height = M.HEAD,
        point = { "RIGHT", head, "RIGHT", -(M.BAR_WIDTH + M.MD), 0 },
        onChange = function(value) V.setTarget(value) end,
    }) or nil
    if summary.target ~= nil then
        setShown(summary.target, false)
        hoverOn(summary.target.box, nil, function()
            return { "text", label("CRAFT_LEVEL_TARGET_HINT", "The skill the route ends at."), false }
        end)
    end
    summary.trained = UI.Label(head, { font = "small", color = "text.low", justify = "RIGHT",
        point = { "RIGHT", head, "RIGHT", -(M.BAR_WIDTH + 2 * M.MD + 60), 0 } })

    -- The figures: two columns where they fit, one otherwise (V.mode).
    local figures = UI.Frame(sh, { height = 3 * M.LINE + 2 * M.GAP })
    summary.figures = figures
    summary.left = UI.Frame(figures, { height = 3 * M.LINE + 2 * M.GAP,
        point = { "TOPLEFT", figures, "TOPLEFT", 0, 0 } })
    summary.right = UI.Frame(figures, { height = 3 * M.LINE + 2 * M.GAP,
        point = { { "TOPLEFT", figures, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", figures, "TOPRIGHT", 0, 0 } } })
    summary.rows = {
        expected = figureRow(kit, summary.left, summary.left, "expected"),
        ninety = figureRow(kit, summary.left, summary.left, "ninety"),
        -- To buy moves to the left column on the compact card, so it hangs on the frame
        -- both columns share.
        buy = figureRow(kit, summary.right, summary.figures, "buy"),
        feeNote = figureRow(kit, summary.right, summary.right, "feeNote"),
        stock = figureRow(kit, summary.right, summary.right, "stock"),
        back = figureRow(kit, summary.right, summary.right, "back"),
    }
    summary.stamp = UI.Label(summary.left, { font = "small", color = "text.low",
        point = { { "LEFT", summary.left, "TOPLEFT", 0, -(2 * M.PITCH + M.LINE / 2) },
            { "RIGHT", summary.left, "TOPRIGHT", 0, -(2 * M.PITCH + M.LINE / 2) } } })
    function figures:ContentHeight() return V.figuresHeight or 0 end
    stack:Add(figures, { measure = true })

    -- A slow tally under the totals, behind the warn mark; a calm one is on the hover.
    local foot = UI.Frame(sh)
    summary.foot = foot
    foot.mark = callable(UI.Badge) and UI.Badge(foot, { width = M.MARK,
        point = { "TOPLEFT", foot, "TOPLEFT", 0, -1 } }) or nil
    setShown(foot.mark, false)
    foot.text = UI.TextBlock(foot, { font = "small", color = "text.mid", maxLines = 2,
        point = { { "TOPLEFT", foot, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", foot, "TOPRIGHT", 0, 0 } } })
    function foot:SetTextWidth(width)
        local inset = V.footInset or 0
        if foot.text ~= nil then foot.text:SetTextWidth((tonumber(width) or 0) - inset) end
        return true
    end
    function foot:ContentHeight()
        return foot.text ~= nil and foot.text:ContentHeight() or 0
    end
    stack:Add(foot, { measure = true })

    -- The compact card's breakdown, why the headline is not the steps' sum, and the tally,
    -- on its hover.
    call(summary, "SetMouseMotionEnabled", true)
    hoverOn(summary, function()
        local costs = V.figuresOn and (V.mode == "compact" or V.cardNote ~= nil)
        return costs and label("CRAFT_LEVEL_TOTALS_HOVER", "Where the cost goes") or nil
    end, function()
        local lines = {}
        local costs = V.figuresOn and (V.mode == "compact" and V.cardHover or V.cardNote) or nil
        for _, part in ipairs({ costs or {}, V.cardTally or {}, V.cardWait or {} }) do
            for index = 1, #part do lines[#lines + 1] = part[index] end
        end
        return lines
    end)

    function summary:ContentHeight()
        V.layoutSummary(pane)
        local height = self.stack:Reflow()
        V.fitListFloor(pane, height)
        return height
    end
    return summary
end

local function buildNotice(host)
    local notice = UI.Frame(host, { height = M.NOTICE })
    if notice == nil then return nil end
    notice.mark = callable(UI.Badge) and UI.Badge(notice, { width = M.MARK,
        point = { "LEFT", notice, "LEFT", 0, 0 } }) or nil
    notice.switch = UI.Button(notice, { kind = "secondary", size = "sm", fit = true,
        key = "CRAFT_LEVEL_SWITCH", fallback = "Switch",
        point = { "RIGHT", notice, "RIGHT", 0, 0 },
        onClick = function() V.takeOffer() end })
    if notice.switch ~= nil then
        notice.switch._hintFn = function()
            return label("CRAFT_LEVEL_SWITCH_HINT",
                "Takes that route; your queue and lists stay as they are.")
        end
    end
    notice.text = UI.TextBlock(notice, { font = "small", color = "text.mid", maxLines = 1,
        point = { { "LEFT", notice, "LEFT", M.MARK + 4, 0 },
            { "RIGHT", notice, "RIGHT", -(64 + M.MD), 0 } } })
    call(notice, "SetMouseMotionEnabled", true)
    hoverOn(notice, nil, function() return V.noticeHover end)
    setShown(notice, false)
    return notice
end

local function buildDetail(kit, pane, host)
    local panel = UI.Panel(host, {})
    if panel == nil then return nil end
    kit.pinAcross(panel, host, M.HEAD + 2 * M.PAD)
    panel.stack = UI.Stack(panel, { padding = M.PAD, gap = M.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } } })
    local stack = panel.stack
    if stack == nil then return nil end
    local dh = stack:Host()
    -- As tall as the materials' head, so the panel's title stands still when a step is
    -- picked or let go.
    local head = UI.Frame(dh, { height = M.HEAD })
    panel.head = head
    panel.meta = UI.Label(head, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { "RIGHT", head, "RIGHT", 0, 0 } })
    panel.title = UI.Label(head, { font = "head", color = "text.head",
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", head, "RIGHT", 0, 0 } } })
    panel.hover, panel.icon = V.headArt(kit, head, panel.title)
    panel.all = UI.Button(head, { kind = "ghost", height = M.HEAD, fit = true,
        key = "CRAFT_LEVEL_ALL_MATERIALS", fallback = "All materials",
        point = { "RIGHT", head, "RIGHT", 0, 0 }, onClick = function() V.allMaterials() end })
    setShown(panel.all, false)
    stack:Add(head, { height = M.HEAD })
    panel.lineRows = {}
    for index = 1, M.DETAIL_LINES do
        local row = figureRow(kit, panel, dh, "line" .. index)
        -- A line that names one item answers over its name with that item's tooltip.
        row.hover = callable(UI.ItemHover) and UI.ItemHover(row.line, { height = M.LINE,
            point = { { "LEFT", row.name, "LEFT", 0, 0 }, { "RIGHT", row.name, "RIGHT", 0, 0 } } })
            or nil
        panel["line" .. index .. "Hover"] = row.hover
        panel.lineRows[index] = row
        stack:Add(row.line, { height = M.LINE })
    end
    panel.where = V.buildWhere(kit, dh)
    function panel:ContentHeight()
        V.layDetailHead(self)
        V.fitWhere(self.where)
        local cap = V.detailCap(pane)
        for index = 1, #self.lineRows do
            local row = self.lineRows[index]
            setShown(row.line, row.shown == true and index <= cap)
        end
        local height = self.stack:Reflow()
        -- Beside a route with materials the panel keeps at least their height, so the steps
        -- above stand still when a step is picked or let go.
        if (V.matCount or 0) > 0 and height > 0 then
            local rows = V.matCap(pane, 0)
            local mats = 2 * M.PAD + M.HEAD + (rows > 0 and (M.LIST_GAP + M.HEADER + rows * M.ROW) or 0)
            if mats > height then height = mats end
        end
        return height
    end
    return panel
end

-- A head's item, its art and its title, answers a hover with the item's tooltip up to the
-- title's right edge, so the presses beyond it keep their own. The art is the hover's child.
function V.headArt(kit, head, title)
    local hover = callable(UI.ItemHover) and UI.ItemHover(head, { height = M.HEAD,
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", title, "RIGHT", 0, 0 } } }) or nil
    local icon = callable(UI.ItemCell) and UI.ItemCell(hover or head, { size = kit.PANE.HEAD_ICON,
        width = kit.PANE.HEAD_ICON, showName = false, mouse = false,
        point = { "LEFT", head, "LEFT", 0, 0 } }) or nil
    setShown(icon, false)
    return hover, icon
end

-- The route's materials: a head naming what the switch prices (every material, or the one
-- selected) with the switch at its right, over the list.
V.MAT_EMPTY = { titleResolver = function() return nil end }

function V.buildMaterials(kit, pane, host)
    local panel = UI.Panel(host, {})
    if panel == nil then return nil end
    kit.pinAcross(panel, host, M.HEAD + 2 * M.PAD)
    panel.stack = UI.Stack(panel, { padding = M.PAD, gap = M.GAP,
        point = { { "TOPLEFT", panel, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0 } } })
    local stack = panel.stack
    if stack == nil then return nil end
    local mh = stack:Host()
    local head = UI.Frame(mh, { height = M.HEAD })
    panel.head = head
    panel.title = UI.Label(head, { font = "head", color = "text.head",
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", head, "RIGHT", 0, 0 } } })
    panel.hover, panel.icon = V.headArt(kit, head, panel.title)
    panel.chips = callable(UI.ChipGroup) and UI.ChipGroup(head, {
        height = M.HEAD, selected = "market", point = { "RIGHT", head, "RIGHT", 0, 0 },
        chips = {
            { id = "market", text = function() return label("MARKET_COL_MARKET", "Market value") end },
            { id = "buyout", text = function() return label("MARKET_COL_BUYOUT", "Min buyout") end },
        },
        onSelect = function(id) V.chooseBasis(id) end,
    }) or nil
    if panel.chips ~= nil then
        -- A greyed chip says why in the page's own words, which carry a name.
        for _, id in ipairs(V.CHIP_IDS) do
            local chip = panel.chips:Chip(id)
            if chip ~= nil then
                local reasonOf = chip.Reason
                function chip:Reason()
                    if self._levelWhy ~= nil then return self._levelWhy end
                    return reasonOf(self)
                end
                chip._hintFn = function() return V.chipHint end
            end
        end
        setShown(panel.chips, false)
    end
    stack:Add(head, { height = M.HEAD })
    panel.list = UI.List(mh, {
        sectionId = kit.sectionId, emptyState = V.MAT_EMPTY, selectionMode = "single",
        onSelectionChanged = function(list) V.pickMaterial(list) end, headerOpensUp = false,
    })
    V.matListSpec = { height = 0, gap = M.LIST_GAP }
    if panel.list ~= nil then stack:Add(panel.list, V.matListSpec) end
    function panel:ContentHeight()
        local rows = V.matCap(pane)
        V.matListSpec.height = rows > 0 and (M.HEADER + rows * M.ROW) or 0
        setShown(self.list, rows > 0)
        return self.stack:Reflow()
    end
    setShown(panel, false)
    return panel
end

local function buildBar(kit, pane, host)
    local bar = UI.ActionBar(host, {})
    if bar == nil then return nil end
    bar.queue = UI.Button(bar.slots.secondary, { kind = "secondary",
        key = "CRAFT_LEVEL_QUEUE", fallback = "Queue next step",
        onClick = function() V.queueNext() end })
    bar.shop = UI.Button(bar.slots.tertiary, { kind = "secondary",
        key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
        onClick = function() V.shopMissing() end })
    -- A greyed press says why in the route's own words, which carry a name or a count.
    for _, press in ipairs({ bar.queue, bar.shop }) do
        local reasonOf = press.Reason
        function press:Reason()
            if self._levelWhy ~= nil then return self._levelWhy end
            return reasonOf(self)
        end
    end
    if bar.queue ~= nil then
        call(bar.queue, "SetWidth", bar.queue:FitWidth())
        bar.queue._hintFn = function() return V.queueHint end
        bar:SetSecondary(bar.queue)
    end
    if bar.shop ~= nil then
        call(bar.shop, "SetWidth", bar.shop:FitWidth())
        bar.shop._hintFn = function() return V.shopHint end
        bar:SetTertiary({ bar.shop })
    end
    bar.note = bar.contextNote
    pane:Add(bar, { measure = true, pin = "bottom" })
    kit.followBar(bar, pane)
    setShown(bar, false)
    return bar
end

-- The list's own state: its title and sentence, read through resolvers each paint.
local EMPTY = {
    titleResolver = function() return V.emptyTitle end,
    becauseResolver = function() return V.emptyBecause end,
}

-- A first solve's state in the list: its title and the work done against the cap, the bar
-- moved in place each paint and the view set again only when its sentence changes (a
-- fight pausing it, or its end).
local WORKING = {
    titleResolver = function() return V.emptyTitle end,
    becauseResolver = function() return V.emptyBecause end,
    progress = {},
}

function V.paintWorking(list, vm, state)
    if state ~= "solving" then
        if V.working ~= nil then
            V.working = nil
            if callable(list.SetState) then pcall(list.SetState, list, nil) end
        end
        return
    end
    local solving = type(vm) == "table" and type(vm.solving) == "table" and vm.solving or {}
    WORKING.progress.done, WORKING.progress.total = whole(solving.done), whole(solving.total)
    -- "" for no sentence, so the first paint still sets the state.
    local said = V.emptyBecause or ""
    if V.working ~= said then
        V.working = said
        if callable(list.SetState) then pcall(list.SetState, list, "working", WORKING) end
        return
    end
    local view = list.stateView
    if type(view) == "table" and callable(view.SetProgress) then
        pcall(view.SetProgress, view, WORKING.progress.done, WORKING.progress.total)
    end
end

local function pick(list)
    if V.mirroring then return end
    local ordinal
    if type(list) == "table" and callable(list.Selection) then
        local ok, ids = pcall(list.Selection, list)
        if ok and type(ids) == "table" then ordinal = ids[1] end
    end
    local provider = V.provider
    local row = ordinal ~= nil and provider ~= nil and provider:RowAtOrdinal(ordinal) or nil
    -- A click on the selected step lets it go: the route's materials come back.
    if (row ~= nil and row.key ~= V.selected) or (row == nil and V.selected ~= nil) then
        V.selected, V.matSelected, V.auto = row and row.key or nil, nil, nil
        V.said = nil
        if row == nil then V.holdWhere(nil, nil) end
        BBB:RefreshLevelingSection()
    end
end

local function build(pane, kit)
    V.kit, V.pane = kit, pane
    local host = pane:Host()
    pane.summary = buildSummary(kit, pane, host)
    if pane.summary ~= nil then pane:Add(pane.summary, { measure = true }) end
    pane.notice = buildNotice(host)
    if pane.notice ~= nil then pane:Add(pane.notice, { height = M.NOTICE }) end
    pane.list = UI.List(host, {
        sectionId = kit.sectionId, emptyState = EMPTY, stateFill = true,
        selectionMode = "single", onSelectionChanged = pick, headerOpensUp = false,
    })
    V.listSpec = { fill = true, min = M.HEADER + M.ROOMY_ROWS * M.ROW }
    if pane.list ~= nil then pane:Add(pane.list, V.listSpec) end
    pane.detail = buildDetail(kit, pane, host)
    if pane.detail ~= nil then pane:Add(pane.detail, { measure = true }) end
    pane.materials = V.buildMaterials(kit, pane, host)
    if pane.materials ~= nil then pane:Add(pane.materials, { measure = true }) end
    pane.bar = buildBar(kit, pane, host)
    V.provider = makeProvider()
    V.matProvider = V.makeMatProvider()
    V.probe = UI.Label(host, { hideOnRefusal = false })
    call(V.probe, "Hide")
    kit.holdPaneForm(pane, function()
        local summary, detail = pane.summary, pane.detail
        V.tight = kit.paneForm(pane.list, pane.bar, {
            summary and summary.rows or {}, detail and detail.lineRows or {},
        }) == true
    end)
    V.noteFn = function() return V.note end
    -- A text size changed under the page: one repaint lays the trip press and the words
    -- beside it in the new face. Held on V: the broadcast keeps its listeners weakly.
    if V.themeListener == nil and callable(UI.OnThemeChange) then
        V.themeListener = { OnThemeChanged = function(_, kind)
            if (kind == nil or kind == "scale") and V.shown then V.schedule() end
        end }
        pcall(UI.OnThemeChange, V.themeListener)
    end
    V.barContext = {}
    -- A solve runs its turns only while this section shows its profession on screen.
    ask("LevelingOnScreen", function()
        if V.shown and V.pane ~= nil and call(V.pane.list, "IsVisible") == true then return V.line end
        return nil
    end)
    if callable(BBB.LevelingWatch) then
        pcall(BBB.LevelingWatch, BBB, function()
            if V.shown and callable(kit.repaint) then kit.repaint() end
        end)
    end
    return true
end

-- ── Layout ──────────────────────────────────────────────────────────────────

local function paneHeight(pane)
    local h = pane ~= nil and call(pane, "Height") or nil
    return tonumber(h) or 0
end

local function barHeight(pane)
    local bar = pane and pane.bar
    if bar == nil or call(bar, "IsShown") ~= true then return 0 end
    local h = tonumber(call(bar, "Height")) or tonumber(call(bar, "GetHeight")) or 0
    if h <= 0 then h = M.BAR_ROOMY end
    return h
end

-- The card's form for this pane: two columns while they fit across and the pane is
-- tall enough to leave the list and the detail their floors; one tall column where
-- only the width fails; else compact (the head, the expected cost, To buy).
function V.chooseMode(pane, summary)
    local width = tonumber(call(pane, "Width")) or 0
    local inner = width - 2 * M.PAD
    local rows = summary.rows
    local leftNeed, rightNeed, moneyNeed = 0, 0, 0
    for _, key in ipairs({ "expected", "ninety", "buy", "stock", "back" }) do
        if key ~= "stock" or V.stockShown then
            local w = widthOf(rows[key].name)
            if (key == "expected" or key == "ninety") and w > leftNeed then leftNeed = w end
            if key ~= "expected" and key ~= "ninety" and w > rightNeed then rightNeed = w end
        end
    end
    local breakdown = 2 + (V.stockShown and 1 or 0) + (V.feeNoteShown and 1 or 0)
    if callable(UI.MoneyColumnWidth) then moneyNeed = UI.MoneyColumnWidth(V.tight) end
    local floor = V.kit and V.kit.PANE.NAME_WIDTH or 0
    -- Each column as the wide form lays it: the left at its own names (and the stamp under
    -- them), the right at the breakdown's.
    local left = math.max(math.ceil(leftNeed) + 4, floor) + M.NAME_GAP + moneyNeed
    left = math.max(left, math.ceil(widthOf(summary.stamp)))
    local right = math.ceil(rightNeed) + 4 + M.NAME_GAP + moneyNeed
    if V.feeNoteShown then right = math.max(right, math.ceil(widthOf(rows.feeNote.name))) end
    local twoFit = inner <= 0 or left + M.COLUMN_GAP + right <= inner
    local height = paneHeight(pane)
    if height <= 0 then return twoFit and "two" or "tall" end
    local notice = (pane.notice ~= nil and call(pane.notice, "IsShown") == true) and M.NOTICE or 0
    local gaps = (notice > 0 and 4 or 3) * M.MD
    local avail = height - barHeight(pane) - notice - gaps
    local foot = V.footHeight or 0
    local footCost = foot > 0 and (foot + M.GAP) or 0
    local detailFloor = V.lowerFloor()
    local roomy = M.HEADER + M.ROOMY_ROWS * M.ROW
    local twoLines = math.max(3, breakdown)
    local twoHeight = 2 * M.PAD + M.HEAD + M.GAP + twoLines * M.LINE
        + (twoLines - 1) * M.GAP + footCost
    local tallLines = 2 + breakdown
    local tallHeight = 2 * M.PAD + M.HEAD + M.GAP + tallLines * M.LINE
        + (tallLines - 1) * M.GAP + footCost
    if twoFit and twoHeight + detailFloor + roomy <= avail then return "two" end
    if not twoFit and tallHeight + detailFloor + roomy <= avail then return "tall" end
    return "compact"
end

-- Place the card's figure lines for its form, and the head's parts by what fits.
function V.layoutSummary(pane)
    local summary = pane and pane.summary
    if summary == nil then return end
    local rows = summary.rows
    local figures = V.figuresOn
    summary.stamp:SetUntrusted(V.stampText)
    local mode = figures and V.chooseMode(pane, summary) or V.mode
    V.mode = mode
    local left, right = summary.left, summary.right
    local place = function(row, host, slot, shown)
        row.shown = shown
        if row.slot ~= slot or row.host ~= host then
            row.slot, row.host = slot, host
            call(row.line, "ClearAllPoints")
            call(row.line, "SetPoint", "TOPLEFT", host, "TOPLEFT", 0, -(slot - 1) * M.PITCH)
            call(row.line, "SetPoint", "TOPRIGHT", host, "TOPRIGHT", 0, -(slot - 1) * M.PITCH)
        end
        setShown(row.line, shown)
    end
    local compact = mode == "compact"
    local ninety = V.ninetyShown == true
    place(rows.expected, left, 1, figures)
    -- The compact card keeps the outlay: To buy takes the second line, nine runs in ten
    -- goes to its hover.
    place(rows.ninety, left, 2, figures and not compact and ninety)
    local rightShown = figures and not compact
    -- The breakdown in the order it adds up; the bags' line only where stock is used.
    local rightRows = compact and {} or { rows.buy }
    if V.feeNoteShown and not compact then rightRows[#rightRows + 1] = rows.feeNote end
    if V.stockShown and not compact then rightRows[#rightRows + 1] = rows.stock end
    if not compact then rightRows[#rightRows + 1] = rows.back end
    for slot, row in ipairs(rightRows) do place(row, right, slot, rightShown) end
    if not V.stockShown or compact then place(rows.stock, right, 4, false) end
    if not V.feeNoteShown or compact then place(rows.feeNote, right, 4, false) end
    if compact then
        place(rows.buy, left, 2, figures)
        place(rows.back, right, 4, false)
    end
    local breakdown = math.max(1, #rightRows)
    call(right, "SetHeight", breakdown * M.LINE + (breakdown - 1) * M.GAP)
    setShown(right, rightShown)
    local leftRows = compact and { rows.expected, rows.buy }
        or (ninety and { rows.expected, rows.ninety } or { rows.expected })
    local height = 0
    -- One money column for the card, the measured worst case the list's Cost column
    -- holds, so a figure keeps its coins whatever their drawn size.
    local money = callable(UI.MoneyColumnWidth) and UI.MoneyColumnWidth(V.tight) or 104
    -- At least the detail's own name floor, so the detail's figure lines end on this
    -- column's edge unless one of their names is longer still.
    local name = math.max(measureRows(leftRows), V.kit and V.kit.PANE.NAME_WIDTH or 0)
    if mode == "tall" then name = math.max(name, measureRows(rightRows)) end
    -- The stamp names the derived figures: its own line under the two in the wide form,
    -- Expected cost's source in the others while it fits there whole, else its own line.
    local stampAlone = mode == "two"
    summary.stamp:SetUntrusted(V.stampText)
    if figures and not stampAlone then
        local width = tonumber(call(summary.figures, "GetWidth")) or 0
        local room = width - name - 2 * M.NAME_GAP - money
        stampAlone = width > 0 and widthOf(summary.stamp) > room
    end
    if stampAlone then
        rows.expected.source:SetUntrusted(nil)
    else
        rows.expected.source:SetUntrusted(V.stampText)
        summary.stamp:SetUntrusted(nil)
    end
    setShown(summary.stamp, figures and stampAlone)
    local leftLines = #leftRows + (stampAlone and 1 or 0)
    if V.stampSlot ~= #leftRows then
        V.stampSlot = #leftRows
        local y = -(#leftRows * M.PITCH + M.LINE / 2)
        call(summary.stamp, "ClearAllPoints")
        call(summary.stamp, "SetPoint", "LEFT", left, "TOPLEFT", 0, y)
        call(summary.stamp, "SetPoint", "RIGHT", left, "TOPRIGHT", 0, y)
    end
    if figures then
        if mode == "two" then
            -- The left column as wide as its names and figures; the right takes the rest,
            -- so One-off costs keeps the room its note needs.
            local column = name + M.NAME_GAP + money
            call(left, "ClearAllPoints")
            call(left, "SetPoint", "TOPLEFT", summary.figures, "TOPLEFT", 0, 0)
            call(left, "SetWidth", column)
            call(right, "ClearAllPoints")
            call(right, "SetPoint", "TOPLEFT", summary.figures, "TOPLEFT", column + M.COLUMN_GAP, 0)
            call(right, "SetPoint", "TOPRIGHT", summary.figures, "TOPRIGHT", 0, 0)
            local lines = math.max(leftLines, breakdown)
            height = lines * M.LINE + (lines - 1) * M.GAP
            layRows(leftRows, name, money)
            layRows(rightRows, measureRows(rightRows), money)
        else
            call(left, "ClearAllPoints")
            call(left, "SetPoint", "TOPLEFT", summary.figures, "TOPLEFT", 0, 0)
            call(left, "SetPoint", "TOPRIGHT", summary.figures, "TOPRIGHT", 0, 0)
            local lines = leftLines
            if mode == "tall" then
                local top = -leftLines * M.PITCH
                call(right, "ClearAllPoints")
                call(right, "SetPoint", "TOPLEFT", summary.figures, "TOPLEFT", 0, top)
                call(right, "SetPoint", "TOPRIGHT", summary.figures, "TOPRIGHT", 0, top)
                lines = leftLines + breakdown
                layRows(rightRows, name, money)
            end
            height = lines * M.LINE + (lines - 1) * M.GAP
            layRows(leftRows, name, money)
        end
    end
    V.figuresHeight = height
    -- The detail's money column ends where the card's left one does.
    V.cardName, V.cardMoney = figures and name or nil, money
    V.layDetail()
    call(summary.figures, "SetHeight", height > 0 and height or 1)
    setShown(summary.figures, height > 0)
    local foot = summary.foot
    local footShown = V.footText ~= nil
    if foot ~= nil and foot.text ~= nil then
        foot.text:SetUntrusted(footShown and V.footText or nil)
        if foot.mark ~= nil then
            setShown(foot.mark, footShown and V.footSlow == true)
            V.footInset = (footShown and V.footSlow) and (M.MARK + 4) or 0
            call(foot.text, "ClearAllPoints")
            call(foot.text, "SetPoint", "TOPLEFT", foot, "TOPLEFT", V.footInset, 0)
            call(foot.text, "SetPoint", "TOPRIGHT", foot, "TOPRIGHT", 0, 0)
            paintInk(foot.text.text, V.footSlow and "warn" or "text.mid")
        end
        setShown(foot, footShown)
        V.footHeight = footShown and foot.text:ContentHeight() or 0
    end
    V.layoutHead(summary)
end

-- The head's parts from the right edge: the bar, the target, the skill, the rank's
-- ceiling. As the width shrinks the ceiling goes first, then the bar; the skill and its
-- target stay, and the chooser keeps 120 and cuts its word with a hover.
function V.layoutHead(summary)
    local head = summary.head
    local width = tonumber(call(head, "GetWidth")) or 0
    local chooser = summary.chooser
    local useChooser = V.chooserShown == true and chooser ~= nil
    local left = useChooser and (V.chooserWidth or M.CHOOSER_MIN)
        or (math.ceil(widthOf(summary.name)) + 4)
    local skillW = math.ceil(widthOf(summary.skill)) + 2
    -- The stepper's own width: it widens where the client's face needs more for the cap.
    local stepW = 0
    if V.targetShown then
        local w = tonumber(call(summary.target, "GetWidth")) or 0
        stepW = (w > 0 and w or M.STEPPER) + M.STEP_GAP
    end
    local trainedW = V.trainedText ~= nil and (math.ceil(widthOf(summary.trained)) + 2) or 0
    local barShown, trainedShown = summary.bar ~= nil and V.barShown == true, trainedW > 0
    local function need()
        return left + M.MD + skillW + stepW + (barShown and (M.MD + M.BAR_WIDTH) or 0)
            + (trainedShown and (M.MD + trainedW) or 0)
    end
    if width > 0 and need() > width then trainedShown = false end
    if width > 0 and need() > width then barShown = false end
    if width > 0 and useChooser then
        local room = width - (need() - left)
        local w = math.max(M.CHOOSER_MIN, math.min(left, room))
        call(chooser, "SetWidth", w)
    end
    setShown(summary.bar, barShown)
    setShown(summary.trained, trainedShown)
    local right = barShown and (M.BAR_WIDTH + M.MD) or 0
    if summary.target ~= nil then
        call(summary.target, "ClearAllPoints")
        call(summary.target, "SetPoint", "RIGHT", head, "RIGHT", -right, 0)
    end
    right = right + stepW
    call(summary.skill, "ClearAllPoints")
    call(summary.skill, "SetPoint", "RIGHT", head, "RIGHT", -right, 0)
    call(summary.skill, "SetWidth", skillW)
    call(summary.trained, "ClearAllPoints")
    call(summary.trained, "SetPoint", "RIGHT", head, "RIGHT", -(right + skillW + M.MD), 0)
    call(summary.trained, "SetWidth", trainedW > 0 and trainedW or 1)
    if not useChooser then
        local room = width - (need() - left) - M.MD
        call(summary.name, "SetWidth", math.max(1, width > 0 and math.min(left, room) or left))
    end
end

-- The list's floor: the header and five rows beside a roomy card, three beside a compact
-- one. Where the card, the notice and the bar leave less, the detail gives way first: to
-- its head and two lines, then its head alone, then all of it (the smallest window at a
-- larger text scale or in a longer language, where the bar takes two rows). Only past
-- that does the list go below its floor, down to the header and one row, so nothing is
-- pushed past the pane's foot.
function V.fitListFloor(pane, summaryHeight)
    if V.listSpec == nil then return end
    local floor = M.HEADER + (V.mode == "compact" and M.SHORT_ROWS or M.ROOMY_ROWS) * M.ROW
    local height = paneHeight(pane)
    local wanted = V.detailWanted == true
    local mats = V.materialsWanted == true
    V.detailRoom = 2
    V.matRoom = math.min(M.MAT_LEAST, V.matCount or 0)
    if height > 0 then
        local notice = (pane.notice ~= nil and call(pane.notice, "IsShown") == true)
            and M.NOTICE or 0
        local summary = tonumber(summaryHeight) or 0
        local others = 1 + (notice > 0 and 1 or 0) + (barHeight(pane) > 0 and 1 or 0)
            + (summary > 0 and 1 or 0)
        local room = height - summary - notice - barHeight(pane) - (others - 1) * M.MD
        local head = M.MD + 2 * M.PAD + M.HEAD
        if wanted then
            if room - head - 2 * M.PITCH >= floor then
                room = room - head - 2 * M.PITCH
            elseif room - head >= floor then
                V.detailRoom, room = 0, room - head
            else
                V.detailRoom = -1
            end
        elseif mats then
            -- The materials give way the same: to one row, then their head and switch alone.
            local body = M.LIST_GAP + M.HEADER
            if room - head - body - V.matRoom * M.ROW >= floor then
                room = room - head - body - V.matRoom * M.ROW
            elseif room - head - body - M.ROW >= floor then
                V.matRoom, room = 1, room - head - body - M.ROW
            elseif room - head >= floor then
                V.matRoom, room = 0, room - head
            else
                V.matRoom = -1
            end
        end
        if room < floor then floor = math.max(M.HEADER + M.ROW, math.floor(room)) end
    end
    V.listSpec.min = floor
    if pane.detail ~= nil then setShown(pane.detail, wanted and V.detailRoom >= 0) end
    if pane.materials ~= nil then setShown(pane.materials, mats and V.matRoom >= 0) end
end

-- The lower panel's least: the route's materials (their head, the list's header and three
-- rows) wherever the route has any, so the card keeps its form when a step is picked or
-- let go; else a step's head and two lines.
function V.lowerFloor()
    local rows = V.matCount or 0
    if rows > 0 then
        return 2 * M.PAD + M.HEAD + M.LIST_GAP + M.HEADER + math.min(M.MAT_LEAST, rows) * M.ROW
    end
    return 2 * M.PAD + M.HEAD + 2 * M.PITCH
end

-- How many material rows the pane leaves room for: never under what the list's floor left
-- them (or `least`), never more than eight or than the route has, and three beside a
-- compact card.
function V.matCap(pane, least)
    local cap = math.min(V.matCount or 0, M.MAT_ROWS)
    local height = paneHeight(pane)
    if height <= 0 then return cap end
    local summary = 0
    if pane.summary ~= nil and call(pane.summary, "IsShown") == true then
        summary = tonumber(pane.summary.stack and pane.summary.stack:ContentHeight()) or 0
    end
    local notice = (pane.notice ~= nil and call(pane.notice, "IsShown") == true) and M.NOTICE or 0
    local floor = tonumber(V.listSpec and V.listSpec.min) or (M.HEADER + M.SHORT_ROWS * M.ROW)
    local gaps = (notice > 0 and 4 or 3) * M.MD
    local room = math.floor((height - summary - notice - barHeight(pane) - floor - gaps
        - (2 * M.PAD + M.HEAD + M.LIST_GAP + M.HEADER)) / M.ROW)
    least = least or V.matRoom or 0
    if room < least then room = least end
    if V.mode == "compact" and room > M.MAT_LEAST then room = M.MAT_LEAST end
    if room < cap then cap = room end
    return cap > 0 and cap or 0
end

-- How many detail lines the pane leaves room for: never under what the list's floor left
-- it (two, or none where the detail gave way to its head), never more than it has; the
-- list keeps its floor and the card, the notice and the bar their heights.
function V.detailCap(pane)
    local lines = V.detailLines or 0
    local height = paneHeight(pane)
    if height <= 0 then return lines end
    local summary = 0
    if pane.summary ~= nil and call(pane.summary, "IsShown") == true then
        summary = tonumber(pane.summary.stack and pane.summary.stack:ContentHeight()) or 0
    end
    local notice = (pane.notice ~= nil and call(pane.notice, "IsShown") == true) and M.NOTICE or 0
    local floor = tonumber(V.listSpec and V.listSpec.min) or (M.HEADER + M.SHORT_ROWS * M.ROW)
    local gaps = (notice > 0 and 4 or 3) * M.MD
    local cap = math.floor((height - summary - notice - barHeight(pane) - floor - gaps
        - (2 * M.PAD + M.HEAD)) / M.PITCH)
    local least = V.detailRoom == 0 and 0 or 2
    if cap < least then cap = least end
    -- Beside a compact card the detail keeps two lines; the rest goes to the steps.
    if V.mode == "compact" and cap > 2 then cap = 2 end
    -- Beside a route with materials the panel keeps their height anyway (ContentHeight),
    -- so the lines that height holds cost the steps nothing.
    if (V.matCount or 0) > 0 and V.detailRoom ~= 0 and not V.detailCut then
        local rows = V.matCap(pane, 0)
        local held = rows > 0 and math.floor((M.LIST_GAP + M.HEADER + rows * M.ROW) / M.PITCH) or 0
        if held > cap then cap = held end
    end
    if cap > lines then cap = lines end
    return cap
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- The bar's context: the total to buy and the sentence after it. A total taken away
-- leaves no figure behind in the bar's own region.
function V.setContext(bar, total, note)
    if bar == nil or not callable(bar.SetContext) then return end
    local ctx = V.barContext
    V.note = note
    ctx.total = total
    ctx.noteResolver = note ~= nil and V.noteFn or nil
    bar:SetContext(ctx)
    if total == nil and bar.contextTotal ~= nil then call(bar.contextTotal, "SetUntrusted", nil) end
end

local function clearRow(row)
    if row == nil then return end
    if row.hover ~= nil then row.hover:SetItem(nil) end
    if row.name then row.name:SetUntrusted(nil) end
    if row.value then row.value:SetUntrusted(nil) end
    if row.source then row.source:SetUntrusted(nil) end
    row.shown, row.spans = false, nil
    setShown(row.line, false)
end

-- Every region that can hold a figure, emptied: the card, the detail, the bar and the
-- list's rows. The route stays the model's.
local function clearFigures()
    local pane = V.pane
    if pane == nil then return end
    local summary = pane.summary
    if summary ~= nil then
        for _, row in pairs(summary.rows) do clearRow(row) end
        summary.stamp:SetUntrusted(nil)
    end
    local detail = pane.detail
    if detail ~= nil then
        for _, row in ipairs(detail.lineRows) do clearRow(row) end
        detail.title:SetUntrusted(nil)
        detail.meta:SetUntrusted(nil)
        V.headItem(detail, nil)
        V.placeWhere(detail, nil)
    end
    if pane.notice ~= nil and pane.notice.text ~= nil then pane.notice.text:Clear() end
    V.setContext(pane.bar, nil, nil)
    if V.provider ~= nil and pane.list ~= nil and V.filled ~= false then
        fillProvider(V.provider, nil)
        V.filled, V.filledFigures = false, nil
        call(pane.list, "SetProvider", V.provider)
    end
    V.matFill(nil)
    if pane.materials ~= nil then
        pane.materials.title:SetUntrusted(nil)
        V.layMatHead(pane.materials, nil)
        setShown(pane.materials, false)
    end
    V.vm = nil
    V.drawn = false
end

local function leave()
    V.selected, V.matSelected, V.said, V.reveal = nil, nil, nil, true
    -- The selection goes, and the trainer's place with it: selecting the step again asks.
    V.holdWhere(nil, nil)
    local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
    if chooser ~= nil then call(chooser, "Close") end
    clearFigures()
    V.shown = false
end

-- What the skill bar is asked to fill. The kit's fill never draws narrower than the bar
-- is tall, and its capsule's two caps then meet with no middle between them; any skill
-- above zero is asked for at least the share that leaves the middle two units.
function V.barDone(skill, cap)
    local done, total = whole(skill), whole(cap)
    if done <= 0 or total <= 0 or done >= total then return done end
    local least = total * (M.BAR_HEIGHT + 2) / M.BAR_WIDTH
    if done < least then return math.min(total, least) end
    return done
end

function V.typing(stepper)
    local box = type(stepper) == "table" and stepper.box or nil
    if type(box) ~= "table" then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused and true or false
end

local function paintHead(vm, profs)
    local summary = V.pane.summary
    local many = type(profs) == "table" and #profs >= 2
    V.chooserShown = many and summary.chooser ~= nil
    if V.chooserShown then
        local signature = {}
        for index, prof in ipairs(profs) do
            signature[index] = tostring(prof.line) .. "=" .. tostring(prof.name)
        end
        signature = table.concat(signature, "\n")
        if V.chooserSignature ~= signature then
            V.chooserSignature = signature
            local items, widest = {}, 0
            for _, prof in ipairs(profs) do
                local name = safe(prof.name, M.NAME_BYTES) or ""
                items[#items + 1] = { id = prof.line, untrusted = name }
                V.probe:SetUntrusted(name)
                local w = widthOf(V.probe)
                if w > widest then widest = w end
            end
            V.probe:Clear()
            summary.chooser:SetItems(items, vm.line)
            V.chooserWidth = math.min(M.CHOOSER_MAX,
                math.max(M.CHOOSER_MIN, math.ceil(widest) + 2 * M.MD + 20))
        end
        summary.chooser:Select(vm.line, true)
        setShown(summary.name, false)
    else
        summary.name:SetUntrusted(W.profession(vm))
        setShown(summary.name, true)
        if summary.chooser ~= nil then call(summary.chooser, "Close") end
    end
    setShown(summary.chooser, V.chooserShown)
    -- The target's stepper runs from the next point to the cap; at the cap there is none.
    local skill, cap = whole(vm.skill), whole(vm.cap)
    local target = whole(tonumber(vm.target) or cap)
    local stepper = summary.target
    V.targetShown = stepper ~= nil and skill < cap
    if V.targetShown then
        summary.skill:SetUntrusted(BBB.FormatLabel("CRAFT_LEVEL_SKILL_TO", "%s /", count(skill)))
        -- Never under the player's own cursor: a box being typed in keeps its text and
        -- commits it when it lets go (UI.Stepper).
        if not V.typing(stepper) then
            V.painting = true
            pcall(stepper.SetRange, stepper, skill + 1, cap)
            pcall(stepper.SetValue, stepper, target, true)
            V.painting = nil
        end
    else
        summary.skill:SetUntrusted(BBB.FormatLabel("CRAFT_LEVEL_SKILL", "%s / %s", count(skill),
            count(cap)))
    end
    setShown(stepper, V.targetShown)
    local trained = (tonumber(vm.maxRank) or 0) < target
        and BBB.FormatLabel("CRAFT_LEVEL_TRAINED_TO", "trained to %d", whole(vm.maxRank)) or nil
    V.trainedText = trained
    summary.trained:SetUntrusted(trained)
    V.barShown = true
    if summary.bar ~= nil then summary.bar:SetProgress(V.barDone(skill, target), target) end
end

--- The player's own end for the profession on screen, stored per character; the end a
--- route has without one (the rank trained) stores nothing, so it follows the character
--- until a target is set.
function V.setTarget(value)
    local vm = V.vm
    if V.painting or vm == nil or vm.line == nil then return false end
    local n = whole(value)
    ask("LevelingSetTarget", vm.line, n ~= whole(vm.targetDefault or vm.cap) and n or nil)
    V.said, V.saidQueued = nil, nil
    V.schedule()
    return true
end

-- The card's figure lines and the tally, for this paint.
local function paintCard(vm)
    local summary = V.pane.summary
    local rows = summary.rows
    local totals = type(vm.totals) == "table" and vm.totals or nil
    local figures = vm.figures == true and vm.state == "route" and totals ~= nil
        and type(totals.net) == "number"
    V.figuresOn = figures
    V.stampText = nil
    V.cardHover, V.cardNote = nil, nil
    if figures then
        local kit = V.kit
        local stamp = vm.oldest ~= nil and callable(BBB.CraftOldestText)
            and BBB:CraftOldestText({ parts = { { figure = vm.oldest } } }, true) or nil
        V.stampText = stamp
        local function put(row, name, copper, source)
            if type(copper) ~= "number" then
                clearRow(row)
                return
            end
            kit.paintFigureLine(row, name, copper, source)
            signedValue(row.value, copper)
            row.shown, row.spans, row.copper = true, nil, copper
        end
        -- The model's one headline figure: the steps' sum, or the mean where held stock
        -- makes following the route dearer than the sum. It is net of vendoring what the
        -- route makes, and says so.
        local headline = type(totals.expected) == "number" and totals.expected or totals.net
        put(rows.expected, label("CRAFT_LEVEL_EXPECTED", "Expected cost after vendoring"), headline, nil)
        -- None where a run can use up an item only the bags hold: no line, not a zero.
        put(rows.ninety, label("CRAFT_LEVEL_NINETY", "Cost if unlucky"), totals.p90, nil)
        V.ninetyShown = type(totals.p90) == "number"
        -- Spend holds the bags' units at what using them gives up: To buy is the cash
        -- (materials still to buy and the one-off costs), From your bags the rest, and the
        -- vendor's pay comes off, so the three lines add up to the net.
        local stock = type(totals.stock) == "number" and totals.stock > 0 and totals.stock or nil
        local cash = type(totals.spend) == "number" and totals.spend - (stock or 0) or nil
        local fees = type(totals.fees) == "number" and totals.fees or 0
        V.stockShown = stock ~= nil
        local unseen = tonumber(vm.feesUnseen) or 0
        local unseenText = nil
        if unseen == 1 then
            unseenText = label("CRAFT_LEVEL_ONE_OFF_UNSEEN_ONE", "plus 1 trainer fee not known yet")
        elseif unseen > 1 then
            unseenText = BBB.FormatLabel("CRAFT_LEVEL_ONE_OFF_UNSEEN", "plus %d trainer fees not known yet",
                whole(unseen))
        end
        put(rows.buy, label("CRAFT_LEVEL_TO_BUY", "To buy"), cash and (cash + fees) or nil, nil)
        -- The fees To buy leaves out, on a line of their own under it: too long for a source.
        local feeNote = rows.feeNote
        V.feeNoteShown = unseenText ~= nil and cash ~= nil
        clearRow(feeNote)
        if V.feeNoteShown then
            feeNote.name:SetUntrusted(unseenText)
            paintInk(feeNote.name, "text.low")
            feeNote.shown, feeNote.spans = true, true
        end
        put(rows.stock, label("CRAFT_LEVEL_FROM_BAGS", "From your bags"), stock, nil)
        -- What a vendor pays, as the step's own line says it: unsigned.
        local back = type(totals.recoup) == "number" and totals.recoup or nil
        put(rows.back, label("CRAFT_LEVEL_BACK", "What a vendor pays for what you make"), back, nil)
        -- Where the cost goes, line by line: the outlay parted into materials and one-off
        -- costs, the bags, the vendor's pay.
        local hover = {}
        local function pair(name, copper)
            if type(copper) ~= "number" then return end
            hover[#hover + 1], hover[#hover + 2], hover[#hover + 3] = "pair", name,
                inlineMoney(copper) or false
        end
        pair(label("CRAFT_LEVEL_MATERIALS", "Materials to buy"), cash)
        pair(label("CRAFT_LEVEL_ONE_OFF", "One-off costs"), fees)
        if unseenText ~= nil then
            hover[#hover + 1], hover[#hover + 2], hover[#hover + 3] = "age", unseenText, false
        end
        if stock ~= nil then pair(label("CRAFT_LEVEL_FROM_BAGS", "From your bags"), stock) end
        if back ~= nil and back ~= 0 then
            pair(label("CRAFT_LEVEL_BACK", "What a vendor pays for what you make"), back)
        end
        -- The hover is the compact card's, which keeps nine runs in ten here.
        pair(label("CRAFT_LEVEL_NINETY", "Cost if unlucky"), totals.p90)
        if headline ~= totals.net then
            local note = { "pair", label("CRAFT_LEVEL_STEPS_SUM", "The steps add up to"),
                inlineMoney(totals.net) or false, "text",
                label("CRAFT_LEVEL_HELD_BINDS",
                    "Expected cost is higher because unlucky skill-ups can use up your"
                    .. " materials and make you buy more."),
                false }
            for index = 1, #note do hover[#hover + 1] = note[index] end
            V.cardNote = note
        end
        V.cardHover = hover
    else
        V.stockShown, V.feeNoteShown, V.ninetyShown = false, false, false
        for _, row in pairs(rows) do clearRow(row) end
    end
    -- The tally: this character's own crafts against what the odds expected. A slow one
    -- warns on the card; a calm one is only on its hover.
    local tally = vm.tally
    V.footText, V.footSlow, V.cardTally = nil, false, nil
    local tallied = vm.state == "route" or vm.state == "at_cap" or vm.state == "gap_only"
    if tallied and type(tally) == "table" and (tonumber(tally.crafts) or 0) > 0 then
        local crafts, points = W.nCrafts(tally.crafts), W.nPoints(tally.points)
        local expected = count(tally.expected)
        if tally.slow then
            V.footSlow = true
            V.footText = BBB.FormatLabel("CRAFT_LEVEL_TALLY_SLOW",
                "Points are coming slower than expected: %s gave %s, not %s.", crafts, points, expected)
        else
            V.cardTally = { "text", BBB.FormatLabel("CRAFT_LEVEL_TALLY", "So far: %s gave %s (%s expected).",
                crafts, points, expected), false }
        end
    end
    local wait = vm.state == "route" and W.trainerWait(vm) or nil
    V.cardWait = wait and { "text", wait, false } or nil
    if V.pane.summary.foot ~= nil and V.pane.summary.foot.mark ~= nil and V.footSlow then
        V.pane.summary.foot.mark:SetState("warn")
    end
end

-- The notice row: a cheaper route on offer, or the reason the held one was replaced.
local function paintNotice(vm)
    local notice = V.pane.notice
    if notice == nil then return end
    local said, state, offer = nil, nil, false
    V.noticeHover = nil
    local held = vm.notice
    if vm.state == "route" and type(held) == "table" then
        if held.kind == "offer" and vm.figures and type(held.saves) == "number" then
            -- Quicker by a minute at least names the time, whatever it saves; else cheaper.
            -- An offer that is neither says nothing.
            local casting = (tonumber(held.quicker) or 0) >= 60 and W.casting(held.quicker) or nil
            local saves = whole(held.saves)
            if casting ~= nil and saves > 0 then
                said = BBB.FormatLabel("CRAFT_LEVEL_OFFER_QUICKER_CHEAPER",
                    "A quicker route saves %s of crafting and %s.", casting, inlineMoney(saves) or "")
            elseif casting ~= nil and saves == 0 then
                said = BBB.FormatLabel("CRAFT_LEVEL_OFFER_QUICKER_SAME",
                    "A quicker route saves %s of crafting at the same cost.", casting)
            elseif casting ~= nil then
                said = BBB.FormatLabel("CRAFT_LEVEL_OFFER_QUICKER",
                    "A quicker route saves %s of crafting for %s more.", casting,
                    inlineMoney(-saves) or "")
            elseif saves > 0 and whole(held.changed) == 1 then
                said = BBB.FormatLabel("CRAFT_LEVEL_OFFER_ONE", "A cheaper route saves %s; 1 step changes.",
                    inlineMoney(saves) or "")
            elseif saves > 0 then
                said = BBB.FormatLabel("CRAFT_LEVEL_OFFER", "A cheaper route saves %s; %s steps change.",
                    inlineMoney(saves) or "", count(held.changed))
            end
            if said ~= nil then state, offer = "info", true end
            local hover = {}
            for index = 1, math.min(3, #(held.preview or {})) do
                local step = held.preview[index]
                hover[#hover + 1], hover[#hover + 2], hover[#hover + 3] = "text",
                    BBB.FormatLabel("CRAFT_LEVEL_OFFER_STEP", "%s: %s instead of %s",
                        W.span(step.from, step.to), safe(step.name, M.NAME_BYTES * 2) or "",
                        safe(step.was, M.NAME_BYTES * 2) or ""), false
            end
            if said ~= nil then V.noticeHover = hover end
        elseif held.kind == "replaced" then
            state = "warn"
            local name = held.item ~= nil and itemName(held.item)
                or safe(held.name, M.NAME_BYTES * 2) or ""
            if held.why == "no_price" then
                said = BBB.FormatLabel("CRAFT_LEVEL_REPLACED_NO_PRICE", "Your route changed: %s has no price"
                    .. " now.", name)
            elseif held.why == "grey" then
                said = BBB.FormatLabel("CRAFT_LEVEL_REPLACED_GREY",
                    "Your route changed: %s no longer gives points.", name)
            elseif held.why == "trainer" then
                said = BBB.FormatLabel("CRAFT_LEVEL_REPLACED_TRAINER",
                    "Your route changed: a trainer teaches %s only from %d.", name, whole(held.skill))
            else
                said = label("CRAFT_LEVEL_REPLACED_OTHER",
                    "Your route changed: a step could no longer be followed.")
            end
            if V.listExists(vm) then
                V.noticeHover = { "text", label("CRAFT_LEVEL_REPLACED_LIST",
                    "Your shopping list still holds the old route's materials."), false }
            end
            if V.noticeSeen ~= held then
                V.noticeSeen = held
                V.reveal = true
                V.selected = nil
                V.holdWhere(nil, nil)
            end
        end
    end
    V.noticeText = said
    if said == nil then
        notice.text:Clear()
        setShown(notice, false)
        return
    end
    if notice.mark ~= nil then notice.mark:SetState(state) end
    notice.text:SetResolver(V.noticeResolver)
    setShown(notice.switch, offer)
    local right = 0
    if offer and notice.switch ~= nil then
        notice.switch:Refresh()
        right = (tonumber(call(notice.switch, "GetWidth")) or 64) + M.MD
    end
    call(notice.text, "ClearAllPoints")
    call(notice.text, "SetPoint", "LEFT", notice, "LEFT", M.MARK + 4, 0)
    call(notice.text, "SetPoint", "RIGHT", notice, "RIGHT", -right, 0)
    setShown(notice, true)
end
V.noticeResolver = function() return V.noticeText end

-- ── Where the trainer stands (FerrymanLink.lua) ─────────────────────────────

-- Whether the step is done at a trainer: a rank to train, or a recipe a trainer teaches.
function V.trainsAt(vm, step)
    if type(step) ~= "table" or step.gap then return false end
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then return true end
    local learn = step.learn
    return type(learn) == "table" and learn.kind == "trainer"
end

function V.takePlace(place)
    local held = V.where
    held.place, held.forms = type(place) == "table" and place or nil, nil
    if held.place ~= nil then
        held.forms = { ask("PlaceWhereText", place, 1), ask("PlaceWhereText", place, 2),
            ask("PlaceWhereText", place, 3) }
    end
    -- Whether a trip can be handed over: Ferryman may answer where with no Go to take one.
    held.travel = held.place ~= nil and ask("TravelOffered") == true
end

-- The trainer's place for the selected step: asked once a selection, held while the same
-- step of the same profession stays selected, and dropped with it. The lookup is another
-- addon's and may be slow, so no repaint asks it again.
function V.holdWhere(vm, step)
    local held = V.where
    local key = V.trainsAt(vm, step) and step.key or nil
    if key == nil then
        held.key, held.line, held.place, held.forms, held.refused = nil, nil, nil, nil, nil
        return
    end
    if held.key == key and held.line == V.line then return end
    held.key, held.line, held.refused = key, V.line, nil
    V.takePlace((ask("TrainerPlace", V.line)))
end

-- The detail line the place stands on; the where frame draws it.
function V.addWhere(out)
    if V.where.place ~= nil then out[#out + 1] = { spans = true, where = true } end
end

-- The press: where again, from where the player now stands, then the trip.
function V.travel()
    local held = V.where
    if held.key == nil then return end
    V.takePlace((ask("TrainerPlace", held.line)))
    held.refused = nil
    local taken = nil
    if held.place ~= nil and held.travel then taken = ask("TravelTo", held.place, held.place.name) end
    -- nil: no trip offered after all, which is no refusal.
    if taken == nil then held.travel = false end
    if taken == false then
        held.refused = warnGlyph() .. " " .. tostring(ask("TravelRefusedText") or "")
    end
    BBB:RefreshLevelingSection()
end

-- The place's words and the press at the right end, laid over the line that holds them.
function V.buildWhere(kit, host)
    local frame = UI.Frame(host, { height = M.LINE + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() V.travel() end })
    local pane = kit.PANE or {}
    frame.text = UI.Label(frame, {
        font = (tonumber(pane.MONEY_HEIGHT) or 0) > (tonumber(pane.REAGENT_HEIGHT) or 0)
            and "body" or "small",
        color = "text.mid",
        point = { { "LEFT", frame, "LEFT", 0, 0 },
            { "RIGHT", frame.press or frame, frame.press and "LEFT" or "RIGHT", -M.MD, 0 } },
    })
    setShown(frame, false)
    return frame
end

-- The where frame over `row`, the detail line that holds it, or put away with none: a
-- unit taller than the line on each side, so its press stands at a control's height.
function V.placeWhere(panel, row)
    local where = panel and panel.where
    if where == nil then return end
    where.on = row ~= nil
    if row == nil then
        setShown(where, false)
        return
    end
    if where.row ~= row then
        where.row = row
        call(where, "SetParent", row.line)
        call(where, "ClearAllPoints")
        call(where, "SetPoint", "TOPLEFT", row.line, "TOPLEFT", 0, 1)
        call(where, "SetPoint", "BOTTOMRIGHT", row.line, "BOTTOMRIGHT", 0, -1)
    end
    setShown(where, true)
    V.fitWhere(where)
end

-- The refusal's one clause, else the place in the longest of its forms the line holds
-- beside the press: the zone gives way first, then the distance.
function V.fitWhere(where)
    if where == nil or not where.on then return end
    local held = V.where
    -- The press stands only where a trip can be handed over; the words take its room.
    local offered = held.travel == true and where.press ~= nil
    if where.offered ~= offered then
        where.offered = offered
        setShown(where.press, offered)
        call(where.text, "ClearAllPoints")
        call(where.text, "SetPoint", "LEFT", where, "LEFT", 0, 0)
        if offered then
            call(where.text, "SetPoint", "RIGHT", where.press, "LEFT", -M.MD, 0)
        else
            call(where.text, "SetPoint", "RIGHT", where, "RIGHT", 0, 0)
        end
    end
    -- Measured again at each fit: a face or text size changed in the session moves it.
    if offered then where.press:FitWidth() end
    if held.refused ~= nil then
        where.text:SetUntrusted(held.refused)
        paintInk(where.text, "warn")
        return
    end
    paintInk(where.text, "text.mid")
    local forms = held.forms
    if forms == nil then return end
    local room = (tonumber(call(where, "GetWidth")) or 0)
        - (offered and ((tonumber(call(where.press, "GetWidth")) or 0) + M.MD) or 0)
    for index = 1, 3 do
        local words = forms[index]
        if words ~= nil then
            where.text:SetUntrusted(words)
            if room <= 0 or index == 3 or widthOf(where.text) <= room then return end
        end
    end
end

-- The selected step's lines, in the order the cap cuts them from the bottom.
local function detailLines(vm, step)
    local kit, out = V.kit, {}
    local figures = vm.figures == true
    -- `markup` is a source this file composed with a coin in it: the line's own words,
    -- never a name the client gave.
    local function add(text, copper, source, tone, spans, markup)
        out[#out + 1] = { text = text, copper = copper, source = source, tone = tone,
            spans = spans, markup = markup }
    end
    -- The one item the line just added names, which its hover shows.
    local function about(item) out[#out].item = item end
    if step.gap then
        -- The line under the heading may already say it, word for word.
        local said = W.gap({ from = step.from, to = step.to, why = step.gapWhy })
        local banner = V.bannerText
        if said ~= nil and not (type(banner) == "string" and banner:find(said, 1, true)) then
            add(said, nil, nil, nil, true)
        end
        return out
    end
    if step.longShot then
        add(warnGlyph() .. " " .. BBB.FormatLabel("CRAFT_LEVEL_LONG_SHOT", "Slow step: near %d, each"
            .. " point takes about %d crafts.", whole(step.to), whole(step.longShotCrafts)), nil, nil,
            "warn", true)
    end
    -- A rank owed further on; the one owed now the line under the heading says.
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then
        local at = whole(type(step.rank) == "table" and step.rank.at or vm.maxRank)
        if not (atRankCeiling(vm) and at == whole(vm.skill)) then
            add(BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", at), nil, nil,
                nil, true)
        end
    end
    local learn = step.learn
    local trainerLearn = type(learn) == "table" and learn.kind == "trainer"
    -- Where the trainer stands, under the line that sends the player there.
    if not trainerLearn then V.addWhere(out) end
    if type(learn) == "table" and learn.kind == "trainer" and learn.seen then
        -- A fee is shown only beside where it was seen.
        local seen = W.seen(learn.at)
        add(BBB.FormatLabel("CRAFT_LEVEL_LEARN_TRAINER", "Learn at a trainer from skill %d", whole(learn.skill)),
            (figures and seen ~= nil) and tonumber(learn.fee) or nil, seen)
    elseif type(learn) == "table" and learn.kind == "trainer" then
        add(warnGlyph() .. " " .. BBB.FormatLabel("CRAFT_LEVEL_LEARN_TRAINER", "Learn at a trainer from skill %d",
            whole(learn.skill)) .. " · " .. label("CRAFT_LEVEL_LEARN_UNSEEN", "no trainer has shown it yet"),
            nil, nil, "warn", true)
    elseif type(learn) == "table" and learn.kind == "scroll" and learn.held then
        add(BBB.FormatLabel("CRAFT_LEVEL_USE_RECIPE", "Use %s from your bags", itemName(learn.item)),
            nil, nil, nil, true)
        about(learn.item)
    elseif type(learn) == "table" and learn.kind == "scroll" then
        local name = itemName(learn.item)
        local text = BBB.FormatLabel("CRAFT_LEVEL_BUY_RECIPE", "Buy %s", name)
        if learn.bop then
            add(text, nil, label("CRAFT_LEVEL_BOUND_RECIPE", "binds when picked up: no auction"
                .. " price"))
        elseif figures and type(learn.figure) == "table" then
            add(text, learn.figure.copper, kit.eachText(BBB, learn.figure))
        else
            add(text, figures and false or nil,
                figures and BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name) or nil)
        end
        about(learn.item)
    end
    if trainerLearn then V.addWhere(out) end
    local station = step.station
    if type(station) == "table" then
        local name = itemName(station.item)
        local text = BBB.FormatLabel("CRAFT_LEVEL_PLACE_STATION", "Place %s", name)
        if figures and type(station.figure) == "table" then
            add(text, station.figure.copper, kit.eachText(BBB, station.figure))
        else
            add(text, figures and false or nil,
                figures and BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name) or nil)
        end
        about(station.item)
    end
    -- What to make first, in the order to make it: the queue takes only what is known.
    for _, side in ipairs(type(step.sideCrafts) == "table" and step.sideCrafts or {}) do
        local name = safe(side.name, M.NAME_BYTES * 2) or itemName(side.item)
        local text = BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST", "Make %s first", name)
        local crafts = W.aboutCrafts(side.queueCrafts)
        if side.known then
            add(text, nil, crafts)
        else
            add(warnGlyph() .. " " .. text, nil, BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST_LEARN",
                "%s · learn it first", crafts), "warn")
        end
        about(side.item)
    end
    -- The materials, the largest shortfall first, then by need.
    local materials = {}
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        materials[#materials + 1] = entry
    end
    table.sort(materials, function(a, b)
        local sa, sb = tonumber(a.short) or 0, tonumber(b.short) or 0
        if sa ~= sb then return sa > sb end
        local na, nb = tonumber(a.need) or 0, tonumber(b.need) or 0
        if na ~= nb then return na > nb end
        return (tonumber(a.item) or 0) < (tonumber(b.item) or 0)
    end)
    for index = 1, math.min(M.MATERIALS, #materials) do
        local entry = materials[index]
        local name = itemName(entry.item)
        local text, short = W.material(name, entry.have, entry.need)
        local tone = short and "short" or nil
        if figures and type(entry.figure) == "table" then
            -- The line's total in the money column, as the lines above and below hold
            -- theirs; the unit price leads its source.
            add(text, entry.total, nil, tone, nil, W.each(entry.figure, W.otherFigure(vm, entry)))
        elseif figures and not short then
            add(text, false, label("CRAFT_LEVEL_HELD_UNPRICED", "no price · you hold enough"), tone)
        elseif figures then
            add(text, false, BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name), tone)
        else
            add(text, nil, nil, tone, true)
        end
        about(entry.item)
    end
    local makes = step.makes
    -- A product no vendor pays for draws no line.
    if type(makes) == "table" and (tonumber(makes.sell) or 0) > 0 then
        local made = whole(makes.made)
        local text = made == 1 and label("CRAFT_LEVEL_MAKES_ONE", "Makes 1")
            or BBB.FormatLabel("CRAFT_LEVEL_MAKES", "Makes about %d", made)
        if figures and type(makes.recoup) == "number" and whole(makes.left) > 0 then
            local left, later = whole(makes.left), whole(makes.usedLater)
            local source
            if later > 0 then
                source = BBB.FormatLabel("CRAFT_LEVEL_SOLD_BACK_USED",
                    "a vendor pays this for %d; %d go into later steps", left, later)
            elseif left == 1 then
                source = label("CRAFT_LEVEL_SOLD_BACK_ONE", "a vendor pays this for 1")
            else
                source = BBB.FormatLabel("CRAFT_LEVEL_SOLD_BACK", "a vendor pays this for %d", left)
            end
            add(text, makes.recoup, source)
        else
            add(text, nil, nil, nil, true)
        end
    end
    local runner = step.runnerUp
    if type(runner) == "table" then
        local text = BBB.FormatLabel("CRAFT_LEVEL_NEXT_BEST", "Next best: %s",
            safe(runner.name, M.NAME_BYTES * 2) or "")
        if figures and type(runner.extra) == "number" and runner.extra > 0 then
            add(text, runner.extra, label("CRAFT_LEVEL_NEXT_BEST_MORE", "more for these points"))
        elseif figures and type(runner.extra) == "number" and runner.extra < 0 and runner.slower then
            add(text, -runner.extra, label("CRAFT_LEVEL_NEXT_BEST_LESS", "less for these points, but slower"))
        elseif figures and runner.extra == 0 then
            add(text, nil, label("CRAFT_LEVEL_NEXT_BEST_SAME", "costs the same for these points"))
        else
            add(text, nil, nil, nil, true)
        end
        about(runner.output)
    end
    return out
end

function V.headItem(panel, itemId)
    if panel.hover ~= nil then panel.hover:SetItem(itemId) end
    local icon = panel.icon
    local shown = false
    if icon ~= nil then
        if itemId ~= nil then icon:BindItem(itemId) else icon:SetItem(nil) end
        shown = itemId ~= nil and call(icon, "ShowsIcon") == true
        setShown(icon, shown)
    end
    panel.headInset = shown and (V.kit.PANE.HEAD_ICON + 4) or 0
    V.layDetailHead(panel)
end

-- The detail's head from its right end: "All materials" wherever the route has materials
-- to go back to, then the meta, then the title. Where the three do not share the line the
-- meta gives way whole, never cut, and the title takes its room. Laid again at each
-- reflow, so a resize holds the same rule.
function V.layDetailHead(panel)
    local title, meta, head = panel.title, panel.meta, panel.head
    local inset = panel.headInset or 0
    local all, allW = panel.all, 0
    if all ~= nil then
        local offered = V.detailWanted == true and (V.matCount or 0) > 0
        setShown(all, offered)
        if offered then allW = (tonumber(call(all, "GetWidth")) or 0) + M.MD end
    end
    local width = tonumber(call(head, "GetWidth")) or 0
    local metaW = widthOf(meta)
    metaW = metaW > 0 and (math.ceil(metaW) + 2) or 0
    if metaW > 0 and width > 0
        and inset + math.ceil(widthOf(title)) + 2 + M.MD + metaW + allW > width then
        metaW = 0
    end
    setShown(meta, metaW > 0)
    call(meta, "SetWidth", metaW > 0 and metaW or 1)
    call(meta, "ClearAllPoints")
    call(meta, "SetPoint", "RIGHT", head, "RIGHT", -allW, 0)
    call(title, "ClearAllPoints")
    call(title, "SetPoint", "LEFT", head, "LEFT", inset, 0)
    call(title, "SetPoint", "RIGHT", head, "RIGHT", -(allW + (metaW > 0 and (metaW + M.MD) or 0)), 0)
end

local function paintDetail(vm, step)
    local panel = V.pane.detail
    if panel == nil then return end
    local kit = V.kit
    for _, row in ipairs(panel.lineRows) do clearRow(row) end
    V.detailRows = nil
    V.holdWhere(vm, step)
    -- With no step selected the detail is put away: nothing stands in for it.
    if step == nil then
        panel.title:SetUntrusted(nil)
        panel.meta:SetUntrusted(nil)
        V.headItem(panel, nil)
        V.placeWhere(panel, nil)
        V.detailLines = 0
        return
    end
    if step.gap then
        panel.title:SetUntrusted(BBB.FormatLabel("CRAFT_LEVEL_GAP_HEAD", "Points %d – %d", whole(step.from),
            whole(step.to)))
        panel.meta:SetUntrusted(nil)
        V.headItem(panel, nil)
    else
        panel.title:SetUntrusted(W.recipe(step))
        panel.meta:SetUntrusted(W.span(step.from, step.to) .. " · " .. W.aboutCrafts(W.crafts(step))
            .. " · " .. W.chance(step))
        V.headItem(panel, step.output)
    end
    local lines = detailLines(vm, step)
    local laid, whereRow = {}, nil
    for index = 1, math.min(#lines, #panel.lineRows) do
        local entry, row = lines[index], panel.lineRows[index]
        if entry.where then whereRow = row end
        row.name:SetUntrusted(entry.text)
        if entry.tone == "warn" then
            paintInk(row.name, "warn")
        else
            kit.PANE.shortTone(row.name, entry.tone == "short")
        end
        if type(entry.copper) == "number" and entry.copper < 0 then
            signedValue(row.value, entry.copper)
        elseif type(entry.copper) == "number" then
            row.value:SetCopper(entry.copper)
        elseif entry.copper == false then
            row.value:SetCopper(nil)
        else
            row.value:SetUntrusted(nil)
        end
        kit.PANE.tone(row.value, nil)
        if entry.markup ~= nil then
            local words = entry.markup
            row.source:SetResolver(function() return words end)
        else
            row.source:SetUntrusted(entry.source)
        end
        row.spans = entry.spans == true
        if row.hover ~= nil then row.hover:SetItem(entry.item) end
        row.shown = true
        laid[#laid + 1] = row
    end
    V.detailLines = #laid
    V.detailRows, V.detailNeed = laid, measureRows(laid)
    V.layDetail()
    V.placeWhere(panel, whereRow)
end

-- The detail's figure lines at the card's name width and money column, so the two
-- stacked cards share the money column's right edge; a step with a longer name widens
-- its own column rather than cutting the name. The kit's own layout where the card draws
-- no figure.
function V.layDetail()
    local laid = V.detailRows
    V.detailCut = false
    if laid == nil or #laid == 0 then return end
    if V.cardName == nil then
        V.kit.PANE.layNames(laid, nil)
        return
    end
    local name = math.max(V.cardName, V.detailNeed or 0)
    -- A source the shared edge would cut (a narrow pane, a longer language) takes the
    -- detail's own columns: its names, and its money column only as wide as the figures
    -- it holds, so the sources keep the rest.
    local width = tonumber(call(laid[1].line, "GetWidth")) or 0
    if width > 0 then
        local room = width - name - 2 * M.NAME_GAP - V.cardMoney
        for _, row in ipairs(laid) do
            if not row.spans and widthOf(row.source) > room then
                local figures = 0
                for _, each in ipairs(laid) do
                    if not each.spans then figures = math.max(figures, widthOf(each.value)) end
                end
                -- Names no wider than the kit's cap, as its own layout lays them.
                local cap = V.kit.PANE.NAME_MAX or name
                local names, money = math.min(V.detailNeed or name, cap), math.ceil(figures)
                layRows(laid, names, money)
                -- Whether a source is cut even so: then the detail draws no line past its floor.
                local left = width - names - 2 * M.NAME_GAP - money
                for _, each in ipairs(laid) do
                    if not each.spans and widthOf(each.source) > left then V.detailCut = true end
                end
                return
            end
        end
    end
    layRows(laid, name, V.cardMoney)
end

-- Queue next step greys with the first reason that applies.
local function queueWhy(vm, current)
    if vm.state ~= "route" or current == nil then
        return label("CRAFT_LEVEL_QUEUE_NO_ROUTE", "there is no route yet.")
    end
    if current.gap then
        return label("CRAFT_LEVEL_QUEUE_GAP", "nothing to craft for these points.")
    end
    if atRankCeiling(vm) then
        return BBB.FormatLabel("CRAFT_LEVEL_QUEUE_RANK_FIRST", "train the next rank to pass %d.",
            whole(vm.skill))
    end
    if not current.known then
        return BBB.FormatLabel("CRAFT_LEVEL_QUEUE_LEARN_FIRST", "learn %s first.", W.recipe(current))
    end
    local queued, wanted = tonumber(vm.queued) or 0, tonumber(current.queueCrafts) or 1
    if (tonumber(vm.sidesOwed) or 0) > 0 then return nil end
    if queued >= wanted and queued == 1 then
        return label("CRAFT_LEVEL_QUEUE_ALREADY_ONE", "1 craft of it is already on your queue.")
    elseif queued >= wanted then
        return BBB.FormatLabel("CRAFT_LEVEL_QUEUE_ALREADY", "%s crafts of it are already on your queue.",
            count(queued))
    end
    return nil
end

local function greyWith(press, why)
    if press == nil then return end
    press._levelWhy = why
    if why ~= nil then press:SetUIEnabled(false) else press:SetReason(nil) end
end

local function paintBar(vm, current, shown)
    local bar = V.pane.bar
    if bar == nil then return end
    setShown(bar, shown)
    if not shown then
        -- A bar put away keeps no total and no sentence behind it.
        if V.barContext.total ~= nil or V.barContext.noteResolver ~= nil then
            V.setContext(bar, nil, nil)
        end
        return
    end
    if callable(bar.HoldLayout) then bar:HoldLayout() end
    local ok, err = pcall(function()
        local listName = V.listName(vm)
        local shop = type(vm.shop) == "table" and vm.shop or {}
        local short, merchant = tonumber(shop.short) or 0, whole(shop.merchant)
        -- With no figure which items the route buys or makes is not known: both presses
        -- wait for prices.
        local needsPrices = vm.state == "route" and vm.figures ~= true
            and label("CRAFT_LEVEL_NEEDS_PRICES", "the route needs prices first.") or nil
        local shopWhy = needsPrices
        if vm.state ~= "route" then
            shopWhy = label("CRAFT_LEVEL_SHOP_NO_ROUTE", "there is no route to shop for yet.")
        elseif shopWhy == nil and short <= 0 and merchant == 1 then
            shopWhy = label("CRAFT_LEVEL_SHOP_MERCHANT_ONE",
                "the 1 material still short is sold by a merchant.")
        elseif shopWhy == nil and short <= 0 and merchant > 1 then
            shopWhy = BBB.FormatLabel("CRAFT_LEVEL_SHOP_MERCHANT",
                "the %s materials still short are sold by a merchant.", count(merchant))
        elseif shopWhy == nil and short <= 0 then
            shopWhy = label("CRAFT_LEVEL_SHOP_NONE", "you hold everything the route needs.")
        end
        greyWith(bar.shop, shopWhy)
        V.shopHint = BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT", "Adds what the route still needs to your"
            .. " list '%s', with a margin on each material.", listName)
        greyWith(bar.queue, needsPrices or queueWhy(vm, current))
        V.queueHint = nil
        local queued = whole(vm.queued)
        if current ~= nil and not current.gap then
            local qty = whole(current.queueCrafts)
            if queued > 0 and queued < qty then
                V.queueHint = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_HINT_MORE",
                    "Puts %s more crafts of %s on your queue, %s in all: points %d to %d.",
                    count(qty - queued), W.recipe(current), count(qty), whole(current.from),
                    whole(current.to))
            elseif qty == 1 then
                V.queueHint = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_HINT_ONE",
                    "Puts 1 craft of %s on your queue: point %d.", W.recipe(current),
                    whole(current.to))
            else
                V.queueHint = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_HINT",
                    "Puts %s crafts of %s on your queue: points %d to %d.", count(qty),
                    W.recipe(current), whole(current.from), whole(current.to))
            end
            if (tonumber(vm.sidesOwed) or 0) > 0 and queued >= qty then
                V.queueHint = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_HINT_ONLY_FIRST",
                    "Queues the items %s needs crafted first.", W.recipe(current))
            elseif (tonumber(vm.sidesOwed) or 0) > 0 then
                V.queueHint = V.queueHint .. " " .. label("CRAFT_LEVEL_QUEUE_HINT_FIRST",
                    "Anything it needs crafted first is queued before it.")
            end
        end
        -- What the last queue press said stands only while the queue still holds it; what
        -- the last Shop missing said, while the count and total it was said over stand.
        if V.saidQueued ~= nil and V.saidQueued ~= queued then V.said, V.saidQueued = nil, nil end
        local saidShop = V.saidShop
        if saidShop ~= nil and (saidShop.short ~= tonumber(shop.short)
            or saidShop.buy ~= tonumber(shop.buy)) then
            V.said, V.saidShop = nil, nil
        end
        -- The materials' Total column summed, a merchant's share in it.
        local mats = type(vm.materials) == "table" and vm.materials or nil
        local total = vm.figures and tonumber(mats ~= nil and mats.buy or shop.buy) or nil
        if total ~= nil and total <= 0 then total = nil end
        -- A sentence after a press follows the total as the note does: set off by a dot.
        local note = V.said
        if note ~= nil and total ~= nil then note = "· " .. note end
        if note == nil and total ~= nil and merchant == 1 then
            note = "· " .. label("CRAFT_LEVEL_SHOP_NOTE_FROM_MERCHANT_ONE",
                "to buy, with a margin; 1 of them from a merchant")
        elseif note == nil and total ~= nil and merchant > 1 then
            note = "· " .. BBB.FormatLabel("CRAFT_LEVEL_SHOP_NOTE_FROM_MERCHANT",
                "to buy, with a margin; %s of them from a merchant", count(merchant))
        elseif note == nil and total ~= nil then
            note = "· " .. label("CRAFT_LEVEL_SHOP_NOTE", "to buy, with a margin")
        end
        V.setContext(bar, total, note)
    end)
    if callable(bar.ReleaseLayout) then bar:ReleaseLayout() end
    if not ok then error(err, 0) end
end

-- The profession's own list name ("Tailoring route"), within the list's bytes.
function V.listName(vm)
    return BBB.FormatLabel("CRAFT_LEVEL_SHOP_LIST", "%s route", W.profession(vm))
end

-- Whether the player has a list by the profession's route name.
function V.listExists(vm)
    local lists = ask("ShoppingLocalLists")
    local name = V.listName(vm):lower()
    for _, list in ipairs(type(lists) == "table" and lists or {}) do
        if type(list) == "table" and type(list.name) == "string" and list.name:lower() == name then
            return true
        end
    end
    return false
end

local function mirror(list, provider)
    if list == nil or not callable(list.Selection) or not callable(list.SetSelection) then
        return nil
    end
    local ordinal = provider:OrdinalFor(V.selected)
    local current = list:Selection()
    local same = (ordinal == nil and #current == 0) or (#current == 1 and current[1] == ordinal)
    if not same then
        V.mirroring = true
        pcall(list.SetSelection, list, ordinal ~= nil and { ordinal } or {})
        V.mirroring = nil
    end
    return ordinal
end

local function reveal(list, provider, ordinal)
    if not V.reveal or ordinal == nil then return end
    V.reveal = false
    if V.pane ~= nil then call(V.pane, "Reflow") end
    if callable(list.VisibleRange) and callable(list.ScrollToId) then
        local index = provider:indexOfId(ordinal)
        local first, last = list:VisibleRange()
        if index ~= nil and (index < (first or 0) or index > (last or 0)) then
            pcall(list.ScrollToId, list, ordinal)
        end
    end
end

-- The list: its rows (refilled only when the model handed a new route or its figures
-- came or went), its state for a state with no route, and the selection.
local function paintList(vm, state, title, because)
    local pane, provider = V.pane, V.provider
    local list = pane.list
    if list == nil or provider == nil then return nil end
    local route = state == "route"
    V.emptyTitle, V.emptyBecause = title, because
    local figures = vm ~= nil and vm.figures == true
    if not route then
        if V.filled ~= false then
            fillProvider(provider, nil)
            V.filled, V.filledFigures = false, nil
        end
    elseif V.filled ~= vm or V.filledFigures ~= figures or V.filledStamp ~= V.stampText then
        fillProvider(provider, vm)
        V.filled, V.filledFigures, V.filledStamp = vm, figures, V.stampText
    end
    setShown(list.header, route and #provider.rows > 0)
    V.paintWorking(list, vm, state)
    list:SetProvider(provider)
    if not route then return nil end
    -- The selection: kept by its key; else, where a new end moved the step's own end (the
    -- key carries it), the step of the same recipe from the same skill; else none, and the
    -- route's materials stand under the list. Where the route has none (no figures), the
    -- first step that is not a gap stands there instead, and goes once they come back
    -- unless the player chose a step.
    local mats = figures and type(vm.materials) == "table"
    local auto = V.auto ~= nil and V.selected == V.auto
    if mats and auto then V.selected, auto = nil, false end
    V.auto = nil
    local chosen, held = nil, V.selectedAt
    for _, step in ipairs(provider.rows) do
        if step.key == V.selected then chosen = step end
    end
    if chosen == nil and V.selected ~= nil and held ~= nil and held.key == V.selected then
        for _, step in ipairs(provider.rows) do
            if chosen == nil and step.recipe == held.recipe and step.from == held.from
                and (step.gap == true) == held.gap then
                chosen = step
            end
        end
        if chosen ~= nil then V.selected = chosen.key end
    end
    if chosen == nil then V.selected = nil end
    if chosen ~= nil and auto then V.auto = chosen.key end
    if chosen == nil and not mats then
        for _, step in ipairs(provider.rows) do
            if chosen == nil and not step.gap then chosen = step end
        end
        if chosen ~= nil then V.selected, V.auto = chosen.key, chosen.key end
    end
    if chosen ~= nil and (held == nil or held.key ~= chosen.key) then
        V.selectedAt = { key = chosen.key, recipe = chosen.recipe, from = chosen.from,
            gap = chosen.gap == true }
    end
    local ordinal = mirror(list, provider)
    reveal(list, provider, ordinal)
    return chosen
end

-- The materials' rows for this paint, refilled only when the model handed a new view model
-- or the stamp moved; with no route or no figures the list holds nothing.
function V.matFill(vm)
    local provider, panel = V.matProvider, V.pane and V.pane.materials
    if provider == nil or panel == nil then return end
    local mats = type(vm) == "table" and vm.figures == true and type(vm.materials) == "table"
    local key = mats and vm or false
    if V.matFilled == key and V.matFilledStamp == V.stampText then return end
    V.matFilled, V.matFilledStamp = key, V.stampText
    V.fillMaterials(provider, mats and vm or nil)
    call(panel.list, "SetProvider", provider)
end

-- The selected material, kept by its item: the switch is that item's while it stands.
function V.matRow()
    local provider = V.matProvider
    local ordinal = provider ~= nil and provider:OrdinalFor(V.matSelected) or nil
    return ordinal ~= nil and provider:RowAtOrdinal(ordinal) or nil
end

function V.pickMaterial(list)
    if V.mirroring then return end
    local ordinal
    local ok, ids = pcall(list.Selection, list)
    if ok and type(ids) == "table" then ordinal = ids[1] end
    local row = ordinal ~= nil and V.matProvider:RowAtOrdinal(ordinal) or nil
    local item = row and row.item or nil
    if item ~= V.matSelected then
        V.matSelected = item
        BBB:RefreshLevelingSection()
    end
end

-- The route's materials under the list: the rows, the head naming what the switch
-- prices, and the switch.
function V.paintMaterials(vm, wanted)
    local panel = V.pane and V.pane.materials
    if panel == nil then return end
    if not wanted then
        V.layMatHead(panel, nil)
        setShown(panel, false)
        return
    end
    local provider, list = V.matProvider, panel.list
    if list ~= nil then
        setShown(list.header, true)
        list:SetProvider(provider)
    end
    local row = V.matRow()
    if row == nil then V.matSelected = nil end
    if list ~= nil then
        local id = provider:OrdinalFor(V.matSelected)
        local current = list:Selection()
        if not ((id == nil and #current == 0) or (#current == 1 and current[1] == id)) then
            V.mirroring = true
            pcall(list.SetSelection, list, id ~= nil and { id } or {})
            V.mirroring = nil
        end
        -- A selected row a re-price moved stays in sight; the player's own scroll is left.
        local index = id ~= nil and provider:indexOfId(id) or nil
        if index ~= nil and (id ~= V.matRevealed or index ~= V.matRevealedAt)
            and callable(list.VisibleRange) and callable(list.ScrollToId) then
            local first, last = list:VisibleRange()
            if index < (first or 0) or index > (last or 0) then pcall(list.ScrollToId, list, id) end
        end
        V.matRevealed, V.matRevealedAt = id, index
    end
    local basis = type(vm.basis) == "table" and vm.basis or nil
    local title
    if row ~= nil then
        title = itemName(row.item)
    else
        title = label("CRAFT_LEVEL_MATERIALS_TITLE", "Materials")
        local changed = basis ~= nil and whole(basis.changed) or 0
        if changed > 0 then
            title = title .. " · " .. BBB.FormatLabel("CRAFT_LEVEL_BASIS_CHANGED", "%s changed",
                count(changed))
        end
    end
    panel.title:SetUntrusted(title)
    V.paintChips(panel, basis, row)
    V.layMatHead(panel, row and row.item or nil)
end

-- The switch for every material (its rule lit while no item differs, neither while some
-- do) or for the selected one (the player's own choice for it lit, whatever figure priced
-- it; the other greyed, with why, only where pressing it could not change what prices the
-- item, and never the rule's chip while the item is set apart, since that press takes the
-- item back). A model with no pricing word offers none.
function V.paintChips(panel, basis, row)
    local chips = panel.chips
    if chips == nil then return end
    setShown(chips, basis ~= nil)
    if basis == nil then return end
    local all = basis.all == "buyout" and "buyout" or "market"
    local lit, grey, why
    if row ~= nil then
        local other = all == "market" and "buyout" or "market"
        lit = row.changed and other or all
        if type(row.alt) ~= "table" and not row.changed then
            grey = other
            if row.merchant or row.basis == "vendor" then
                why = label("CRAFT_LEVEL_BASIS_MERCHANT", "a merchant sells it for less.")
            elseif type(row.figure) ~= "table" then
                why = label("CRAFT_LEVEL_BASIS_UNPRICED", "nothing prices it yet.")
            else
                why = label("CRAFT_LEVEL_BASIS_SAME", "it has the same price either way.")
            end
        end
        V.chipHint = BBB.FormatLabel("CRAFT_LEVEL_BASIS_HINT_ITEM",
            "For %s only; click its row again for every material.", itemName(row.item))
    else
        lit = whole(basis.changed) == 0 and all or nil
        V.chipHint = label("CRAFT_LEVEL_BASIS_HINT_ALL", "Prices every material by this figure.")
    end
    for _, id in ipairs(V.CHIP_IDS) do
        local chip = chips:Chip(id)
        if chip ~= nil then
            chip._levelWhy = id == grey and why or nil
            if id == grey then
                chip:SetUIEnabled(false)
            elseif not chip:IsUIEnabled() then
                chip:SetReason(nil)
            end
        end
    end
    chips:Select(lit, true)
end

-- The head's title from the icon (a selected material's) to the switch.
function V.layMatHead(panel, item)
    if panel.hover ~= nil then panel.hover:SetItem(item) end
    local icon, head = panel.icon, panel.head
    local shown = false
    if icon ~= nil then
        if item ~= nil then icon:BindItem(item) else icon:SetItem(nil) end
        shown = item ~= nil and call(icon, "ShowsIcon") == true
        setShown(icon, shown)
    end
    local inset = shown and (V.kit.PANE.HEAD_ICON + 4) or 0
    local chips, right = panel.chips, 0
    if chips ~= nil and call(chips, "IsShown") == true then right = chips:Width() + M.MD end
    call(panel.title, "ClearAllPoints")
    call(panel.title, "SetPoint", "LEFT", head, "LEFT", inset, 0)
    call(panel.title, "SetPoint", "RIGHT", head, "RIGHT", -right, 0)
end

-- One paint of the section: the banner, the counts and whether a figure was drawn.
local function paintShown(ctx)
    local pane = V.pane
    local profs = ask("LevelingProfessions")
    if type(profs) ~= "table" then profs = {} end
    local line = nil
    for _, prof in ipairs(profs) do
        if prof.line == V.line then line = prof.line end
    end
    if line == nil then
        local remembered = V.rememberedLine()
        for _, prof in ipairs(profs) do
            if prof.line == remembered then line = prof.line end
        end
    end
    if line == nil and profs[1] ~= nil then line = profs[1].line end
    V.line = line
    local vm = line ~= nil and ask("LevelingViewModel", line, ctx.memo, ctx.carried) or nil
    if type(vm) ~= "table" then vm = nil end
    local state = vm ~= nil and vm.state or "no_profession"
    if vm ~= nil and state == "route" and type(vm.steps) ~= "table" then state = "nothing_priced" end
    V.vm = vm
    local summary = pane.summary
    V.summaryShown = vm ~= nil and summary ~= nil
    setShown(summary, V.summaryShown)
    local banner, meta, title, because = nil, nil, nil, nil
    if vm ~= nil then
        paintHead(vm, profs)
        paintCard(vm)
        paintNotice(vm)
    else
        V.figuresOn, V.footText, V.footSlow, V.cardTally, V.cardWait = false, nil, false, nil, nil
        if pane.notice ~= nil then setShown(pane.notice, false) end
    end
    if state == "route" then
        banner = W.banner(vm)
        -- The crafts the rows show, so the column adds up to the count.
        local steps, crafts = 0, 0
        for _, step in ipairs(vm.steps) do
            if not step.gap then
                steps = steps + 1
                crafts = crafts + W.crafts(step)
            end
        end
        meta = W.steps(steps) .. " · " .. W.aboutCrafts(crafts)
        local casting = type(vm.totals) == "table" and W.casting(vm.totals.seconds) or nil
        if casting ~= nil then
            meta = meta .. " · " .. BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting", casting)
        end
    else
        title, because = W.state(vm, state)
    end
    V.bannerText = banner
    local chosen = paintList(vm, state, title, because)
    -- Under the list: the selected step's detail, else the route's materials.
    V.matFill(state == "route" and vm or nil)
    if state == "route" then
        V.detailWanted = chosen ~= nil
        V.materialsWanted = chosen == nil and (V.matCount or 0) > 0
        setShown(pane.detail, V.detailWanted)
        paintDetail(vm, chosen)
    else
        if pane.detail ~= nil then
            for _, row in ipairs(pane.detail.lineRows) do clearRow(row) end
            V.headItem(pane.detail, nil)
            V.detailLines, V.detailRows = 0, nil
            V.placeWhere(pane.detail, nil)
        end
        V.detailWanted, V.materialsWanted = false, false
        setShown(pane.detail, false)
    end
    V.paintMaterials(vm, V.materialsWanted)
    -- The row the player is on: a gap where the skill sits in one, and then nothing
    -- is queued, as the model's own press refuses.
    local current = state == "route" and vm.steps[1] or nil
    paintBar(vm or {}, current, state == "route")
    call(pane, "Reflow")
    local drew = state == "route" and vm.figures == true
    V.drawn = vm ~= nil
    return banner, meta, drew
end

local function paint(_, ctx)
    if not ctx.shown then
        local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
        if chooser ~= nil and callable(chooser.IsOpen) and chooser:IsOpen() then chooser:Close() end
        V.shown = false
        if V.drawn then clearFigures() end
        return nil
    end
    if V.pane == nil then return nil end
    V.shown = true
    return paintShown(ctx)
end

-- ── The two presses: list edits only, nothing confirmed and no money moved ──

-- The switch: every material, or the selected one. The model re-prices and works the
-- route out again; the page meanwhile shows its working state.
function V.chooseBasis(id)
    local vm = V.vm
    if vm == nil or (id ~= "market" and id ~= "buyout") then return false end
    local row = V.matRow()
    local done, sentence
    if row ~= nil then
        local code
        done, code, sentence = ask("LevelingSetItemBasis", row.item, id)
        if code ~= "cap" then sentence = nil end
    elseif callable(BBB.LevelingSetLineBasis) then
        -- The profession on the page alone: an item only another one reads keeps its word.
        done = ask("LevelingSetLineBasis", vm.line, id)
    else
        done = ask("LevelingSetBasis", id)
    end
    -- A refusal is said where the presses say theirs, until the switch is pressed again.
    if V.said ~= nil and V.said == V.saidBasis then V.said = nil end
    V.saidBasis = nil
    if done == nil and type(sentence) == "string" and sentence ~= "" then
        V.said, V.saidBasis, V.saidQueued, V.saidShop = sentence, sentence, nil, nil
    end
    BBB:RefreshLevelingSection()
    return done ~= nil
end

-- Back from a step, or a material, to every material of the route.
function V.allMaterials()
    V.selected, V.matSelected, V.said = nil, nil, nil
    V.holdWhere(nil, nil)
    BBB:RefreshLevelingSection()
    return true
end

function V.shopMissing()
    local vm = V.vm
    if vm == nil or vm.state ~= "route" then return false end
    local listName = V.listName(vm)
    local listId, added, sentence = ask("LevelingShopMissing", vm.line, listName)
    local merchant = listId ~= nil and whole(sentence) or 0
    local said
    -- What the press says stands while the shopping count and total it was said over do.
    local shop = type(vm.shop) == "table" and vm.shop or {}
    V.saidShop = { short = tonumber(shop.short), buy = tonumber(shop.buy) }
    if listId == nil then
        said = (type(sentence) == "string" and sentence ~= "" and sentence)
            or (callable(BBB.CraftQueueRefusalText) and BBB:CraftQueueRefusalText(added))
            or label("CRAFT_SHOP_FAILED",
                "Your shopping list could not be changed. Type /reload, then try again.")
        V.said, V.saidQueued = said, nil
        BBB:RefreshLevelingSection()
        return false
    end
    if (tonumber(added) or 0) == 0 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_ALREADY", "Your list '%s' already has it all.", listName)
    elseif tonumber(added) == 1 then
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED_ONE", "Added %d material to your list '%s'.", 1, listName)
    else
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED", "Added %d materials to your list '%s'.",
            tonumber(added) or 0, listName)
    end
    if merchant == 1 then
        said = said .. " " .. label("CRAFT_LEVEL_SHOP_MERCHANT_MORE_ONE", "1 more from a merchant.")
    elseif merchant > 1 then
        said = said .. " " .. BBB.FormatLabel("CRAFT_LEVEL_SHOP_MERCHANT_MORE",
            "%s more from a merchant.", count(merchant))
    end
    -- A press that added nothing stays here and says so; one that added opens the list,
    -- and what it said is kept for the player's return (leaving the section drops it).
    if (tonumber(added) or 0) > 0 and V.kit ~= nil and callable(V.kit.openShoppingOn) then
        V.kit.openShoppingOn(BBB, listId, nil)
        V.said, V.saidQueued = said, nil
    else
        V.said, V.saidQueued = said, nil
        BBB:RefreshLevelingSection()
    end
    return true, said
end

-- "N crafts of X" for each side craft, joined as the names are.
function W.sideCrafts(list)
    local parts = {}
    for index = 1, math.min(3, #(list or {})) do
        local side = list[index]
        local name = safe(side.name, M.NAME_BYTES * 2) or itemName(side.item)
        if whole(side.crafts) == 1 then
            parts[index] = BBB.FormatLabel("CRAFT_LEVEL_QUEUED_SIDE_ONE", "1 craft of %s", name)
        else
            parts[index] = BBB.FormatLabel("CRAFT_LEVEL_QUEUED_SIDE", "%s crafts of %s",
                count(side.crafts), name)
        end
    end
    return W.join(parts)
end

function W.join(parts)
    if #parts == 1 then return parts[1] end
    if #parts == 2 then return BBB.FormatLabel("CRAFT_LEVEL_NAMES_TWO", "%s and %s", parts[1], parts[2]) end
    if #parts >= 3 then
        return BBB.FormatLabel("CRAFT_LEVEL_NAMES_THREE", "%s, %s and %s", parts[1], parts[2], parts[3])
    end
    return nil
end

function V.queueNext()
    local vm = V.vm
    if vm == nil or vm.state ~= "route" then return nil end
    local qty, code, sides = ask("LevelingQueueNext", vm.line)
    local current = nil
    for _, step in ipairs(vm.steps or {}) do
        if current == nil and not step.gap then current = step end
    end
    V.saidQueued = nil
    local total = qty ~= nil and whole(code) or 0
    -- A refusal's third answer is its sentence; a queued press's, its side crafts.
    local sentence = sides
    sides = type(sides) == "table" and sides or {}
    local added = type(sides.added) == "table" and sides.added or {}
    local unknown = type(sides.unknown) == "table" and sides.unknown or {}
    if qty == nil then
        V.said = (type(sentence) == "string" and sentence ~= "" and sentence)
            or (callable(BBB.CraftQueueRefusalText) and BBB:CraftQueueRefusalText(code)) or nil
    elseif whole(qty) == 0 then
        V.said = BBB.FormatLabel("CRAFT_LEVEL_QUEUED_FIRST_ONLY", "On your queue: %s, to make first"
            .. " for %s.", W.sideCrafts(added) or "", W.recipe(current))
        V.saidQueued = total
    elseif total > whole(qty) then
        V.said = BBB.FormatLabel("CRAFT_LEVEL_QUEUED_MORE", "On your queue: %s more crafts of %s, %s in"
            .. " all.", count(qty), W.recipe(current), count(total))
        V.saidQueued = total
    elseif whole(qty) == 1 then
        V.said = BBB.FormatLabel("CRAFT_LEVEL_QUEUED_ONE", "On your queue: 1 craft of %s.",
            W.recipe(current))
        V.saidQueued = total
    else
        V.said = BBB.FormatLabel("CRAFT_LEVEL_QUEUED", "On your queue: %s crafts of %s.", count(qty),
            W.recipe(current))
        V.saidQueued = total
    end
    if qty ~= nil and whole(qty) > 0 and #added > 0 then
        V.said = V.said .. " " .. BBB.FormatLabel("CRAFT_LEVEL_QUEUED_FIRST",
            "Queued before them: %s.",
            W.sideCrafts(added))
    end
    -- What the player must still do leads: a side craft not known, and so not queued. The
    -- note cuts the rest and its hover holds the whole.
    if qty ~= nil and #unknown > 0 then
        local names = {}
        for index, side in ipairs(unknown) do
            names[index] = safe(side.name, M.NAME_BYTES * 2) or itemName(side.item)
        end
        local learn
        if #unknown == 1 then
            learn = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_SIDE_UNKNOWN", "Learn %s first; it is not queued.",
                names[1])
        else
            learn = BBB.FormatLabel("CRAFT_LEVEL_QUEUE_SIDE_UNKNOWN_MANY",
                "Learn %s first; they are not queued.", W.join(names))
        end
        V.said = learn .. " " .. V.said
    end
    V.saidShop = nil
    BBB:RefreshLevelingSection()
    return qty, V.said
end

function V.takeOffer()
    local vm = V.vm
    if vm == nil then return false end
    local took = ask("LevelingTakeOffer", vm.line) == true
    if took then
        V.reveal, V.selected, V.said, V.saidQueued = true, nil, nil, nil
        V.holdWhere(nil, nil)
    end
    BBB:RefreshLevelingSection()
    return took
end

-- The profession the player last chose, kept in the window's own profile table.
function V.rememberedLine()
    local ok, section = false, nil
    if callable(BBB.ProfileTable) then ok, section = pcall(BBB.ProfileTable, BBB, "ui") end
    local line = ok and type(section) == "table" and section.levelingLine or nil
    if type(line) == "number" and line > 0 and line % 1 == 0 then return line end
    return nil
end

--- Show one profession's route (its skill line id) and repaint. Answers false for a
--- line no profession of this character has.
function BBB:SelectLevelingProfession(line)
    local profs = ask("LevelingProfessions")
    for _, prof in ipairs(type(profs) == "table" and profs or {}) do
        if prof.line == line then
            if V.line ~= line then
                V.line, V.selected, V.said, V.reveal = line, nil, nil, true
                -- A selection cleared is a selection changed: the trainer's place goes too.
                V.holdWhere(nil, nil)
            end
            if V.rememberedLine() ~= line and callable(UI.SaveWindowState) then
                pcall(UI.SaveWindowState, { levelingLine = line }, true)
            end
            local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
            if chooser ~= nil then call(chooser, "Close") end
            self:RefreshLevelingSection()
            return true
        end
    end
    return false
end

--- Select one step of the route on screen by its key and repaint, scrolling it into view.
function BBB:SelectLevelingStep(key)
    V.selected, V.matSelected, V.said, V.reveal, V.auto = key, nil, nil, true, nil
    self:RefreshLevelingSection()
    return true
end

-- ── The section ─────────────────────────────────────────────────────────────
-- Its own page in the window (the sidebar's row under Crafting): the kit's section band
-- (the title, the counts at its right, the warning under it) over the pane. Published
-- so a suite can reach the pane's own build and paint; the section reads its fields at
-- call time.
local SECTION_ID = "leveling"

local SPEC = { id = SECTION_ID, build = build, paint = paint, leave = leave }
BBB.LEVELING_VIEW = SPEC

-- One repaint a frame for everything but the player's own press; without a timer the
-- work runs in the call.
function V.runScheduled()
    V.armed = false
    BBB:RefreshLevelingSection()
end

function V.schedule()
    if V.armed then return true end
    V.armed = true
    local timer = rawget(_G, "C_Timer")
    local after = type(timer) == "table" and timer.After or nil
    if not callable(after) or not pcall(after, 0, V.runScheduled) then V.runScheduled() end
    return true
end

-- A paint that drew a figure keeps it honest while shown (UI.ArmPriceRetraction: one
-- repaint when the open window ends); one that drew none stands it down.
function V.armRetraction(drew)
    if drew and callable(BBB.CraftNoteFiguresShown) then pcall(BBB.CraftNoteFiguresShown, BBB) end
    local owner = V.container
    if owner == nil then return end
    if drew and callable(UI.ArmPriceRetraction) then
        pcall(UI.ArmPriceRetraction, owner, function() BBB:RefreshLevelingSection() end)
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
end

--- Repaint the section where it is on screen: one bag walk and one price memo for the
--- paint. Off screen it marks itself dirty and repaints on show. A paint that raises
--- clears every figure it held.
function BBB:RefreshLevelingSection()
    local container = V.container
    if container == nil or V.pane == nil then return false end
    if call(container, "IsVisible") ~= true then
        V.dirty = true
        return false
    end
    V.dirty = false
    local ctx = V.ctx or {}
    V.ctx = ctx
    ctx.shown = true
    -- The page's own pricing (market value by default, the player's switch over it).
    ctx.memo = ask("LevelingQuoteMemo")
    if ctx.memo == nil and callable(self.CraftQuoteMemo) then ctx.memo = self:CraftQuoteMemo() end
    ctx.carried = callable(self.CraftCarried) and self:CraftCarried() or nil
    local ok, banner, meta, drew = pcall(SPEC.paint, self, ctx)
    ctx.memo, ctx.carried = nil, nil
    if not ok then
        pcall(SPEC.leave, self)
        banner, meta, drew = nil, nil, false
    end
    local header = V.header
    if header ~= nil then
        header.hint:SetUntrusted(banner)
        header.meta:SetUntrusted(meta)
        header:Layout()
    end
    V.armRetraction(drew == true)
    local win = V.window
    if win ~= nil and callable(win.ClearSectionState) then
        pcall(win.ClearSectionState, win, SECTION_ID)
    end
    -- The band may have changed height: the stack first, then the pane at its new size.
    call(V.stack, "Reflow")
    call(V.pane, "Reflow")
    return true
end

local function buildSection(container, win)
    V.container, V.window = container, win
    if not (callable(UI.Stack) and callable(UI.SectionHeader) and callable(BBB.CraftPaneKit)) then
        return true
    end
    local stack = UI.Stack(container, { gap = "sm",
        point = { { "TOPLEFT", container, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0 } } })
    if stack == nil then return true end
    container.stack, V.stack = stack, stack
    local host = stack:Host()
    local header = UI.SectionHeader(host, {
        titleResolver = function() return UI.SectionLabel(SECTION_ID) end,
    })
    if header == nil then return true end
    container.header, V.header = header, header
    container.heading, container.meta, container.banner = header.title, header.meta, header.hint
    stack:Add(header, { measure = true })
    local body = UI.Frame(host)
    container.body = body
    stack:Add(body, { fill = true, min = M.BODY_MIN })
    local pane = UI.Stack(body, { gap = "md",
        point = { { "TOPLEFT", body, "TOPLEFT", 0, 0 },
            { "BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0 } } })
    container.pane = pane
    if pane == nil then return true end
    local kit = BBB:CraftPaneKit(container, SECTION_ID, V.schedule)
    -- A build that raises is the shell's: it shows the section's error state.
    SPEC.build(pane, kit)
    call(container, "HookScript", "OnShow", function()
        if V.dirty then BBB:RefreshLevelingSection() end
    end)
    return true
end

local entry = {}

entry.build = function(container, win) return buildSection(container, win) end

entry.activate = function() return BBB:RefreshLevelingSection() end

-- New data under the open section: a repaint in place, keeping the selection.
entry.refresh = function() return BBB:RefreshLevelingSection() end

-- The selection and every figure go on the way out; the held route stays the model's.
entry.deactivate = function()
    pcall(SPEC.leave, BBB)
    if V.container ~= nil and callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, V.container)
    end
    return true
end

if callable(UI.RegisterSection) then pcall(UI.RegisterSection, SECTION_ID, entry) end
