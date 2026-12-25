-- WoW Forever's Leveling section: the cheapest crafting route for a profession, its materials, and
-- the Shop missing and Craft presses. It draws what Leveling.lua's view model holds and reads no
-- price itself.

local _, BBB = ...

BBB.UI = BBB.UI or {}
local UI = BBB.UI

-- Captured as functions: this file loads before Locales\enUS.lua.
local label = BBB.LocaleLabel

-- What the page keeps between paints; the route itself is the model's.
local V = {
    line = nil, selected = nil, reveal = true, said = nil, shown = false, drawn = false,
    low = false, vm = nil, filled = nil, filledFigures = nil, tight = false, where = { page = true },
    openPick = true,
}

local M = {
    HEAD = 22, LINE = 18, PITCH = 20, PAD = 8, GAP = 2, MD = 8,
    BAR_WIDTH = 120, BAR_LEAST = 60, BAR_HEIGHT = 8, CHOOSER_MIN = 120, CHOOSER_MAX = 200, OPTIONS_LEAST = 32,
    CHOOSER_POPUP = 200, NOTICE = 22, MARK = 14, HEADER = 22, ROW = 20,
    ROOMY_ROWS = 5, SHORT_ROWS = 3, DETAIL_LINES = 14, MATERIALS = 8, NAME_GAP = 8,
    BAR_ROOMY = 40, BAR_NARROW = 30, NAME_BYTES = 40, STEPPER = 84, STEP_GAP = 4, STEP = 5,
    BODY_MIN = 120, MAT_ROWS = 8, MAT_LEAST = 3, LIST_GAP = 4, LEAVE = 20, LEAVE_GLYPH = 10,
    ITEM_PRESSES = 3, TREE_STEP = 12, RANK = 75, STATUS = 80,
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

-- For a name the client gives: sanitized before it is drawn.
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

-- Money inside a sentence, with coins sized for the small face.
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
--
-- A missing Leveling.lua, or a call that raises, shows the no-profession state rather than a
-- half-drawn page.
local function ask(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    local ok, a, b, c, d, e = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b, c, d, e
end

-- ── Words ───────────────────────────────────────────────────────────────────

local W = {}

function W.span(from, to)
    return BBB.FormatLabel("CRAFT_LEVEL_SPAN", "%d – %d", whole(from), whole(to))
end

-- The model's own count first, because the step's other figures are worked from it. Never fewer
-- than the step's points.
function W.crafts(step)
    if tonumber(step.craftsShown) ~= nil then return whole(step.craftsShown) end
    local n = whole(step.crafts)
    local points = (tonumber(step.to) or 0) - (tonumber(step.from) or 0)
    if n < points then n = points end
    return n
end

function W.held(name, have, need)
    return BBB.FormatLabel("CRAFT_REAGENT_LINE", "%s  %d / %d", name, whole(have), whole(need))
end

-- Also answers whether the bags hold too few.
function W.material(name, have, need)
    have, need = whole(have), whole(need)
    local text = W.held(name, have, need)
    if need <= have then return text, false end
    return warnGlyph() .. " " .. text, true
end

-- A unit price with its source and age: "5s 68c each · updated 3 m ago". `named` adds which price
-- it is.
function W.each(figure, named)
    local each = safe(V.kit.eachText(BBB, figure)) or ""
    local word = named and W.figureWord(figure.basis) or nil
    if word ~= nil then
        local age = safe(BBB:CraftFigureText(figure, true))
        each = BBB.FormatLabel("CRAFT_FIGURE_EACH_SOURCE", "each · %s",
            age ~= nil and (word .. BBB.JoinSeparator() .. age) or word)
    end
    local unit = inlineMoney(figure.copper)
    if unit == nil then return each end
    return unit .. " " .. each
end

-- A merchant's price another character saw, with that said first; nil for any other figure.
function W.sharedShort(figure)
    if figure.basis ~= "vendor" or not figure.shared or not callable(BBB.CraftFigureAgeText) then return nil end
    return (safe(BBB:CraftFigureAgeText(figure)))
end

-- Shorter and shorter words for a line too narrow for the whole source; nil where the figure has no
-- age.
function W.eachForms(figure, named)
    local age = safe(BBB:CraftFigureText(figure, true))
    if age == nil then return nil end
    local word = named and W.figureWord(figure.basis) or nil
    local unit = inlineMoney(figure.copper)
    local function led(words) return unit ~= nil and (unit .. " " .. words) or words end
    local forms = { W.each(figure, named), led(word ~= nil and (word .. BBB.JoinSeparator() .. age) or age) }
    for _, words in ipairs({ W.sharedShort(figure) or false, W.age(figure) or false }) do
        if words then forms[#forms + 1] = led(words) end
    end
    return forms
end

-- The same for a one-off purchase, whose unit price stands in the money column.
function W.eachTextForms(figure)
    local full, bare = safe(V.kit.eachText(BBB, figure)), W.age(figure)
    if full == nil or bare == nil then return nil end
    local forms = { full, W.sharedShort(figure) }
    forms[#forms + 1] = bare
    return forms
end

-- A recipe that binds has only a merchant's price.
function W.merchantAsks(vm, learn)
    return vm.figures == true and type(learn.figure) == "table" and learn.figure.basis == "vendor"
end

function W.figureWord(basis)
    if basis == "market" then return label("UI_SOURCE_MARKET", "market value") end
    if basis == "buyout" then return label("UI_SOURCE_MIN_BUYOUT", "min buyout") end
    if basis == "vendor" then return label("CRAFT_FIGURE_VENDOR", "vendor") end
    return nil
end

function W.figureName(basis)
    if basis == "market" then return label("MARKET_COL_MARKET", "Market value") end
    if basis == "buyout" then return label("MARKET_COL_BUYOUT", "Min buyout") end
    return label("CRAFT_LEVEL_HOVER_VENDOR", "Vendor")
end

-- Priced by the other auction figure than the page's rule: the player's exception, or a fallback.
function W.otherFigure(vm, entry)
    local all = type(vm.basis) == "table" and vm.basis.all or nil
    local basis = entry.basis or (type(entry.figure) == "table" and entry.figure.basis) or nil
    return all ~= nil and (basis == "market" or basis == "buyout") and basis ~= all
end

-- A figure's age for the Updated column; nil where it has no stamp.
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

-- A minute at least; nil for none.
function W.casting(seconds)
    seconds = tonumber(seconds)
    if seconds == nil or seconds ~= seconds or seconds <= 0 or not callable(BBB.AgeSpanText) then
        return nil
    end
    local ok, text = pcall(BBB.AgeSpanText, seconds < 60 and 60 or seconds, { units = 2 })
    return ok and type(text) == "string" and text ~= "" and text or nil
end

function W.covers(n)
    if whole(n) == 1 then return label("CRAFT_LEVEL_HELD_COVERS_ONE", "You hold enough for 1 craft") end
    return BBB.FormatLabel("CRAFT_LEVEL_HELD_COVERS", "You hold enough for %s crafts", count(n))
end

function W.sincePoint(step)
    if whole(step.made) == 1 then return label("CRAFT_LEVEL_MADE_SINCE_ONE", "1 made since the last point") end
    return BBB.FormatLabel("CRAFT_LEVEL_MADE_SINCE", "%s made since the last point", count(step.made))
end

function W.toolMade(tool)
    return BBB.FormatLabel("CRAFT_LEVEL_TOOL_MADE_AT", "%s: made at step %d", itemName(tool.item),
        whole(tool.at))
end

function W.nCrafts(n)
    if whole(n) == 1 then return label("CRAFT_LEVEL_N_CRAFTS_ONE", "1 craft") end
    return BBB.FormatLabel("CRAFT_LEVEL_N_CRAFTS", "%s crafts", count(n))
end

function W.nPoints(n)
    if whole(n) == 1 then return label("CRAFT_LEVEL_N_POINTS_ONE", "1 point") end
    return BBB.FormatLabel("CRAFT_LEVEL_N_POINTS", "%s points", count(n))
end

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
    elseif why == "left_out" then
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_LEFT_OUT", "Points %d to %d need a recipe you left"
            .. " out.", whole(gap.from), whole(gap.to))
    elseif why == "standing" then
        local standing, faction = V.needWords(gap.need or gap.gapNeed)
        if standing == nil then
            return BBB.FormatLabel("CRAFT_LEVEL_GAP_REPUTATION", "Points %d to %d need more reputation.",
                whole(gap.from), whole(gap.to))
        end
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_STANDING", "Points %d to %d need %s with %s.",
            whole(gap.from), whole(gap.to), standing, faction)
    end
    return BBB.FormatLabel("CRAFT_LEVEL_GAP_NONE", "No recipe gives points %d to %d.", whole(gap.from),
        whole(gap.to))
end

-- ── Recipes behind a standing or Merchant's Favor, and the ranks' fees ───────

-- The standing and the faction in the client's own words, or nil where it did not name both.
function V.needWords(need)
    if type(need) ~= "table" then return nil end
    local standing, faction = safe(need.label, M.NAME_BYTES), safe(need.name, M.NAME_BYTES)
    if standing == nil or faction == nil then return nil end
    return standing, faction
end

function V.needText(need)
    local standing, faction = V.needWords(need)
    if standing == nil then return label("CRAFT_LEVEL_NEEDS_REPUTATION", "Needs more reputation") end
    return BBB.FormatLabel("CRAFT_LEVEL_NEEDS_STANDING", "Needs %s with %s", standing, faction)
end

-- Merchant's Favor is a count of tokens, not money.
function V.favorText(n)
    return BBB.FormatLabel("CRAFT_LEVEL_FAVOR_COST", "%s Merchant's Favor", count(n))
end

function W.seen(at, shared)
    local age = nil
    if callable(BBB.ScanAgeText) then
        local ok, text = pcall(BBB.ScanAgeText, BBB, at)
        if ok and type(text) == "string" and text ~= "" then age = text end
    end
    if age == nil then return nil end
    if shared then return BBB.FormatLabel("TRAINER_FEE_SEEN_BY_OTHER", "seen by another character · %s", age) end
    return BBB.FormatLabel("CRAFT_LEVEL_SEEN_AT_TRAINER", "seen at a trainer · %s", age)
end

-- The same with the age alone after it, for a line that says trainer already and is short of room.
function W.seenForms(at, shared)
    local seen = W.seen(at, shared)
    return seen ~= nil and { seen, BBB:ScanAgeText(at) } or nil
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

-- For a rank no trainer teaches: the book or the quest that gives it. nil where it is trained.
function W.rankSentence(vm, at)
    return UI.OpenOnCapital(ask("LevelingRankWords", vm.line, whole(at)))
end

-- The line under the heading, drawn only to warn of what the page does not show: with no
-- figures, that the route is kept and why; otherwise the first two of the next rank (at the
-- end of the one trained, or once a trainer would teach it), the first gap, the steps that
-- need a tool nothing prices and what is left out for a missing price. A guessed step says
-- so on its own mark and hover and on the card's fee line, and recipes waiting for a trainer
-- on the card's hover. Nothing to warn about draws nothing.
function W.banner(vm)
    if not vm.figures then
        return label("CRAFT_LEVEL_BANNER_NO_FIGURES", "Route kept from your last prices.") .. " "
            .. W.noPrices()
    end
    local parts = {}
    if vm.preview then parts[1] = W.preview() end
    if (tonumber(vm.maxRank) or 0) < (tonumber(vm.target) or 0)
        and (tonumber(vm.skill) or 0) >= (tonumber(vm.maxRank) or 0) then
        parts[#parts + 1] = W.rankSentence(vm, vm.maxRank)
            or BBB.FormatLabel("CRAFT_LEVEL_RANK_CEILING", "Train the next rank to pass %d.", whole(vm.skill))
    elseif vm.rankOpen then
        parts[#parts + 1] = W.nextRank(vm, vm.maxRank)
    end
    if vm.firstGap ~= nil then parts[#parts + 1] = W.gap(vm.firstGap) end
    if #parts < 2 then parts[#parts + 1] = W.toolsUnpriced(vm.toolsUnpriced) end
    if #parts < 2 then parts[#parts + 1] = W.mail(vm) end
    if #parts < 2 then parts[#parts + 1] = W.leftOut(vm.leftOut) end
    if #parts == 0 then return nil end
    return table.concat(parts, " ", 1, math.min(2, #parts))
end

-- Nothing is left to buy and some of it is still in the mail.
function W.mail(vm)
    local mats = type(vm.materials) == "table" and vm.materials.rows or {}
    local waiting = false
    for _, row in ipairs(mats) do
        if whole(row.buy) > 0 then return nil end
        if whole(row.fromMail) > 0 then waiting = true end
    end
    if not waiting then return nil end
    return label("CRAFT_LEVEL_COLLECT_MAIL", "Collect your mail.")
end

function W.trainerWait(vm)
    local out = vm.leftOut
    local trainer = type(out) == "table" and whole(out.trainer) or 0
    if trainer == 1 then
        return label("CRAFT_LEVEL_LEFT_OUT_TRAINER_ONE",
            "1 recipe is left out until you see it at a trainer.")
    elseif trainer > 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_LEFT_OUT_TRAINER",
            "%s recipes are left out until you see them at a trainer.", count(trainer))
    end
    return nil
end

function W.toolsUnpriced(out)
    if type(out) ~= "table" or (tonumber(out.steps) or 0) <= 0 then return nil end
    local names = W.names(out.items)
    if names == nil then return nil end
    if whole(out.steps) == 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_TOOL_UNPRICED_ONE", "1 step needs a tool: no price for %s.",
            names)
    end
    return BBB.FormatLabel("CRAFT_LEVEL_TOOL_UNPRICED", "%s steps need a tool: no price for %s.",
        count(out.steps), names)
end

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

-- The list's title where it has no route, and a reason only where the title does not say it.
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
        local gap = vm.firstGap
        local why = type(gap) == "table" and (gap.why or gap.gapWhy) or nil
        return BBB.FormatLabel("CRAFT_LEVEL_GAP_TITLE", "Nothing to craft from %d",
            whole(vm.skill)),
            (why == "veins" or why == "unpriced" or why == "left_out" or why == "standing")
                and W.gap(gap) or nil
    elseif state == "at_cap" then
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
    elseif cause == "shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_NO_SCAN", "No market prices yet.")
    elseif cause == "lapsed_shut" then
        return label("CRAFT_OVERLAY_NO_PRICES_LAPSED", "Your prices have expired.")
    end
    return label("CRAFT_LEVEL_NO_PRICES_SCAN", "Scan the auction house.")
end

-- ── The Status marks ────────────────────────────────────────────────────────
-- One per row, the first that applies: Train rank (Read book or Do quest where no trainer teaches
-- it), Needs tool, Learn (seen, from a skill still ahead or not, a guess, or from a recipe item of his in the
-- bank or the mail), Buy recipe, Place
-- station, Known; a gap row's muted mark has no word. "Ready" is the Queue tab's word for a craft
-- the bags cover, so a known step here says Known, the current one included, and so does the one
-- cast of a cooldown recipe, which the route holds only while it is ready.
local MARK = {
    rank = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_RANK", "Train rank") end },
    book = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_RANK_BOOK", "Read book") end },
    quest = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_RANK_QUEST", "Do quest") end },
    learn = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_LEARN", "Learn") end },
    -- Only a skill a trainer has shown is said; a guess keeps the plain word.
    learnAt = { state = "info",
        word = function(step)
            return BBB.FormatLabel("CRAFT_LEVEL_MARK_LEARN_AT", "Learn at %d", whole(step.learn.skill))
        end },
    learnFrom = { state = "info",
        word = function(step)
            return label("CRAFT_LEVEL_MARK_LEARN", "Learn") .. BBB.JoinSeparator() .. BBB.CraftHeldText(step.learn.place)
        end },
    unseen = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_LEARN", "Learn") end },
    scroll = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_RECIPE", "Buy recipe") end },
    station = { state = "info",
        word = function() return label("CRAFT_LEVEL_MARK_STATION", "Place station") end },
    tool = { state = "warn",
        word = function() return label("CRAFT_LEVEL_MARK_TOOL", "Needs tool") end },
    known = { state = "muted",
        word = function() return label("CRAFT_LEVEL_MARK_KNOWN", "Known") end },
}

local function atRankCeiling(vm)
    local skill, rank, target = tonumber(vm.skill) or 0, tonumber(vm.maxRank) or 0,
        tonumber(vm.target) or 0
    return rank < target and skill >= rank
end

-- "book" or "quest" for a rank no trainer teaches, else nil.
function V.rankHow(vm, step)
    return (ask("LevelingRankSource", vm.line, type(step.rank) == "table" and step.rank.at or vm.maxRank))
end

local function markOf(vm, step)
    if step.gap then return "gap" end
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then return V.rankHow(vm, step) or "rank" end
    -- A tool held nowhere stops the step before anything else it owes.
    if type(step.tools) == "table" and #step.tools > 0 then return "tool" end
    for _, mark in ipairs(type(step.marks) == "table" and step.marks or {}) do
        if mark == "learn" then
            local learn = step.learn
            -- A recipe item he has already is learned, not bought.
            if type(learn) == "table" and learn.kind == "scroll" and not learn.held then
                return "scroll"
            end
            if type(learn) == "table" and learn.place ~= nil then return "learnFrom" end
            if type(learn) == "table" and learn.seen == false then return "unseen" end
            if type(learn) == "table" and learn.kind == "trainer" and learn.seen
                and (tonumber(learn.skill) or 0) > (tonumber(vm.skill) or 0) then
                return "learnAt"
            end
            return "learn"
        elseif mark == "scroll" or mark == "station" then
            return mark
        end
    end
    if step.known then return "known" end
    return "unseen"
end

--- The Status word for what a step needs before it can be crafted; nil for a step that is ready and
--- for a gap. `vm` is the page's model or a `BBB:LevelingBannerRoute` answer.
function BBB:LevelingStepWord(vm, step)
    local key = markOf(vm, step)
    local mark = key ~= "known" and MARK[key] or nil
    return mark ~= nil and mark.word(step) or nil
end

-- ── The list's columns ──────────────────────────────────────────────────────
--
-- Rows keep the route's order. In a narrow list the column with the highest `priority` drops first.
local LEVEL_COLUMNS = {
    -- Holds the step's leave-out press.
    { key = "leave", cell = "text", width = M.LEAVE, sortable = false },
    { key = "span", titleKey = "CRAFT_LEVEL_COL_SKILL", titleFallback = "Skill", cell = "text",
        width = 60, sample = "300 – 300", justify = "RIGHT", sortable = false, required = true },
    { key = "recipe", titleId = "RECIPE", cell = "item", flex = true, min = 130,
        sortable = false },
    { key = "crafts", titleKey = "CRAFT_LEVEL_COL_CRAFTS", titleFallback = "Crafts",
        cell = "num", width = 52, justify = "RIGHT", priority = 4, sortable = false },
    { key = "chance", titleKey = "CRAFT_LEVEL_COL_CHANCE", titleFallback = "Chance",
        cell = "badge", width = 76, sample = "! 100 – 100%", priority = 5, sortable = false },
    { key = "cost", titleKey = "CRAFT_LEVEL_COL_COST", titleFallback = "Cost", cell = "money",
        priority = 2, sortable = false },
    { key = "status", titleId = "STATUS", cell = "badge", width = M.STATUS, priority = 3,
        lead = true, sortable = false },
}
BBB.CRAFT_LEVEL_COLUMNS = LEVEL_COLUMNS

-- Kept by width, so a fill that changes nothing hands the list the set it already has.
local laidSets = {}

-- The recipe column's floor rises to its longest name, up to this, so a narrow list drops Chance
-- and Crafts before it cuts a name.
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

-- The marks whose longer word the rows say, by the set the list is laid with: "Learn · In your mail" gives way
-- before "Learn at 45" does.
V.LONGER = { wide = { learnFrom = true, learnAt = true }, skill = { learnAt = true }, plain = {} }

-- The steps' columns at the list's width: the first of the provider's sets, from the longest Status words to the
-- bare "Learn", that lays Status whole and costs no other column. The rows then say that set's words.
function V.stepSet(list, provider, width)
    local plain, without = provider.plain, nil
    provider.longer = V.LONGER.plain
    if plain == nil then return provider.columns end
    for _, which in ipairs({ "wide", "skill" }) do
        local set, fits = provider[which], true
        if set ~= nil and set ~= plain and callable(UI.ListShownFor) then
            local shown, laid = UI.ListShownFor(list, set, width)
            without = without or UI.ListShownFor(list, plain, width) or {}
            for key in pairs(shown and without or {}) do
                if not shown[key] then fits = false end
            end
            for _, column in ipairs(set) do
                if column.key == "status" and laid ~= nil and laid.status ~= nil and laid.status < column.width then
                    fits = false
                end
            end
        end
        if set ~= nil and fits then
            provider.longer = V.LONGER[which]
            return set
        end
    end
    return plain
end

-- After a resize the choice is made again.
function V.stepRelay(list, width)
    local provider = V.provider
    if provider == nil then return end
    local set = V.stepSet(list, provider, width)
    if set ~= provider.columns then
        provider.columns = set
        call(list, "SetProvider", provider)
    end
end

-- ── The provider ────────────────────────────────────────────────────────────
--
-- Every string is written at the fill; `bind` formats nothing.
local function makeProvider()
    local provider = {
        columns = LEVEL_COLUMNS,
        cache = UI.RowCache(LEVEL_COLUMNS),
        rows = {}, index = {}, money = {}, crafts = {},
        chanceTone = {}, chanceWord = {}, mark = {}, hover = {}, trip = {},
        endsAt = nil, endsSpaced = nil, endsTight = nil, longer = V.LONGER.plain,
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache, step = self.cache, self.rows[id]
        V.bindLeave(row, step)
        V.bindTrip(row, self.trip[id])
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
        cell = cells.chance
        if cell ~= nil then
            local tone = self.chanceTone[id]
            cell:SetState(tone or "muted")
            if tone == nil then
                -- Clear the mark but keep its empty slot, so every word starts at one x.
                if cell.glyph then cell.glyph:Clear() end
                call(cell.glyphMark, "Hide")
            end
            if not step.gap and cell.text then cell.text:SetResolver(self.chanceWord[id]) end
        end
        cell = cells.cost
        if cell ~= nil then
            local value = self.money[id]
            -- Cells are reused: one that showed the step the gold ends on gets its ink back.
            if cell.levelEnds and id ~= self.endsAt then
                cell.levelEnds = nil
                call(cell, "SetInk", "text.hi")
            end
            -- A step can come out ahead, because held materials count at a vendor's price: show the
            -- sign, never the missing mark.
            if id == self.endsAt then
                cell.levelEnds = true
                cell:SetResolver(cell._tight and self.endsTight or self.endsSpaced)
                paintInk(cell, "warn")
            elseif type(value) == "number" and value < 0 and callable(cell.SetSignedCopper) then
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
                local word = self.markWord[id]
                if word ~= nil and not self.longer[self.mark[id]] then word = MARK.learn.word end
                if cell.text then cell.text:SetResolver(word or spec.word) end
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

-- Costs that To buy leaves out because nobody has seen them. `book`: a rank's book is among them.
function W.unseen(n, book)
    if n == 1 then
        return book and label("CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK_ONE", "plus 1 cost not known yet")
            or label("CRAFT_LEVEL_ONE_OFF_UNSEEN_ONE", "plus 1 trainer fee not known yet")
    elseif n > 1 then
        return book and BBB.FormatLabel("CRAFT_LEVEL_ONE_OFF_UNSEEN_BOOK", "plus %d costs not known yet", whole(n))
            or BBB.FormatLabel("CRAFT_LEVEL_ONE_OFF_UNSEEN", "plus %d trainer fees not known yet", whole(n))
    end
    return nil
end

-- The age of the oldest price behind the step's cost; nil for none.
function W.stepStamp(step)
    if not callable(BBB.CraftOldestText) then return nil end
    local parts = {}
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        if type(entry.figure) == "table" then parts[#parts + 1] = { figure = entry.figure } end
    end
    local learn, station, rank = step.learn, step.station, step.rank
    if type(rank) == "table" and type(rank.figure) == "table" then parts[#parts + 1] = { figure = rank.figure } end
    if type(learn) == "table" and not learn.held and type(learn.figure) == "table" then
        parts[#parts + 1] = { figure = learn.figure }
    end
    if type(station) == "table" and type(station.figure) == "table" then
        parts[#parts + 1] = { figure = station.figure }
    end
    for _, tool in ipairs(type(step.tools) == "table" and step.tools or {}) do
        if type(tool.figure) == "table" then parts[#parts + 1] = { figure = tool.figure } end
    end
    local makes = type(step.makes) == "table" and step.makes or {}
    if type(makes.dust) == "table" and whole(makes.left) > 0 then parts[#parts + 1] = { figure = makes.dust } end
    if #parts == 0 then return nil end
    local ok, text = pcall(BBB.CraftOldestText, BBB, { parts = parts }, true)
    return ok and text or nil
end

-- A step's material as a hover's flat triples, onto `out`: held over needed with its total, then its
-- unit price with its source and age.
function W.materialHover(out, vm, entry)
    local n, text = #out, W.material(itemName(entry.item), entry.have, entry.need)
    if vm.figures and type(entry.figure) == "table" and V.kit then
        out[n + 1], out[n + 2], out[n + 3] = "pair", text, inlineMoney(entry.total) or false
        out[n + 4], out[n + 5], out[n + 6] = "age", W.each(entry.figure, W.otherFigure(vm, entry)), false
    else
        out[n + 1], out[n + 2], out[n + 3] = "text", text, false
    end
end

-- Flat triples (kind, text, figure). `gold` is the copper carried, given on the step it runs out
-- at; `need` is the route's cost up to that step's end.
local function hoverFor(vm, step, gold, need)
    local out = {}
    local function put(kind, a, b)
        if type(a) ~= "string" or a == "" then return end
        out[#out + 1], out[#out + 2], out[#out + 3] = kind, a, b or false
    end
    if step.gap then
        put("text", W.gap({ from = step.from, to = step.to, why = step.gapWhy, need = step.gapNeed }))
        return out
    end
    local name = W.profession(vm)
    put("pair", label("CRAFT_LEVEL_COL_SKILL", "Skill"), W.span(step.from, step.to))
    put("pair", label("CRAFT_LEVEL_COL_CRAFTS", "Crafts"),
        BBB.FormatLabel("CRAFT_LEVEL_HOVER_CRAFTS", "about %s; up to %s if unlucky",
            count(W.crafts(step)), count(step.crafts90)))
    if step.current and tonumber(step.made) ~= nil then put("text", W.sincePoint(step)) end
    put("pair", label("CRAFT_LEVEL_COL_CHANCE", "Chance"), W.chance(step))
    if (tonumber(step.seconds) or 0) >= 60 then
        put("pair", label("CRAFT_LEVEL_HOVER_TIME", "Crafting time"), W.casting(step.seconds))
    end
    if vm.figures and type(step.cost) == "number" then
        put("pair", label("CRAFT_LEVEL_COL_COST", "Cost"), inlineMoney(step.cost))
        put("age", W.stepStamp(step))
    end
    if gold ~= nil then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_GOLD_ENDS",
            "You need %s by the end of this step and carry %s.", inlineMoney(need) or "",
            inlineMoney(gold) or ""))
    end
    if step.longShot then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_LONG_SHOT", "Slow step: near %d, each"
            .. " point takes about %d crafts.", whole(step.to), whole(step.longShotCrafts)))
    end
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then
        local at = type(step.rank) == "table" and step.rank.at or vm.maxRank
        put("text", W.rankSentence(vm, at)
            or BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", whole(at)))
        local rank = type(step.rank) == "table" and step.rank or {}
        local seen = W.seen(rank.seen)
        if vm.figures and type(rank.figure) == "table" then
            put("pair", itemName(rank.item), inlineMoney(rank.figure.copper))
            put("age", BBB:CraftFigureText(rank.figure, true))
        end
        if vm.figures and type(rank.fee) == "number" and seen ~= nil then
            put("pair", label("CRAFT_LEVEL_FEE", "Fee"), inlineMoney(rank.fee))
            put("age", seen)
        end
        if rank.short then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_RANK_LEVEL", "The next rank needs character level %d.",
                whole(rank.level)))
        end
    end
    local learn = step.learn
    if type(learn) == "table" and learn.kind == "trainer" and learn.seen then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_TRAINER", "Learn it from a %s trainer from skill %d.",
            name, whole(learn.skill)))
        -- A fee is shown only beside where it was seen.
        local seen = W.seen(learn.at, learn.shared)
        if vm.figures and type(learn.fee) == "number" and seen ~= nil then
            put("pair", label("CRAFT_LEVEL_FEE", "Fee"), inlineMoney(learn.fee))
            put("age", seen)
        end
    elseif type(learn) == "table" and learn.kind == "trainer" then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_UNSEEN",
            "No trainer has shown you this yet: skill %d is a guess and"
            .. " its fee is not counted.", whole(learn.skill)))
    elseif type(learn) == "table" and learn.kind == "scroll" and learn.held then
        -- His already: learned, not bought, as the detail says.
        local scroll = itemName(learn.item)
        if learn.place == nil then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_USE_RECIPE", "Use %s from your bags", scroll))
        else
            put("pair", scroll, BBB.CraftHeldText(learn.place))
        end
        if tonumber(learn.level) ~= nil then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_LEVEL", "%s needs character level %d.", scroll,
                whole(learn.level)))
        end
    elseif type(learn) == "table" and learn.kind == "scroll" then
        local scroll = itemName(learn.item)
        put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_RECIPE", "Learn it from %s.", scroll))
        if whole(learn.favor) > 0 then
            put("pair", scroll, V.favorText(learn.favor))
        elseif learn.bop and not W.merchantAsks(vm, learn) then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_BOUND",
                "%s binds when picked up: no auction price.", scroll))
        elseif vm.figures and type(learn.figure) == "table" then
            put("pair", scroll, inlineMoney(learn.figure.copper))
            put("age", BBB:CraftFigureText(learn.figure, true))
        end
        local standing, faction = V.needWords(learn.need)
        if learn.rep and standing ~= nil then
            put("text", BBB.FormatLabel("CRAFT_LEVEL_HOW_STANDING", "%s needs %s with %s.", scroll,
                standing, faction))
        elseif learn.rep then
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
    for _, tool in ipairs(type(step.tools) == "table" and step.tools or {}) do
        put("text", BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", itemName(tool.item)))
    end
    for _, tool in ipairs(type(step.toolsMade) == "table" and step.toolsMade or {}) do
        put("text", W.toolMade(tool))
    end
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        W.materialHover(out, vm, entry)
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

-- ── The gold to bring ───────────────────────────────────────────────────────

function V.gold()
    local copper = BBB.PlainValue(BBB.ClientCall(rawget(_G, "GetMoney")))
    if type(copper) ~= "number" or copper ~= copper or copper < 0 then return nil end
    return math.floor(copper)
end

-- What the route still costs in cash, spares included, kept while its model stands. `steps[k]` is
-- step k's share.
function V.cashOf(vm)
    local held = V.cashHeld
    if held ~= nil and held.vm == vm then return held end
    local steps = type(vm.steps) == "table" and vm.steps or {}
    local out = { vm = vm, auction = 0, merchant = 0, fees = 0, all = 0, steps = {} }
    -- Whatever no step claims falls to the last step crafted.
    local uses, last = {}, #steps
    while last > 1 and steps[last].gap do last = last - 1 end
    for k, step in ipairs(steps) do
        for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
            uses[entry.item] = uses[entry.item] or {}
            table.insert(uses[entry.item], { at = k, short = whole(entry.short) })
        end
        local rank = type(step.rank) == "table" and step.rank or {}
        out.steps[k] = (tonumber(step.lessons) or 0) + (tonumber(rank.fee) or 0)
        out.fees = out.fees + out.steps[k]
    end
    local function share(at, copper)
        if out.steps[at] ~= nil then out.steps[at] = out.steps[at] + copper end
    end
    local rows = type(vm.materials) == "table" and vm.materials.rows or {}
    for _, row in ipairs(rows) do
        local total = tonumber(row.total) or 0
        local kind = row.merchant and "merchant" or "auction"
        out[kind] = out[kind] + total
        local list, buy = uses[row.item] or {}, whole(row.buy)
        if row.oneOff or #list == 0 then
            share(tonumber(row.at) or last, total)
        else
            -- Split by units; the last step takes the remainder, so the shares add up.
            local units, given = 0, 0
            for i, use in ipairs(list) do
                units = units + use.short
                local upTo = i == #list and total
                    or (buy > 0 and math.min(total, math.floor(total * units / buy)) or 0)
                share(use.at, upTo - given)
                given = upTo
            end
        end
    end
    out.all = out.auction + out.merchant + out.fees
    V.cashHeld = out
    return out
end

-- The step at which the gold carried runs out, that gold, and the cash needed through that step.
-- nil where the gold covers the route or is unknown.
function V.goldEnds(vm)
    if vm.figures ~= true or type(vm.materials) ~= "table" then return nil end
    local gold, cash = V.gold(), V.cashOf(vm)
    if gold == nil or cash.all <= gold then return nil end
    local sum = 0
    for k, copper in ipairs(cash.steps) do
        sum = sum + copper
        if sum > gold then return k, gold, sum end
    end
    return nil
end

-- In the list's two money forms, spaced and tight.
function V.endsWords(copper)
    local function form(tight)
        local text = UI.MONEY_MISSING or ""
        if type(copper) == "number" and callable(BBB.FormatMoneyIcons) and callable(UI.CompactMoney) then
            local ok, line = pcall(BBB.FormatMoneyIcons, BBB, copper < 0 and -copper or copper)
            line = ok and type(line) == "string"
                and UI.CompactMoney(line, callable(UI.CoinSize) and UI.CoinSize() or nil, nil, tight) or nil
            if line ~= nil then text = (copper < 0 and "-" or "") .. line end
        end
        return warnGlyph() .. " " .. text
    end
    local spaced, tight = form(nil), form(true)
    return function() return spaced end, function() return tight end
end

local function fillProvider(provider, vm)
    local steps = vm ~= nil and vm.state == "route" and type(vm.steps) == "table" and vm.steps
        or {}
    provider.rows = steps
    provider.money, provider.crafts, provider.hover = {}, {}, {}
    provider.chanceTone, provider.chanceWord, provider.mark, provider.trip = {}, {}, {}, {}
    provider.markWord = {}
    local cache = provider.cache
    cache:InvalidateAll()
    local endsAt, gold, need = nil, nil, nil
    if #steps > 0 then endsAt, gold, need = V.goldEnds(vm) end
    provider.endsAt = endsAt
    local figures = vm ~= nil and vm.figures == true
    -- The Status words of the list's sets (V.stepSet); `skill` only where a pattern's place is among them.
    local chanceWords, words, elsewhere = {}, { wide = {}, skill = {}, plain = {} }, false
    for i = 1, #steps do
        local step = steps[i]
        cache:Set(i, "span", W.span(step.from, step.to))
        if step.gap then
            local gapRow = label("CRAFT_LEVEL_GAP_ROW", "No recipe gives these points")
            if step.gapWhy == "veins" then
                gapRow = label("CRAFT_LEVEL_GAP_ROW_VEINS", "Mining veins: nothing to craft")
            elseif step.gapWhy == "unpriced" then
                gapRow = label("CRAFT_LEVEL_GAP_ROW_UNPRICED", "No recipe with a price gives these points")
            elseif step.gapWhy == "left_out" then
                gapRow = label("CRAFT_LEVEL_GAP_ROW_LEFT_OUT", "Needs a recipe you left out")
            elseif step.gapWhy == "standing" then
                gapRow = V.needText(step.gapNeed)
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
            if i == endsAt then provider.endsSpaced, provider.endsTight = V.endsWords(step.cost) end
        end
        local mark = markOf(vm, step)
        provider.mark[i] = mark
        provider.trip[i] = V.tripOf(vm, step)
        if MARK[mark] ~= nil then
            local word, longer = MARK[mark].word(step), V.LONGER.wide[mark]
            elsewhere = elsewhere or mark == "learnFrom"
            for which, says in pairs(V.LONGER) do
                table.insert(words[which], longer and not says[mark] and MARK.learn.word() or word)
            end
            if longer then provider.markWord[i] = function() return word end end
        end
        provider.hover[i] = hoverFor(vm, step)
        provider.index[i] = i
    end
    if endsAt ~= nil then provider.hover[endsAt] = hoverFor(vm, steps[endsAt], gold, need) end
    for i = #steps + 1, #provider.index do provider.index[i] = nil end
    local kit = V.kit
    local chanceWidth = kit and kit.badgeWidth(BBB, chanceWords) or nil
    -- At its own words only: the materials list follows this width and never the other way, so
    -- lining the two up costs the steps no column.
    local widths = {}
    if not elsewhere then words.skill = nil end
    for which, list in pairs(kit and words or {}) do widths[which] = kit.badgeWidth(BBB, list) end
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
    for which in pairs(V.LONGER) do
        -- A word past the widest the column is ever laid (columnsFor) stands on the hover alone.
        local width = widths[which]
        local over = width ~= nil and width > 2 * M.STATUS and width ~= widths.plain
        provider[which] = words[which] and not over and columnsFor(figures, chanceWidth, width, nameWidth) or nil
    end
    provider.columns = provider.wide or provider.skill or provider.plain
end

-- ── The route's materials ───────────────────────────────────────────────────
--
-- The counts and the money never drop and are never cut: in a narrow window the column heads give
-- way first, then the item's name. Priced by stands last, as Status does above, so Total lines up
-- with Cost.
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

-- One width for all three words, so a change of pricing never moves the column.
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

-- The width a column's head needs to stand whole; nil where it cannot say.
function V.headNeed(column)
    local probe = V.headProbe
    if probe == nil then return nil end
    local words
    if column.titleId ~= nil and callable(UI.ColumnLabel) then
        words = UI.ColumnLabel(column.titleId)
    else
        words = label(column.titleKey, column.titleFallback)
    end
    probe:SetUntrusted(words)
    local width = widthOf(probe)
    probe:Clear()
    return width > 0 and math.ceil(width) or nil
end

-- `heads` says which count columns keep a whole head: "full" (or nil) both, "short" both with Have
-- for Have / Need, "spare" only Have, "counts" neither.
function V.matColumnsFor(haveWidth, basisWidth, most, nameWidth, ageWidth, spareWidth, heads)
    local status = nil
    for _, column in ipairs(V.provider and V.provider.columns or {}) do
        if column.key == "status" then status = column.width end
    end
    heads = heads or "full"
    local key = tostring(haveWidth) .. ":" .. tostring(basisWidth) .. ":" .. tostring(most.each)
        .. ":" .. tostring(most.total) .. ":" .. tostring(status) .. ":" .. tostring(nameWidth)
        .. ":" .. tostring(ageWidth) .. ":" .. tostring(spareWidth) .. ":" .. heads
    local held = V.matSets[key]
    if held ~= nil then return held end
    local out = {}
    for index = 1, #V.MAT_COLUMNS do
        local column, wider = V.MAT_COLUMNS[index], {}
        for k, value in pairs(column) do wider[k] = value end
        if column.key == "item" and nameWidth ~= nil and nameWidth > column.min then
            wider.min = math.min(nameWidth, RECIPE_MAX)
        elseif column.key == "have" and haveWidth ~= nil then
            if heads ~= "full" then
                wider.titleId, wider.titleKey, wider.titleFallback = "HAVE", nil, nil
            end
            -- `figure` is the least the list may cut the column to.
            local floor = math.max(haveWidth, heads ~= "counts" and V.headNeed(wider) or 0)
            wider.figure = floor
            if floor > column.width then wider.width = floor end
        elseif column.key == "spare" and haveWidth ~= nil then
            local headHeld = heads == "full" or heads == "short"
            local floor = math.max(spareWidth or 0, headHeld and V.headNeed(wider) or 0)
            wider.figure = floor > 0 and floor or nil
            if floor > column.width then wider.width = floor end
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

-- Whether every column that never drops fits at its floor, with hidden columns left out and money
-- in its compact form.
function V.matFits(list, set, width)
    width = tonumber(width)
    if width == nil or width <= 0 or not callable(UI.ListDeclaredWidth) then return true end
    local floors = {}
    for _, column in ipairs(set) do
        local hidden = callable(UI.ListColumnHidden) and UI.ListColumnHidden(list, column.key)
        if (tonumber(column.priority) or 1) <= 1 and not hidden then
            local floor = {}
            for k, value in pairs(column) do floor[k] = value end
            if tonumber(column.figure) ~= nil then floor.width, floor.sample = column.figure, nil end
            floors[#floors + 1] = floor
        end
    end
    local ok, need = pcall(UI.ListDeclaredWidth, floors, nil, true)
    return not ok or type(need) ~= "number" or need <= width
end

-- The fullest heads that fit.
function V.matSetFor(list, args, width)
    local set
    for _, heads in ipairs({ "full", "short", "spare", "counts" }) do
        set = V.matColumnsFor(args[1], args[2], args[3], args[4], args[5], args[6], heads)
        if heads == "counts" or V.matFits(list, set, width) then return set end
    end
    return set
end

function V.matRelay(list, width)
    local provider = V.matProvider
    local args = provider ~= nil and provider.matArgs or nil
    if args == nil then return end
    local set = V.matSetFor(list, args, tonumber(width) or call(list, "LaidWidth"))
    if set ~= provider.columns then
        provider.columns = set
        call(list, "SetProvider", provider)
    end
end

-- A row's id is its item, so a re-price that reorders the rows keeps it.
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

    -- Cells are reused, so every bind sets the ink again.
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
        -- A row the bags fully cover is muted.
        local low = self.covered[id]
        local cell = cells.item
        if cell ~= nil and callable(cell.BindItem) then cell:BindItem(entry.item, cache:Get(id, "item")) end
        cell = cells.basis
        if cell ~= nil then
            cell:SetUntrusted(cache:Get(id, "basis"))
            -- An item priced apart from the rest stands out.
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
        -- What is to buy may stand with a merchant, whose line is said again once the client has named him.
        local row = self.byId[id] or {}
        if whole(row.buy) > 0 then
            self.heard = self.heard or function() call(V.pane.materials.list, "Rehover") end
            write:Text((ask("SellerLine", row.item, self.heard, nil, row.basis == "vendor")))
        end
    end

    function provider:RowAtOrdinal(id) return id ~= nil and self.byId[id] or nil end

    function provider:OrdinalFor(item)
        if item == nil or self.byId[item] == nil then return nil end
        return item
    end

    return provider
end

-- Every price the item has, each with its source and age; a merchant's first where that is the one
-- used.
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
                -- A merchant's list price has no day. One that another character saw says so.
                local age = figure.shared and W.age(figure) or nil
                if age ~= nil then
                    put("age", label("TRAINER_FEE_BY_OTHER", "seen by another character")
                        .. BBB.JoinSeparator() .. age)
                elseif basis ~= "vendor" or figure.at ~= nil then
                    put("age", safe(BBB:CraftFigureText(figure, true)))
                end
            end
        end
    end
    if whole(row.spare) > 0 then
        put("text", BBB.FormatLabel("CRAFT_LEVEL_SPARE_HOVER",
            "%s spare for bad luck, enough 9 times out of 10.", count(row.spare)))
    end
    -- Stacks the player locked count in Have, but the Craft press cannot use them.
    if whole(row.locked) > 0 then
        local words = label("ITEM_LOCK_REASON", "Locked")
        if callable(BBB.ItemLockMark) then words = BBB.ItemLockMark(words) end
        put("text", BBB.FormatLabel("UI_NAV_BADGE_COUNT", "%s: %d", words, whole(row.locked)))
    end
    return out
end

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
        local have = BBB.FormatLabel("CRAFT_LEVEL_HAVE_NEED", "%s / %s", count(row.have), count(row.need))
        if whole(row.coming) > 0 then
            have = have .. BBB.JoinSeparator()
                .. BBB.FormatLabel("CRAFT_LEVEL_IN_MAIL", "%s in the mail", count(row.coming))
        end
        cache:Set(id, "have", have)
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
        -- The icon and its gap take the row's height in all.
        if longest > 0 then nameWidth = math.ceil(longest) + M.ROW end
        if widest > 0 then haveWidth = math.ceil(widest) + 2 end
        if oldest > 0 then ageWidth = math.ceil(oldest) + 2 end
        if margin > 0 then spareWidth = math.ceil(margin) + 2 end
    end
    provider.matArgs = { haveWidth, V.basisNeed(), most, nameWidth, ageWidth, spareWidth }
    local list = V.pane and V.pane.materials and V.pane.materials.list or nil
    provider.columns = V.matSetFor(list, provider.matArgs, call(list, "LaidWidth"))
    V.matCount = #rows
end

-- ── Small tooltips of the view's own ────────────────────────────────────────

local function hideTip(owner)
    local tip = rawget(_G, "GameTooltip")
    if type(tip) ~= "table" or not callable(tip.Hide) then return end
    if callable(tip.GetOwner) then
        local ok, current = pcall(tip.GetOwner, tip)
        -- An owner the client will not name is not ours to hide.
        if ok and current ~= nil then
            current = BBB.PlainValue(current)
            if current == nil or current ~= owner then return end
        end
    end
    pcall(tip.Hide, tip)
end

-- `linesFn` answers flat triples, as a row's hover does.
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

local function figureRow(kit, owner, host, prefix)
    local row = kit.figureLine(host, kit.PANE.MONEY_HEIGHT, kit.PANE.NAME_WIDTH)
    owner[prefix .. "Line"] = row.line
    owner[prefix .. "Name"], owner[prefix .. "Value"], owner[prefix .. "Source"] =
        row.name, row.value, row.source
    setShown(row.line, false)
    return row
end

-- Lay figure rows at one name width and one money width: the money column's right
-- edge is one x down a column. A row's last words end where what stands at its right end begins
-- (its press, and before that the count of V.placeMore). Latched per row.
local function layRows(rows, nameWidth, valueWidth)
    local gap = M.NAME_GAP
    for _, row in ipairs(rows) do
        local last = row.more or row.press
        if row.nameWidth ~= nameWidth or row.valueLaid ~= valueWidth or row.spanLaid ~= row.spans
            or row.lastLaid ~= last then
            row.nameWidth, row.valueLaid, row.spanLaid, row.lastLaid = nameWidth, valueWidth, row.spans, last
            local line = row.line
            call(row.name, "ClearAllPoints")
            call(row.name, "SetPoint", "LEFT", line, "LEFT", 0, 0)
            if not row.spans then
                call(row.name, "SetWidth", nameWidth)
            elseif last ~= nil then
                call(row.name, "SetPoint", "RIGHT", last, "LEFT", -M.MD, 0)
            else
                call(row.name, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
            end
            call(row.value, "ClearAllPoints")
            call(row.value, "SetPoint", "LEFT", line, "LEFT", nameWidth + gap, 0)
            call(row.value, "SetWidth", valueWidth)
            call(row.source, "ClearAllPoints")
            call(row.source, "SetPoint", "LEFT", line, "LEFT", nameWidth + 2 * gap + valueWidth, 0)
            if last ~= nil then
                call(row.source, "SetPoint", "RIGHT", last, "LEFT", -M.MD, 0)
            else
                call(row.source, "SetPoint", "RIGHT", line, "RIGHT", 0, 0)
            end
        end
    end
end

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

-- Square on top and without a light edge, so the chosen tab and the card read as one surface.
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

    local head = UI.Frame(sh, { height = M.HEAD })
    summary.head = head
    stack:Add(head, { height = M.HEAD })
    if callable(UI.Dropdown) then
        summary.chooser = UI.Dropdown(head, {
            dynamic = true, width = 150, popupWidth = M.CHOOSER_POPUP, height = M.HEAD,
            point = { "LEFT", head, "LEFT", 0, 0 },
            onSelect = function(id) V.choose(id) end,
            bindRow = function(row, spec) V.bindChooserRow(row, spec) end,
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
    summary.options = UI.Button(head, { kind = "secondary", fit = true, height = M.HEAD,
        key = "CRAFT_LEVEL_ROUTE_OPTIONS", fallback = "Route options",
        point = { "LEFT", head, "LEFT", 0, 0 }, onClick = function() V.toggleOptions() end })
    setShown(summary.options, false)
    -- Shown only where the head has room for it whole. The Route options menu always has it too.
    summary.bannerCheck = callable(UI.CheckBox) and UI.CheckBox(head, { row = true, fit = true,
        faceRoom = true, height = M.HEAD, key = "CRAFT_LEVEL_BANNER_CHECK", fallback = "Step banner",
        point = { "LEFT", head, "LEFT", 0, 0 }, onToggle = function(on) V.setBanner(on) end }) or nil
    if summary.bannerCheck ~= nil then
        summary.bannerCheck._hintFn = function()
            local entry = callable(V.bannerEntry) and V.bannerEntry() or nil
            return type(entry) == "table" and callable(entry.hint) and entry.hint() or nil
        end
        setShown(summary.bannerCheck, false)
    end
    summary.bar = callable(UI.ProgressBar) and UI.ProgressBar(head, { width = M.BAR_WIDTH,
        height = M.BAR_HEIGHT, color = "accent", point = { "RIGHT", head, "RIGHT", 0, 0 } })
        or nil
    summary.skill = UI.Label(head, { font = "num", color = "text.hi", justify = "RIGHT",
        point = { "RIGHT", head, "RIGHT", -(M.BAR_WIDTH + M.MD), 0 } })
    -- The skill the route ends at; a step snaps to the next multiple of five.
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
    -- Until the route ends at the cap: one press takes it on to the next rank's end, the next to the one after.
    summary.onward = UI.Button(head, { kind = "ghost", size = "sm", font = "small", fit = true,
        point = { "RIGHT", head, "RIGHT", -(M.BAR_WIDTH + 2 * M.MD + 60), 0 },
        onClick = function(press)
            V.finishTarget()
            V.setTarget(V.nextRank, true)
            if callable(UI.RefreshTooltip) then UI.RefreshTooltip(press) end
        end })
    if summary.onward ~= nil then
        summary.onward:SetWords(function()
            return V.nextRank ~= nil and BBB.FormatLabel("CRAFT_LEVEL_TO_RANK", "to %d", V.nextRank) or ""
        end)
        summary.onward._hintFn = function() return V.onwardHint() end
        setShown(summary.onward, false)
    end

    local figures = UI.Frame(sh, { height = 2 * M.LINE + M.GAP })
    summary.figures = figures
    summary.rows = {
        buy = figureRow(kit, figures, figures, "buy"),
        expected = figureRow(kit, figures, figures, "expected"),
    }
    for slot, key in ipairs({ "buy", "expected" }) do
        local line = summary.rows[key].line
        call(line, "ClearAllPoints")
        call(line, "SetPoint", "TOPLEFT", figures, "TOPLEFT", 0, -(slot - 1) * M.PITCH)
        call(line, "SetPoint", "TOPRIGHT", figures, "TOPRIGHT", 0, -(slot - 1) * M.PITCH)
    end
    summary.stamp = UI.Label(figures, { font = "small", color = "text.low",
        point = { { "LEFT", figures, "TOPLEFT", 0, -(2 * M.PITCH + M.LINE / 2) },
            { "RIGHT", figures, "TOPRIGHT", 0, -(2 * M.PITCH + M.LINE / 2) } } })
    function figures:ContentHeight() return V.figuresHeight or 0 end
    stack:Add(figures, { measure = true })

    -- A slow tally warns here; a calm one stands only on the hover.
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

    call(summary, "SetMouseMotionEnabled", true)
    hoverOn(summary, function()
        return V.figuresOn and label("CRAFT_LEVEL_TOTALS_HOVER", "Where the cost goes") or nil
    end, function()
        local lines = {}
        for _, part in ipairs({ V.figuresOn and V.cardHover or {}, V.cardUnused or {}, V.cardAuction or {},
            V.cardTally or {}, V.cardWait or {} }) do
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
    -- Keep your route. Left of Switch, so that Switch keeps its place.
    notice.decline = callable(UI.IconButton) and UI.IconButton(notice, { glyph = "close", size = M.LEAVE,
        glyphSize = M.LEAVE_GLYPH, tooltipFn = V.declineHint,
        onClick = function() V.declineOffer() end }) or nil
    if notice.decline ~= nil then
        call(notice.decline, "ClearAllPoints")
        if notice.switch ~= nil then
            call(notice.decline, "SetPoint", "RIGHT", notice.switch, "LEFT", -M.MD, 0)
        else
            call(notice.decline, "SetPoint", "RIGHT", notice, "RIGHT", 0, 0)
        end
        setShown(notice.decline, false)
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
    -- As tall as the materials' head, so the title stands still when a step is picked or let go.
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
    panel.shopStep = UI.Button(head, { kind = "ghost", height = M.HEAD, fit = true,
        key = "CRAFT_LEVEL_SHOP_STEP", fallback = "Shop step",
        point = { "RIGHT", head, "RIGHT", 0, 0 }, onClick = function() V.shopMissing("step") end })
    if panel.shopStep ~= nil then panel.shopStep._hintFn = function() return V.shopStepHint end end
    setShown(panel.shopStep, false)
    stack:Add(head, { height = M.HEAD })
    panel.lineRows = {}
    for index = 1, M.DETAIL_LINES do
        local row = figureRow(kit, panel, dh, "line" .. index)
        row.hover = callable(UI.ItemHover) and UI.ItemHover(row.line, { height = M.LINE,
            point = { { "LEFT", row.name, "LEFT", 0, 0 }, { "RIGHT", row.name, "RIGHT", 0, 0 } } })
            or nil
        panel["line" .. index .. "Hover"] = row.hover
        panel.lineRows[index] = row
        -- Kept, because `V.fitPressLine` changes its height.
        row.spec = { height = M.LINE }
        stack:Add(row.line, row.spec)
    end
    panel.where = V.buildWhere(kit, dh)
    panel.more = V.buildMore(dh)
    panel.presses = { buy = {}, make = {} }
    for index = 1, M.ITEM_PRESSES do
        panel.presses.buy[index] = V.itemPress(dh, "buy")
        panel.presses.make[index] = V.itemPress(dh, "make")
    end
    function panel:ContentHeight()
        V.fitDetail(self, pane)
        V.layDetailHead(self)
        local height = self.stack:Reflow()
        -- Never shorter than the route's materials, so the steps above stand still when a step is
        -- picked or let go.
        if (V.matCount or 0) > 0 and height > 0 then
            local rows = V.matCap(pane, 0)
            local mats = 2 * M.PAD + M.HEAD + (rows > 0 and (M.LIST_GAP + M.HEADER + rows * M.ROW) or 0)
            if mats > height then height = mats end
        end
        return height
    end
    return panel
end

-- The item's tooltip answers from the art to the title's right edge; the presses beyond it keep
-- their own.
function V.headArt(kit, head, title)
    local hover = callable(UI.ItemHover) and UI.ItemHover(head, { height = M.HEAD,
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", title, "RIGHT", 0, 0 } } }) or nil
    local icon = callable(UI.ItemCell) and UI.ItemCell(hover or head, { size = kit.PANE.HEAD_ICON,
        width = kit.PANE.HEAD_ICON, showName = false, mouse = false,
        point = { "LEFT", head, "LEFT", 0, 0 } }) or nil
    setShown(icon, false)
    return hover, icon
end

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
    -- The hover for changed items that the route in view does not use.
    panel.apart = UI.Frame(head, { height = M.HEAD,
        point = { { "LEFT", head, "LEFT", 0, 0 }, { "RIGHT", panel.title, "RIGHT", 0, 0 } } })
    if panel.apart ~= nil then
        call(panel.apart, "EnableMouse", true)
        hoverOn(panel.apart, function()
            return label("CRAFT_LEVEL_BASIS_OFF_ROUTE", "Changed, not on this route")
        end, function() return V.apartLines end)
        setShown(panel.apart, false)
    end
    panel.chips = callable(UI.ChipGroup) and UI.ChipGroup(head, {
        height = M.HEAD, selected = "market", point = { "RIGHT", head, "RIGHT", 0, 0 },
        chips = {
            { id = "market", text = function() return label("MARKET_COL_MARKET", "Market value") end },
            { id = "buyout", text = function() return label("MARKET_COL_BUYOUT", "Min buyout") end },
        },
        onSelect = function(id) V.chooseBasis(id) end,
    }) or nil
    if panel.chips ~= nil then
        -- The page's own reason comes first, because it can carry a name.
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
        columnsId = "levelingMaterials",
        onSelectionChanged = function(list) V.pickMaterial(list) end, headerOpensUp = false,
    })
    V.matListSpec = { height = 0, gap = M.LIST_GAP }
    if panel.list ~= nil then
        stack:Add(panel.list, V.matListSpec)
        call(panel.list, "HookScript", "OnSizeChanged", function(list, width) V.matRelay(list, width) end)
    end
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
    bar.shop = UI.Button(bar.slots.secondary, { kind = "secondary",
        key = "CRAFT_NEEDS_SHOP", fallback = "Shop missing",
        onClick = function() V.shopMissing() end })
    if bar.shop ~= nil then
        -- The page's own reason comes first, because it can carry a name or a count.
        local reasonOf = bar.shop.Reason
        function bar.shop:Reason()
            if self._levelWhy ~= nil then return self._levelWhy end
            return reasonOf(self)
        end
        call(bar.shop, "SetWidth", bar.shop:FitWidth())
        bar.shop._hintFn = function() return V.shopHint end
        bar:SetSecondary(bar.shop)
    end
    V.mountCraft(bar)
    bar.note = bar.contextNote
    pane:Add(bar, { measure = true, pin = "bottom" })
    kit.followBar(bar, pane)
    setShown(bar, false)
    return bar
end

local EMPTY = {
    titleResolver = function() return V.emptyTitle end,
    becauseResolver = function() return V.emptyBecause end,
}

-- The state is set again only when its sentence changes; otherwise only the bar moves.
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
    -- A click on the selected step lets it go.
    if (row ~= nil and row.key ~= V.selected) or (row == nil and V.selected ~= nil) then
        V.selected, V.matSelected, V.auto, V.openPick = row and row.key or nil, nil, nil, nil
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
        sectionId = kit.sectionId, emptyState = EMPTY, stateFill = true, columnsId = "leveling",
        selectionMode = "single", onSelectionChanged = pick, headerOpensUp = false,
    })
    V.listSpec = { fill = true, min = M.HEADER + M.ROOMY_ROWS * M.ROW }
    if pane.list ~= nil then
        pane:Add(pane.list, V.listSpec)
        call(pane.list, "HookScript", "OnSizeChanged", function(list, width) V.stepRelay(list, width) end)
    end
    pane.detail = buildDetail(kit, pane, host)
    if pane.detail ~= nil then pane:Add(pane.detail, { measure = true }) end
    pane.materials = V.buildMaterials(kit, pane, host)
    if pane.materials ~= nil then pane:Add(pane.materials, { measure = true }) end
    pane.overview = V.buildOverview(kit, pane, host)
    pane.bar = buildBar(kit, pane, host)
    V.provider = makeProvider()
    V.matProvider = V.makeMatProvider()
    V.probe = UI.Label(host, { hideOnRefusal = false })
    call(V.probe, "Hide")
    V.headProbe = UI.Label(host, { font = "small", hideOnRefusal = false })
    call(V.headProbe, "Hide")
    -- The card asks for the pane's compact money form when only that leaves room for the prices'
    -- age.
    local cardAndBar = {
        MoneyNeedsTight = function()
            return V.cardNeedsTight == true or call(pane.bar, "MoneyNeedsTight") == true
        end,
        HoldMoneyTight = function(_, hold) call(pane.bar, "HoldMoneyTight", hold) end,
    }
    kit.holdPaneForm(pane, function()
        local summary, detail = pane.summary, pane.detail
        V.tight = kit.paneForm(pane.list, cardAndBar, {
            summary and summary.rows or {}, detail and detail.lineRows or {},
        }) == true
    end)
    V.noteFn = function() return V.note end
    -- A changed text size needs one repaint. Held on `V`, because the theme keeps its listeners
    -- weakly.
    if V.themeListener == nil and callable(UI.OnThemeChange) then
        V.themeListener = { OnThemeChanged = function(_, kind)
            if (kind == nil or kind == "scale") and V.shown then V.schedule() end
        end }
        pcall(UI.OnThemeChange, V.themeListener)
    end
    V.barContext = {}
    -- The gold carried decides which step it runs out at.
    local okPurse, purse = pcall(_G.CreateFrame, "Frame")
    if okPurse and type(purse) == "table" then
        call(purse, "SetScript", "OnEvent", function() if V.shown then V.schedule() end end)
        call(purse, "RegisterEvent", "PLAYER_MONEY")
        V.purse = purse
    end
    -- The model works on a route only while this page shows it.
    ask("LevelingOnScreen", function()
        if V.shown and V.pane ~= nil and V.overviewOn then
            return call(V.pane.overview, "IsVisible") == true and BBB.LEVELING_OVERVIEW or nil
        end
        if V.shown and V.pane ~= nil and call(V.pane.list, "IsVisible") == true then return V.line end
        return nil
    end)
    if callable(BBB.LevelingWatch) then
        pcall(BBB.LevelingWatch, BBB, function(reason)
            if reason == "bags" or reason == "recipes" then V.craftRows = nil end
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

-- Too low for five step rows beside the card, the bar and the lower panel's least. Such a pane
-- shows three.
function V.isLow(pane)
    local height = paneHeight(pane)
    if height <= 0 then return false end
    local notice = (pane.notice ~= nil and call(pane.notice, "IsShown") == true) and M.NOTICE or 0
    local lines, foot = V.stampAlone and 3 or 2, V.footHeight or 0
    local card = 2 * M.PAD + M.HEAD + M.GAP + lines * M.LINE + (lines - 1) * M.GAP
        + (foot > 0 and (foot + M.GAP) or 0)
    return card + V.lowerFloor() + M.HEADER + M.ROOMY_ROWS * M.ROW
        > height - barHeight(pane) - notice - (notice > 0 and 4 or 3) * M.MD
end

function V.layoutSummary(pane)
    local summary = pane and pane.summary
    if summary == nil then return end
    local rows, figures = summary.rows, V.figuresOn == true
    local lines = { rows.buy, rows.expected }
    -- At least the detail's own name floor, so the two cards line up unless a name there is longer.
    local name = math.max(measureRows(lines), V.kit and V.kit.PANE.NAME_WIDTH or 0)
    local width = tonumber(call(summary.figures, "GetWidth")) or 0
    local function column(tight)
        return callable(UI.MoneyColumnWidth) and UI.MoneyColumnWidth(tight) or 104
    end
    local function beside(words, tight)
        if words == nil or not figures then return false end
        summary.stamp:SetUntrusted(words)
        return width <= 0 or widthOf(summary.stamp) <= width - name - 2 * M.NAME_GAP - column(tight)
    end
    V.cardNeedsTight = not beside(V.stampText, false) and beside(V.stampText, true)
    local tight = V.tight == true or V.cardNeedsTight
    local money = column(tight)
    -- Fees nobody has seen stand beside To buy only where they fit; the hover always has them.
    rows.buy.source:SetUntrusted(beside(V.unseenText, tight) and V.unseenText or nil)
    local dated = beside(V.stampText, tight)
    rows.expected.source:SetUntrusted(dated and V.stampText or nil)
    V.stampAlone = figures and V.stampText ~= nil and not dated
    summary.stamp:SetUntrusted(V.stampAlone and V.stampText or nil)
    setShown(summary.stamp, V.stampAlone)
    for _, row in ipairs(lines) do setShown(row.line, figures) end
    local tall = V.stampAlone and 3 or 2
    local height = figures and (tall * M.LINE + (tall - 1) * M.GAP) or 0
    if figures then layRows(lines, name, money) end
    V.figuresHeight = height
    -- The detail's money column ends where the card's does.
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
    V.low = V.isLow(pane)
    V.layoutHead(summary)
end

-- The head's parts from the right edge: the skill bar, the target, the skill and what stands before
-- it (the press that plans on, or the rank trained); from the left the profession, Route options and
-- the step banner's switch. As the width shrinks the chooser's field gives way first, down to its own
-- caption (its list stays as wide as its longest word), then the bar, to half of itself and then
-- whole, then what stands before the skill, then the switch; the skill, its target and Route options
-- stay. Room is kept for the wider of the two that can stand before the skill, so nothing moves
-- under the pointer as the player steps the end up to the cap.
function V.layoutHead(summary)
    local head = summary.head
    local width = tonumber(call(head, "GetWidth")) or 0
    local chooser = summary.chooser
    local useChooser = V.chooserShown == true and chooser ~= nil
    local full = useChooser and (V.chooserWidth or M.CHOOSER_MIN)
        or (math.ceil(widthOf(summary.name)) + 4)
    local least = useChooser and math.min(full, V.chooserLeast or full) or full
    local skillW = math.ceil(widthOf(summary.skill)) + 2
    -- The stepper widens itself where the client's face needs more room.
    local stepW = 0
    if V.targetShown then
        local w = tonumber(call(summary.target, "GetWidth")) or 0
        stepW = (w > 0 and w or M.STEPPER) + M.STEP_GAP
    end
    -- Never gives way: it holds the way back to what was left out or bought ready-made.
    local options = V.optionsShown == true and summary.options or nil
    local optW = 0
    if options ~= nil then
        local fit = tonumber(call(options, "FitWidth")) or 0
        if fit > 0 then call(options, "SetWidth", fit) end
        optW = (tonumber(call(options, "GetWidth")) or fit) + M.MD
    end
    local rest = M.MD + optW + skillW + stepW
    local function fits(more) return width <= 0 or least + rest + more <= width end
    local check = options ~= nil and callable(V.bannerEntry) and summary.bannerCheck or nil
    local checkW = check ~= nil and width > 0 and math.ceil(tonumber(call(check, "Measure")) or 0) or 0
    if checkW > 0 then
        -- A profession shown as a label keeps a gap after it, which the switch may not take.
        local more = checkW + M.MD + (useChooser and 0 or M.MD)
        if fits(more) then rest = rest + more else checkW = 0 end
    end
    local before, beforeW, kept = nil, 0, 0
    for _, kind in ipairs({ "trained", "onward" }) do
        local part, w = summary[kind], 0
        if kind == "trained" and V.trainedText ~= nil then
            w = math.ceil(widthOf(part)) + 2
        elseif kind == "onward" and V.nextRank ~= nil then
            w = V.onwardRoom(part)
        end
        if w > 0 and fits(M.MD + w) then
            kept = math.max(kept, M.MD + w)
            if V.beforeSkill == kind then before, beforeW = part, w end
        end
    end
    rest = rest + kept
    local barW = summary.bar ~= nil and V.barShown == true and M.BAR_WIDTH or 0
    if width > 0 then barW = math.min(barW, width - least - rest - M.MD) end
    if barW < M.BAR_LEAST then barW = 0 end
    if barW > 0 then rest = rest + M.MD + barW end
    -- Too narrow even so: Route options keeps its place with its word cut.
    local over = math.min(least, M.CHOOSER_MIN) + rest - width
    if options ~= nil and width > 0 and over > 0 then
        local cut = math.max(M.OPTIONS_LEAST + M.MD, optW - over)
        rest, optW = rest - optW + cut, cut
        call(options, "SetWidth", optW - M.MD)
    end
    local leftW = full
    if width > 0 and useChooser then
        leftW = math.max(M.CHOOSER_MIN, math.min(full, width - rest))
        call(chooser, "SetWidth", leftW)
    end
    setShown(summary.bar, barW > 0)
    if barW > 0 then
        call(summary.bar, "SetWidth", barW)
        call(summary.bar, "ClearAllPoints")
        call(summary.bar, "SetPoint", "RIGHT", head, "RIGHT", 0, 0)
        call(summary.bar, "FillToWidth")
    end
    local right = barW > 0 and (barW + M.MD) or 0
    if summary.target ~= nil then
        call(summary.target, "ClearAllPoints")
        call(summary.target, "SetPoint", "RIGHT", head, "RIGHT", -right, 0)
    end
    right = right + stepW
    call(summary.skill, "ClearAllPoints")
    call(summary.skill, "SetPoint", "RIGHT", head, "RIGHT", -right, 0)
    call(summary.skill, "SetWidth", skillW)
    for _, part in ipairs({ summary.trained, summary.onward }) do
        setShown(part, part == before)
        if part == before then
            call(part, "ClearAllPoints")
            call(part, "SetPoint", "RIGHT", head, "RIGHT", -(right + skillW + M.MD), 0)
            call(part, "SetWidth", beforeW)
        end
    end
    if not useChooser then
        leftW = math.max(1, width > 0 and math.min(full, width - rest) or full)
        call(summary.name, "SetWidth", leftW)
    end
    setShown(summary.options, options ~= nil)
    if options ~= nil then
        call(options, "ClearAllPoints")
        call(options, "SetPoint", "LEFT", summary.head, "LEFT", leftW + M.MD, 0)
    end
    setShown(summary.bannerCheck, checkW > 0)
    if checkW > 0 then
        call(check, "SetWidth", checkW)
        call(check, "ClearAllPoints")
        call(check, "SetPoint", "LEFT", summary.head, "LEFT", leftW + M.MD + optW, 0)
    end
end

-- Where space runs out the lower panel shrinks first: to two lines, to its head, to nothing. Only
-- then does the list shrink, down to one row, so nothing is pushed past the pane's foot.
function V.fitListFloor(pane, summaryHeight)
    if V.listSpec == nil then return end
    local floor = M.HEADER + (V.low and M.SHORT_ROWS or M.ROOMY_ROWS) * M.ROW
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
            local lines = 2 * M.PITCH + V.pressRise(pane, 2)
            if room - head - lines >= floor then
                room = room - head - lines
            elseif room - head >= floor then
                V.detailRoom, room = 0, room - head
            else
                V.detailRoom = -1
            end
        elseif mats then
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

-- The least the lower panel takes. Where the route has materials it is theirs, so the card keeps
-- its form when a step is picked.
function V.lowerFloor()
    local rows = V.matCount or 0
    if rows > 0 then
        return 2 * M.PAD + M.HEAD + M.LIST_GAP + M.HEADER + math.min(M.MAT_LEAST, rows) * M.ROW
    end
    return 2 * M.PAD + M.HEAD + 2 * M.PITCH
end

-- The material rows that fit: eight at most, three in a low pane, and never fewer than the list's
-- floor left them (or `least`).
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
    if V.low and room > M.MAT_LEAST then room = M.MAT_LEAST end
    if room < cap then cap = room end
    return cap > 0 and cap or 0
end

-- How many detail lines the pane leaves room for: never under what the list's floor left
-- it (two, or none where the detail gave way to its head), never more than it has; the
-- list keeps its floor and the card, the notice and the bar their heights. A line set aside
-- (`row.aside`) is counted by none of this.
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
    local cap = V.linesIn(pane, height - summary - notice - barHeight(pane) - floor - gaps
        - (2 * M.PAD + M.HEAD))
    local least = V.detailRoom == 0 and 0 or 2
    if cap < least then cap = least end
    if V.low and cap > 2 then cap = 2 end
    -- Beside a route with materials the panel keeps their height anyway (ContentHeight),
    -- so the lines that height holds cost the steps nothing: down to one whose source is cut.
    if (V.matCount or 0) > 0 and V.detailRoom ~= 0 then
        local rows = V.matCap(pane, 0)
        local held = rows > 0 and V.linesIn(pane, M.LIST_GAP + M.HEADER + rows * M.ROW) or 0
        if V.detailCut then
            local before = 0
            for index = 1, V.detailCut - 1 do
                if not V.detailRows[index].aside then before = before + 1 end
            end
            held = math.min(held, before)
        end
        if held > cap then cap = held end
    end
    if cap > lines then cap = lines end
    return cap
end

-- ── Painting ────────────────────────────────────────────────────────────────

function V.setContext(bar, total, note)
    if bar == nil or not callable(bar.SetContext) then return end
    local ctx = V.barContext
    V.note = note
    ctx.total = total
    ctx.noteResolver, ctx.noteRow = note ~= nil and V.noteFn or nil, true
    bar:SetContext(ctx)
    -- A region that is put away must not keep its last words.
    if total == nil then call(bar.contextTotal, "SetUntrusted", nil) end
    if note == nil then call(bar.contextNote, "SetUntrusted", nil) end
end

local function clearRow(row)
    if row == nil then return end
    if row.hover ~= nil then row.hover:SetItem(nil) end
    if row.name then row.name:SetUntrusted(nil) end
    if row.value then row.value:SetUntrusted(nil) end
    if row.source then row.source:SetUntrusted(nil) end
    row.shown, row.spans, row.forms, row.formAt, row.markup = false, nil, nil, nil, nil
    row.material, row.aside, row.more = nil, nil, nil
    setShown(row.line, false)
end

-- Empties every region that can hold a figure. The model keeps the route.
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
        V.whereRow, V.learnRow, V.detailMats = nil, nil, nil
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
    V.clearOverview()
    V.vm = nil
    V.drawn = false
end

local function leave()
    -- Next time the Craft press starts over, with its full delay and fresh rows.
    V.craftRows = nil
    local phase = call(ask("CraftLocalConfirmButton", V.LANE), "Phase")
    if phase ~= "pending" and phase ~= "blizzard_confirm" then ask("CraftDisarmLocalConfirm", V.LANE) end
    V.selected, V.matSelected, V.said, V.reveal = nil, nil, nil, true
    -- Opened again, the page starts on the current step and looks for the trainer again.
    if V.nobody ~= nil then V.filled = nil end
    V.openPick, V.nobody = true, nil
    -- A moved cost is said only on the visit it is first seen.
    ask("LevelingCostSeen")
    if V.optionsMenu then V.optionsMenu:Close() end
    V.holdWhere(nil, nil)
    local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
    if chooser ~= nil then call(chooser, "Close") end
    clearFigures()
    V.shown = false
end

function V.barDone(skill, cap)
    return whole(skill)
end

function V.typing(stepper)
    local box = type(stepper) == "table" and stepper.box or nil
    if type(box) ~= "table" then return false end
    local ok, focused = pcall(function() return box:HasFocus() end)
    return ok and focused and true or false
end

function V.finishTarget()
    local summary = V.pane and V.pane.summary
    local target = summary and summary.target
    if V.typing(target) then call(target.box, "ClearFocus") end
end

-- The press that takes the route on, as wide as its widest end: measured once, and again where the face
-- draws the words on it at another width.
function V.onwardRoom(press)
    local now, seen = V.nextRank, V.onwardSeen
    local own = tonumber(call(press, "FitWidth")) or 0
    if type(seen) == "table" and seen.cap == V.lastRank and seen[now] == own then return seen.widest end
    seen = { cap = V.lastRank, widest = own }
    local at = 0
    repeat
        at = math.min(V.lastRank, at + M.RANK)
        V.nextRank = at
        call(press, "Refresh")
        seen[at] = tonumber(call(press, "FitWidth")) or 0
        seen.widest = math.max(seen.widest, seen[at])
    until at >= V.lastRank
    V.nextRank, V.onwardSeen = now, seen
    call(press, "Refresh")
    return seen.widest
end

-- Its hover, with the rank trained where the route already goes past it. An end below that rank is only
-- put back to it, which is no next rank's.
function V.onwardHint()
    local vm = V.vm or {}
    local rank, target = whole(vm.maxRank), whole(tonumber(vm.target) or vm.cap)
    if target < rank then return nil end
    local words = label("CRAFT_LEVEL_TO_RANK_HINT", "Extends the route to the end of the next rank.")
    if target == rank then return words end
    return words .. "\n" .. UI.OpenOnCapital(BBB.FormatLabel("CRAFT_LEVEL_TRAINED_TO", "trained to %d", rank))
end

local function paintHead(vm, profs, others)
    local summary = V.pane.summary
    V.fillChooser(type(profs) == "table" and profs or {}, others or {}, vm.line)
    if V.chooserShown then
        setShown(summary.name, false)
    else
        summary.name:SetUntrusted(W.profession(vm))
        setShown(summary.name, true)
        if summary.chooser ~= nil then call(summary.chooser, "Close") end
    end
    setShown(summary.chooser, V.chooserShown)
    -- The target's stepper runs from the next point to the cap; at the cap there is none, nor where nothing
    -- levels by crafting: the skill stands there beside the rank trained.
    local none, rank = vm.state == "none", whole(vm.maxRank)
    local skill, cap = whole(vm.skill), none and rank > 0 and rank or whole(vm.cap)
    local target = none and cap or whole(tonumber(vm.target) or cap)
    local stepper = summary.target
    V.targetShown = stepper ~= nil and skill < cap and not none
    if V.targetShown then
        summary.skill:SetUntrusted(BBB.FormatLabel("CRAFT_LEVEL_SKILL_TO", "%s /", count(skill)))
        -- Never while the player types in it: the box commits its text when it loses focus.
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
    -- Before the skill, while a rank is still to train: the press that takes the route on to the next
    -- rank's end; at the cap, where the one trained ends. Both keep their words whichever stands.
    local more = V.targetShown and rank < cap
    V.trainedText = more and BBB.FormatLabel("CRAFT_LEVEL_TRAINED_TO", "trained to %d", rank) or nil
    summary.trained:SetUntrusted(V.trainedText)
    V.nextRank = more and math.min(cap, (math.floor(target / M.RANK) + 1) * M.RANK) or nil
    V.lastRank = cap
    call(summary.onward, "Refresh")
    V.beforeSkill = target < cap and "onward" or "trained"
    V.barShown = true
    if summary.bar ~= nil then summary.bar:SetProgress(V.barDone(skill, target), target) end
    -- A preview stores nothing but its end, so it offers no route options.
    V.optionsShown = vm.state ~= "at_cap" and vm.state ~= "unread" and vm.state ~= "none" and not vm.preview
        and V.optionCount(vm) > 0
    if not V.optionsShown and V.optionsMenu then V.optionsMenu:Close() end
    V.paintBannerCheck()
end

function V.paintBannerCheck()
    local check = V.pane and V.pane.summary and V.pane.summary.bannerCheck
    if check == nil then return end
    local entry = callable(V.bannerEntry) and V.bannerEntry() or nil
    local on = type(entry) == "table" and callable(entry.checked) and entry.checked() == true
    call(check, "SetChecked", on)
end

function V.setBanner(on)
    local entry = callable(V.bannerEntry) and V.bannerEntry() or nil
    if type(entry) == "table" and callable(entry.onToggle) then pcall(entry.onToggle, on == true) end
    V.paintBannerCheck()
end

--- Stores the player's own end for this profession and character. The default end stores nothing,
--- so it keeps following the rank trained. `now` repaints in the click; the stepper shares one
--- repaint a frame.
function V.setTarget(value, now)
    local vm = V.vm
    if V.painting or vm == nil or vm.line == nil then return false end
    local n = whole(value)
    ask(vm.preview and "LevelingSetPreviewEnd" or "LevelingSetTarget", vm.line,
        n ~= whole(vm.targetDefault or vm.cap) and n or nil)
    V.said = nil
    if now then BBB:RefreshLevelingSection() else V.schedule() end
    return true
end

-- Hover lines that add up: what To buy holds, then what separates it from the expected cost. Spares
-- come off, held materials go on, a vendor's pay comes off.
function V.costLines(vm, totals, cash, headline)
    local out = {}
    local function put(kind, name, words)
        out[#out + 1], out[#out + 2], out[#out + 3] = kind, name, words or false
    end
    local function pair(name, copper, off)
        if type(copper) == "number" and whole(copper) > 0 then
            put("pair", name, inlineMoney(off and -copper or copper))
        end
    end
    pair(label("CRAFT_LEVEL_FROM_AUCTION", "From the auction house"), cash.auction)
    pair(label("CRAFT_LEVEL_FROM_MERCHANTS", "From merchants"), cash.merchant)
    pair(label("CRAFT_LEVEL_FROM_TRAINERS", "Trainer fees"), cash.fees)
    if V.unseenText ~= nil then put("age", V.unseenText) end
    -- Merchant's Favor is tokens, never part of the gold.
    local favor = type(vm.favor) == "table" and whole(vm.favor.count) or 0
    if favor > 0 then
        put("pair", label("CRAFT_LEVEL_FAVOR_RECIPES", "Recipes for Merchant's Favor"), V.favorText(favor))
    end
    local stock, back = tonumber(totals.stock) or 0, tonumber(totals.recoup)
    if type(totals.spend) == "number" then
        -- To buy, less the cash the expected run still needs.
        pair(label("CRAFT_LEVEL_SPARES", "Spares for bad luck"),
            cash.all - (totals.spend - stock + (tonumber(totals.fees) or 0)), true)
    end
    pair(label("CRAFT_LEVEL_FROM_BAGS", "From your bags"), stock)
    -- What comes back is a vendor's pay, but for what an enchanter breaks down.
    local dust = back ~= nil and tonumber(totals.dust) or 0
    pair(label("CRAFT_LEVEL_BACK", "What a vendor pays for what you make"), (back or 0) - dust, true)
    pair(label("CRAFT_LEVEL_BACK_DUST", "What disenchanting brings"), dust, true)
    -- Drawn with its sign: on a route that earns gold, even an unlucky run may bring some in.
    if type(totals.p90) == "number" then
        put("pair", label("CRAFT_LEVEL_NINETY", "Cost if unlucky"), inlineMoney(totals.p90))
    end
    if headline ~= totals.net then
        put("pair", label("CRAFT_LEVEL_STEPS_SUM", "The steps add up to"), inlineMoney(totals.net))
        put("text", label("CRAFT_LEVEL_HELD_BINDS",
            "Expected cost is higher because unlucky skill-ups can use up your"
            .. " materials and make you buy more."))
    end
    local at, gold = V.goldEnds(vm)
    if at ~= nil then put("pair", label("CRAFT_LEVEL_YOU_CARRY", "You carry"), inlineMoney(gold)) end
    return out
end

local function paintCard(vm)
    local summary = V.pane.summary
    local rows = summary.rows
    local totals = type(vm.totals) == "table" and vm.totals or nil
    local figures = vm.figures == true and vm.state == "route" and totals ~= nil
        and type(totals.net) == "number"
    V.figuresOn = figures
    V.stampText, V.unseenText, V.cardHover, V.cardAuction, V.cardUnused = nil, nil, nil, nil, nil
    if figures then
        local kit = V.kit
        V.stampText = vm.oldest ~= nil and callable(BBB.CraftOldestText)
            and BBB:CraftOldestText({ parts = { { figure = vm.oldest } } }, true) or nil
        local function put(row, name, copper)
            if type(copper) ~= "number" then return clearRow(row) end
            kit.paintFigureLine(row, name, copper, nil)
            signedValue(row.value, copper)
            row.shown, row.spans, row.copper = true, nil, copper
        end
        V.unseenText = W.unseen(tonumber(vm.feesUnseen) or 0, (tonumber(vm.booksUnseen) or 0) > 0)
        local cash = V.cashOf(vm)
        put(rows.buy, label("CRAFT_LEVEL_TO_BUY", "To buy"), cash.all)
        -- The model's one headline figure: the steps' sum, or the mean where held stock
        -- makes following the route dearer than the sum. It is net of what the route's
        -- products bring back, and says so.
        local headline = type(totals.expected) == "number" and totals.expected or totals.net
        put(rows.expected, (tonumber(totals.dust) or 0) > 0
            and label("CRAFT_LEVEL_EXPECTED_DUST", "Expected cost after resale")
            or label("CRAFT_LEVEL_EXPECTED", "Expected cost after vendoring"), headline)
        V.cardHover = V.costLines(vm, totals, cash, headline)
        V.cardAuction = V.auctionLine(totals.auction)
        V.cardUnused = V.unusedLine(vm)
    else
        for _, row in pairs(rows) do clearRow(row) end
    end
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

local function paintNotice(vm)
    local notice = V.pane.notice
    if notice == nil then return end
    local said, state, offer = nil, nil, false
    V.noticeHover = nil
    local held = vm.notice
    if vm.state == "route" and type(held) == "table" then
        if held.kind == "offer" and vm.figures and type(held.saves) == "number" then
            -- Names the time only from a minute saved. An offer neither quicker nor cheaper says
            -- nothing.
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
        elseif held.kind == "leftover" and vm.figures and type(held.saves) == "number" then
            said, state, offer = V.leftoverText(held), "info", true
            V.noticeHover = { "text", BBB.FormatLabel("CRAFT_LEVEL_LEFTOVER_STEP", "%s: %s first, then your route",
                W.span(held.from, held.to), W.recipe(held)), false }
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
            elseif held.why == "shown" then
                said = label("CRAFT_LEVEL_REPLACED_SHOWN", "Your route changed: the trainer's fees are known now.")
                ask("LevelingNoticeDrawn", vm.line)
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
    if said == nil and vm.state == "route" and vm.figures then said, state = V.movedClause(vm) end
    V.noticeText = said
    if said == nil then
        notice.text:Clear()
        setShown(notice.decline, false)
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
    setShown(notice.decline, offer)
    if offer and notice.decline ~= nil then
        right = right + (tonumber(call(notice.decline, "GetWidth")) or M.LEAVE) + M.MD
    end
    call(notice.text, "ClearAllPoints")
    call(notice.text, "SetPoint", "LEFT", notice, "LEFT", M.MARK + 4, 0)
    call(notice.text, "SetPoint", "RIGHT", notice, "RIGHT", -right, 0)
    setShown(notice, true)
end
V.noticeResolver = function() return V.noticeText end

-- The cost moved since the page was last left. Said only where no offer or replacement is.
function V.movedClause(vm)
    local moved = vm.moved
    if type(moved) ~= "table" or type(moved.diff) ~= "number" or whole(moved.diff) == 0 then return nil end
    local diff = whole(moved.diff)
    if type(moved.was) == "number" then
        V.noticeHover = { "pair", label("CRAFT_LEVEL_COST_WAS", "When you last looked"),
            inlineMoney(whole(moved.was)) or false }
    end
    if diff > 0 then
        return BBB.FormatLabel("CRAFT_LEVEL_COST_UP", "Your route now costs %s more.",
            inlineMoney(diff) or ""), "warn"
    end
    return BBB.FormatLabel("CRAFT_LEVEL_COST_DOWN", "Your route now costs %s less.",
        inlineMoney(-diff) or ""), "info"
end

V.declineHint = function()
    return label("CRAFT_LEVEL_DECLINE_HINT",
        "Keep your route. This offer stays away this session unless prices or the route change.")
end

function V.declineOffer()
    local vm = V.vm
    if vm == nil then return false end
    local declined = ask("LevelingDeclineOffer", vm.line) == true
    BBB:RefreshLevelingSection()
    return declined
end

-- What the route's products bring at auction beyond a vendor's price; nil where no auction price
-- has an age.
function V.auctionLine(auction)
    if type(auction) ~= "table" or type(auction.copper) ~= "number" or auction.copper <= 0
        or auction.oldest == nil or not callable(BBB.CraftOldestText) then
        return nil
    end
    local ok, age = pcall(BBB.CraftOldestText, BBB, { parts = { { figure = auction.oldest } } }, true)
    if not ok or type(age) ~= "string" or age == "" then return nil end
    return { "age", BBB.FormatLabel("CRAFT_LEVEL_AUCTION_MORE",
        "What you make brings %s more at auction", inlineMoney(auction.copper) or "")
        .. BBB.JoinSeparator() .. age, false }
end

-- After the figure of what a step makes: how many of it bring that, sold to a vendor or disenchanted, and
-- what later steps use. A vendor's pay has no age; the dust has its materials'.
function V.backSource(makes)
    local left, later = whole(makes.left), whole(makes.usedLater)
    if type(makes.dust) == "table" then
        local words = later > 0 and BBB.FormatLabel("CRAFT_LEVEL_DUST_USED",
            "from disenchanting %d, %d for later steps", left, later)
            or BBB.FormatLabel("CRAFT_LEVEL_DUST", "from disenchanting %d", left)
        local ok, age = pcall(BBB.CraftFigureText, BBB, makes.dust, true, true)
        if not ok or type(age) ~= "string" or age == "" then return words end
        return words .. BBB.JoinSeparator() .. age
    end
    if later > 0 then
        return BBB.FormatLabel("CRAFT_LEVEL_SOLD_BACK_USED", "selling %d to a vendor, %d for later steps",
            left, later)
    end
    if left == 1 then return label("CRAFT_LEVEL_SOLD_BACK_ONE", "a vendor pays this for 1") end
    return BBB.FormatLabel("CRAFT_LEVEL_SOLD_BACK", "a vendor pays this for %d", left)
end

-- The runner-up worked out over the whole route, with one reason for the difference.
function V.exactSource(exact)
    local lead
    if exact.diff > 0 then
        lead = label("CRAFT_LEVEL_EXACT_MORE", "more in all")
    elseif exact.diff < 0 then
        lead = label("CRAFT_LEVEL_EXACT_LESS", "less in all")
    else
        lead = label("CRAFT_LEVEL_EXACT_SAME", "costs the same in all")
    end
    local why = nil
    if exact.why == "materials" then
        why = label("CRAFT_LEVEL_WHY_MATERIALS", "its materials cost more")
    elseif exact.why == "back" then
        why = label("CRAFT_LEVEL_WHY_BACK", "what it makes brings back less")
    elseif exact.why == "fee" then
        why = label("CRAFT_LEVEL_WHY_FEE", "it has a fee or recipe to buy")
    elseif exact.why == "crafts" then
        why = BBB.FormatLabel("CRAFT_LEVEL_WHY_CRAFTS", "%s crafts against %s", count(exact.crafts),
            count(exact.against))
    elseif exact.why == "slower" then
        why = label("CRAFT_LEVEL_WHY_SLOWER", "slower")
    end
    if why == nil then return lead end
    return lead .. BBB.JoinSeparator() .. why
end

-- What it would cost to use a held material that the route leaves unused.
function V.unusedLine(vm)
    local u = vm.unused
    if type(u) ~= "table" or type(u.diff) ~= "number" or whole(u.diff) == 0 then return nil end
    local units, item, recipe = count(u.units), itemName(u.item), W.recipe(u)
    local longer = (tonumber(u.seconds) or 0) >= 60 and W.casting(u.seconds) or nil
    local text
    if u.diff > 0 then
        text = BBB.FormatLabel("CRAFT_LEVEL_UNUSED_MORE", "Using your %s %s on %s would cost %s more.",
            units, item, recipe, inlineMoney(whole(u.diff)) or "")
    elseif longer ~= nil then
        text = BBB.FormatLabel("CRAFT_LEVEL_UNUSED_SLOWER",
            "Using your %s %s on %s would save %s but take %s longer.", units, item, recipe,
            inlineMoney(whole(-u.diff)) or "", longer)
    else
        text = BBB.FormatLabel("CRAFT_LEVEL_UNUSED_LESS", "Using your %s %s on %s would cost %s less.",
            units, item, recipe, inlineMoney(whole(-u.diff)) or "")
    end
    return { "text", text, false }
end

function V.leftoverText(notice)
    return BBB.FormatLabel("CRAFT_LEVEL_LEFTOVER", "Crafting %s first with your %s %s saves %s.",
        W.recipe(notice), count(notice.units), itemName(notice.item),
        inlineMoney(whole(notice.saves)) or "")
end

-- ── Where the trainer or the merchant stands (FerrymanLink.lua) ─────────────

-- The skill passed by the rank a step sends the player to train: the one it owes, or on the current step the
-- one a trainer would teach already (`vm.rankOpen`), unless the step has a way of its own to show, to the
-- trainer or the merchant it gets its recipe from; nil for none.
function V.rankDue(vm, step)
    if type(step.rank) == "table" then return step.rank.at end
    if not step.current then return nil end
    local learn = type(step.learn) == "table" and step.learn or {}
    local open = vm.rankOpen and learn.kind ~= "trainer" and V.soldAt(step) == nil
    return (atRankCeiling(vm) or open) and vm.maxRank or nil
end

-- Whether that is a rank he could train by now, while the step crafts on without it.
function V.rankEarly(vm, step)
    return type(step.rank) ~= "table" and not atRankCeiling(vm) and V.rankDue(vm, step) ~= nil
end

-- Whether the step is done at a trainer: a rank to train, or a recipe a trainer teaches.
function V.trainsAt(vm, step)
    if type(step) ~= "table" or step.gap then return false end
    if V.rankDue(vm, step) ~= nil and V.rankHow(vm, step) == nil then return true end
    local learn = step.learn
    return type(learn) == "table" and learn.kind == "trainer"
end

-- What the step learns at a trainer: the recipe a trainer teaches, and the skill the rank
-- due there passes.
function V.serviceOf(vm, step)
    local learn, rank = step.learn, V.rankDue(vm, step)
    local spell = type(learn) == "table" and learn.kind == "trainer" and step.recipe or nil
    if rank ~= nil and V.rankHow(vm, step) ~= nil then rank = nil end
    return spell, rank
end

-- The recipe item the step buys from a merchant, by the route's own count, for his Favor or for his
-- price; then true for the latter, which the step's cost says with its age.
function V.soldAt(step)
    local learn = type(step) == "table" and not step.gap and step.learn or nil
    if type(learn) ~= "table" or learn.kind ~= "scroll" or learn.held then return nil end
    if whole(learn.favor) > 0 then return learn.item, false end
    if type(learn.figure) == "table" and learn.figure.basis == "vendor" then return learn.item, true end
    return nil
end

-- The same for what V.soldAt leaves out, though a merchant is known to sell it: the book of the rank the
-- step owes (then true as a third answer), else a recipe item the route counts at the auction house or
-- not at all. A merchant the player's characters met who asks more than the auction house is nobody the
-- route sends to.
function V.offeredBy(step)
    if type(step) ~= "table" or step.gap then return nil end
    local function known(item, figure)
        if item == nil or ask("SellerKnown", item) ~= true then return false end
        return type(figure) ~= "table" or figure.basis == "vendor" or (ask("SellersMet", item) or {})[1] == nil
    end
    local rank, learn = step.rank, step.learn
    if type(rank) == "table" and (type(rank.figure) == "table" or rank.unpriced) and known(rank.item, rank.figure) then
        return rank.item, type(rank.figure) == "table" and rank.figure.basis == "vendor", true
    end
    if type(learn) == "table" and learn.kind == "scroll" and not learn.held and known(learn.item, learn.figure) then
        return learn.item
    end
    return nil
end

-- Where the held step's trainer stands, or the merchant who sells its recipe item or its rank's book.
function V.lookUp(held)
    if held.item ~= nil then return (ask("SellerPlace", held.item, held.dated)) end
    return (ask("LearnPlace", held.line, held.spell, held.rank))
end

-- The place just looked up, or none: the line's words, and what its press can do (BBB:WayThere); no
-- line for a merchant nobody met. Ferryman names a profession's trainer, not a recipe's, so whether the
-- page's own lookup (`held.page`) had one of it is remembered for the other rows this visit.
function V.takePlaceIn(held, place)
    ask("HoldPlace", held, place, held.item == nil and held.line or nil)
    held.forms = nil
    if held.place == nil and held.item ~= nil then return end
    held.forms = ask("PlaceForms", held.place, held.dated)
    if held.early and held.place ~= nil and held.place.teaches then held.forms = V.rankForms(held.place) end
    if held.page and held.item == nil and not (held.place ~= nil and held.place.teaches) then
        local nobody = held.place == nil
        V.nobody = V.nobody or {}
        -- Until asked the rows are filled for somebody.
        if nobody ~= (V.nobody[held.line] == true) then V.filled = nil end
        V.nobody[held.line] = nobody
    end
end

-- The line's words, longest first, for a rank no step owes yet (`held.early`), which no line of the card says:
-- "Train rank · Arnok, Orgrimmar · 120 yd".
function V.rankForms(place)
    local bare, forms = { name = place.name, zone = place.zone, yards = place.yards }, {}
    for form = 1, 3 do
        forms[form] = MARK.rank.word() .. BBB.JoinSeparator() .. (ask("PlaceWhereText", bare, form) or "")
    end
    return forms
end

-- The place for the selected step: asked once a selection, and again once somebody was met, held while
-- the same step of the same profession stays selected, and dropped with it. The lookup may be another
-- addon's and slow, so no repaint asks it again.
function V.holdWhere(vm, step) return V.holdWhereIn(V.where, V.line, vm, step) end

-- For any holder of a place, the step banner's included.
function V.holdWhereIn(held, line, vm, step)
    local trains = V.trainsAt(vm, step)
    local item, dated, spell, rank, book = nil, nil, nil, nil, nil
    if trains then spell, rank = V.serviceOf(vm, step) else item, dated = V.soldAt(step) end
    if not trains and item == nil then item, dated, book = V.offeredBy(step) end
    local key = (trains or item ~= nil) and step.key or nil
    held.book = book
    if key == nil then
        held.key, held.line, held.place, held.forms, held.refused, held.item = nil, nil, nil, nil, nil, nil
        held.spell, held.rank, held.travel, held.told = nil, nil, nil, nil
        return
    end
    if held.key == key and held.line == line and held.item == item and held.dated == dated
        and held.spell == spell and held.rank == rank
        and ask("HeldPlaceOld", held, trains and line or nil) ~= true then
        return
    end
    held.key, held.line, held.item, held.dated, held.refused, held.told = key, line, item, dated, nil, nil
    held.spell, held.rank, held.early = spell, rank, V.rankEarly(vm, step)
    V.takePlaceIn(held, V.lookUp(held))
end

-- Other recipes of the route that this trainer was seen to teach, within the character's skill and
-- not learned yet.
function V.alsoHere(vm, step)
    local place = V.where.place
    local npc = type(place) == "table" and place.teaches == true and place.npcID or nil
    if npc == nil or type(vm) ~= "table" or type(vm.steps) ~= "table" then return 0 end
    local skill, counted, n = tonumber(vm.skill) or 0, {}, 0
    local function take(recipe, from)
        if recipe ~= nil and recipe ~= step.recipe and not counted[recipe]
            and (tonumber(from) or math.huge) <= skill
            and ask("LevelingTrainerListed", npc, recipe) == true then
            counted[recipe], n = true, n + 1
        end
    end
    for _, other in ipairs(vm.steps) do
        if type(other) == "table" and not other.gap then
            local learn = not other.known and other.learn
            if type(learn) == "table" and learn.kind == "trainer" then take(other.recipe, learn.skill) end
            for _, side in ipairs(type(other.sideCrafts) == "table" and other.sideCrafts or {}) do
                if not side.known and not side.convert and side.line == nil then
                    take(side.recipe, (ask("LevelingTrainerFact", side.recipe)))
                end
            end
        end
    end
    return n
end

-- The detail line the place stands on, or whom to ask with none known, which the where frame draws,
-- and under it how many more of the route's recipes that trainer teaches now.
function V.addWhere(out, vm, step)
    if V.where.forms == nil or V.where.forms[1] == nil then return end
    out[#out + 1] = { spans = true, where = true }
    local also = V.alsoHere(vm, step)
    if also == 1 then
        out[#out + 1] = { text = label("CRAFT_LEVEL_ALSO_HERE_ONE",
            "1 more of this route's recipes can be learned here"), spans = true }
    elseif also > 1 then
        out[#out + 1] = { text = BBB.FormatLabel("CRAFT_LEVEL_ALSO_HERE",
            "%d more of this route's recipes can be learned here", also), spans = true }
    end
end

-- Look the place up again from where the player now stands, then do what the caption said.
function V.travel()
    -- Once the marks are on no row has them to offer.
    if V.where.travel == "marks" then V.filled = nil end
    V.travelIn(V.where)
    -- In a card short of lines what the press did is said where the bar's presses say theirs.
    if V.detailShort and V.where.told ~= nil then
        V.said, V.saidShop, V.where.told = V.where.told, nil, nil
    end
    BBB:RefreshLevelingSection()
end

function V.travelIn(held)
    if held.key == nil then return end
    local said = held.travel
    V.takePlaceIn(held, V.lookUp(held))
    V.goIn(held, said)
end

-- What the press's caption `said` it would do, at `held`'s place as just looked up (BBB:TakeWay):
-- a refusal on `held.refused`, else what the press did where nothing shows it by itself on `held.told`.
function V.goIn(held, said)
    local clause, refused
    held.travel, clause, refused = ask("TakeWay", said, held.place, held.item == nil and held.line or nil)
    held.refused = refused and warnGlyph() .. " " .. tostring(clause) or nil
    held.told = not refused and clause or nil
    if not held.refused then
        if V.said == V.tripRefusal then V.said = nil end
        V.tripRefusal = nil
        if V.where.line == held.line and V.where.key == held.key then V.where.refused = nil end
    end
end

-- The place's words and the press at the right end, laid over the line that holds them; over the line
-- that sends the player to a trainer the press alone, whose hover then has the words (V.fitDetail).
function V.buildWhere(kit, host)
    local frame = UI.Frame(host, { height = M.LINE + 2 })
    if frame == nil then return nil end
    frame.press = UI.Button(frame, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = "TRAVEL_GO", fallback = "Directions",
        point = { "RIGHT", frame, "RIGHT", 0, 0 }, onClick = function() V.travel() end })
    if frame.press ~= nil then
        frame.press._hintFn = function()
            local hint, asks = BBB.WayHint(V.where.travel), V.whereAside and V.where.forms or {}
            if hint == nil or asks[1] == nil then return hint or asks[1] end
            return hint .. "\n" .. asks[1]
        end
    end
    local pane = kit.PANE or {}
    frame.text = UI.Label(frame, {
        font = (tonumber(pane.MONEY_HEIGHT) or 0) > (tonumber(pane.REAGENT_HEIGHT) or 0)
            and "body" or "small",
        color = "text.mid",
        point = { { "LEFT", frame, "LEFT", 0, 0 }, { "RIGHT", frame, "RIGHT", 0, 0 } },
    })
    setShown(frame, false)
    return frame
end

-- The where frame over `row`, the detail line that holds it (or its press alone), or put away with
-- none: a unit taller than the line on each side, so its press stands at a control's height.
function V.placeWhere(panel, row)
    local where = panel and panel.where
    if where == nil then return end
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
end

-- The where frame's press in the words of what it can do now, or put away where that is nothing.
-- Measured again at each fit: a face or text size changed in the session moves it.
function V.fitWay(where)
    local way = V.where.travel
    local offered = way ~= nil and where.press ~= nil
    if offered and where.caption ~= way then
        where.caption = way
        where.press:SetKey(BBB.WayCaption(way))
    end
    setShown(where.press, offered)
    if offered then where.press:FitWidth() end
    return offered and where.press or nil
end

-- The last press's one clause, else the place in the longest of its forms the line holds beside what
-- stands at its right end, `taken` wide. Answers whether that stands whole.
function V.fitWhere(where, taken)
    local held = V.where
    if where.taken ~= taken then
        where.taken = taken
        call(where.text, "ClearAllPoints")
        call(where.text, "SetPoint", "LEFT", where, "LEFT", 0, 0)
        call(where.text, "SetPoint", "RIGHT", where, "RIGHT", -taken, 0)
    end
    paintInk(where.text, held.refused ~= nil and "warn" or "text.mid")
    local room = V.lineWidth() - taken
    local clause = held.refused or held.told
    if clause ~= nil then
        where.text:SetUntrusted(clause)
        return room <= 0 or widthOf(where.text) <= room
    end
    for _, words in ipairs(held.forms or {}) do
        where.text:SetUntrusted(words)
        if room <= 0 or widthOf(where.text) <= room then return true end
    end
    return false
end

-- The most important lines first: a short pane cuts from the bottom.
local function detailLines(vm, step)
    local kit, out = V.kit, {}
    local figures = vm.figures == true
    -- `markup` is a source written here with a coin in it, never a name the client gave.
    local function add(text, copper, source, tone, spans, markup)
        out[#out + 1] = { text = text, copper = copper, source = source, tone = tone,
            spans = spans, markup = markup }
    end
    -- The item the line just added names, for its hover.
    local function about(item) out[#out].item = item end
    if step.gap then
        -- Skip what the line under the heading already says.
        local said = W.gap({ from = step.from, to = step.to, why = step.gapWhy, need = step.gapNeed })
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
    -- The line under the heading already names a rank owed now, so that rank is listed here only
    -- with its cost.
    local early = V.rankEarly(vm, step)
    if step.rank ~= nil or (step.current and atRankCeiling(vm)) then
        local at = whole(type(step.rank) == "table" and step.rank.at or vm.maxRank)
        local rank = type(step.rank) == "table" and step.rank or {}
        local seen = W.seen(rank.seen)
        local fee = figures and seen ~= nil and type(rank.fee) == "number" and rank.fee or nil
        local text = W.rankSentence(vm, at)
            or BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", at)
        if fee ~= nil then
            add(text, fee, seen)
            out[#out].forms, out[#out].sends = W.seenForms(rank.seen), true
        elseif rank.place ~= nil then
            -- Its book is his already, as a recipe item is; what it is for stands on the row's hover.
            add(itemName(rank.item), nil, BBB.CraftHeldText(rank.place))
            about(rank.item)
        elseif figures and (type(rank.figure) == "table" or rank.unpriced) then
            -- Or bought like one.
            local name = itemName(rank.item)
            text = BBB.FormatLabel("CRAFT_LEVEL_BUY_RECIPE", "Buy %s", name)
            if rank.unpriced then
                add(text, false, BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name))
            else
                add(text, rank.figure.copper, kit.eachText(BBB, rank.figure))
                out[#out].forms = W.eachTextForms(rank.figure)
            end
            about(rank.item)
        elseif not (atRankCeiling(vm) and at == whole(vm.skill)) then
            add(text, nil, nil, nil, true)
            out[#out].sends = true
            if rank.item ~= nil then about(rank.item) end
        end
        if rank.short then
            add(warnGlyph() .. " " .. BBB.FormatLabel("CRAFT_LEVEL_RANK_LEVEL",
                "The next rank needs character level %d.", whole(rank.level)), nil, nil, "warn", true)
        end
    end
    local learn = step.learn
    local trainerLearn = type(learn) == "table" and learn.kind == "trainer"
    -- Where the trainer or the merchant stands, under the line that sends the player there.
    local under = trainerLearn or (V.where.item ~= nil and not V.where.book)
    if not under and not early then V.addWhere(out, vm, step) end
    if type(learn) == "table" and learn.kind == "trainer" and learn.seen then
        -- A fee is shown only beside where it was seen.
        local seen = W.seen(learn.at, learn.shared)
        add(BBB.FormatLabel("CRAFT_LEVEL_LEARN_TRAINER", "Learn at a trainer from skill %d", whole(learn.skill)),
            (figures and seen ~= nil) and tonumber(learn.fee) or nil, seen)
        out[#out].forms, out[#out].sends = W.seenForms(learn.at, learn.shared), true
    elseif type(learn) == "table" and learn.kind == "trainer" then
        add(warnGlyph() .. " " .. BBB.FormatLabel("CRAFT_LEVEL_LEARN_ABOUT", "Learn at a trainer from about skill %d",
            whole(learn.skill)), nil, nil, "warn", true)
        out[#out].sends = true
    elseif type(learn) == "table" and learn.kind == "scroll" and learn.held then
        if learn.place == nil then
            add(BBB.FormatLabel("CRAFT_LEVEL_USE_RECIPE", "Use %s from your bags", itemName(learn.item)),
                nil, nil, nil, true)
        else
            add(itemName(learn.item), nil, BBB.CraftHeldText(learn.place))
        end
        about(learn.item)
    elseif type(learn) == "table" and learn.kind == "scroll" then
        local name = itemName(learn.item)
        local text = BBB.FormatLabel("CRAFT_LEVEL_BUY_RECIPE", "Buy %s", name)
        if whole(learn.favor) > 0 then
            -- Bought with tokens, so never a gold figure.
            add(text, nil, V.favorText(learn.favor))
        elseif learn.bop and not W.merchantAsks(vm, learn) then
            add(text, nil, label("CRAFT_LEVEL_BOUND_RECIPE", "binds when picked up: no auction"
                .. " price"))
        elseif figures and type(learn.figure) == "table" then
            add(text, learn.figure.copper, kit.eachText(BBB, learn.figure))
            out[#out].forms = W.eachTextForms(learn.figure)
        else
            add(text, figures and false or nil,
                figures and BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name) or nil)
        end
        about(learn.item)
    end
    if under then V.addWhere(out, vm, step) end
    local station = step.station
    if type(station) == "table" then
        local name = itemName(station.item)
        local text = BBB.FormatLabel("CRAFT_LEVEL_PLACE_STATION", "Place %s", name)
        if station.place ~= nil then
            add(text, nil, BBB.CraftHeldText(station.place))
        elseif figures and type(station.figure) == "table" then
            add(text, station.figure.copper, kit.eachText(BBB, station.figure))
            out[#out].forms = W.eachTextForms(station.figure)
        else
            add(text, figures and false or nil,
                figures and BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name) or nil)
        end
        about(station.item)
    end
    -- Each tool the step needs and the character does not carry: where one of his lies, its price on the step
    -- the route counts it in, the warn mark where nothing prices it, and the bare need elsewhere.
    for _, tool in ipairs(type(step.tools) == "table" and step.tools or {}) do
        local text = BBB.FormatLabel("CRAFT_LEVEL_NEEDS_TOOL", "Needs: %s", itemName(tool.item))
        if tool.place ~= nil then
            add(text, nil, BBB.CraftHeldText(tool.place))
        elseif figures and type(tool.figure) == "table" then
            add(text, tool.figure.copper, kit.eachText(BBB, tool.figure))
            out[#out].forms = W.eachTextForms(tool.figure)
        elseif figures and tool.unpriced then
            add(warnGlyph() .. " " .. text, false, tool.bop and label("CRAFT_LEVEL_BOUND_RECIPE",
                "binds when picked up: no auction price") or label("TOOLTIP_VARIANT_UNPRICED", "no price"),
                "warn")
        else
            add(text, nil, nil, nil, true)
        end
        about(tool.item)
    end
    for _, tool in ipairs(type(step.toolsMade) == "table" and step.toolsMade or {}) do
        add(W.toolMade(tool), nil, nil, nil, true)
        about(tool.item)
    end
    -- What to make first, in the order to make it.
    for _, side in ipairs(type(step.sideCrafts) == "table" and step.sideCrafts or {}) do
        local name = safe(side.name, M.NAME_BYTES * 2) or itemName(side.item)
        -- Another profession's recipe, or a conversion, is named by what it makes.
        if side.lineName ~= nil or type(side.use) == "table" then
            local made = itemName(side.item)
            if made ~= "" then name = made end
        end
        local text = BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST", "Make %s first", name)
        local crafts = W.aboutCrafts(side.queueCrafts)
        -- Whole casts can make more than the step takes.
        if whole(side.left) > 0 then
            crafts = BBB.FormatLabel("CRAFT_LEVEL_MAKE_LEFT", "%s · %d left over", crafts, whole(side.left))
        end
        local other = safe(side.lineName, M.NAME_BYTES)
        if type(side.use) == "table" then
            -- A conversion is made by using the item, not by a craft.
            add(text, nil, BBB.FormatLabel("CRAFT_LEVEL_MAKE_FROM", "from %s %s", count(side.use.qty),
                itemName(side.use.item)))
        elseif side.known and other ~= nil then
            add(text, nil, BBB.FormatLabel("CRAFT_LEVEL_MAKE_WITH", "%s · with %s", crafts, other))
        elseif side.known then
            add(text, nil, crafts)
        else
            add(warnGlyph() .. " " .. text, nil, BBB.FormatLabel("CRAFT_LEVEL_MAKE_FIRST_LEARN",
                "%s · learn it first", crafts), "warn")
        end
        about(side.item)
        if side.buyable then out[#out].press = { kind = "buy", item = side.item } end
    end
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
    out.materials = materials
    for index = 1, math.min(M.MATERIALS, #materials) do
        local entry = materials[index]
        local name = itemName(entry.item)
        local text, short = W.material(name, entry.have, entry.need)
        local tone = short and "short" or nil
        if figures and type(entry.figure) == "table" then
            -- The unit price leads the source, so the money column holds totals on every line.
            add(text, entry.total, nil, tone, nil, W.each(entry.figure, W.otherFigure(vm, entry)))
            out[#out].forms = W.eachForms(entry.figure, W.otherFigure(vm, entry))
        elseif figures and not short then
            add(text, false, label("CRAFT_LEVEL_HELD_UNPRICED", "no price · you hold enough"), tone)
        elseif figures then
            add(text, false, BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", name), tone)
        else
            add(text, nil, nil, tone, true)
        end
        about(entry.item)
        out[#out].material = true
        if figures and V.boughtSet(vm)[entry.item] then
            out[#out].press = { kind = "make", item = entry.item }
        end
    end
    -- A rank that could be trained by now waits under the materials, the way first: the craft needs neither, and
    -- the line under the heading says to train it.
    if early then
        V.addWhere(out, vm, step)
        local fee, _, at = ask("LevelingRankFact", vm.line, math.floor(whole(vm.maxRank) / M.RANK) + 1)
        local seen = W.seen(at)
        if figures and seen ~= nil and type(fee) == "number" then
            add(label("CRAFT_LEVEL_FEE", "Fee"), fee, seen)
            out[#out].forms = W.seenForms(at)
        end
    end
    if step.current and tonumber(step.covers) ~= nil then add(W.covers(step.covers), nil, nil, nil, true) end
    if step.slow and W.casting(step.seconds) ~= nil then
        add(BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting", W.casting(step.seconds)), nil, nil, nil,
            true)
    end
    local makes = step.makes
    -- A product that brings nothing back draws no line.
    if type(makes) == "table" and (tonumber(makes.sell) or 0) > 0 then
        local made = whole(makes.made)
        local text = made == 1 and label("CRAFT_LEVEL_MAKES_ONE", "Makes 1")
            or BBB.FormatLabel("CRAFT_LEVEL_MAKES", "Makes about %d", made)
        if figures and type(makes.recoup) == "number" and whole(makes.left) > 0 then
            add(text, makes.recoup, V.backSource(makes))
        else
            add(text, nil, nil, nil, true)
        end
    end
    local runner = step.runnerUp
    if type(runner) == "table" then
        local text = BBB.FormatLabel("CRAFT_LEVEL_NEXT_BEST", "Next best: %s",
            safe(runner.name, M.NAME_BYTES * 2) or "")
        -- The exact comparison over the whole route, once the model has worked it out.
        local exact = figures and type(runner.exact) == "table" and type(runner.exact.diff) == "number"
            and runner.exact or nil
        if exact ~= nil then
            add(text, exact.diff ~= 0 and math.abs(exact.diff) or nil, V.exactSource(exact))
        elseif figures and type(runner.extra) == "number" and runner.extra > 0 then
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

-- From the right: All materials, Shop step, the meta, the title. Where they do not all fit the meta
-- goes whole and is never cut.
function V.layDetailHead(panel)
    local title, meta, head = panel.title, panel.meta, panel.head
    local inset = panel.headInset or 0
    local all, allW = panel.all, 0
    if all ~= nil then
        local offered = V.detailWanted == true and (V.matCount or 0) > 0
        setShown(all, offered)
        if offered then allW = (tonumber(call(all, "GetWidth")) or 0) + M.MD end
    end
    local shopStep = panel.shopStep
    if shopStep ~= nil then
        local offered = V.detailWanted == true and V.shopStepOn == true
        setShown(shopStep, offered)
        if offered then
            call(shopStep, "ClearAllPoints")
            call(shopStep, "SetPoint", "RIGHT", head, "RIGHT", -allW, 0)
            allW = allW + (tonumber(call(shopStep, "GetWidth")) or 0) + M.MD
        end
    end
    -- The count of what the card leaves out, where no line of it holds that (V.placeMore), in the meta's place.
    if V.moreOnHead then
        call(panel.more, "SetParent", head)
        call(panel.more, "ClearAllPoints")
        call(panel.more, "SetPoint", "RIGHT", head, "RIGHT", -allW, 0)
        allW = allW + (tonumber(call(panel.more, "GetWidth")) or 0) + M.MD
    end
    local width = tonumber(call(head, "GetWidth")) or 0
    local metaW = V.moreOnHead and 0 or widthOf(meta)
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
    V.detailRows, V.whereRow, V.learnRow, V.detailMats = nil, nil, nil, nil
    V.placePresses(panel, nil)
    V.holdWhere(vm, step)
    V.shopStepOn, V.shopStepHint = V.shopStepFor(vm, step)
    -- The model works out the selected step's runner-up in turns of its own, never here.
    ask("LevelingStepSelected", vm.line, step ~= nil and not step.gap and step.key or nil)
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
        local join = BBB.JoinSeparator()
        panel.meta:SetUntrusted(W.span(step.from, step.to) .. join .. W.aboutCrafts(W.crafts(step))
            .. join .. W.chance(step))
        V.headItem(panel, step.output)
    end
    local lines = detailLines(vm, step)
    local laid = {}
    V.detailMats = lines.materials
    for index = 1, math.min(#lines, #panel.lineRows) do
        local entry, row = lines[index], panel.lineRows[index]
        -- The line over whom to ask, where the panel sets that one aside (V.fitDetail).
        if entry.sends and V.whereRow == nil then V.learnRow = row end
        if entry.where then V.whereRow = row end
        row.material = entry.material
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
        row.markup, row.forms, row.formAt = entry.markup ~= nil, entry.forms, entry.forms and 1 or nil
        V.setSource(row, entry.markup or entry.source)
        row.spans = entry.spans == true
        if row.hover ~= nil then row.hover:SetItem(entry.item) end
        row.shown = true
        laid[#laid + 1] = row
    end
    V.placePresses(panel, lines)
    V.detailLines = #laid
    V.detailRows, V.detailNeed = laid, measureRows(laid)
    V.layDetail()
end

-- ── What the card shows of the step's lines ─────────────────────────────────

-- "+1 more" at the end of the card's last line; its hover says the materials it counts.
function V.buildMore(host)
    local more = UI.Frame(host, { height = M.LINE })
    if more == nil then return nil end
    more.text = UI.Label(more, { font = "small", color = "text.mid", justify = "RIGHT",
        point = { { "LEFT", more, "LEFT", 0, 0 }, { "RIGHT", more, "RIGHT", 0, 0 } } })
    call(more, "SetMouseMotionEnabled", true)
    hoverOn(more, nil, function()
        local lines, mats = {}, V.detailMats or {}
        for index = #mats - (more.left or 0) + 1, #mats do W.materialHover(lines, V.vm, mats[index]) end
        return lines
    end)
    setShown(more, false)
    return more
end

-- THE CARD SHOWS THE FIRST OF ITS LINES, as many as the pane has room for (V.detailCap), and leaves no
-- material out without a word. Where a line would be cut, whom to ask, with nobody known to lead to, is
-- set aside, and its press stands at the end of the line that sends the player there, where that
-- line's words stand whole beside it. What the card still cannot hold, its last line counts.
function V.fitDetail(panel, pane)
    local where, own, over = panel.where, V.whereRow, V.learnRow
    local press = own ~= nil and V.fitWay(where) or nil
    for _, row in ipairs(panel.lineRows) do row.more, row.aside = nil, nil end
    V.detailShort = V.detailCap(pane) < (V.detailLines or 0)
    local aside = V.detailShort and own ~= nil and over ~= nil and V.where.place == nil
        and V.where.item == nil and V.where.told == nil
    if aside and press ~= nil then
        over.press = press
        aside = V.standsWhole(over)
    end
    if over ~= nil then over.press = aside and press or nil end
    if own ~= nil then own.aside, own.press = aside or nil, not aside and press or nil end
    V.whereAside = aside
    local at = own
    if aside then at = press ~= nil and over or nil end
    V.placeWhere(panel, at)
    if aside then where.text:SetUntrusted(nil) end
    local left, last, held = V.detailCap(pane), nil, 0
    for _, row in ipairs(panel.lineRows) do
        local stands = row.shown == true and not row.aside and left > 0
        if stands then
            left, last = left - 1, row
            if row.material then held = held + 1 end
        end
        setShown(row.line, stands)
    end
    local cut = #(V.detailMats or {}) - held
    V.placeMore(panel, last, cut)
    -- The columns again beside what now stands at a line's end, and once more when it has gone.
    local moved = aside or cut > 0
    if moved or V.detailMoved then V.layDetail() end
    V.detailMoved = moved
    if own ~= nil and not aside then V.fitWhere(where, V.pressRoom(own)) end
end

-- How many materials the card leaves out, `left`, at the end of its last line `row`, before that
-- line's press; on the head where no line stands, or none whose words stand whole beside it.
function V.placeMore(panel, row, left)
    local more = panel.more
    if more == nil then return end
    more.left, V.moreOnHead = left, false
    setShown(more, left > 0)
    if left <= 0 then return end
    more.text:SetUntrusted(BBB.FormatLabel("UI_LAUNCHER_COOLDOWN_MORE", "+%d more", left))
    call(more, "SetWidth", math.ceil(widthOf(more.text)) + 2)
    if row ~= nil then
        row.more = more
        if not V.standsWhole(row) then row.more, row = nil, nil end
    end
    V.moreOnHead = row == nil
    if row == nil then return end
    call(more, "SetParent", row.line)
    call(more, "ClearAllPoints")
    if row.press ~= nil then
        call(more, "SetPoint", "RIGHT", row.press, "LEFT", -M.MD, 0)
    else
        call(more, "SetPoint", "RIGHT", row.line, "RIGHT", 0, 0)
    end
end

-- How wide the card's lines are, the head's own width: one not shown yet has none.
function V.lineWidth()
    return tonumber(call(V.pane.detail.head, "GetWidth")) or 0
end

-- Whether a line's words stand whole beside what stands at its right end (V.pressRoom), its source in
-- the shortest words it has.
function V.standsWhole(row)
    local width, taken = V.lineWidth(), V.pressRoom(row)
    if width <= 0 then return true end
    if row == V.whereRow then return V.fitWhere(V.pane.detail.where, taken) end
    if row.spans then return widthOf(row.name) + taken <= width end
    local names, money = V.ownColumns(V.detailRows)
    return V.fitSource(row, width - names - 2 * M.NAME_GAP - money - taken)
end

-- The detail's own two columns: its names, no wider than the kit's cap, and its money column only
-- as wide as the figures it holds; the kit's own where the card draws no figure.
function V.ownColumns(laid)
    if V.cardName == nil then return math.max(V.kit.PANE.NAME_WIDTH, V.detailNeed or 0), 120 end
    local figures = 0
    for _, each in ipairs(laid) do
        if not each.spans then figures = math.max(figures, widthOf(each.value)) end
    end
    return math.min(V.detailNeed or 0, V.kit.PANE.NAME_MAX or math.huge), math.ceil(figures)
end

-- Uses the card's columns, so the money lines up across the two. A longer name widens the column
-- here rather than being cut.
function V.layDetail()
    local laid = V.detailRows
    V.detailCut = false
    if laid == nil or #laid == 0 then return end
    if V.cardName == nil then
        V.kit.PANE.layNames(laid, nil)
        for _, row in ipairs(laid) do
            row.nameWidth = nil
            local last = row.more or row.press
            if last ~= nil then
                call(row.spans and row.name or row.source, "SetPoint", "RIGHT", last, "LEFT", -M.MD, 0)
            end
        end
        return
    end
    local name = math.max(V.cardName, V.detailNeed or 0)
    -- Start from the whole words: a wider line can hold again what a narrower one gave up.
    for _, row in ipairs(laid) do
        if row.forms ~= nil and row.formAt ~= 1 then
            row.formAt = 1
            V.setSource(row, row.forms[1])
        end
    end
    -- Where the shared columns would cut a source, the detail uses its own: its names, and money
    -- only as wide as its figures.
    local width = tonumber(call(laid[1].line, "GetWidth")) or 0
    if width > 0 then
        local room = width - name - 2 * M.NAME_GAP - V.cardMoney
        for _, row in ipairs(laid) do
            if not row.spans and widthOf(row.source) > room - V.pressRoom(row) then
                local names, money = V.ownColumns(laid)
                layRows(laid, names, money)
                -- A source still cut steps down to its shorter words; from the first one cut even
                -- so the card draws no line past the detail's floor (V.detailCap).
                local left = width - names - 2 * M.NAME_GAP - money
                for index, each in ipairs(laid) do
                    if not each.spans and not V.fitSource(each, left - V.pressRoom(each)) then
                        V.detailCut = V.detailCut or index
                    end
                end
                return
            end
        end
    end
    layRows(laid, name, V.cardMoney)
end

function V.setSource(row, words)
    if row.markup then
        row.source:SetResolver(function() return words end)
    else
        row.source:SetUntrusted(words)
    end
end

-- Also answers whether the words it ends on fit.
function V.fitSource(row, room)
    local forms = row.forms
    if forms == nil then return widthOf(row.source) <= room end
    for index = 1, #forms do
        if row.formAt ~= index then
            row.formAt = index
            V.setSource(row, forms[index])
        end
        if widthOf(row.source) <= room then return true end
    end
    return false
end

local function greyWith(press, why)
    if press == nil then return end
    press._levelWhy = why
    if why ~= nil then press:SetUIEnabled(false) else press:SetReason(nil) end
end

-- Why Shop missing is greyed, or nil, and its hover. The step banner asks the same.
function V.shopWhy(vm, listName)
    local shop = type(vm.shop) == "table" and vm.shop or {}
    local short, merchant = tonumber(shop.short) or 0, whole(shop.merchant)
    -- Without prices it is not known which items the route buys and which it makes.
    local shopWhy = vm.state == "route" and vm.figures ~= true
        and label("CRAFT_LEVEL_NEEDS_PRICES", "the route needs prices first.") or nil
    -- Nothing is short, but lines this press wrote ask for more than the route needs now: it lowers
    -- them.
    local lowers = (vm.state == "route" and shopWhy == nil and short <= 0)
        and whole(ask("LevelingShopLowers", vm.line, listName)) or 0
    if vm.state ~= "route" then
        shopWhy = label("CRAFT_LEVEL_SHOP_NO_ROUTE", "there is no route to shop for yet.")
    elseif lowers > 0 then
        shopWhy = nil
    elseif shopWhy == nil and short <= 0 and shop.unpriced ~= nil then
        shopWhy = BBB.FormatLabel("CRAFT_FIGURE_COST_MISSING", "no price for %s", itemName(shop.unpriced)) .. "."
    elseif shopWhy == nil and short <= 0 and merchant == 1 then
        shopWhy = label("CRAFT_LEVEL_SHOP_MERCHANT_ONE",
            "the 1 material still short is sold by a merchant.")
    elseif shopWhy == nil and short <= 0 and merchant > 1 then
        shopWhy = BBB.FormatLabel("CRAFT_LEVEL_SHOP_MERCHANT",
            "the %s materials still short are sold by a merchant.", count(merchant))
    elseif shopWhy == nil and short <= 0 then
        shopWhy = label("CRAFT_LEVEL_SHOP_NONE", "you hold everything the route needs.")
    end
    local hint
    if lowers > 0 then
        hint = BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT_LOWER", "Lowers the lines it added to your"
            .. " list '%s' to what is still needed.", listName)
    elseif shop.span == "step" then
        hint = BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT_STEP", "Adds what this step still needs"
            .. " to your list '%s', plus spares for bad luck.", listName)
    elseif shop.span == "rank" then
        hint = BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT_RANK", "Adds to your list '%s' what the route"
            .. " still needs up to the next rank, plus spares for bad luck.", listName)
    else
        hint = BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT", "Adds what the route still needs to your"
            .. " list '%s', plus spares for bad luck.", listName)
    end
    return shopWhy, hint
end

-- Shop step: offered on the current step alone, and only where it would add or raise a line. It
-- never lowers one.
function V.shopStepFor(vm, step)
    if type(vm) ~= "table" or vm.preview or vm.state ~= "route" or vm.figures ~= true
        or type(step) ~= "table" or step.gap or not step.current or type(vm.shop) ~= "table"
        or type(vm.shop.step) ~= "table" then
        return false, nil
    end
    local listName = V.listName(vm)
    if whole(ask("LevelingShopStepAdds", vm.line, listName)) <= 0 then return false, nil end
    return true, BBB.FormatLabel("CRAFT_LEVEL_SHOP_HINT_STEP", "Adds what this step still needs"
        .. " to your list '%s', plus spares for bad luck.", listName)
end

local function paintBar(vm, current, shown)
    local bar = V.pane.bar
    if bar == nil then return end
    setShown(bar, shown)
    V.showCraft(shown and not vm.preview)
    if not shown then
        -- A hidden bar keeps no old total.
        if V.barContext.total ~= nil or V.barContext.noteResolver ~= nil then
            V.setContext(bar, nil, nil)
        end
        return
    end
    if callable(bar.HoldLayout) then bar:HoldLayout() end
    local ok, err = pcall(function()
        V.noteStop(vm)
        V.paintCraft(vm, current)
        local shop = type(vm.shop) == "table" and vm.shop or {}
        local shopWhy
        shopWhy, V.shopHint = V.shopWhy(vm, V.listName(vm))
        if V.shopMoved then shopWhy = shopWhy or label("UI_CONFIRM_NOT_READY", "ready in a moment.") end
        greyWith(bar.shop, shopWhy)
        -- The last answer stands while the count and the total it was given for do.
        local saidShop = V.saidShop
        if saidShop ~= nil and (saidShop.short ~= tonumber(shop.short)
            or saidShop.buy ~= tonumber(shop.buy)) then
            V.said, V.saidShop = nil, nil
        end
        -- The card already shows the whole route's total, so the bar shows one only where the press
        -- buys a part.
        local total = shop.span ~= nil and vm.figures and tonumber(shop.buy) or nil
        if total ~= nil and total <= 0 then total = nil end
        local note = V.said or (V.PAGE.missed and W.openedNothing()) or nil
        local led = BBB.JoinSeparator():gsub("^%s+", "")
        if total ~= nil then note = led .. (note or W.spanNote(shop.span, whole(shop.merchant))) end
        V.setContext(bar, total, note)
    end)
    if callable(bar.ReleaseLayout) then bar:ReleaseLayout() end
    if not ok then error(err, 0) end
end

function W.spanNote(span, merchant)
    if span == "step" then
        if merchant == 1 then
            return label("CRAFT_LEVEL_SHOP_NOTE_STEP_MERCHANT_ONE",
                "to buy for this step, with a margin; 1 of them from a merchant")
        elseif merchant > 1 then
            return BBB.FormatLabel("CRAFT_LEVEL_SHOP_NOTE_STEP_MERCHANT",
                "to buy for this step, with a margin; %s of them from a merchant", count(merchant))
        end
        return label("CRAFT_LEVEL_SHOP_NOTE_STEP", "to buy for this step, with a margin")
    end
    if merchant == 1 then
        return label("CRAFT_LEVEL_SHOP_NOTE_RANK_MERCHANT_ONE",
            "to buy up to the next rank, incl. spares; 1 material from a merchant")
    elseif merchant > 1 then
        return BBB.FormatLabel("CRAFT_LEVEL_SHOP_NOTE_RANK_MERCHANT",
            "to buy up to the next rank, incl. spares; %s materials from a merchant",
            count(merchant))
    end
    return label("CRAFT_LEVEL_SHOP_NOTE_RANK", "to buy up to the next rank, incl. spares")
end

function W.byHand()
    return label("CRAFT_LEVEL_CRAFT_BY_HAND", "craft it in the profession window.")
end

function W.nextRank(vm, trained)
    return W.rankSentence(vm, trained)
        or BBB.FormatLabel("CRAFT_LEVEL_HOW_RANK", "Train the next rank to pass %d.", whole(trained))
end

-- Said after a press that should have opened a profession's window opened none.
function W.openedNothing()
    local text = ask("CraftRefusalText", "house_closed")
    if type(text) == "string" and callable(UI.OpenOnCapital) then return UI.OpenOnCapital(text) end
    return text
end

-- The same for a profession never opened here.
function W.openByHand(vm)
    return BBB.FormatLabel("CRAFT_LEVEL_UNREAD_BY_HAND", "In the Professions window, click %s.",
        W.profession(vm))
end

function V.listName(vm)
    return BBB:LevelingShopListName(W.profession(vm))
end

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

local function reveal(list, ordinal)
    if not V.reveal or ordinal == nil then return end
    V.reveal = false
    if V.pane ~= nil then call(V.pane, "Reflow") end
    call(list, "RevealId", ordinal)
end

-- The press under "Open Tailoring once", where this client can open that window. Answers the
-- sentence for a click that opened none.
function V.opensUnread(vm, state)
    EMPTY.action = nil
    if state ~= "unread" or BBB.LEVELING_CRAFT_PRESS_ENABLED ~= true
        or not callable(BBB.ProfessionOpenAction) then
        return nil
    end
    V.openAction = V.openAction or BBB:ProfessionOpenAction(V.PAGE.soon)
    local can, missed = V.openAction:Aim(vm.name, vm.line)
    if not can then return nil end
    EMPTY.action = V.openAction
    return missed and W.openByHand(vm) or nil
end

-- Refilled only when the route, its figures, the stamp or the step the gold ends on changed.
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
    else
        local at, gold = V.goldEnds(vm)
        local ends = at ~= nil and (at .. ":" .. gold) or nil
        if V.filled ~= vm or V.filledFigures ~= figures or V.filledStamp ~= V.stampText
            or V.filledEnds ~= ends then
            fillProvider(provider, vm)
            V.filled, V.filledFigures, V.filledStamp, V.filledEnds = vm, figures, V.stampText, ends
        end
    end
    setShown(list.header, route and #provider.rows > 0)
    V.paintWorking(list, vm, state)
    provider.columns = V.stepSet(list, provider)
    list:SetProvider(provider)
    V.paintPutBack(vm, route)
    if not route then return nil end
    -- On opening, select the current step, unless a step is already chosen or this is a preview.
    if V.openPick then
        V.openPick = nil
        if V.selected == nil and not vm.preview then
            for _, step in ipairs(provider.rows) do
                if V.selected == nil and step.current and not step.gap then
                    V.selected, V.auto, V.reveal = step.key, nil, true
                end
            end
        end
    end
    -- Keep the selection by its key. A new end changes the last step's key, so next try the same
    -- recipe from the same skill, then the current step. While there are no materials to show, the
    -- first step that is not a gap is selected instead.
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
    if chosen == nil and V.selected ~= nil then
        for _, step in ipairs(provider.rows) do
            if chosen == nil and step.current and not step.gap then chosen = step end
        end
        if chosen ~= nil then V.selected, V.reveal = chosen.key, true end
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
    reveal(list, ordinal)
    return chosen
end

-- Refilled only for a new model or a moved stamp.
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
        -- Follow a selected row that a re-price moved, but leave the player's own scroll alone.
        local index = id ~= nil and provider:indexOfId(id) or nil
        if index ~= nil and (id ~= V.matRevealed or index ~= V.matRevealedAt) then
            call(list, "RevealId", id)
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
            title = title .. BBB.JoinSeparator() .. BBB.FormatLabel("CRAFT_LEVEL_BASIS_CHANGED", "%s changed",
                count(changed))
        end
    end
    panel.title:SetUntrusted(title)
    V.apartLines = row == nil and V.offRouteLines(basis, provider) or nil
    setShown(panel.apart, V.apartLines ~= nil)
    V.paintChips(panel, basis, row)
    V.layMatHead(panel, row and row.item or nil)
end

function V.offRouteLines(basis, provider)
    local lines = nil
    for _, item in ipairs(basis ~= nil and type(basis.apart) == "table" and basis.apart or {}) do
        if provider == nil or provider.byId[item] == nil then
            lines = lines or {}
            lines[#lines + 1] = "line"
            lines[#lines + 1] = itemName(item)
            lines[#lines + 1] = false
        end
    end
    return lines
end

-- For every material, or for the selected one. A choice is greyed only where it could change
-- nothing, and never the page's rule while the item is set apart, because that press takes the item
-- back.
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
            if row.merchant or row.basis == "vendor" or row.altMerchant then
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

-- Opens on the profession whose window is open, once per window, so a later choice here stands. A
-- window opened to make a part of the current step does not count.
function V.arrive()
    local open, child = ask("CraftOpenLineNames")
    if type(open) ~= "string" then
        V.windowTaken = nil
        return
    end
    if V.windowTaken == open then return end
    local plan = not V.overview and ask("LevelingCraftStep", V.line or V.rememberedLine()) or nil
    if type(plan) == "table" and plan.craftLine ~= plan.lineId and (plan.line == open or plan.line == child) then
        V.windowTaken = open
        return
    end
    for _, prof in ipairs(ask("LevelingProfessions") or {}) do
        if prof.name == open or prof.name == child then
            V.windowTaken, V.overview = open, false
            V.showLine(prof.line)
            return
        end
    end
end

-- The profession whose window this character opened last, else the first.
function V.openedLast(profs)
    local ok, db = false, nil
    if callable(BBB.CharacterDb) then ok, db = pcall(BBB.CharacterDb, false) end
    local known = ok and type(db) == "table" and type(db.craftKnown) == "table" and db.craftKnown or {}
    local line, latest = profs[1] and profs[1].line or nil, 0
    for _, prof in ipairs(profs) do
        local entry = prof.name ~= nil and known[prof.name] or nil
        local at = type(entry) == "table" and tonumber(entry.at) or 0
        if at > latest then line, latest = prof.line, at end
    end
    return line
end

-- An end set on a preview becomes the route's first end once the profession is learned, and never
-- replaces one.
function V.keepPlannedEnd(line)
    local planned = tonumber((ask("LevelingRouteOption", line, "previewEnd"))) or 0
    if planned <= 0 then return end
    if ask("LevelingTarget", line) == nil and ask("LevelingHeld", line) == nil then
        ask("LevelingSetTarget", line, planned)
    end
    ask("LevelingSetRouteOption", line, "previewEnd", 0)
end

-- Answers the banner, the counts and whether a figure was drawn.
local function paintShown(ctx)
    local pane = V.pane
    -- Somebody met since the rows were filled: what their presses offer is worked out again.
    local met = ask("PeopleMetSerial")
    if V.met ~= met then V.met, V.nobody, V.filled = met, nil, nil end
    local profs = ask("LevelingProfessions")
    if type(profs) ~= "table" then profs = {} end
    local others = V.othersOf()
    if V.wantsOverview(profs) then return V.paintOverview(ctx, profs, others) end
    V.leaveOverview()
    local line = nil
    for _, prof in ipairs(profs) do
        if prof.line == V.line then line = prof.line end
    end
    local preview = line == nil and V.otherLine(others, V.line) or nil
    if line == nil and preview == nil then
        local remembered = V.rememberedLine()
        for _, prof in ipairs(profs) do
            if prof.line == remembered then line = prof.line end
        end
    end
    if line == nil and preview == nil then line = V.openedLast(profs) end
    if V.vm and V.vm.line ~= (preview or line) then V.finishTarget() end
    V.line = preview or line
    local vm = nil
    if preview ~= nil then
        vm = ask("LevelingPreviewModel", preview, ctx.memo, ctx.carried)
    elseif line ~= nil then
        V.keepPlannedEnd(line)
        vm = ask("LevelingViewModel", line, ctx.memo, ctx.carried)
    end
    if type(vm) ~= "table" then vm = nil end
    local state = vm ~= nil and vm.state or "no_profession"
    if vm ~= nil and state == "route" and type(vm.steps) ~= "table" then state = "nothing_priced" end
    V.vm = vm
    local summary = pane.summary
    V.summaryShown = vm ~= nil and summary ~= nil
    if vm == nil and #others > 0 then V.summaryShown = V.headOnly(profs, others, V.NOT_LEARNED) end
    setShown(summary, V.summaryShown)
    local banner, meta, title, because = nil, nil, nil, nil
    if vm ~= nil then
        paintHead(vm, profs, others)
        paintCard(vm)
        paintNotice(vm)
    else
        V.figuresOn, V.footText, V.footSlow, V.cardTally, V.cardWait = false, nil, false, nil, nil
        if pane.notice ~= nil then setShown(pane.notice, false) end
    end
    if state == "route" then
        banner = W.banner(vm)
        -- Adds up the crafts as the rows show them, so the column matches the count.
        local steps, crafts = 0, 0
        for _, step in ipairs(vm.steps) do
            if not step.gap then
                steps = steps + 1
                crafts = crafts + W.crafts(step)
            end
        end
        local join = BBB.JoinSeparator()
        meta = W.steps(steps) .. join .. W.aboutCrafts(crafts)
        local casting = type(vm.totals) == "table" and W.casting(vm.totals.seconds) or nil
        if casting ~= nil then
            meta = meta .. join .. BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting", casting)
        end
    else
        title, because = W.state(vm, state)
        if vm ~= nil and vm.preview then banner = W.preview() end
    end
    because = V.opensUnread(vm, state) or because
    V.bannerText = banner
    local chosen = paintList(vm, state, title, because)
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
            V.whereRow, V.learnRow, V.detailMats = nil, nil, nil
            V.placeWhere(pane.detail, nil)
        end
        V.detailWanted, V.materialsWanted = false, false
        setShown(pane.detail, false)
    end
    V.paintMaterials(vm, V.materialsWanted)
    -- The current row can be a gap, and then nothing is crafted.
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
    if not V.shown then V.arrive() end
    V.shown = true
    return paintShown(ctx)
end

-- ── The route's options ─────────────────────────────────────────────────────
--
-- One entry per choice: `option` is its key in LevelingObserve.lua's registry; `kind` is "flag" (a
-- check) or "word" (a title, then one radio for each of `words`). Keep `key` and `fallback` side by
-- side: the locale tests read them as a pair.
V.ROUTE_OPTIONS = {}

-- `hint` answers the entry's hover.
V.ROUTE_OPTIONS[#V.ROUTE_OPTIONS + 1] = { option = "pace", kind = "word",
    key = "CRAFT_LEVEL_OPT_PACE", fallback = "Pace",
    hint = function(vm, value) return V.paceHint(vm, value) end,
    words = {
        { value = "cheapest", key = "CRAFT_LEVEL_PACE_CHEAPEST", fallback = "Cheapest" },
        { value = "balanced", key = "CRAFT_LEVEL_PACE_BALANCED", fallback = "Balanced" },
        { value = "fewest", key = "CRAFT_LEVEL_PACE_FEWEST", fallback = "Fewest crafts" },
    } }
V.ROUTE_OPTIONS[#V.ROUTE_OPTIONS + 1] = { option = "noGreen", kind = "flag",
    key = "CRAFT_LEVEL_OPT_NO_GREEN", fallback = "No green recipes",
    hint = function(vm) return V.greenHint(vm) end }

-- No recipe item from the auction house or a merchant; one the bags hold still counts.
V.ROUTE_OPTIONS[#V.ROUTE_OPTIONS + 1] = { option = "noRecipes", kind = "flag",
    key = "CRAFT_LEVEL_OPT_NO_RECIPES", fallback = "No recipes to buy" }

-- The route may then learn recipes sold for Merchant's Favor, at no gold cost.
V.ROUTE_OPTIONS[#V.ROUTE_OPTIONS + 1] = { option = "favor", kind = "flag",
    key = "CRAFT_LEVEL_OPT_FAVOR", fallback = "Use Merchant's Favor recipes" }

-- Changes only the shopping list, so it solves no route and stands after the choices that do.
V.ROUTE_OPTIONS[#V.ROUTE_OPTIONS + 1] = { option = "shop", kind = "word",
    key = "CRAFT_LEVEL_OPT_SHOP", fallback = "Shop missing buys",
    words = {
        { value = "route", key = "CRAFT_LEVEL_OPT_SHOP_ROUTE", fallback = "Whole route" },
        { value = "rank", key = "CRAFT_LEVEL_OPT_SHOP_RANK", fallback = "To the next rank" },
        { value = "step", key = "CRAFT_LEVEL_OPT_SHOP_STEP", fallback = "This step" },
    } }

-- nil for a pace not chosen, and until both routes are known.
function V.paceHint(vm, value)
    local pace = type(vm) == "table" and vm.pace or nil
    if type(pace) ~= "table" or pace.pace ~= value then return nil end
    if pace.same then return label("CRAFT_LEVEL_PACE_SAME", "The same route as Balanced") end
    local money = whole(pace.net) - whole(pace.balancedNet)
    local seconds = whole(pace.seconds) - whole(pace.balancedSeconds)
    local cost
    if money == 0 then
        cost = label("CRAFT_LEVEL_PACE_SAME_COST", "same cost")
    else
        cost = (money > 0 and "+" or "") .. (inlineMoney(money) or "")
    end
    local time
    if seconds > -30 and seconds < 30 then
        time = label("CRAFT_LEVEL_PACE_SAME_TIME", "same crafting time")
    else
        time = BBB.FormatLabel("CRAFT_LEVEL_CASTING", "%s crafting",
            (seconds > 0 and "+" or "-") .. (W.casting(seconds > 0 and seconds or -seconds) or ""))
    end
    return BBB.FormatLabel("CRAFT_LEVEL_PACE_VS", "Against Balanced: %s, %s", cost, time)
end

function V.greenHint(vm)
    if type(vm) ~= "table" or type(vm.greenPoints) ~= "number" then return nil end
    return BBB.FormatLabel("CRAFT_LEVEL_GREEN_POINTS", "Green points on the route: %s", count(vm.greenPoints))
end

function V.entryHint(choice, value)
    if not callable(choice.hint) then return nil end
    return function() return choice.hint(V.vm, value) end
end

function V.optionCount(vm)
    local opts = type(vm) == "table" and type(vm.options) == "table" and vm.options or {}
    return #(opts.struck or {}) + #(opts.bought or {}) + #V.ROUTE_OPTIONS
end

function V.boughtSet(vm)
    local set = {}
    local opts = type(vm) == "table" and type(vm.options) == "table" and vm.options or {}
    for _, entry in ipairs(opts.bought or {}) do set[entry.item] = true end
    return set
end

function V.optionEntries(vm)
    local entries = {}
    local opts = type(vm) == "table" and type(vm.options) == "table" and vm.options or {}
    local struck, bought = opts.struck or {}, opts.bought or {}
    if #struck > 0 then
        entries[#entries + 1] = { kind = "title",
            text = BBB.FormatLabel("CRAFT_LEVEL_LEFT_OUT_COUNT", "Left out: %d", #struck) }
        for _, entry in ipairs(struck) do
            local spell = entry.recipe
            entries[#entries + 1] = { text = V.putBackOne(entry), onPress = function() V.putBack(spell) end }
        end
        if #struck > 1 then
            entries[#entries + 1] = { text = label("CRAFT_LEVEL_PUT_BACK_ALL", "Put back all"),
                onPress = function() V.putBack(nil) end }
        end
    end
    if #bought > 0 then
        if #entries > 0 then entries[#entries + 1] = { kind = "gap" } end
        entries[#entries + 1] = { kind = "title",
            text = BBB.FormatLabel("CRAFT_LEVEL_BOUGHT_COUNT", "Bought ready-made: %d", #bought) }
        for _, entry in ipairs(bought) do
            local item = entry.item
            entries[#entries + 1] = { text = BBB.FormatLabel("CRAFT_LEVEL_MAKE_AGAIN", "Make %s", itemName(item)),
                onPress = function() V.setBuyReady(item, false) end }
        end
    end
    local line = type(vm) == "table" and vm.line or nil
    for _, choice in ipairs(V.ROUTE_OPTIONS) do
        if #entries > 0 then entries[#entries + 1] = { kind = "gap" } end
        local key = choice.option
        if choice.kind == "flag" then
            entries[#entries + 1] = { kind = "check", text = label(choice.key, choice.fallback),
                checked = function() return ask("LevelingRouteOption", line, key) == true end,
                onToggle = function(on) V.setOption(key, on) end, hint = V.entryHint(choice) }
        else
            entries[#entries + 1] = { kind = "title", text = label(choice.key, choice.fallback) }
            for _, word in ipairs(choice.words or {}) do
                local value = word.value
                entries[#entries + 1] = { kind = "radio", text = label(word.key, word.fallback),
                    checked = function() return ask("LevelingRouteOption", line, key) == value end,
                    onPress = function() V.setOption(key, value) end, hint = V.entryHint(choice, value) }
            end
        end
    end
    -- The step banner's switch belongs to the character and not to this route, so it stands last
    -- and apart.
    local banner = callable(V.bannerEntry) and V.bannerEntry() or nil
    if type(banner) == "table" then
        if #entries > 0 then entries[#entries + 1] = { kind = "gap" } end
        entries[#entries + 1] = banner
    end
    return entries
end

function V.toggleOptions()
    local summary = V.pane and V.pane.summary
    local press = summary and summary.options
    if press == nil then return false end
    if V.optionsMenu == nil then V.optionsMenu = callable(UI.Menu) and UI.Menu(press, {}) or false end
    local menu = V.optionsMenu
    if not menu then return false end
    if menu:IsOpen() then
        menu:Close()
        return true
    end
    local entries = V.optionEntries(V.vm)
    if #entries == 0 then return false end
    menu:Open(entries, { below = press })
    return true
end

-- A refusal is said in the bar's note.
function V.afterOption(done, sentence)
    V.said, V.saidShop = nil, nil
    if done == nil and type(sentence) == "string" and sentence ~= "" then V.said = sentence end
    BBB:RefreshLevelingSection()
    return done == true
end

function V.setOption(key, value)
    local vm = V.vm
    if vm == nil or vm.line == nil then return false end
    local done, _, sentence = ask("LevelingSetRouteOption", vm.line, key, value)
    return V.afterOption(done, sentence)
end

-- nil puts back every recipe left out.
function V.putBack(spell)
    local vm = V.vm
    if vm == nil or vm.line == nil then return false end
    local done, _, sentence = ask("LevelingSetStruck", vm.line, spell, false)
    return V.afterOption(done, sentence)
end

function V.setBuyReady(item, buy)
    local vm = V.vm
    if vm == nil or vm.line == nil or item == nil then return false end
    local done, _, sentence = ask("LevelingSetBuyReady", vm.line, item, buy)
    return V.afterOption(done, sentence)
end

-- Built once for each reused row.
V.leaveHint = function() return label("CRAFT_LEVEL_LEAVE_OUT", "Leave out") end

function V.bindLeave(row, step)
    local press = row.levelLeave
    if press == nil and not row.levelLeaveTried then
        row.levelLeaveTried = true
        press = callable(UI.IconButton) and UI.IconButton(row, { glyph = "close", size = M.LEAVE,
            glyphSize = M.LEAVE_GLYPH, tooltipFn = V.leaveHint,
            onClick = function() V.leaveOut(row) end }) or nil
        row.levelLeave = press
    end
    if press == nil then return end
    local cell = row.cells and row.cells.leave or nil
    if cell ~= nil and press.levelCell ~= cell then
        press.levelCell = cell
        call(press, "ClearAllPoints")
        call(press, "SetPoint", "CENTER", cell, "CENTER", 0, 0)
    end
    local shown = cell ~= nil and type(step) == "table" and not step.gap and step.recipe ~= nil
        and not (V.vm and V.vm.preview)
    if press.levelShown ~= shown then
        press.levelShown = shown
        setShown(press, shown)
    end
end

function V.leaveOut(row)
    local vm, provider = V.vm, V.provider
    local id = type(row) == "table" and callable(row.Id) and row:Id() or nil
    local step = id ~= nil and provider ~= nil and provider:RowAtOrdinal(id) or nil
    if vm == nil or vm.line == nil or type(step) ~= "table" or step.gap or step.recipe == nil then
        return false
    end
    -- A step left out keeps its key as the selection; `paintList` then moves to the current step.
    local done, _, sentence = ask("LevelingSetStruck", vm.line, step.recipe, true)
    return V.afterOption(done, sentence)
end

-- Puts back every recipe left out, and is drawn only while there is one. A material bought
-- ready-made is not one of them.
function V.paintPutBack(vm, route)
    local list = V.pane and V.pane.list
    local head = route and list ~= nil and callable(list.HeaderAt) and list:HeaderAt("leave") or nil
    local opts = head ~= nil and type(vm) == "table" and type(vm.options) == "table" and vm.options or nil
    local struck = opts ~= nil and type(opts.struck) == "table" and opts.struck or {}
    local shown = #struck > 0 and not vm.preview
    local press = V.putBackPress
    if press == nil and shown then
        press = callable(UI.IconButton) and UI.IconButton(head, { glyph = "plus", size = M.LEAVE,
            glyphSize = M.LEAVE_GLYPH, tooltipFn = function() return V.putBackHint() end,
            onClick = function() V.putBack(nil) end }) or false
        V.putBackPress = press
        if V.pane ~= nil and press then V.pane.putBack = press end
    end
    if not press then return end
    V.putBackStruck = shown and struck or nil
    if shown and press.levelHead ~= head then
        press.levelHead = head
        call(press, "SetParent", head)
        call(press, "ClearAllPoints")
        call(press, "SetPoint", "CENTER", head, "CENTER", 0, 0)
    end
    setShown(press, shown)
end

-- A left-out recipe's name, or nil while the client has none to give (itemName would answer the
-- word for one still loading).
function V.leftOutName(entry)
    return safe(entry.name, M.NAME_BYTES * 2)
        or safe((ask("CraftItemName", entry.output)), M.NAME_BYTES * 2)
end

function V.putBackOne(entry)
    local name = V.leftOutName(entry)
    if name == nil then return label("CRAFT_LEVEL_PUT_BACK_ONE", "Put back 1 recipe") end
    return BBB.FormatLabel("CRAFT_LEVEL_PUT_BACK", "Put back %s", name)
end

function V.putBackHint()
    local struck = V.putBackStruck or {}
    if #struck == 0 then return nil end
    if #struck == 1 then return V.putBackOne(struck[1]) end
    local names = {}
    for _, entry in ipairs(struck) do names[#names + 1] = V.leftOutName(entry) end
    local head = BBB.FormatLabel("CRAFT_LEVEL_PUT_BACK_COUNT", "Put back %d recipes", #struck)
    if names[1] == nil then return head end
    return head .. "\n" .. table.concat(names, "\n")
end

-- ── A Learn row's Status cell ───────────────────────────────────────────────
-- The cell is the step's Directions press: the trip or the map pin the detail's press would set
-- where the page can name the step's trainer, else the game's own marks of trainers on the minimap,
-- what it leaves to say said where the bar's presses say theirs, and nothing else. The rows are filled
-- without asking Ferryman: it is asked as the pointer comes, and again in the click.

-- The step a pooled row shows, or nil.
function V.stepOf(row)
    local id = type(row) == "table" and callable(row.Id) and row:Id() or nil
    return id ~= nil and V.provider ~= nil and V.provider:RowAtOrdinal(id) or nil
end

-- What the press would do for `step`: "trip", "pin" or "marks", or nil where it stands no press. Then
-- true where a trainer is known without Ferryman: one of the player's characters met him, or the shared
-- list names him.
function V.tripOf(vm, step)
    if type(vm) ~= "table" or vm.preview or type(step) ~= "table" or step.gap then return nil end
    -- A Learn that is a pattern of the player's own leads nowhere, whoever trains the next rank.
    local mark, spell, rank = markOf(vm, step), V.serviceOf(vm, step)
    if spell == nil or (mark ~= "learn" and mark ~= "learnAt" and mark ~= "unseen") then return nil end
    local offered, seen = ask("LearnPlaceOffered", V.line, spell, rank)
    if offered and (seen or not (V.nobody ~= nil and V.nobody[V.line])) then
        return (ask("WayThere", true, V.line)), seen
    end
    return (ask("WayThere", nil, V.line))
end

-- What a click on the row's cell does now, and the step it is for. Where only Ferryman may name
-- somebody it is asked first, once a visit: no hover promises a way to nobody.
function V.tripNow(row)
    local vm, step = V.vm, V.stepOf(row)
    local way, seen = V.tripOf(vm, step)
    if way ~= nil and way ~= "marks" and not seen and (V.nobody == nil or V.nobody[V.line] == nil) then
        V.holdWhereIn({ page = true }, V.line, vm, step)
        way = V.tripOf(vm, step)
    end
    return way, step
end

-- The hover: what a click would do; with nothing left to do, whom to ask.
function V.tripHint(row)
    local way = V.tripNow(row)
    if way == nil then return (ask("PlaceForms", nil) or {})[1] end
    return BBB.WayHint(way) or label(BBB.WayCaption(way))
end

-- Covers the Status cell but takes only the hover. The row hands it the click (`_cellPress`), so
-- the row keeps the mouse.
function V.bindTrip(row, trip)
    local cell = row.cells and row.cells.status or nil
    local list = V.pane and V.pane.list
    if cell ~= nil and list ~= nil and call(list, "ColumnShown", "status") == false then cell = nil end
    local press = row.levelTrip
    if press == nil and trip ~= nil and cell ~= nil and not row.levelTripTried then
        row.levelTripTried = true
        press = UI.Button(row, { kind = "flat", border = false, material = false, height = M.ROW,
            onClick = function() V.rowTravel(row) end })
        if press ~= nil then
            press._hintFn = function() return V.tripHint(row) end
            if callable(press.SetMouseClickEnabled) then
                call(press, "SetMouseClickEnabled", false)
                call(press, "SetMouseMotionEnabled", true)
                row._cellPress = press
            end
        end
        row.levelTrip = press
    end
    if press == nil then return end
    if cell ~= nil and press.levelCell ~= cell then
        press.levelCell = cell
        call(press, "ClearAllPoints")
        call(press, "SetPoint", "LEFT", cell, "LEFT", 0, 0)
        call(press, "SetPoint", "RIGHT", cell, "RIGHT", 0, 0)
        call(press, "SetHeight", M.ROW)
    end
    setShown(press, trip ~= nil and cell ~= nil)
end

-- The click: where the step's trainer stands, from where the player now stands, then what the hover
-- said, the trip, the pin or the marks, and only that. Where nobody is there after all, or the marks went
-- on since the rows were filled, the bar's note says whom to ask.
function V.rowTravel(row)
    local way, step = V.tripNow(row)
    if step == nil then return end
    local held = { page = true, line = V.line }
    if way ~= nil and way ~= "marks" then V.holdWhereIn(held, V.line, V.vm, step) end
    if way == "marks" or held.place ~= nil then V.goIn(held, way) end
    if held.refused ~= nil then V.tripRefusal = held.refused end
    local said = held.refused or held.told
    if held.place == nil then
        -- Nobody for one row is nobody for all, and marks once on are nothing to offer: filled again.
        V.filled, said = nil, said or (ask("PlaceForms", nil) or {})[1]
    end
    if said ~= nil then V.said, V.saidShop = said, nil end
    BBB:RefreshLevelingSection()
end

V.PRESS_WORDS = {
    buy = { key = "CRAFT_LEVEL_BUY_IT", fallback = "Buy it" },
    make = { key = "CRAFT_LEVEL_MAKE_IT", fallback = "Make it" },
}

function V.itemPress(host, kind)
    local press
    local words = V.PRESS_WORDS[kind]
    press = UI.Button(host, { kind = "ghost", size = "sm", font = "small", fit = true,
        key = words.key, fallback = words.fallback,
        onClick = function() V.setBuyReady(press and press.levelItem, kind == "buy") end })
    if press == nil then return nil end
    press._hintFn = kind == "buy" and V.buyHint or V.makeHint
    setShown(press, false)
    return press
end

V.buyHint = function()
    return label("CRAFT_LEVEL_BUY_IT_HINT", "The route buys it ready-made instead.")
end
V.makeHint = function()
    return label("CRAFT_LEVEL_MAKE_IT_HINT", "The route may make it again.")
end

function V.placePresses(panel, lines)
    local pools = panel and panel.presses
    if pools == nil then return end
    local used = { buy = 0, make = 0 }
    for index, row in ipairs(panel.lineRows) do
        local want = lines ~= nil and lines[index] ~= nil and not (V.vm and V.vm.preview)
            and lines[index].press or nil
        local pool = want ~= nil and pools[want.kind] or nil
        local press = nil
        if pool ~= nil and used[want.kind] < #pool then
            used[want.kind] = used[want.kind] + 1
            press = pool[used[want.kind]]
        end
        if press ~= nil then
            press.levelItem = want.item
            if press.levelRow ~= row then
                press.levelRow = row
                call(press, "SetParent", row.line)
                call(press, "ClearAllPoints")
                call(press, "SetPoint", "RIGHT", row.line, "RIGHT", 0, 0)
            end
            local fit = tonumber(call(press, "FitWidth"))
            if fit ~= nil and fit > 0 then call(press, "SetWidth", fit) end
            setShown(press, true)
        end
        row.press = press
        V.fitPressLine(row, press)
    end
    for kind, pool in pairs(pools) do
        for index = used[kind] + 1, #pool do
            local press = pool[index]
            if press ~= nil then
                press.levelItem = nil
                setShown(press, false)
            end
        end
    end
end

-- A line with a press grows to the press's height.
function V.fitPressLine(row, press)
    local spec = row and row.spec
    if spec == nil then return end
    local height = M.LINE
    local tall = press ~= nil and tonumber(call(press, "GetHeight")) or nil
    if tall ~= nil and tall > height then height = math.ceil(tall) end
    spec.height = height
end

-- The extra height the first `lines` lines take for their presses.
function V.pressRise(pane, lines)
    local rows = pane and pane.detail and pane.detail.lineRows or {}
    local rise = 0
    for index = 1, #rows do
        if lines <= 0 then break end
        local spec = rows[index].spec
        if not rows[index].aside then
            lines = lines - 1
            if spec ~= nil and spec.height > M.LINE then rise = rise + spec.height - M.LINE end
        end
    end
    return rise
end

function V.linesIn(pane, room)
    local lines = math.floor(room / M.PITCH)
    while lines > 0 and lines * M.PITCH + V.pressRise(pane, lines) > room do lines = lines - 1 end
    return lines
end

-- The room what stands at a line's right end takes from its words: its press, the count.
function V.pressRoom(row)
    local room = 0
    if row.press ~= nil then room = (tonumber(call(row.press, "GetWidth")) or 0) + M.MD end
    if row.more ~= nil then room = room + (tonumber(call(row.more, "GetWidth")) or 0) + M.MD end
    return room
end

-- ── The pricing switch and Shop missing ─────────────────────────────────────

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
        -- This profession alone: an item only another one uses keeps its own choice.
        done = ask("LevelingSetLineBasis", vm.line, id)
    else
        done = ask("LevelingSetBasis", id)
    end
    if V.said ~= nil and V.said == V.saidBasis then V.said = nil end
    V.saidBasis = nil
    if done == nil and type(sentence) == "string" and sentence ~= "" then
        V.said, V.saidBasis, V.saidShop = sentence, sentence, nil
    end
    BBB:RefreshLevelingSection()
    return done ~= nil
end

function V.allMaterials()
    V.selected, V.matSelected, V.said, V.openPick = nil, nil, nil, nil
    V.holdWhere(nil, nil)
    BBB:RefreshLevelingSection()
    return true
end

-- `span` "step" covers the current step alone, and only adds.
function V.shopMissing(span)
    local vm = V.vm
    if vm == nil or vm.state ~= "route" then return false end
    local listName = V.listName(vm)
    local listId, added, said = V.shopMissingOn(vm, listName, nil, span)
    local shop = type(vm.shop) == "table" and vm.shop or {}
    V.saidShop = { short = tonumber(shop.short), buy = tonumber(shop.buy) }
    V.said = said
    if listId == nil then
        BBB:RefreshLevelingSection()
        return false
    end
    V.bringBanner(vm)
    -- Opens the list only where something was added and Shopping is not hidden. Leaving this
    -- section clears `V.said`, so it is set again.
    if (tonumber(added) or 0) > 0 and V.kit ~= nil and callable(V.kit.openShoppingOn)
        and not (callable(UI.SectionHidden) and UI.SectionHidden("shopping")) then
        V.kit.openShoppingOn(BBB, listId, nil)
        V.said = said
    else
        BBB:RefreshLevelingSection()
    end
    return true, said
end

-- Writes the missing materials to the list and answers `listId, added, said`. On a refusal `listId`
-- is nil, `added` is the code and `said` the reason. Opens nothing.
function V.shopMissingOn(vm, listName, quietOnly, span)
    local listId, added, sentence, lowered, removed = ask("LevelingShopMissing", vm.line, listName,
        quietOnly, span)
    local merchant = listId ~= nil and whole(sentence) or 0
    lowered = listId ~= nil and whole(lowered) or 0
    removed = listId ~= nil and whole(removed) or 0
    local said
    if listId == nil then
        said = (type(sentence) == "string" and sentence ~= "" and sentence)
            or (callable(BBB.CraftQueueRefusalText) and BBB:CraftQueueRefusalText(added))
            or label("CRAFT_SHOP_FAILED",
                "Your shopping list could not be changed. Type /reload, then try again.")
        return nil, added, said
    end
    if (tonumber(added) or 0) == 0 and lowered == 0 and removed == 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED_ONE", "Removed 1 material from your list '%s'.", listName)
    elseif (tonumber(added) or 0) == 0 and lowered == 0 and removed > 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED", "Removed %d materials from your list '%s'.",
            removed, listName)
    elseif (tonumber(added) or 0) == 0 and lowered == 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_LOWERED_ONE", "Lowered 1 material on your list '%s'.", listName)
    elseif (tonumber(added) or 0) == 0 and lowered > 1 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_LOWERED", "Lowered %d materials on your list '%s'.",
            lowered, listName)
    elseif (tonumber(added) or 0) > 0 and lowered > 0 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_ADDED_LOWERED", "Added %d and lowered %d materials on"
            .. " your list '%s'.", tonumber(added) or 0, lowered, listName)
    elseif (tonumber(added) or 0) == 0 then
        said = BBB.FormatLabel("CRAFT_LEVEL_SHOP_ALREADY", "Your list '%s' already has it all.", listName)
    elseif tonumber(added) == 1 then
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED_ONE", "Added %d material to your list '%s'.", 1, listName)
    else
        said = BBB.FormatLabel("CRAFT_SHOP_ADDED", "Added %d materials to your list '%s'.",
            tonumber(added) or 0, listName)
    end
    if removed > 0 and ((tonumber(added) or 0) > 0 or lowered > 0) then
        said = said .. " " .. BBB.FormatLabel("CRAFT_LEVEL_SHOP_REMOVED_MORE", "%s removed.", count(removed))
    end
    if merchant == 1 then
        said = said .. " " .. label("CRAFT_LEVEL_SHOP_MERCHANT_MORE_ONE",
            "Buy 1 more material from a merchant.")
    elseif merchant > 1 then
        said = said .. " " .. BBB.FormatLabel("CRAFT_LEVEL_SHOP_MERCHANT_MORE",
            "Buy %s other materials from merchants.", count(merchant))
    end
    return listId, added, said
end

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

-- ── The Craft press ─────────────────────────────────────────────────────────
--
-- The craft family's local press (CraftAdapter.lua, lane "leveling"), always for the current step,
-- whichever step is selected. One click crafts one batch of what the bags cover. Where the
-- profession's window is shut, the press that opens it stands here instead.

-- The page's bar first, then the step banner (LevelingBanner.lua).
V.PAGE = { lane = "leveling", vmOf = function() return V.vm end,
    words = function() return label("CRAFT_LEVEL_CRAFT_NEXT", "Craft next step") end,
    before = function() V.said, V.saidShop = nil, nil end,
    repaint = function() BBB:RefreshLevelingSection() end, soon = function() V.schedule() end,
    carried = function() return V.ctx and V.ctx.carried or nil end,
    visible = function() return V.shown and not V.craftAway end,
    place = function(press) V.placeCraft(press) end }
V.PLACES = { V.PAGE }
V.LANE = V.PAGE.lane

-- False leaves the page and the banner without a Craft press; the step is then crafted in the
-- game's own window.
if BBB.LEVELING_CRAFT_PRESS_ENABLED == nil then BBB.LEVELING_CRAFT_PRESS_ENABLED = true end

function V.mountCraft(bar)
    if BBB.LEVELING_CRAFT_PRESS_ENABLED ~= true then return end
    if not callable(BBB.CraftMountLocalConfirm) or not callable(UI.Frame)
        or type(bar.slots) ~= "table" then
        return
    end
    local host = UI.Frame(bar)
    if host == nil then return end
    call(host, "Hide")
    bar.craftHost = host
    if callable(BBB.CraftLocalPressHooks) then
        BBB:CraftLocalPressHooks(V.LANE, { check = V.craftHolds, before = V.craftStep,
            after = V.afterCraft, settled = V.craftSettled, changed = V.PAGE.soon })
    end
    if not BBB:CraftMountLocalConfirm(host, nil, V.LANE) then return end
    local press = host.craftLocal
    if type(press) ~= "table" then return end
    call(press, "SetParent", bar.slots.primary)
    call(press, "SetCaptionWords", V.PAGE.words)
    V.voiceCraft(bar)
    V.bar = bar
    V.placeCraft(press)
    -- Built while Craft stands on the bar, because that is where it learns its place.
    ask("CraftOpenPress", V.LANE)
    -- The end of a fight, and a profession window opening or closing, change what the press can do.
    if callable(host.SetScript) and callable(host.RegisterEvent) then
        pcall(host.SetScript, host, "OnEvent", function(_, event)
            if event ~= "PLAYER_REGEN_ENABLED" then V.craftRows, V.windowTaken = nil, nil end
            if V.shown then V.schedule() end
        end)
        pcall(host.RegisterEvent, host, "PLAYER_REGEN_ENABLED")
        pcall(host.RegisterEvent, host, "TRADE_SKILL_SHOW")
        pcall(host.RegisterEvent, host, "TRADE_SKILL_CLOSE")
    end
end

function V.placeCraft(press)
    local bar = V.bar
    if bar == nil or call(bar, "Primary") == press then return end
    if press ~= nil then call(press, "SetParent", bar.slots.primary) end
    bar:SetPrimary(press)
end

-- Hides the Craft press where there is nothing to craft. One the game is still working on stays
-- where it is.
function V.showCraft(shown)
    if V.bar == nil or (V.craftAway == true) == not shown then return end
    local phase = call(ask("CraftLocalConfirmButton", V.LANE), "Phase")
    if not shown and (phase == "pending" or phase == "blizzard_confirm") then return end
    V.craftAway = not shown or nil
    if not shown then
        ask("CraftDisarmLocalConfirm", V.LANE)
        V.PAGE.missed = nil
        V.placeCraft(nil)
    end
end

-- The bar gives the adapter's own reason for a stop and, while a batch runs, what is being made.
function V.voiceCraft(bar)
    local render = bar.SetState
    if not callable(render) then return end
    bar.SetState = function(self, kind, model)
        if kind == "guided" then
            -- The game refused the craft to addons: say how to make it by hand.
            local own = {}
            for key, value in pairs(type(model) == "table" and model or {}) do own[key] = value end
            own.becauseResolver = W.byHand
            model = own
        elseif kind == "pending" and V.PAGE.making ~= nil then
            local making = V.PAGE.making
            model = { titleResolver = function() return making end, becauseResolver = function() return "" end }
        elseif kind == "review" or kind == "disarmed" then
            local host = self.craftHost
            local text = host ~= nil and call(host.craftLocalReason, "GetText") or nil
            if type(text) == "string" and text ~= "" then
                model = { titleResolver = type(model) == "table" and model.titleResolver or nil,
                    becauseResolver = function() return text end }
            end
        end
        local answer = render(self, kind, model)
        -- After a refusal Shop missing moves to where Craft stood. It is not ready for a moment, so
        -- that the second half of a double click on Craft does not press it.
        if kind == "refused" then
            V.shopMoved = BBB.ClientAfter(tonumber(UI.CONFIRM_SETTLE_SECONDS) or 0.4, function()
                V.shopMoved = nil
                V.schedule()
            end) == true or nil
            V.schedule()
        end
        return answer
    end
end

function V.craftWhy(vm, current)
    if vm.state ~= "route" or current == nil then
        return label("CRAFT_LEVEL_QUEUE_NO_ROUTE", "there is no route yet.")
    end
    if vm.figures ~= true then
        return label("CRAFT_LEVEL_NEEDS_PRICES", "the route needs prices first.")
    end
    if current.gap then
        return label("CRAFT_LEVEL_QUEUE_GAP", "nothing to craft for these points.")
    end
    if atRankCeiling(vm) then
        return ask("LevelingRankWords", vm.line, whole(vm.maxRank)) or BBB.FormatLabel(
            "CRAFT_LEVEL_QUEUE_RANK_FIRST", "train the next rank to pass %d.", whole(vm.skill))
    end
    if not current.known then
        return BBB.FormatLabel("CRAFT_LEVEL_QUEUE_LEARN_FIRST", "learn %s first.", W.recipe(current))
    end
    local tool = type(current.tools) == "table" and current.tools[1] or nil
    if tool ~= nil then
        return BBB.FormatLabel("CRAFT_LEVEL_QUEUE_TOOL_FIRST", "get %s first.", itemName(tool.item))
    end
    return nil
end

-- Kept until the bags, the recipes or a profession window change. A key not found is read again at
-- the next paint.
function V.craftRow(key)
    local rows = V.craftRows
    if rows == nil then
        rows = {}
        local list = ask("CraftBomRows", V.ctx and V.ctx.carried or nil)
        for _, row in ipairs(type(list) == "table" and list or {}) do
            if type(row) == "table" and row.key ~= nil then rows[row.key] = row end
        end
        V.craftRows = rows
    end
    local row = rows[key]
    -- A row that lacks its station is read again too, in case the player walks up to one.
    if row == nil or row.lacks ~= nil then V.craftRows = nil end
    return row
end

-- nil where the recipe's row cannot be read.
function V.craftRequest(plan)
    local row = V.craftRow("s:" .. tostring(plan.recipe))
    if row == nil then return nil end
    local request = ask("CraftBomLocalRequest", row, plan.crafts)
    if type(request) ~= "table" then return nil end
    -- A row read while no window was open may carry no profession.
    request.profession = plan.line or request.profession
    local cap = tonumber(request.castLimit)
    if plan.limit ~= nil and (cap == nil or cap > plan.limit) then request.castLimit = plan.limit end
    return request
end

function V.sameRequest(press, request)
    local ctx = call(press, "Context")
    local held = type(ctx) == "table" and ctx.request or nil
    return type(held) == "table" and held.key == request.key and held.qty == request.qty
        and held.castLimit == request.castLimit
end

function V.hintFor(plan, request, current)
    local n = tonumber(request.qty) or 1
    local limit = tonumber(request.castLimit)
    if limit ~= nil and limit < n then n = limit end
    local ceiling = tonumber(BBB.CRAFT_MAX_CASTS_PER_CONFIRM) or 1
    if ceiling < n then n = ceiling end
    n = math.max(1, math.floor(n))
    local makes = W.sideCrafts({ { name = plan.name, item = plan.item, crafts = n } })
    if plan.side then
        return BBB.FormatLabel("CRAFT_LEVEL_CRAFT_MAKES_FIRST", "Makes %s now, needed first for %s.",
            makes, W.recipe(current)), makes
    end
    return BBB.FormatLabel("CRAFT_LEVEL_CRAFT_MAKES", "Makes %s now.", makes), makes
end

-- Made once for each place. `look` checks again for a station the character walks up to.
function V.placeFns(P)
    if P.hintFn == nil then
        P.hintFn = function() return P.hint end
        P.whyFn = function() return P.whyText end
        P.look = { visible = function() return P.visible == nil or P.visible() end, repaint = P.soon }
    end
end

function V.greyCraftIn(P, press, why)
    ask("CraftDisarmLocalConfirm", P.lane)
    V.placeFns(P)
    P.whyText, P.missed = why, nil
    if callable(press.SetReason) then press:SetReason("CRAFT_PRESS_CRAFT", P.whyFn) end
end

-- The material too short for even one craft, worded as the step's line has it; nil where the bags
-- cover one.
function V.shortOf(plan, step, carried)
    local covered, item = ask("LevelingPlanCovered", plan, carried)
    if covered ~= false then return nil end
    for _, entry in ipairs(type(step.materials) == "table" and step.materials or {}) do
        if entry.item == item and whole(entry.have) < whole(entry.need) then
            return W.held(itemName(item), entry.have, entry.need)
        end
    end
    return ask("CraftRefusalText", "insufficient_materials")
end

-- Whether only the shut profession window stops the craft. A recipe that cannot be read may be
-- waiting for it too.
function V.waitsOnWindow(request)
    if request == nil then return true end
    local _, refusal, _, diff = ask("CraftLocalCanRun", request)
    return refusal == "house_closed" and not (type(diff) == "table" and diff.field == "foreign")
end

-- Puts the press that opens the profession's window in place of Craft. `P.missed` marks a click
-- that opened nothing.
function V.offerOpen(P, name, line)
    call(ask("CraftLocalConfirmButton", P.lane), "Disarm")
    local stands, missed = ask("CraftOfferOpen", P.lane, name, line)
    P.missed = stands == true and missed == true or nil
    return stands == true
end

-- Paints one place's Craft press. Each place is a lane of its own and waits its own delay. Answers
-- false, and why, where the step needs something first.
function V.paintCraftIn(P, vm, current)
    local press = ask("CraftLocalConfirmButton", P.lane)
    if type(press) ~= "table" then return false end
    V.placeFns(P)
    press._hintFn = P.hintFn
    if P.words ~= nil then call(press, "SetCaptionWords", P.words) end
    ask("CraftLook", P.look, nil)
    ask("CraftSettleLocalPress", P.lane)
    local phase = call(press, "Phase")
    -- The game has this press, so nothing here touches it.
    if phase == "pending" or phase == "blizzard_confirm" then return true end
    P.plan, P.hint, P.making, P.vm = nil, nil, nil, vm
    -- After a batch whose outcome nobody saw, this profession's press waits until its route
    -- changes.
    local unseen = V.unknown
    if unseen ~= nil and unseen.line == vm.line then
        if unseen.vm == nil then
            unseen.vm = vm
        elseif unseen.vm ~= vm then
            V.unknown, unseen = nil, nil
        end
    end
    local function grey(why)
        P.place(press)
        V.greyCraftIn(P, press, why)
    end
    local owes = V.craftWhy(vm, current)
    local carried = P.carried ~= nil and P.carried() or nil
    local plan, code, sentence
    if owes == nil then
        plan, code, sentence = ask("LevelingCraftStep", vm.line, carried)
        if type(plan) ~= "table" then
            plan = nil
            owes = code ~= nil and type(sentence) == "string" and sentence ~= "" and sentence
                or label("CRAFT_LEVEL_QUEUE_NO_ROUTE", "there is no route yet.")
        end
    end
    -- Say what is short before offering to open a window that would lead nowhere.
    if owes == nil then owes = V.shortOf(plan, current, carried) end
    if owes ~= nil then
        grey(owes)
        return false, owes
    end
    local why = nil
    if unseen ~= nil and unseen.line == vm.line then
        why = BBB:CraftPressText("unknown")
    elseif ask("CraftObserve") == "pending" then
        why = BBB:CraftRefusalText("throttled")
    end
    if why ~= nil then
        grey(why)
        return true
    end
    P.plan = plan
    local request = V.craftRequest(plan)
    local name, line = plan.line, plan.craftLine or vm.line
    local open, child = ask("CraftOpenLineNames")
    local shut = open ~= name and child ~= name
    -- Once the game refused the craft to addons, that window is where the player makes it.
    local byHand = call(press, "Mechanism") == "player-executes"
    if shut and (byHand or V.waitsOnWindow(request)) and V.offerOpen(P, name, line) then return true end
    P.missed = nil
    if P == V.PAGE and not shut then V.windowTaken = open end
    P.place(press)
    if request == nil then
        -- A window not opened yet may be what keeps the recipe's row from reading.
        V.greyCraftIn(P, press, shut and ask("CraftRefusalText", "house_closed")
            or label("CRAFT_BOM_MATS_UNREADABLE", "the game did not list what this takes."))
        return true
    end
    P.hint, P.making = V.hintFor(plan, request, current)
    -- A refusal drawn for this same request stands until the player acts on it.
    if phase == "review" and V.sameRequest(press, request) then return true end
    local armed, refusal, diff = ask("CraftArmLocalConfirm", request, P.lane)
    if armed ~= true then
        V.greyCraftIn(P, press, ask("CraftStopText", refusal, diff)
            or label("CRAFT_BLOCKED_GENERIC", "this craft cannot start yet."))
        if type(diff) == "table" and diff.condition == "10a" then
            ask("CraftLook", P.look, { { key = diff.key, said = diff.now } })
        end
    end
    return true
end

function V.paintCraft(vm, current)
    if V.bar ~= nil and not V.craftAway then V.paintCraftIn(V.PAGE, vm, current) end
end

-- Runs inside the click, before the craft: takes off the queue what an earlier press left there.
function V.craftStepIn(P)
    local vm = P.vmOf ~= nil and P.vmOf() or P.vm
    if vm == nil or vm.state ~= "route" then return end
    if P.before ~= nil then P.before() end
    ask("LevelingTakeQueued", vm.line, {})
end

function V.craftStep() return V.craftStepIn(V.PAGE) end

-- Runs inside the click, before anything is queued or made: craft only if the route and the step
-- are still the ones shown.
function V.craftHoldsIn(P)
    local plan = P.plan
    local holds = type(plan) == "table" and ask("LevelingCraftCurrent", plan.lineId) == true
        and V.samePlan(plan, (ask("LevelingCraftStep", plan.lineId)))
    if not holds and P.soon ~= nil then pcall(P.soon) end
    return holds
end

function V.craftHolds() return V.craftHoldsIn(V.PAGE) end

V.PLAN_FIELDS = { "recipe", "crafts", "side", "stopAt", "stop", "limit", "lineId", "line", "craftLine" }

function V.samePlan(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for _, key in ipairs(V.PLAN_FIELDS) do
        if a[key] ~= b[key] then return false end
    end
    return true
end

-- One batch at a time: every other place's press is greyed.
function V.busyOthers(P)
    for _, other in ipairs(V.PLACES) do
        local press = other ~= P and ask("CraftLocalConfirmButton", other.lane) or nil
        local phase = type(press) == "table" and call(press, "Phase") or nil
        if type(press) == "table" and phase ~= "pending" and phase ~= "blizzard_confirm" then
            V.greyCraftIn(other, press, BBB:CraftRefusalText("throttled"))
        end
    end
end

-- The batch has started: queue its crafts and, where the client can stop a batch, watch for the
-- point that ends the step.
function V.afterCraftIn(P, serial, prepared)
    local plan = P.plan
    V.batchLine = plan and plan.lineId or nil
    ask("LevelingQueueCraft", plan, type(prepared) == "table" and prepared.casts or nil)
    V.busyOthers(P)
    V.bringBanner(P.vm)
    if plan == nil or not plan.stops then return end
    ask("LevelingWatchBatch", plan.lineId, plan.stopAt, plan.stop, serial,
        type(prepared) == "table" and prepared.spellId or plan.recipe)
end

function V.afterCraft(serial, prepared) return V.afterCraftIn(V.PAGE, serial, prepared) end

-- Takes what is left of the batch off the queue.
function V.craftSettledIn(P, result)
    if result == "unknown" and V.batchLine ~= nil then V.unknown = { line = V.batchLine } end
    ask("LevelingTakeQueued", V.batchLine, {})
    for _, other in ipairs(V.PLACES) do
        if other ~= P and other.repaint ~= nil then pcall(other.repaint) end
    end
end

function V.craftSettled(result) return V.craftSettledIn(V.PAGE, result) end

-- LevelingBanner.lua knows whether this character wants the banner. A profession not learned yet
-- has no step to follow.
function V.bringBanner(vm)
    if type(vm) == "table" and not vm.preview and callable(V.bannerBring) then pcall(V.bannerBring) end
end

-- Said once for each stop.
function V.noteStop(vm)
    local said = ask("LevelingBatchStopped")
    if type(said) ~= "table" or said.n == V.stopSeen then return end
    V.stopSeen = said.n
    if said.line ~= vm.line then return end
    local at = whole(said.at)
    local text
    -- The line under the heading already says it for a rank that a book or a quest gives.
    if said.why == "rank" and W.rankSentence(vm, at) == nil then
        text = BBB.FormatLabel("CRAFT_LEVEL_STOPPED_RANK", "Crafting stopped at %d: train the next rank.", at)
    elseif said.why == "end" then
        text = BBB.FormatLabel("CRAFT_LEVEL_STOPPED_END", "Crafting stopped at %d, the route's end.", at)
    else
        text = BBB.FormatLabel("CRAFT_LEVEL_STOPPED_STEP", "Crafting stopped at %d, the step's last point.",
            at)
    end
    V.said, V.saidShop = text, nil
end

function V.takeOffer()
    local vm = V.vm
    if vm == nil then return false end
    local took = ask("LevelingTakeOffer", vm.line) == true
    if took then
        V.reveal, V.selected, V.said = true, nil, nil
        V.holdWhere(nil, nil)
    end
    BBB:RefreshLevelingSection()
    return took
end

function V.rememberedLine()
    local ok, section = false, nil
    if callable(BBB.ProfileTable) then ok, section = pcall(BBB.ProfileTable, BBB, "ui") end
    local line = ok and type(section) == "table" and section.levelingLine or nil
    if type(line) == "number" and line > 0 and line % 1 == 0 then return line end
    return nil
end

-- ── Every profession, and the ones not learned yet ─────────────────────────
--
-- The chooser lists "All professions" where the character has two or more, then its own, then the
-- others as previews.

V.ALL, V.NOT_LEARNED = "all", "notLearned"

V.OVERVIEW_COLUMNS = {
    { key = "name", titleKey = "CRAFT_COL_PROFESSION", titleFallback = "Profession",
        cell = "text", flex = true, min = 100, sortable = false },
    { key = "skill", titleKey = "CRAFT_LEVEL_COL_SKILL", titleFallback = "Skill", cell = "text",
        width = 72, sample = "300 / 300", justify = "RIGHT", sortable = false },
    { key = "ends", titleKey = "CRAFT_LEVEL_COL_ENDS", titleFallback = "Ends at", cell = "text",
        width = 56, sample = "300", justify = "RIGHT", sortable = false },
    { key = "cost", titleKey = "CRAFT_LEVEL_COL_COST", titleFallback = "Cost", cell = "money",
        sortable = false },
}

function W.preview()
    return label("CRAFT_LEVEL_PREVIEW", "A preview: you have not learned this profession.")
end

function V.othersOf()
    if not callable(BBB.LevelingPreviewModel) then return {} end
    local others = ask("LevelingOtherProfessions")
    return type(others) == "table" and others or {}
end

function V.otherLine(others, line)
    if line == nil then return nil end
    for _, other in ipairs(others) do
        if other.line == line then return line end
    end
    return nil
end

function V.wantsOverview(profs)
    return V.overview == true and #profs >= 2 and callable(BBB.LevelingOverview)
        and V.pane.overview ~= nil
end

function V.leaveOverview()
    if not V.overviewOn then return end
    V.overviewOn = false
    setShown(V.pane.overview, false)
    setShown(V.pane.list, true)
end

function V.fillChooser(profs, others, selected)
    local summary = V.pane.summary
    local chooser = summary and summary.chooser
    local all = #profs >= 2 and callable(BBB.LevelingOverview) and V.pane.overview ~= nil
    V.chooserShown = chooser ~= nil and (#profs + #others >= 2 or (#profs == 0 and #others > 0))
    if not V.chooserShown then return false end
    local signature = { all and V.ALL or "" }
    for _, prof in ipairs(profs) do
        signature[#signature + 1] = tostring(prof.line) .. "=" .. tostring(prof.name)
    end
    signature[#signature + 1] = V.NOT_LEARNED
    for _, other in ipairs(others) do
        signature[#signature + 1] = tostring(other.line) .. "=" .. tostring(other.name)
    end
    signature = table.concat(signature, "\n")
    if V.chooserSignature ~= signature then
        V.chooserSignature = signature
        local items, widest = {}, 0
        V.chooserWords = {}
        local function measure(words, indent, id)
            V.probe:SetUntrusted(words)
            local w = widthOf(V.probe) + (indent or 0)
            if w > widest then widest = w end
            if id ~= nil then V.chooserWords[id] = w - (indent or 0) end
        end
        if all then
            items[1] = { id = V.ALL, key = "CRAFT_PROFESSION_ALL", fallback = "All professions" }
            measure(label("CRAFT_PROFESSION_ALL", "All professions"), nil, V.ALL)
        end
        for _, prof in ipairs(profs) do
            local name = safe(prof.name, M.NAME_BYTES) or ""
            items[#items + 1] = { id = prof.line, untrusted = name }
            measure(name, nil, prof.line)
        end
        if #others > 0 then
            items[#items + 1] = { id = V.NOT_LEARNED, key = "CRAFT_LEVEL_NOT_LEARNED",
                fallback = "Not learned", heading = true }
            measure(label("CRAFT_LEVEL_NOT_LEARNED", "Not learned"))
            for _, other in ipairs(others) do
                local name = safe(other.name, M.NAME_BYTES) or ""
                items[#items + 1] = { id = other.line, untrusted = name, indent = true }
                measure(name, M.TREE_STEP, other.line)
            end
        end
        V.probe:Clear()
        chooser:SetItems(items, selected)
        V.chooserWidth = math.min(M.CHOOSER_MAX,
            math.max(M.CHOOSER_MIN, math.ceil(widest) + 2 * M.MD + 20))
    end
    chooser:Select(selected, true)
    -- The least the closed field needs: its own caption.
    local own = V.chooserWords and V.chooserWords[selected]
    V.chooserLeast = math.min(V.chooserWidth or M.CHOOSER_MIN,
        math.max(M.CHOOSER_MIN, math.ceil(own or 0) + 2 * M.MD + 20))
    return true
end

-- Rows are reused, so a heading must be turned back into a choice.
function V.bindChooserRow(row, spec)
    local heading = type(spec) == "table" and spec.heading == true
    if row.levelHeading == heading then return end
    row.levelHeading = heading
    if callable(row.SetUIEnabled) then row:SetUIEnabled(not heading) end
    if heading and row.levelRule == nil and callable(UI.Divider) then
        row.levelRule = UI.Divider(row, { point = { { "TOPLEFT", row, "TOPLEFT", 0, 0 },
            { "TOPRIGHT", row, "TOPRIGHT", 0, 0 } } })
    end
    setShown(row.levelRule, heading)
end

function V.choose(id)
    if id == V.ALL then return V.showOverview() end
    if id == V.NOT_LEARNED then return false end
    return BBB:SelectLevelingProfession(id)
end

function V.showOverview()
    V.finishTarget()
    V.overview = true
    V.selected, V.matSelected, V.said, V.reveal = nil, nil, nil, true
    V.holdWhere(nil, nil)
    local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
    if chooser ~= nil then call(chooser, "Close") end
    BBB:RefreshLevelingSection()
    return true
end

-- The card with only the chooser.
function V.headOnly(profs, others, selected)
    local summary = V.pane.summary
    if summary == nil or not V.fillChooser(profs, others, selected) then return false end
    setShown(summary.chooser, true)
    setShown(summary.name, false)
    summary.skill:SetUntrusted(nil)
    V.targetShown, V.barShown, V.optionsShown = false, false, false
    V.trainedText, V.nextRank = nil, nil
    setShown(summary.target, false)
    summary.trained:SetUntrusted(nil)
    if V.optionsMenu then V.optionsMenu:Close() end
    V.figuresOn, V.stampText, V.unseenText, V.footText, V.footSlow = false, nil, nil, nil, false
    V.cardHover, V.cardAuction, V.cardUnused, V.cardTally, V.cardWait = nil, nil, nil, nil, nil
    for _, row in pairs(summary.rows) do clearRow(row) end
    return true
end

function V.buildOverview(kit, pane, host)
    local list = UI.List(host, {
        sectionId = kit.sectionId, emptyState = V.MAT_EMPTY, selectionMode = "single",
        onSelectionChanged = function(l) V.pickOverview(l) end, headerOpensUp = false,
    })
    if list == nil then return nil end
    V.overviewSpec = { height = 0 }
    pane:Add(list, V.overviewSpec)
    V.overviewProvider = V.makeOverviewProvider()
    setShown(list, false)
    return list
end

function V.makeOverviewProvider()
    local provider = {
        columns = V.OVERVIEW_COLUMNS, cache = UI.RowCache(V.OVERVIEW_COLUMNS),
        rows = {}, byId = {}, at = {}, index = {}, cost = {}, hover = {},
    }

    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:idIsStable() return true end
    function provider:indexOfId(id) return self.at[id] end

    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        local cache = self.cache
        for _, key in ipairs({ "name", "skill", "ends" }) do
            local cell = cells[key]
            if cell ~= nil then cell:SetUntrusted(cache:Get(id, key)) end
        end
        local cell, value = cells.cost, self.cost[id]
        if cell ~= nil then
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
    end

    function provider:hoverLines(id, _, write)
        local lines = self.hover[id]
        if lines == nil then return end
        for index = 1, #lines, 3 do
            if lines[index] == "age" then write:Age(lines[index + 1]) else write:Text(lines[index + 1]) end
        end
    end

    function provider:RowAtOrdinal(id) return id ~= nil and self.byId[id] or nil end

    return provider
end

-- A row with no held route shows the missing mark; one at its cap shows nothing. Answers whether a
-- figure was drawn, and the figures for the page's one stamp.
function V.fillOverview(provider, rows)
    local cache = provider.cache
    cache:InvalidateAll()
    provider.rows, provider.byId, provider.at, provider.cost, provider.hover = rows, {}, {}, {}, {}
    local drew, parts = false, {}
    for i, row in ipairs(rows) do
        local id = row.line
        provider.index[i], provider.byId[id], provider.at[id] = id, row, i
        cache:Set(id, "name", safe(row.name, M.NAME_BYTES) or "")
        cache:Set(id, "skill", BBB.FormatLabel("CRAFT_LEVEL_SKILL", "%s / %s", count(row.skill),
            count(row.maxRank)))
        cache:Set(id, "ends", count(row.target))
        if row.state == "priced" and type(row.cost) == "number" then
            provider.cost[id], drew = row.cost, true
            if row.oldest ~= nil then
                parts[#parts + 1] = { figure = row.oldest }
                local own = callable(BBB.CraftOldestText)
                    and BBB:CraftOldestText({ parts = { { figure = row.oldest } } }, true) or nil
                if own ~= nil then provider.hover[id] = { "age", own, false } end
            end
        elseif row.state ~= "at_cap" then
            provider.cost[id] = false
        end
    end
    for i = #rows + 1, #provider.index do provider.index[i] = nil end
    return drew, parts
end

function V.clearOverview()
    local provider, list = V.overviewProvider, V.pane and V.pane.overview
    if provider == nil or list == nil or #provider.index == 0 then return end
    V.fillOverview(provider, {})
    call(list, "SetProvider", provider)
end

function V.pickOverview(list)
    if V.overviewQuiet then return end
    local ok, ids = pcall(list.Selection, list)
    local id = ok and type(ids) == "table" and ids[1] or nil
    if id ~= nil then BBB:SelectLevelingProfession(id) end
end

function V.paintOverview(ctx, profs, others)
    local pane = V.pane
    -- Clear the profession page's figures first.
    if not V.overviewOn then clearFigures() end
    local rows = ask("LevelingOverview", ctx.memo)
    if type(rows) ~= "table" then rows = {} end
    V.overviewOn, V.vm = true, nil
    V.summaryShown = V.headOnly(profs, others, V.ALL)
    setShown(pane.summary, V.summaryShown)
    if pane.notice ~= nil then setShown(pane.notice, false) end
    setShown(pane.list, false)
    setShown(pane.detail, false)
    setShown(pane.materials, false)
    V.detailWanted, V.materialsWanted = false, false
    paintBar({}, nil, false)
    local list, provider = pane.overview, V.overviewProvider
    local drew, parts = V.fillOverview(provider, rows)
    local room = paneHeight(pane) - (M.HEAD + 2 * M.PAD) - M.MD - M.HEADER
    local wanted = #rows * M.ROW
    if room > M.ROW and wanted > room then wanted = room - room % M.ROW end
    V.overviewSpec.height = M.HEADER + wanted
    setShown(list, true)
    V.overviewQuiet = true
    pcall(list.SetSelection, list, {})
    V.overviewQuiet = false
    list:SetProvider(provider)
    call(pane, "Reflow")
    V.drawn = true
    local stamp = drew and #parts > 0 and callable(BBB.CraftOldestText)
        and BBB:CraftOldestText({ parts = parts }, true) or nil
    return nil, stamp, drew
end

function V.showLine(line, preview)
    if V.line ~= line then
        V.finishTarget()
        V.line, V.selected, V.said, V.reveal, V.openPick = line, nil, nil, true, true
        V.holdWhere(nil, nil)
    end
    if not preview and V.rememberedLine() ~= line and callable(UI.SaveWindowState) then
        pcall(UI.SaveWindowState, { levelingLine = line }, true)
    end
end

--- Shows a profession's route by its skill line id, learned or as a preview. Answers false for any
--- other line.
function BBB:SelectLevelingProfession(line)
    local profs = ask("LevelingProfessions")
    local learned = false
    for _, prof in ipairs(type(profs) == "table" and profs or {}) do
        if prof.line == line then learned = true end
    end
    if not learned and V.otherLine(V.othersOf(), line) == nil then return false end
    -- Counts the open window as handled, so `V.arrive` does not switch away from this choice.
    V.overview, V.windowTaken = false, (ask("CraftOpenLineNames"))
    V.showLine(line, not learned)
    local chooser = V.pane and V.pane.summary and V.pane.summary.chooser
    if chooser ~= nil then call(chooser, "Close") end
    self:RefreshLevelingSection()
    return true
end

function BBB:SelectLevelingStep(key)
    V.selected, V.matSelected, V.said, V.reveal, V.auto, V.openPick = key, nil, nil, true, nil, nil
    self:RefreshLevelingSection()
    return true
end

-- ── The section ─────────────────────────────────────────────────────────────
--
-- Its fields are read at call time, so a test can reach the page's own build and paint.
local SECTION_ID = "leveling"

local SPEC = { id = SECTION_ID, build = build, paint = paint, leave = leave,
    routeOptions = V.ROUTE_OPTIONS }
BBB.LEVELING_VIEW = SPEC

-- One repaint a frame. Without a timer it runs in the call.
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
V.where.repaint = V.schedule

-- A page that shows prices repaints when they expire; one without figures needs no timer.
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

--- One bag walk and one price memo for each paint. Off screen it only marks itself dirty. A paint
--- that raises clears every figure.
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
    -- The page's own pricing, which the player can switch.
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
    -- The header's height may have changed, so the outer stack goes first, then the pane.
    call(V.stack, "Reflow")
    call(V.pane, "Reflow")
    -- A paint may hold a new model that the step banner reads.
    if callable(V.bannerPainted) then pcall(V.bannerPainted) end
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
    -- Not guarded: where a build raises, the window shows the section's error state.
    SPEC.build(pane, kit)
    call(container, "HookScript", "OnShow", function()
        if V.dirty then BBB:RefreshLevelingSection() end
    end)
    return true
end

local entry = {}

entry.build = function(container, win) return buildSection(container, win) end

entry.activate = function() return BBB:RefreshLevelingSection() end

entry.refresh = function() return BBB:RefreshLevelingSection() end

entry.deactivate = function()
    pcall(SPEC.leave, BBB)
    if V.container ~= nil and callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, V.container)
    end
    return true
end

if callable(UI.RegisterSection) then pcall(UI.RegisterSection, SECTION_ID, entry) end

-- ── What the step banner shares ─────────────────────────────────────────────
--
-- LevelingBanner.lua takes this at load, so its words and presses are the page's.

function V.openPage(line)
    if line ~= nil then pcall(BBB.SelectLevelingProfession, BBB, line) end
    if not (callable(BBB.ShowUIWindow) and BBB:ShowUIWindow() == true) then return false end
    local frame = callable(UI.WindowFrame) and UI.WindowFrame() or nil
    if type(frame) ~= "table" or not callable(frame.Select) then return false end
    local ok, id = pcall(frame.Select, frame, SECTION_ID, true)
    return ok and id == SECTION_ID
end

function V.addPlace(P)
    V.PLACES[#V.PLACES + 1] = P
    return {
        check = function() return V.craftHoldsIn(P) end,
        before = function() V.craftStepIn(P) end,
        after = function(serial, prepared) V.afterCraftIn(P, serial, prepared) end,
        settled = function(result) V.craftSettledIn(P, result) end,
        place = P.place, changed = P.soon,
    }
end

BBB._levelingBannerShared = {
    words = W, itemName = itemName, listName = V.listName, shopWhy = V.shopWhy, shopMissing = V.shopMissingOn,
    trainsAt = V.trainsAt, holdWhere = V.holdWhereIn, travel = V.travelIn,
    ink = paintInk, count = count, money = inlineMoney,
    paintCraft = V.paintCraftIn, greyCraft = V.greyCraftIn, offerOpen = V.offerOpen, addPlace = V.addPlace,
    openPage = V.openPage, pageLane = V.LANE,
    -- The banner can run with the page never built, and then no listener of the page forgets the
    -- rows.
    forgetRows = function() V.craftRows = nil end,
    -- The Status word and its state where the step needs something before its craft, else nil.
    mark = function(vm, step)
        local key = markOf(vm, step)
        local tool = step.current and key == "tool" and step.tools[1] or nil
        if tool ~= nil then
            return BBB.FormatLabel("CRAFT_LEVEL_REFUSE_QUEUE_TOOL", "Get %s first.", itemName(tool.item)), "warn"
        elseif step.current and (key == "rank" or key == "book" or key == "quest") then
            return W.nextRank(vm, type(step.rank) == "table" and step.rank.at or vm.maxRank), "warn"
        end
        local mark = key ~= "known" and MARK[key] or nil
        if mark == nil then return nil end
        return mark.word(step), mark.state
    end,
    -- The profession shown now or last this session, then the remembered one.
    pageLine = function() return V.line, V.rememberedLine() end,
    menuEntry = function(fn) V.bannerEntry = fn end,
    onPaint = function(fn) V.bannerPainted = fn end,
    -- Called on the first press on a route.
    onFollow = function(fn) V.bannerBring = fn end,
}
