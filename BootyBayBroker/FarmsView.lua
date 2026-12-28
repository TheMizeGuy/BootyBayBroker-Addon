-- FarmsView.lua — WoW Forever only: the Farm routes page, the window's sidebar row under
-- Leveling. One ranked list of what a player can go and do, solo farms and the route core's
-- mining routes alike, by gold an active hour (Farms.lua's model, in its order: no sort, search
-- or money box of the player's), each row its kind's glyph and name (a kill area's its zone and
-- the creature killed most there), its main drop, what it needs and its figure; over it the title
-- with the Now line beside it (what runs, a ride or a trip, with its one press), the stamp line,
-- drawn in every state, and the bar (the kind, the zone, "Fits me" and the basis); and under it
-- the selected row and nothing else: a head band that never scrolls (its name, its figure and
-- that figure's age, how far it lies and its one press), then a strip of its figures and
-- its body, the breakdown of its figure, its rare drops and, for a mining farm, a press for
-- each route of its zone. That one press sets the player off, on a route of the farm's zone, on
-- a trip or with the game's own map pin, and the window then closes. The Market opens the page
-- held to the farms that give one item (BBB:FarmsShowItem), the most of it first, until the page
-- is left. Nothing on the page moves when a ride or a trip starts or ends. It
-- draws what the model answers and nothing else: it names no price reader, reads the client
-- only through its one door (F.ask) and moves no money. Registered on WoW Forever but Hardcore
-- where the routes are offered or the shipped document lists a farm; nothing is decoded or
-- ranked until it shows. With Farms switched off in Settings the page is one line and the press
-- that turns Farms on; its sidebar row comes with Farms and then stays until a /reload.
local _, BBB = ...

local UI = BBB.UI
local label = BBB.LocaleLabel
local floor = math.floor

local SECTION_ID = "routes"

-- Sizes are in UI units; `NAMES`, `IDENTITY`, `TICK`, `SETTLE` and `AGES` in seconds, `NEAR` in
-- yards, `LOWERED` and `MARKED` in percent. From a page height of `TALL` up the pane keeps `PANE`
-- and the list takes the rest; under it the list keeps `SHORT` rows. `SETTLE` is how long a trip
-- just asked for counts as leading before Ferryman reports it. `SLACK` is room past a control's
-- words, since a typeface may draw a hair wider than it measures. A kill area asks the client for
-- the names of its first `ASKED` creatures and says `MORE` of them past the one it is named by.
local M = {
    ROW = 20, HEADER = 22, LEAST = 3, SHORT = 7, TALL = 600, PANE = 265, PAD = 8, GAP = 4,
    STAMP = 12, MARK = 14, BAR = 22, BAR_GAP = 8, NOW_NAME = 48, NOW_LEAST = 16,
    NAMES = 0.25, IDENTITY = 5, NEAR = 300, SLACK = 6, TICK = 2, SETTLE = 5,
    ZONES_MIN = 120, ZONES_MAX = 220, ZONES_POPUP = 220, ZONES_ROWS = 10, ZONE_BYTES = 120,
    BAND = 42, KPI_W = 124, KPI_H = 32, KPI_GAP = 8, LEFT = 0.62, COLUMN_GAP = 16, TWO = 600,
    TABLE = 6, PRESS = 20, HEAD_LINE = 16, HERO_COIN = 14, LOWERED = 90, MARKED = 75,
    ASKED = 3, MORE = 2,
    FARM = 200, LEAD = 170, LOW_ALPHA = 0.55, DROPS = 3,
    AGES = 30,
}

local V = { dirty = true, shown = false, opened = false }

-- Client calls go through `F.ask` and other files' accessors through `F.shared`: both answer
-- nothing usable where a value is secret, which would raise in any comparison.
local F = {}

local function callable(v) return type(v) == "function" end

local function call(object, method, ...)
    local fn = type(object) == "table" and object[method] or nil
    if not callable(fn) then return false end
    return pcall(fn, object, ...)
end

local function setShown(frame, shown)
    if frame ~= nil then call(frame, shown and "Show" or "Hide") end
end

function F.member(name)
    local space, key = name:match("^([%w_]+)%.([%w_]+)$")
    if space == nil then
        local fn = rawget(_G, name)
        return callable(fn) and fn or nil
    end
    local t = rawget(_G, space)
    if type(t) ~= "table" then return nil end
    local ok, fn = pcall(function() return t[key] end)
    return ok and callable(fn) and fn or nil
end

local function plainAll(ok, ...)
    if not ok then return "raised" end
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) ~= "nil" and BBB.PlainValue(v) == nil then return "secret" end
    end
    return "read", ...
end

--- Answers "read" and the values, or "absent", "raised" or "secret".
function F.ask(name, ...)
    local fn = F.member(name)
    if fn == nil then return "absent" end
    return plainAll(pcall(fn, ...))
end

function F.only(state, ...)
    if state ~= "read" then return nil end
    return ...
end

function F.shared(name, ...)
    local fn = BBB[name]
    if not callable(fn) then return nil end
    return F.only(plainAll(pcall(fn, BBB, ...)))
end

-- ── Words ───────────────────────────────────────────────────────────────────

local W = {}

W.KIND = {
    k = function() return label("FARMS_KIND_KILLS", "Kills") end,
    m = function() return label("FARMS_KIND_MINING", "Mining") end,
    h = function() return label("FARMS_KIND_HERBALISM", "Herbalism") end,
    d = function() return label("FARMS_KIND_DUNGEONS", "Dungeons") end,
}

-- Keyed by `BBB:FarmRouteWaiting`'s word: lower-case clauses that follow the ride's name.
W.WAIT = {
    far = function() return label("FARM_ROUTE_WAIT_FAR", "too far from the route") end,
    away = function() return label("FARM_ROUTE_WAIT_FAR", "too far from the route") end,
    position = function() return label("FARM_ROUTE_WAIT_POSITION", "waiting for your position") end,
    dead = function() return label("FARM_ROUTE_WAIT_DEAD", "paused while dead") end,
    taxi = function() return label("FARM_ROUTE_WAIT_TAXI", "paused while flying") end,
    instance = function() return label("FARM_ROUTE_WAIT_INSTANCE", "paused in an instance") end,
    held = function() return label("FARM_ROUTE_WAIT_HELD", "another addon holds the arrow") end,
    refused = function() return label("FARM_ROUTE_WAIT_REFUSED", "no way back to the route") end,
    timer = function() return label("FARM_ROUTE_NO_TIMER", "the game gave no timer") end,
    clock = function() return label("FARM_ROUTE_NO_CLOCK", "the game gave no clock") end,
}
W.WARN = { refused = true, timer = true, clock = true }

-- Keyed by `BBB:FarmRouteWithheld`'s word.
W.WITHHELD = {
    missing = function()
        return label("FARM_ROUTE_WITHHELD_MISSING",
            "Routes need Ferryman. Install it from the desktop app, then /reload.")
    end,
    off = function()
        return label("FARM_ROUTE_WITHHELD_OFF", "Routes need Ferryman. Turn it on in the AddOns list, then /reload.")
    end,
    old = function()
        return label("FARM_ROUTE_WITHHELD_OLD",
            "Routes need a newer Ferryman. Update it in the desktop app, then /reload.")
    end,
    walking = function()
        return label("FARM_ROUTE_WITHHELD_VERSION", "Routes made for another Ferryman version are hidden.")
    end,
    data = function()
        return label("FARM_ROUTE_WITHHELD_DATA", "Routes wait for fresh farm data. Open the desktop app, then /reload.")
    end,
}

W.UNFIT = {
    level = function() return label("FARMS_UNFIT_LEVEL_TIP", "Above your level.") end,
    elite = function() return label("FARMS_UNFIT_ELITE_TIP", "Elite creatures too strong for your level.") end,
    faction = function() return label("FARMS_UNFIT_FACTION_TIP", "Your faction cannot fight here.") end,
    profession = function()
        return label("FARMS_UNFIT_PROFESSION_TIP", "You have not learned this profession.")
    end,
    skill = function() return label("FARMS_UNFIT_SKILL_TIP", "Needs more skill than you have.") end,
    rogue = function() return label("FARMS_UNFIT_ROGUE_TIP", "Pickpocketing needs a Rogue.") end,
    unread = function() return label("FARMS_UNFIT_UNREAD_TIP", "Your level or class could not be read.") end,
}

-- A row's marks are symbols, each with its one clause on hover: elite creatures and creatures
-- above the character tint the kind's glyph, and after the figure "?" says some drops have no
-- price and "~" that few runs lowered it by a quarter or more (MARKED).
W.ELITE_TIP = function() return label("FARMS_MARK_ELITE_TIP", "Elite creatures.") end
W.UNPRICED_TIP = function() return label("FARMS_MARK_UNPRICED_TIP", "Some drops have no price here.") end
W.THIN, W.UNPRICED = "~", "?"

W.GLYPH = { k = "kindKill", m = "navRoutes", h = "kindHerb", r = "kindRoute", d = "kindKill" }

W.KIND_TIP = {
    farm = function() return label("FARMS_KIND_FARM_TIP", "What players earn here, at your prices.") end,
    route = function()
        return label("FARM_ROUTE_GOLD_TIP", "What you earn if no one else mines this route, at your prices.")
    end,
}

function W.method(method)
    if method == 2 then return label("FARMS_NAME_PICK", "Pickpocketing") end
    return W.KIND.k()
end

function W.dungeonTip(method)
    if method == 2 then
        return label("FARMS_DUNGEON_PICK_TIP", "Measured from players who farm it alone.")
    end
    return label("FARMS_DUNGEON_TIP", "Measured from players who farm it alone. Your class may not manage it.")
end

function W.boundTip(row)
    if type(row) ~= "table" or row.kind ~= "d" or type(row.figures) ~= "table" then return nil end
    local fig = row.figures
    if fig.ranks == "with" and fig.disenchants == true
        and type(fig.with) == "number" and type(fig.without) == "number"
        and fig.with == fig.with and fig.without == fig.without
        and fig.with ~= fig.without then
        return label("FARMS_BOUND_ENCHANTING_TIP",
            "Bound drops count at disenchant value.")
    end
    if fig.ranks == "without" and fig.disenchants == true then
        return label("FARMS_BOUND_VENDOR_TIP", "Bound drops count at vendor price.")
    end
    return nil
end

-- A route's figure is a ceiling, hence "Up to".
function W.upTo() return label("FARMS_UP_TO_LEAD", "Up to") end

W.MISSING = {
    realm = function() return label("FARMS_MISSING_REALM", "realm") end,
    region = function() return label("FARMS_MISSING_REGION", "region") end,
    faction = function() return label("FARMS_MISSING_FACTION", "faction") end,
    level = function() return label("FARMS_MISSING_LEVEL", "level") end,
    mining = function() return label("FARMS_KIND_MINING", "Mining") end,
    herbalism = function() return label("FARMS_KIND_HERBALISM", "Herbalism") end,
}

function W.join(words)
    if #words <= 1 then return words[1] or "" end
    local head = table.concat(words, ", ", 1, #words - 1)
    return BBB.FormatLabel("FARMS_AND", "%s and %s", head, words[#words])
end

function W.missing(list)
    local words = {}
    for _, word in ipairs(type(list) == "table" and list or {}) do
        local fn = W.MISSING[word]
        if fn then words[#words + 1] = fn() end
    end
    return W.join(words)
end

function W.cause(cause)
    if cause == "off" then
        return label("CRAFT_LEVEL_NO_PRICES_OFF", "Prices are switched off in the addon.")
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

function W.rounded(copper)
    return BBB.FarmRound(copper)
end


-- Drops the lower coins that are zero; nil for nothing.
function W.exact(copper)
    if type(copper) ~= "number" or copper <= 0 then return nil end
    local text = F.shared("FormatMoneyIcons", copper)
    if type(text) ~= "string" or text == "" then return nil end
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    if callable(UI.CompactMoney) and callable(UI.CoinSize) then
        text = UI.CompactMoney(text, UI.CoinSize(12), true) or text
    end
    return text
end

function W.about(copper)
    local coins = W.exact(W.rounded(copper))
    if coins == nil then return nil end
    return BBB.FormatLabel("FARMS_ABOUT", "About %s", coins)
end

function W.band(min, max)
    if (max or 0) <= 0 then return nil end
    if min == max or (min or 0) <= 0 then return tostring(max) end
    return BBB.FormatLabel("FARMS_BAND", "%d–%d", min, max)
end

-- Gathering among creatures above the character is a warning, never unfit.
W.DANGER_TIP = function() return label("FARMS_DANGER_TIP", "Creatures here are above your level.") end

function W.zone(name)
    if type(name) == "string" and name ~= "" then return name end
    return label("FARMS_ZONE_UNREAD", "Unnamed zone")
end

-- What the client calls creature `id`, or nil while it has sent no name; with `onArrive` one not
-- held yet is asked for.
function W.creature(id, onArrive)
    if id == nil then return nil end
    local name = F.shared("CreatureName", id, onArrive)
    return type(name) == "string" and name ~= "" and name or nil
end

-- A row's name. A kill area's is "zone · the creature killed most there", that creature after it,
-- where the caller says each row's drop beside it (`said`) and the client has sent the name;
-- until then, and where it does not, "zone · lead item" or "zone · Coin, vendor goods", the band
-- added where two kill areas of one zone share a lead and the centre where they share the band
-- too. A mining or herbalism zone's is the zone alone (V.nameAt adds its kind where two shown rows
-- would share it), and a dungeon's its instance alone (V.nameAt adds its method where two shown
-- rows share the instance); a route's "zone · 9-min route".
function W.name(row, onArrive, said)
    local name = row.name or {}
    local zone = W.zone(name.zone)
    if row.kind == "r" then
        return BBB.FormatLabel("FARM_ROUTE_NAME", "%s · %d-min route", zone, row.minutes)
    end
    if row.kind == "m" or row.kind == "h" or row.kind == "d" then return zone end
    local creature = said and W.creature(row.creature, onArrive) or nil
    if creature ~= nil then return BBB.FormatLabel("FARMS_NAME", "%s · %s", zone, creature), creature end
    local lead
    if name.lead ~= nil then
        lead = callable(UI.ItemName) and UI.ItemName(name.lead, onArrive) or nil
        lead = lead or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", name.lead)
    else
        lead = label("FARMS_LEAD_COIN", "Coin, vendor goods")
    end
    local text = BBB.FormatLabel("FARMS_NAME", "%s · %s", zone, lead)
    local band = type(name.band) == "table" and W.band(name.band.min, name.band.max) or nil
    if band then text = BBB.FormatLabel("FARMS_NAME_BAND", "%s (%s)", text, band) end
    local where = type(name.where) == "table" and name.where or nil
    if where and where.x ~= nil and where.y ~= nil then
        text = BBB.FormatLabel("FARMS_NAME_COORDS", "%s · %d, %d", text, where.x, where.y)
    end
    return text
end

-- An item's name as the client gives it, its number until it has.
function W.itemName(item, onArrive)
    local name = callable(UI.ItemName) and UI.ItemName(item, onArrive) or nil
    return name or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", item)
end

function W.leadName(row, onArrive)
    if row.lead == nil then return label("FARMS_LEAD_COIN", "Coin, vendor goods") end
    return W.itemName(row.lead, onArrive)
end

function W.icon(item)
    if item == nil then return callable(UI.Theme and UI.Theme.icon) and UI.Theme.icon("gold") or nil end
    local state, icon = F.ask("C_Item.GetItemIconByID", item)
    if state == "read" and (type(icon) == "number" or (type(icon) == "string" and icon ~= "")) then return icon end
    return nil
end

function W.needs(row)
    if row.kind == "k" then
        local fit = type(row.fit) == "table" and row.fit or {}
        return W.band(fit.min, fit.max) or ""
    end
    if row.kind == "d" then
        local needs = type(row.needs) == "table" and row.needs or {}
        local level = needs.level or (type(row.fit) == "table" and row.fit.level) or nil
        if type(level) ~= "number" or level <= 0 then return "" end
        if needs.rogue or row.method == 2 then
            return BBB.FormatLabel("FARMS_NEEDS_LEVEL_ROGUE", "Level %d, Rogue", level)
        end
        return BBB.FormatLabel("FARMS_NEEDS_LEVEL", "Level %d", level)
    end
    local word = row.kind == "h" and W.KIND.h() or W.KIND.m()
    local skill = type(row.needs) == "table" and row.needs.skill or nil
    return skill and BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", word, skill) or word
end

function W.needsSamples(dungeons)
    local out = { W.band(60, 60) or "", BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", W.KIND.m(), 300),
        BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", W.KIND.h(), 300) }
    if dungeons then
        out[#out + 1] = BBB.FormatLabel("FARMS_NEEDS_LEVEL", "Level %d", 60)
        out[#out + 1] = BBB.FormatLabel("FARMS_NEEDS_LEVEL_ROGUE", "Level %d, Rogue", 60)
    end
    return out
end

-- The mark after a row's figure: "?" where some drops have no price, else "~" where few runs
-- lowered it by a quarter or more; nil for none.
function W.markOf(row)
    if row.unpriced then return W.UNPRICED end
    if (row.adjPct or 100) <= M.MARKED then return W.THIN end
    return nil
end

-- A stamp's age as the hovers say it, or nil where it dates nothing.
function W.oldest(stamp)
    if type(stamp) ~= "table" or type(stamp.text) ~= "string" then return nil end
    return BBB.FormatLabel("FARMS_STAMP_OLDEST", "Oldest price: %s", stamp.text)
end

-- The same age after a figure, on the figure's own line.
function W.aged(stamp)
    if type(stamp) ~= "table" or type(stamp.text) ~= "string" then return nil end
    return (BBB.JoinSeparator():gsub("^%s+", "")) .. stamp.text
end

-- Nil where the zone's farm figure may not be drawn.
function W.measured(row)
    local zone = W.zone(row.name and row.name.zone)
    if row.measured == false then
        return BBB.FormatLabel("FARM_ROUTE_UNMEASURED", "No mining measured in %s.", zone)
    end
    local coins = type(row.measured) == "table" and W.exact(W.rounded(row.measured.copper)) or nil
    if coins == nil then return nil end
    return BBB.FormatLabel("FARM_ROUTE_MEASURED", "Players mining in %s make about %s an active hour.", zone, coins)
end

-- The Gold column lines figures up on the gold coin, so it reserves the widest silver and copper
-- any row draws: any copper, then any silver, then gold alone. A figure under a gold has no gold
-- coin to line up.
function W.lowerOf(copper, held)
    if copper < 10000 then return held end
    local rank = (copper % 100 > 0) and 3 or ((copper % 10000 > 0) and 2 or 1)
    local was = (held == 19999 and 3) or (held == 19900 and 2) or (held == 10000 and 1) or 0
    if rank <= was then return held end
    return (rank == 3 and 19999) or (rank == 2 and 19900) or 10000
end

-- ── The list ────────────────────────────────────────────────────────────────

-- One order, the model's: nothing sorts. A row is a thing: its kind's glyph and its name, its
-- main drop, what it needs and its gold an active hour. The main drop gives way first, then
-- the needs; a name too wide is cut in its middle and said whole on the row's hover. Other sets
-- are made from this one (V.columnsOf).
V.COLUMNS = {
    { key = "name", titleKey = "FARMS_COL_FARM", titleFallback = "Farm", cell = "glyph", flex = true,
        min = M.FARM, cut = "middle", sortable = false },
    { key = "lead", titleKey = "FARMS_COL_LEAD", titleFallback = "Main drop", cell = "glyph",
        width = M.LEAD, dropOrder = 1, sortable = false },
    { key = "needs", titleKey = "FARMS_COL_NEEDS", titleFallback = "Needs", cell = "glyph", glyphAfter = true,
        sample = function(measure) return W.widest(measure, W.needsSamples()) end, dropOrder = 2,
        sortable = false },
    { key = "gold", titleKey = "FARMS_COL_GOLD", titleFallback = "Gold an active hour", cell = "moneyMark",
        figures = function() return V.goldMost end, lower = function() return V.goldLower end,
        leadSample = function() return W.upTo() end, sortable = false,
        hint = function()
            return label("FARMS_COL_GOLD_TIP",
                "Valued at your prices. A route's figure assumes no one else mines it.")
        end },
}

-- The Gold column's heading over dungeons alone, whose hour has its resets in it and is no active hour.
V.GOLD_RUNS = { titleKey = "FARMS_COL_GOLD_RUNS", titleFallback = "Gold an hour" }

-- Whether some of the rows list `vm` shows are dungeons, and whether all are.
function V.runsShown(vm)
    local header = vm ~= nil and vm.header or {}
    local runs = header.runs or 0
    return runs > 0, runs > 0 and runs == header.shown
end

-- The columns of list `vm`: Needs wide enough for a dungeon's words where one is listed, a heading for
-- dungeons alone and, on a list held to an item, how many of it an hour with its art in the main drop's
-- place. That count is what such a list was opened for, so Needs gives way before it. One table a set, so
-- UI.List measures each once.
function V.columnsOf(vm)
    local dungeons, held = vm.dungeons == true, vm.item ~= nil
    if not dungeons and not held then return V.COLUMNS end
    local _, alone = V.runsShown(vm)
    local key = (dungeons and "dungeons" or "") .. (alone and "alone" or "") .. (held and "held" or "")
    V.columnSets = V.columnSets or {}
    local cols = V.columnSets[key]
    if cols ~= nil then return cols end
    cols = {}
    for i, col in ipairs(V.COLUMNS) do
        local copy = {}
        for k, v in pairs(col) do copy[k] = v end
        if col.key == "needs" then
            if dungeons then copy.sample = function(measure) return W.widest(measure, W.needsSamples(true)) end end
            if held then copy.dropOrder = 1 end
        elseif col.key == "lead" and held then
            copy.titleKey, copy.titleFallback, copy.width, copy.dropOrder = "FARMS_COL_COUNT", "Count", nil, 2
            copy.sample = "9999"
            copy.hint = function()
                local some, all = V.runsShown(V.vm)
                if all then return label("FARMS_COL_COUNT_TIP_RUNS", "How many an hour, resets included.") end
                if some then return label("FARMS_COL_COUNT_TIP_MIXED", "How many an hour.") end
                local header = V.vm ~= nil and V.vm.header or {}
                if (header.loops or 0) > 0 then
                    return label("FARMS_COL_COUNT_TIP_ROUTES",
                        "How many an active hour. A route's count assumes no one else mines it.")
                end
                return label("FARMS_COL_COUNT_TIP", "How many an active hour.")
            end
        elseif col.key == "gold" and alone then
            for k, v in pairs(V.GOLD_RUNS) do copy[k] = v end
        end
        cols[i] = copy
    end
    V.columnSets[key] = cols
    return cols
end

-- Whether what each row gives is said beside its name: the Main drop column on screen, or the item
-- the list is held to named over it. A kill area's name then says its creature.
function V.dropSaid()
    if V.vm ~= nil and V.vm.item ~= nil then return true end
    local ok, shown = call(V.container and V.container.list, "ColumnShown", "lead")
    return ok and shown == true
end

function V.ink(region, token)
    local theme = UI.Theme
    if region == nil or type(theme) ~= "table" then return end
    -- A state's hue is no palette token, so a pooled cell keeps a neutral ink under it.
    local hued = token == "warn"
    if callable(region.SetInk) then
        pcall(region.SetInk, region, hued and "text.mid" or token)
        if not hued then return end
    end
    local r, g, b, a
    if hued and callable(theme.state) then
        local ok, state = pcall(theme.state, token)
        if ok and type(state) == "table" then r, g, b = state.r, state.g, state.b end
    elseif callable(theme.color) then
        local ok, cr, cg, cb, ca = pcall(theme.color, token)
        if ok then r, g, b, a = cr, cg, cb, ca end
    end
    if r ~= nil then call(region, "SetTextColor", r, g, b, a) end
end

function V.glyphOf(row)
    if row.id ~= nil and (row.id == V.riddenId or row.id == V.led) then return W.GLYPH[row.kind], "ok" end
    local token = "text.hi"
    if row.fits == false then
        token = "text.low"
    elseif row.elite or (type(row.fit) == "table" and row.fit.over) then
        token = "warn"
    end
    return W.GLYPH[row.kind], token
end

-- Ids are row ordinals, which the cache keys on. A row's words and art are made on first read, so a
-- paint pays only for the rows in view.
function V.makeProvider()
    local provider = { columns = V.COLUMNS, cache = UI.RowCache(V.COLUMNS), rows = {}, index = {},
        ordOf = {}, figure = {}, leadWords = {}, mark = {}, unknown = {}, icon = {}, filled = {}, lone = {},
        hoverHeadKeys = { name = true } }
    local rowCache, get = provider.cache, provider.cache.Get
    function rowCache.Get(self, index, key)
        local text = get(self, index, key)
        if text == nil and V.LAZY[key] and provider.rows[index] ~= nil and not provider.filled[index] then
            V.ensure(provider, index)
            text = get(self, index, key)
        end
        return text
    end
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:indexOfId(id) return self.rows[id] ~= nil and id or nil end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        V.ensure(self, id)
        local farm, cache = self.rows[id], self.cache
        local low = farm.fits == false
        local cell = cells.name
        if cell ~= nil and callable(cell.SetGlyph) then
            cell:SetGlyph(V.glyphOf(farm))
            cell:SetUntrusted(cache:Get(id, "name"))
            cell:SetInk(low and "text.low" or "text.hi")
        end
        cell = cells.lead
        if cell ~= nil and callable(cell.SetIcon) then
            cell:SetIcon(self.icon[id], low and M.LOW_ALPHA or 1)
            cell:SetUntrusted(cache:Get(id, "lead"))
            cell:SetInk(low and "text.low" or "text.hi")
        end
        cell = cells.needs
        if cell ~= nil and callable(cell.SetGlyph) then
            cell:SetGlyph(self.unknown[id] and "info" or nil, "info")
            cell:SetUntrusted(cache:Get(id, "needs"))
            V.ink(cell, low and "warn" or "text.mid")
        end
        cell = cells.gold
        if cell ~= nil and callable(cell.BindFigure) then
            cell:BindFigure(self.figure[id], self.leadWords[id], self.mark[id])
            cell:SetInk(low and "text.low" or "text.hi")
        end
    end
    function provider:hoverHead(id) return self.cache:Get(id, "name") end
    function provider:isLoading() return V.loading == true end
    function provider:hoverLines(id, _, write)
        local farm = self.rows[id]
        if farm == nil then return end
        for _, line in ipairs(V.rowHover(farm)) do write:Text(line) end
    end
    return provider
end

-- A row's hover under its whole name: up to three of its drops by gold with how many an
-- active hour (a dungeon's an hour with its resets), what kind of figure it is and how old its
-- oldest price is, and the clause of each mark it wears. Read when the pointer comes, from the
-- last paint's model.
function V.rowHover(row)
    local lines = {}
    local vm = V.vm
    local figures = vm ~= nil and vm.prices ~= "off" and vm.prices ~= "closed"
    local items, stamp
    if V.memo ~= nil then items, stamp = BBB:FarmsDrops(row.id, V.memo) end
    local drops = {}
    for _, entry in ipairs(items or {}) do
        if entry.kind == "item" then drops[#drops + 1] = entry end
    end
    table.sort(drops, function(a, b)
        local ag, bg = a.gold or -1, b.gold or -1
        if ag ~= bg then return ag > bg end
        if (a.count or 0) ~= (b.count or 0) then return (a.count or 0) > (b.count or 0) end
        return a.id < b.id
    end)
    for i = 1, math.min(M.DROPS, #drops) do
        local name, count = W.entryName(drops[i]), W.count(drops[i].count)
        lines[#lines + 1] = row.kind == "d"
            and BBB.FormatLabel("FARMS_DROP_LINE_RUNS", "%s · %s an hour, resets included", name, count)
            or BBB.FormatLabel("FARMS_DROP_LINE", "%s · %s an active hour", name, count)
    end
    if row.kind == "r" then
        lines[#lines + 1] = W.KIND_TIP.route()
        local measured = W.measured(row)
        if measured ~= nil then lines[#lines + 1] = measured end
    else
        lines[#lines + 1] = W.KIND_TIP.farm()
        if row.kind == "d" then lines[#lines + 1] = W.dungeonTip(row.method) end
    end
    local oldest = figures and W.oldest(stamp) or nil
    if oldest then lines[#lines + 1] = oldest end
    local bound = figures and W.boundTip(row) or nil
    if bound then lines[#lines + 1] = bound end
    local unfit = row.fits == false and W.UNFIT[row.reason] or nil
    if unfit then lines[#lines + 1] = unfit() end
    if row.elite and not (unfit and row.reason == "elite") then lines[#lines + 1] = W.ELITE_TIP() end
    if type(row.fit) == "table" and row.fit.over then lines[#lines + 1] = W.DANGER_TIP() end
    if type(row.needs) == "table" and row.needs.unknown then lines[#lines + 1] = W.NEEDS_UNKNOWN_TIP() end
    if figures and (row.adjPct or 100) <= M.LOWERED then lines[#lines + 1] = W.LOWERED(100 - row.adjPct) end
    if figures and row.unpriced then lines[#lines + 1] = W.UNPRICED_TIP() end
    return lines
end

-- Compares ids, never words, since item names arrive late.
function V.clashKey(row)
    if row.kind == "r" then return ("r:%s:%s"):format(tostring(row.map), tostring(row.minutes)) end
    if row.kind == "m" or row.kind == "h" then return "z:" .. tostring(row.map) end
    if row.kind == "d" then return "d:" .. tostring(row.map) end
    if row.kind ~= "k" then return row.id end
    local name = row.name or {}
    local band = type(name.band) == "table" and (tostring(name.band.min) .. "-" .. tostring(name.band.max)) or ""
    return ("k:%s:%s:%s"):format(tostring(row.map), tostring(name.lead), band)
end

-- How to tell apart rows whose names would read alike: routes by spot count, gathering zones by
-- kind, dungeons by method, and whatever still clashes by its centre.
function V.clashes(rows)
    local keys, count, again, placed, how = {}, {}, {}, {}, {}
    for i, row in ipairs(rows) do
        keys[i] = V.clashKey(row)
        count[keys[i]] = (count[keys[i]] or 0) + 1
    end
    for i, row in ipairs(rows) do
        if count[keys[i]] > 1 then
            if row.kind == "r" and type(row.spots) == "number" then
                how[i] = "spots"
                keys[i] = keys[i] .. ":" .. row.spots
                again[keys[i]] = (again[keys[i]] or 0) + 1
            elseif row.kind == "m" or row.kind == "h" then
                how[i] = "kind"
            elseif row.kind == "d" then
                how[i] = "method"
            elseif not (type(row.name) == "table" and row.name.where ~= nil) then
                placed[i] = true
            end
        end
    end
    return { keys = keys, again = again, placed = placed, how = how }
end

-- Whether another shown kill area of row `i`'s zone is named by a creature of that name: two
-- creatures may share one.
function V.sameCreature(rows, i, creature)
    for j, other in ipairs(rows) do
        if j ~= i and other.kind == "k" and other.map == rows[i].map and W.creature(other.creature) == creature then
            return true
        end
    end
    return false
end

-- Row `i`'s name as V.clashes tells it apart; a kill area named by its creature takes its centre
-- only beside another of that name, and answers the creature and whether it did.
function V.nameAt(rows, clash, i, onArrive)
    local row = rows[i]
    local name, creature = W.name(row, onArrive, V.dropSaid())
    if creature ~= nil then
        local shared = V.sameCreature(rows, i, creature)
        if shared and type(row.where) == "table" and row.where.x ~= nil then
            name = BBB.FormatLabel("FARMS_NAME_COORDS", "%s · %d, %d", name, row.where.x, row.where.y)
        end
        return name, creature, shared
    end
    if clash.how[i] == "spots" then
        name = BBB.FormatLabel("FARMS_NAME_BAND", "%s (%s)", name,
            BBB.FormatLabel("FARM_ROUTE_SPOTS", "%d spots", row.spots))
    elseif clash.how[i] == "kind" then
        name = BBB.FormatLabel("FARMS_NAME", "%s · %s", name, W.KIND[row.kind]())
    elseif clash.how[i] == "method" then
        name = BBB.FormatLabel("FARMS_NAME", "%s · %s", name, W.method(row.method))
    end
    local where = row.where
    if (clash.placed[i] or (clash.again[clash.keys[i]] or 0) > 1) and type(where) == "table" and where.x ~= nil then
        name = BBB.FormatLabel("FARMS_NAME_COORDS", "%s · %d, %d", name, where.x, where.y)
    end
    return name
end

V.LAZY = { name = true, lead = true, needs = true }

V.rowNames = setmetatable({}, { __index = function(_, id)
    local provider = V.provider
    local i = provider ~= nil and provider.ordOf[id] or nil
    return i ~= nil and provider.cache:Get(i, "name") or nil
end })

function V.ensure(provider, i)
    local row = provider.rows[i]
    if row == nil or provider.filled[i] then return end
    provider.filled[i] = true
    local cache, repaint, item = provider.cache, V.scheduleNames, provider.item
    provider.dropSaid = V.dropSaid()
    local name, creature, shared = V.nameAt(provider.rows, provider.clash, i, repaint)
    cache:Set(i, "name", name)
    if creature ~= nil then
        -- Of two areas one creature names, the one made first took no centre where the other's name was
        -- not held yet: the names are made once more.
        local key = row.map .. ":" .. creature
        if shared and provider.lone[key] then
            provider.lone[key] = nil
            repaint()
        elseif not shared then
            provider.lone[key] = true
        end
    end
    cache:Set(i, "lead", item ~= nil and W.count(row.held) or W.leadName(row, repaint))
    provider.icon[i] = W.icon(item or row.lead)
    cache:Set(i, "needs", W.needs(row))
end

-- A new width may take the Main drop column away or bring it back, and the kill areas' names with
-- it: made again where the names on hand were made for the other.
function V.renamed()
    local provider = V.provider
    if provider == nil or provider.dropSaid == nil or provider.dropSaid == V.dropSaid() or V.renaming then return end
    V.renaming = true
    V.redrawNames()
    V.renaming = nil
end

function V.fill(provider, vm)
    provider.cache:InvalidateAll()
    provider.rows, provider.index, provider.ordOf, provider.filled = {}, {}, {}, {}
    provider.figure, provider.leadWords, provider.mark, provider.unknown, provider.icon = {}, {}, {}, {}, {}
    provider.lone = {}
    provider.dropSaid, provider.item = nil, type(vm) == "table" and vm.item or nil
    local rows = type(vm) == "table" and vm.rows or {}
    local figures = type(vm) == "table" and vm.prices ~= "off" and vm.prices ~= "closed"
    provider.clash = V.clashes(rows)
    local most, lower = 0, nil
    for i, row in ipairs(rows) do
        provider.rows[i], provider.index[i], provider.ordOf[row.id] = row, i, i
        local shown = figures and W.rounded(row.copper) or nil
        provider.figure[i] = shown
        provider.leadWords[i] = row.kind == "r" and shown ~= nil and W.upTo() or nil
        provider.mark[i] = figures and W.markOf(row) or nil
        provider.unknown[i] = type(row.needs) == "table" and row.needs.unknown == true or nil
        if shown ~= nil then
            if shown > most then most = shown end
            lower = W.lowerOf(shown, lower)
        end
    end
    V.goldMost, V.goldLower = most > 0 and most or nil, lower
    provider.columns = type(vm) == "table" and V.columnsOf(vm) or V.COLUMNS
end

-- No title, so the sentence folds at the state's full width and not at a title's measured one.
V.EMPTY = {
    titleResolver = function() return V.emptyTitle end,
    becauseResolver = function() return V.emptyBecause end,
}

function V.emptyWords(state)
    if state == "no_fit" then
        return nil, label("FARMS_NO_FIT", "No farm fits this character.")
    elseif state == "no_match" then
        return nil, label("FARMS_NO_MATCH", "Nothing matches these filters.")
    end
    return nil, label("FARMS_NO_FARMS", "No farm data.")
end

-- The empty state's press: where nothing fits, every farm with the kind and the zone back to all,
-- "Fits me" going off for it, under an item only as long as that holds the list; where a filter hid
-- every row, the kind and the zone back to all; none where there is no row at all.
V.EMPTY_ACTIONS = {
    no_fit = { captionResolver = function() return label("FARMS_SHOW_ALL_FARMS", "Show all farms") end,
        onClick = function()
            V.wantReveal = true
            BBB:FarmsSetKind("all")
            BBB:FarmsSetZone(nil)
            BBB:FarmsShowUnfit()
        end },
    no_match = { captionResolver = function() return label("FARMS_SHOW_ALL", "Show all") end,
        onClick = function()
            V.wantReveal = true
            BBB:FarmsSetKind("all")
            BBB:FarmsSetZone(nil)
        end },
}

function V.pick(list)
    if V.mirroring then return end
    local ok, ids = call(list, "Selection")
    local ordinal = ok and type(ids) == "table" and ids[1] or nil
    local row = ordinal ~= nil and V.provider and V.provider.rows[ordinal] or nil
    local id = row and row.id or nil
    if type(id) == "string" and id ~= V.selected then
        V.selected = id
        V.paneTop()
        V.refreshDetail()
    end
end

function V.select(id)
    local container, provider = V.container, V.provider
    if container == nil or provider == nil or provider.ordOf[id] == nil then return end
    V.selected = id
    V.mirror(container.list, provider, true)
    V.paneTop()
    V.refreshDetail()
end

function V.paneTop()
    local stack = V.container and V.container.scroll
    if stack ~= nil and callable(stack.ScrollTo) then pcall(stack.ScrollTo, stack, 0) end
end

function V.riddenRow(provider)
    local map, id = BBB:FarmRouteRiding()
    if map == nil then return nil end
    local row = ("r:%s:%s"):format(tostring(map), tostring(id))
    return provider.ordOf[row] ~= nil and row or nil
end

-- `reveal` scrolls the list to the row; only the player's own pick, filter or basis asks for it.
function V.mirror(list, provider, reveal)
    if list == nil or not callable(list.Selection) or not callable(list.SetSelection) then return end
    local wanted = V.selected ~= nil and provider.ordOf[V.selected] or nil
    local ok, current = call(list, "Selection")
    current = ok and type(current) == "table" and current or {}
    if not ((wanted == nil and #current == 0) or (#current == 1 and current[1] == wanted)) then
        V.mirroring = true
        pcall(list.SetSelection, list, wanted and { wanted } or {})
        V.mirroring = nil
    end
    if reveal and wanted ~= nil then call(list, "RevealId", wanted) end
end

function V.runningRow(provider)
    local ridden = V.riddenRow(provider)
    if ridden ~= nil then return ridden end
    local trip = V.trip
    if trip ~= nil and (not trip.ended or trip.arrived) and provider.ordOf[trip.id] ~= nil then return trip.id end
    return nil
end

function V.choose(vm, provider)
    if V.opened then
        V.opened = false
        V.selected = nil
        V.atTop = true
    end
    if V.selected == nil or provider.ordOf[V.selected] == nil then
        local before = V.selected
        local first = vm.rows[1]
        local running = V.runningRow(provider)
        V.selected = running or (first and first.id) or nil
        if running ~= nil and V.atTop then V.wantReveal = true end
        if V.selected ~= before then V.paneTop() end
    end
    return V.selected
end

-- ── The pane ────────────────────────────────────────────────────────────────

-- `each` and `gold` are the largest figures the rows draw and `ages` their age words; they size the
-- columns.
function V.itemColumnsFor(each, gold, ages)
    ages = ages or {}
    local key = tostring(each) .. ":" .. tostring(gold) .. ":" .. table.concat(ages, "\1")
    -- Only one breakdown is drawn at a time, so only the newest set is kept.
    local held = V.itemSets and V.itemSets[key]
    if held ~= nil then return held end
    held = {
        { key = "item", titleId = "ITEM", cell = "item", flex = true, min = 160, sortable = false },
        { key = "count", titleKey = "FARMS_COL_COUNT", titleFallback = "Count", cell = "text",
            justify = "RIGHT", sample = "9999", sortable = false,
            hint = function()
                if V.heroDungeon then
                    return label("FARMS_COL_COUNT_TIP_RUNS", "How many an hour, resets included.")
                end
                return label("FARMS_COL_COUNT_TIP", "How many an active hour.")
            end },
        { key = "each", titleKey = "CRAFT_COL_UNIT", titleFallback = "Each", cell = "money",
            figures = function() return each end, dropOrder = 2, sortable = false },
        { key = "gold", titleKey = "FARMS_COL_ITEM_GOLD", titleFallback = "Gold", cell = "money",
            figures = function() return gold end, sortable = false,
            hint = function() return label("FARMS_COL_ITEM_GOLD_TIP", "Count times each.") end },
        { key = "age", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated", cell = "text",
            sample = function(measure) return W.widest(measure, ages) end, dropOrder = 1,
            color = "text.low", sortable = false },
    }
    V.itemSets = { [key] = held }
    return held
end

-- Rounds up to all nines, so the column keeps its width between rows of one size.
function W.worst(copper)
    if type(copper) ~= "number" or copper <= 0 then return nil end
    local digits = #tostring(floor(copper + 0.5))
    return 10 ^ digits - 1
end

-- Items by gold, then coin and vendor goods, within `TABLE` rows; the items that do not fit share
-- one row.
function V.tableRows(items)
    local list, tail = {}, {}
    for _, entry in ipairs(type(items) == "table" and items or {}) do
        if entry.kind == "item" then list[#list + 1] = entry else tail[#tail + 1] = entry end
    end
    local room = M.TABLE - #tail
    if #list > room then
        local keep, rest = {}, { kind = "other", n = 0, entries = {} }
        for i, entry in ipairs(list) do
            if i < room then
                keep[#keep + 1] = entry
            else
                rest.n = rest.n + 1
                rest.entries[#rest.entries + 1] = entry
                if entry.gold ~= nil then rest.gold = (rest.gold or 0) + entry.gold end
            end
        end
        keep[#keep + 1] = rest
        list = keep
    end
    for _, entry in ipairs(tail) do list[#list + 1] = entry end
    return list
end

function V.makeItemProvider(listOf)
    local provider = { columns = V.itemColumnsFor(nil, nil, nil), index = {}, rows = {}, full = {},
        listOf = listOf }
    provider.cache = UI.RowCache(provider.columns)
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        local entry = self.rows[i]
        if cells == nil or id == nil or entry == nil then return end
        local cache = self.cache
        local cell = cells.item
        if cell ~= nil and callable(cell.BindItem) then
            cell:BindItem(entry.kind == "item" and entry.id or nil, cache:Get(id, "item"))
        end
        cell = cells.count
        if cell ~= nil then cell:SetUntrusted(cache:Get(id, "count")) end
        for _, key in ipairs({ "each", "gold" }) do
            cell = cells[key]
            if cell ~= nil then
                local value = self[key][id]
                if type(value) == "number" then cell:BindCopper(value) else cell:SetCopper(nil) end
            end
        end
        cell = cells.age
        if cell ~= nil then cell:SetUntrusted(cache:Get(id, "age")) end
    end
    function provider:hoverLines(id, _, write)
        local items = self.listOf and self.listOf() or nil
        local full = self.full[id]
        if items == nil or full == nil or full == "" then return end
        local ok, shown = call(items, "ColumnShown", "age")
        if self.names[id] or (self.de and self.de[id]) or not (ok and shown) then write:Text(full) end
    end
    return provider
end

function W.widest(measure, words)
    local widest, text = 0, ""
    for _, word in ipairs(words) do
        local w = BBB.PlainValue(measure(word))
        if type(w) == "number" and w > widest then widest, text = w, word end
    end
    return text
end

-- One decimal under 100, so that count times each reads true.
function W.count(n)
    if type(n) ~= "number" or n ~= n then return "" end
    if n >= 100 then return tostring(floor(n + 0.5)) end
    local tenths = floor(n * 10 + 0.5)
    local mark = label("UI_DASH_DECIMAL_MARK", ".")
    if n > 0 and tenths == 0 then return "<0" .. mark .. "1" end
    if tenths % 10 == 0 then return tostring(tenths / 10) end
    return floor(tenths / 10) .. mark .. (tenths % 10)
end

local function disenchantFallbackName()
    local cur = (V.filters and V.filters.basis)
        or (callable(BBB.FarmsBasis) and BBB:FarmsBasis()) or "market"
    return cur == "buyout" and label("MARKET_COL_MARKET", "Market value")
        or label("MARKET_COL_BUYOUT", "Min buyout")
end

-- `short` is for a cell: it leaves the disenchanted material's name to the hover.
function W.age(item, short)
    if item.basis == "vendor" then return label("FARMS_SOURCE_VENDOR", "vendor") end
    if item.basis == "disenchant" then
        if item.material == nil then return nil end
        local dated = short and (item.short or item.age) or item.age
        if type(dated) ~= "string" or dated == "" then return nil end
        if item.other then
            dated = BBB.FormatLabel("FARMS_SOURCE_OTHER", "%s · %s", disenchantFallbackName(), dated)
        end
        if short then return dated end
        local matName = callable(UI.ItemName) and UI.ItemName(item.material, V.scheduleNames) or nil
        matName = matName or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", item.material)
        local de = BBB.FormatLabel("FARMS_SOURCE_DISENCHANT", "disenchanted: %s", matName)
        return BBB.FormatLabel("FARMS_SOURCE_OTHER", "%s · %s", de, dated)
    end
    local words = short and item.short or item.age
    if type(words) ~= "string" or words == "" then return nil end
    if item.other then
        local name = item.basis == "buyout" and label("MARKET_COL_BUYOUT", "Min buyout")
            or label("MARKET_COL_MARKET", "Market value")
        return BBB.FormatLabel("FARMS_SOURCE_OTHER", "%s · %s", name, words)
    end
    return words
end

function W.entryName(entry)
    if entry.kind == "coin" then return label("FARMS_ROW_COIN", "Coin") end
    if entry.kind == "goods" then return label("FARMS_ROW_GOODS", "Vendor goods") end
    if entry.kind == "other" then return BBB.FormatLabel("FARMS_ROW_OTHER", "%d more drops", entry.n) end
    local name = callable(UI.ItemName) and UI.ItemName(entry.id, V.scheduleNames) or nil
    return name or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", entry.id)
end

function W.gold(copper)
    if type(copper) ~= "number" or copper ~= copper or copper < 0 then return nil end
    return floor(copper + 0.5)
end

-- Negative, so none can be an item's id.
V.ROW_IDS = { coin = -1, goods = -2, other = -3 }

function V.fillItems(provider, detail)
    provider.cache:InvalidateAll()
    provider.index, provider.rows, provider.each, provider.gold, provider.full, provider.names =
        {}, {}, {}, {}, {}, {}
    provider.auction, provider.de = {}, {}
    local most, ages, held = { each = 0, gold = 0 }, {}, {}
    for i, entry in ipairs(V.tableRows(detail and detail.items)) do
        local id = entry.kind == "item" and entry.id or V.ROW_IDS[entry.kind]
        provider.index[i], provider.rows[i] = id, entry
        provider.cache:Set(id, "item", W.entryName(entry))
        -- Coin and vendor goods are counted by the kill, so their Count and Each stay blank.
        provider.cache:Set(id, "count", entry.kind == "item" and W.count(entry.count) or "")
        -- An item's figure is drawn only beside the words that name its source and age.
        local age
        if entry.kind == "item" then
            age = entry.copper and W.age(entry) or nil
        elseif entry.kind == "goods" then
            age = label("FARMS_SOURCE_VENDOR", "vendor")
        end
        local each = entry.kind == "item" and age ~= nil and entry.copper or nil
        local gold = W.gold(entry.gold)
        if entry.kind == "item" and age == nil then gold = nil end
        provider.each[id], provider.gold[id] = each, gold
        if each and each > most.each then most.each = each end
        if gold and gold > most.gold then most.gold = gold end
        provider.cache:Set(id, "age", entry.kind == "item" and age and W.age(entry, true) or (age or ""))
        provider.full[id] = age
        if entry.kind == "item" and entry.basis == "disenchant" and age ~= nil then provider.de[id] = true end
        if entry.kind == "other" then
            -- One row for many drops: the hover lists each one's source and age, the cell shows the
            -- oldest auction price's.
            local names, oldest, vendor = {}, nil, false
            for _, item in ipairs(entry.entries) do
                local words = item.copper and W.age(item) or nil
                local name = W.entryName(item)
                names[#names + 1] = words and BBB.FormatLabel("FARMS_ROW_OTHER_LINE", "%s · %s", name, words) or name
                if item.copper and words ~= nil and item.basis ~= "vendor" and type(item.at) == "number"
                    and (oldest == nil or item.at < oldest.at) then
                    oldest = item
                elseif item.copper and item.basis == "vendor" then
                    vendor = true
                end
            end
            provider.full[id], provider.names[id] = table.concat(names, "\n"), true
            local short = oldest and W.age(oldest, true) or (vendor and label("FARMS_SOURCE_VENDOR", "vendor")) or ""
            provider.cache:Set(id, "age", short)
            provider.auction[id] = oldest ~= nil or nil
        end
    end
    for _, id in ipairs(provider.index) do
        local age = provider.cache:Get(id, "age")
        if type(age) == "string" and age ~= "" and not held[age] then ages[#ages + 1], held[age] = age, true end
    end
    provider.columns = V.itemColumnsFor(W.worst(most.each), W.worst(most.gold), ages)
    return #provider.index
end

W.GOLD_TIP = function()
    return label("FARMS_GOLD_TIP", "What players earn here, at your prices.")
end
W.LOWERED = function(pct) return BBB.FormatLabel("FARMS_THIN_LOWERED", "Few runs: lowered %d%%.", pct) end
W.PACE_KILL_TIP = function()
    return label("FARMS_PACE_KILL_TIP",
        "Gaps of up to 5 minutes between kills count as active time.")
end
W.PACE_NODE_TIP = function()
    return label("FARMS_PACE_NODE_TIP",
        "Gaps of up to 15 minutes between nodes count as active time.")
end
W.PACE_RUN_TIP = function()
    return label("FARMS_PACE_RUN_TIP", "The hour includes runs, resets and breaks of up to 20 minutes.")
end
W.LAP_TIP = function() return label("FARM_ROUTE_LAP_TIP", "Riding, mining and fights included.") end
W.NEEDS_UNKNOWN_TIP = function() return label("FARMS_NEEDS_UNKNOWN_TIP", "Some nodes have no known skill.") end

-- Whole minutes of active time, as every text of them says.
function W.activeMinutes(seconds) return floor((tonumber(seconds) or 0) / 60) end

-- This player's own loot on the row's map this session: a total, or a rate once there are 30 active
-- minutes.
function W.session(yours)
    if type(yours) ~= "table" or type(yours.events) ~= "number" or yours.events < 1 then return nil end
    if yours.rate ~= nil then
        local rate = W.exact(W.rounded(yours.rate))
        return rate and BBB.FormatLabel("FARMS_KPI_YOURS", "Yours %s an active hour", rate)
    end
    local coins = W.exact(W.rounded(yours.copper))
    return coins and BBB.FormatLabel("FARMS_KPI_LOOTED", "Looted %s · %d min", coins, W.activeMinutes(yours.seconds))
end

-- This character's last finished run in the row's zone, kept over a logout: the words its session's
-- cell had when it ended, at that day's prices, and on hover how long it ran and when it ended. A run
-- whose age cannot be said is not drawn.
function W.lastRun(last)
    local words = W.session(last)
    local ago = words ~= nil and F.shared("AgeSinceText", last.at) or nil
    if type(ago) ~= "string" or ago == "" then return nil end
    return words,
        BBB.FormatLabel("FARMS_LAST_TIP", "%d active minutes, %s, at that day's prices.",
            W.activeMinutes(last.seconds), ago)
end

W.YOURS_TIP = {
    k = function()
        return label("FARMS_YOURS_TIP_KILL", "Your loot here this session at your prices; waits over 5 minutes left out.")
    end,
    node = function()
        return label("FARMS_YOURS_TIP", "Your loot here this session at your prices; waits over 15 minutes left out.")
    end,
}

-- A text region takes no pointer, so the hover needs a frame of its own.
function V.hoverOver(parent, region, bodyFn)
    local hover = UI.Frame(parent, {})
    if hover == nil then return nil end
    call(hover, "SetPoint", "TOPLEFT", region, "TOPLEFT", 0, 0)
    call(hover, "SetPoint", "BOTTOMRIGHT", region, "BOTTOMRIGHT", 0, 0)
    call(hover, "EnableMouse", true)
    if callable(UI.AttachTooltip) then UI.AttachTooltip(hover, { bodyFn = bodyFn }) end
    return hover
end

-- ── The strip of figures ────────────────────────────────────────────────────

-- Slots keep their place on every row of a kind, blank where there is nothing to say.
V.KPI = {
    k = { "unit", "pace", "chests", "session" },
    m = { "unit", "pace", "needs", "chests", "session" },
    h = { "unit", "pace", "needs", "chests", "session" },
    r = { "lap", "needs", "chests", "session" },
    d = { "unit", "pace", "needs" },
}
V.KPI_KEYS = { "unit", "pace", "needs", "lap", "chests", "session" }

W.KPI = {
    unit = function(kind, method)
        if kind == "d" and method == 2 then
            return label("FARMS_DETAIL_EACH_PICK", "Each pickpocket")
        end
        return (kind == "k" or kind == "d") and label("FARMS_DETAIL_EACH_KILL", "Each looted kill")
            or label("FARMS_DETAIL_EACH_NODE", "Each node visit")
    end,
    pace = function(kind, method)
        if kind == "d" then
            if method == 2 then return label("FARMS_KPI_PICKS", "Pickpockets an hour") end
            return label("FARMS_KPI_KILLS_RUNS", "Kills an hour")
        end
        return kind == "k" and label("FARMS_KPI_KILLS", "Kills an active hour")
            or label("FARMS_KPI_NODES", "Nodes an active hour")
    end,
    needs = function() return label("FARMS_KPI_NEEDS", "Needs") end,
    lap = function() return label("FARM_ROUTE_KPI_LAP", "A lap") end,
    chests = function(kind)
        return kind == "r" and label("FARM_ROUTE_KPI_CHESTS", "Chests along it")
            or label("FARMS_KPI_CHESTS", "Chests nearby")
    end,
    session = function() return label("FARMS_KPI_SESSION", "This session") end,
    last = function() return label("FARMS_KPI_LAST", "Last run in this zone") end,
}

function W.kpiSamples(key, dungeons)
    if key == "unit" then
        local labels = { W.KPI.unit("k"), W.KPI.unit("m") }
        if dungeons then labels[#labels + 1] = W.KPI.unit("d", 2) end
        return labels, { W.about(99000), W.about(990000) }
    end
    if key == "pace" then
        local labels = { W.KPI.pace("k"), W.KPI.pace("m") }
        local values = { BBB.FormatLabel("FARMS_KPI_ABOUT", "About %d", 999) }
        if dungeons then
            labels[#labels + 1] = W.KPI.pace("d", 1)
            labels[#labels + 1] = W.KPI.pace("d", 2)
            values[#values + 1] = BBB.FormatLabel("FARMS_KPI_ABOUT", "About %d", 9999)
        end
        return labels, values
    end
    if key == "needs" then
        local values = { BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", W.KIND.m(), 300),
            BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", W.KIND.h(), 300) }
        if dungeons then
            values[#values + 1] = BBB.FormatLabel("FARMS_NEEDS_LEVEL", "Level %d", 60)
            values[#values + 1] = BBB.FormatLabel("FARMS_NEEDS_LEVEL_ROGUE", "Level %d, Rogue", 60)
        end
        return { W.KPI.needs() }, values
    end
    if key == "lap" then return { W.KPI.lap() }, { W.lap(5940, 99) } end
    if key == "chests" then return { W.KPI.chests("k"), W.KPI.chests("r") }, { "99" } end
    local out = {}
    -- Two significant figures: the widest is two coins (9g 90s) or the most digits of one (990g).
    for _, copper in ipairs({ 99000, 9900000 }) do
        out[#out + 1] = W.session({ events = 1, rate = copper }) or ""
        out[#out + 1] = W.session({ events = 1, copper = copper, seconds = 5940 }) or ""
    end
    return { W.KPI.session(), W.KPI.last() }, out
end

function W.lap(seconds, spots)
    if type(seconds) ~= "number" or type(spots) ~= "number" then return nil end
    local whole = floor(seconds + 0.5)
    if whole < 120 then
        return BBB.FormatLabel("FARM_ROUTE_LAP_SECONDS", "%d s · %d spots", whole, spots)
    end
    return BBB.FormatLabel("FARM_ROUTE_LAP_VALUE", "%d min · %d spots", floor(seconds / 60 + 0.5), spots)
end

function V.buildKpi(host)
    local strip = UI.Frame(host, { height = M.KPI_H })
    if strip == nil then return nil end
    strip.cells, strip.width, strip.slots = {}, nil, {}
    for _, key in ipairs(V.KPI_KEYS) do
        local cell = UI.Frame(strip, { height = M.KPI_H })
        if cell ~= nil then
            cell.key = key
            cell.label = UI.Label(cell, { font = "small", color = "text.low",
                point = { "TOPLEFT", cell, "TOPLEFT", 0, -2 } })
            cell.label:SetResolver(function() return cell.labelText end)
            cell.value = UI.Label(cell, { font = "body", color = "text.hi",
                point = { "TOPLEFT", cell, "TOPLEFT", 0, -16 } })
            cell.value:SetResolver(function() return cell.valueText end)
            call(cell, "EnableMouse", true)
            if callable(UI.AttachTooltip) then
                UI.AttachTooltip(cell, { bodyFn = function() return cell.tip and cell.tip() or nil end })
            end
            setShown(cell, false)
            strip.cells[key] = cell
        end
    end
    function strip:SetTextWidth(width) self.width = width end
    function strip:ContentHeight() return V.layKpi(self) end
    return strip
end

function V.kpiWidth(key)
    local dungeons = V.vm ~= nil and V.vm.dungeons == true
    local slot = dungeons and (key .. ":d") or key
    V.kpiWidths = V.kpiWidths or {}
    local held = V.kpiWidths[slot]
    if held ~= nil then return held end
    local widest = M.KPI_W
    local labels, values = W.kpiSamples(key, dungeons)
    for _, set in ipairs({ { V.probeSmall, labels }, { V.probe, values } }) do
        local probe = set[1]
        for _, words in ipairs(set[2]) do
            if probe ~= nil and callable(UI.TextWidth) and type(words) == "string" and words ~= "" then
                probe:SetResolver(function() return words end)
                local ok, w = pcall(UI.TextWidth, probe, 0)
                w = ok and BBB.PlainValue(w) or nil
                if type(w) == "number" and math.ceil(w) + M.SLACK > widest then widest = math.ceil(w) + M.SLACK end
                probe:Clear()
            end
        end
    end
    V.kpiWidths[slot] = widest
    return widest
end

-- Where the slots do not fit on one line, empty ones give way first, then Chests; the rest wrap.
-- Answers the height.
function V.layKpi(strip)
    local slots = strip.slots
    if #slots == 0 then return 0 end
    local width = type(strip.width) == "number" and strip.width or 1e9
    local widths, total = {}, 0
    for i, key in ipairs(slots) do
        widths[key] = V.kpiWidth(key)
        total = total + widths[key] + (i > 1 and M.KPI_GAP or 0)
    end
    local order = {}
    for i, key in ipairs(slots) do order[i] = key end
    local function giveWay(test)
        for i = #order, 1, -1 do
            if total <= width then return end
            if test(order[i]) then
                total = total - widths[order[i]] - M.KPI_GAP
                table.remove(order, i)
            end
        end
    end
    giveWay(function(key) return strip.cells[key] ~= nil and strip.cells[key].empty == true end)
    giveWay(function(key) return key == "chests" end)
    for _, cell in pairs(strip.cells) do setShown(cell, false) end
    local x, line = 0, 0
    for _, key in ipairs(order) do
        local cell, w = strip.cells[key], widths[key]
        if x > 0 and x + w > width then x, line = 0, line + 1 end
        if cell ~= nil then
            call(cell, "ClearAllPoints")
            call(cell, "SetPoint", "TOPLEFT", strip, "TOPLEFT", x, -line * (M.KPI_H + M.GAP))
            call(cell, "SetWidth", w)
            call(cell.label, "SetWidth", w)
            call(cell.value, "SetWidth", w)
            setShown(cell, true)
        end
        x = x + w + M.KPI_GAP
    end
    strip.shown = order
    local height = (line + 1) * M.KPI_H + line * M.GAP
    call(strip, "SetHeight", height)
    return height
end

function V.setCell(strip, key, labelText, value, tip, token)
    local cell = strip.cells[key]
    if cell == nil then return end
    cell.empty = value == nil
    cell.labelText, cell.valueText = value ~= nil and labelText or nil, value
    cell.tip = value ~= nil and tip or nil
    cell.label:Refresh()
    cell.value:Refresh()
    V.ink(cell.value, token or "text.hi")
end

function V.paintKpi(strip, detail)
    if strip == nil then return end
    if detail == nil then
        strip.slots = {}
        for _, cell in pairs(strip.cells) do
            cell.labelText, cell.valueText, cell.tip = nil, nil, nil
            cell.label:Refresh()
            cell.value:Refresh()
            setShown(cell, false)
        end
        setShown(strip, false)
        return
    end
    local kind = detail.kind
    strip.slots = V.KPI[kind] or V.KPI.k
    local figures = detail.prices ~= "off" and detail.prices ~= "closed"
    local lowered = (detail.adjPct or 100) <= M.LOWERED and W.LOWERED(100 - detail.adjPct) or nil
    if kind ~= "r" then
        V.setCell(strip, "unit", W.KPI.unit(kind, detail.method), figures and W.about(detail.unitCopper) or nil)
        local count = type(detail.count) == "number" and floor(detail.count + 0.5) or nil
        local paceTip = kind == "d" and W.PACE_RUN_TIP or (kind == "k" and W.PACE_KILL_TIP or W.PACE_NODE_TIP)
        V.setCell(strip, "pace", W.KPI.pace(kind, detail.method),
            count and BBB.FormatLabel("FARMS_KPI_ABOUT", "About %d", count) or nil,
            function() return lowered and (paceTip() .. "\n" .. lowered) or paceTip() end)
    else
        V.setCell(strip, "lap", W.KPI.lap(), W.lap(detail.lap, detail.spots), W.LAP_TIP)
    end
    if kind == "d" then
        local value = W.needs(detail)
        local unfit = detail.fits == false and W.UNFIT[detail.reason] or nil
        V.setCell(strip, "needs", W.KPI.needs(), value ~= "" and value or nil, unfit, unfit and "warn" or nil)
    elseif kind == "m" or kind == "h" or kind == "r" then
        local needs = detail.needs or {}
        local word = (kind == "h" and W.KIND.h or W.KIND.m)()
        local value = needs.skill and BBB.FormatLabel("FARMS_NEEDS_SKILL", "%s %d", word, needs.skill) or word
        local unfit = detail.fits == false and W.UNFIT[detail.reason] or nil
        local tips = {}
        if unfit then tips[#tips + 1] = unfit() end
        if needs.unknown then tips[#tips + 1] = W.NEEDS_UNKNOWN_TIP() end
        V.setCell(strip, "needs", W.KPI.needs(), value,
            #tips > 0 and function() return table.concat(tips, "\n") end or nil, unfit and "warn" or nil)
    end
    local chests = kind ~= "d" and type(detail.chests) == "number" and detail.chests > 0
        and tostring(detail.chests) or nil
    V.setCell(strip, "chests", W.KPI.chests(kind), chests)
    -- Session loot is counted by map, so it shows only on the row in use or on the map's only row;
    -- elsewhere it could be a neighbour's.
    local own = kind ~= "d" and (detail.alone == true or (V.led ~= nil and V.led == detail.id)
        or (kind == "r" and V.riddenId == detail.id))
    local session = own and figures and W.session(detail.yours) or nil
    local yours = detail.yours
    strip.sessionShown = session ~= nil
    -- Where it does not, and before its first gain, the last run finished in the zone stands in its place,
    -- on every row of the zone: a run is kept by its zone, which its label says. After a /reload the session goes
    -- on with nothing counted here yet: its own cell waits for the next gain, and shows no older run.
    local last, lastTip = nil, nil
    if figures and session == nil and not (own and detail.looting) then last, lastTip = W.lastRun(detail.last) end
    if last ~= nil then
        V.setCell(strip, "session", W.KPI.last(), last, function() return lastTip end)
    else
        V.setCell(strip, "session", W.KPI.session(), session, session and function()
            local tip = (kind == "k" and W.YOURS_TIP.k or W.YOURS_TIP.node)()
            local oldest = W.oldest(type(yours) == "table" and yours.stamp or nil)
            return oldest and (tip .. "\n" .. oldest) or tip
        end or nil)
    end
    setShown(strip, true)
end

-- ── The body ────────────────────────────────────────────────────────────────

function V.rareColumnsFor(odds)
    V.rareSets = V.rareSets or {}
    local held = V.rareSets[odds]
    if held ~= nil then return held end
    held = {
        { key = "item", titleKey = "FARMS_RARE_DROPS", titleFallback = "Rare drops", cell = "item",
            flex = true, min = 110, sortable = false },
        { key = "odds", cell = "text", justify = "RIGHT", sample = odds, color = "text.mid",
            sortable = false },
    }
    V.rareSets[odds] = held
    return held
end

function V.makeRareProvider()
    local columns = V.rareColumnsFor("1 in 99")
    local provider = { columns = columns, cache = UI.RowCache(columns), index = {}, tips = {} }
    function provider:count() return #self.index end
    function provider:idFor(i) return self.index[i] end
    function provider:bind(row, i)
        local id = self.index[i]
        local cells = row.cells
        if cells == nil or id == nil then return end
        if cells.item ~= nil and callable(cells.item.BindItem) then
            cells.item:BindItem(id, self.cache:Get(id, "item"))
        end
        if cells.odds ~= nil then cells.odds:SetUntrusted(self.cache:Get(id, "odds")) end
    end
    function provider:hoverLines(id, _, write)
        local tip = self.tips[id]
        if tip ~= nil then write:Text(tip) end
    end
    return provider
end

function V.fillRare(provider, detail, figures)
    provider.cache:InvalidateAll()
    provider.index, provider.tips = {}, {}
    local most = 0
    for i, entry in ipairs(detail and detail.jackpot or {}) do
        if (entry.oneIn or 0) > most then most = entry.oneIn end
        provider.index[i] = entry.id
        local name = (callable(UI.ItemName) and UI.ItemName(entry.id, V.scheduleNames))
            or BBB.FormatLabel("FARMS_ITEM_UNREAD", "Item %d", entry.id)
        provider.cache:Set(entry.id, "item", name)
        provider.cache:Set(entry.id, "odds", BBB.FormatLabel("FARMS_RARE_ODDS", "1 in %d", entry.oneIn or 0))
        local vendor = figures and W.exact(entry.vendor) or nil
        provider.tips[entry.id] = vendor and BBB.FormatLabel("FARMS_RARE_VENDOR", "Vendor %s", vendor) or nil
    end
    provider.columns = V.rareColumnsFor(BBB.FormatLabel("FARMS_RARE_ODDS", "1 in %d", math.max(99, floor(10 ^ #tostring(most)) - 1)))
    return #provider.index
end

-- A mining farm's routes of its zone (V.loopsOf): a heading and one press a route, each selecting that
-- route's row.
function V.buildRoutes(host)
    local block = UI.Frame(host, { height = 1 })
    if block == nil then return nil end
    block.head = UI.Label(block, { font = "small", color = "text.mid",
        point = { { "TOPLEFT", block, "TOPLEFT", 0, 0 }, { "TOPRIGHT", block, "TOPRIGHT", 0, 0 } } })
    block.lines = {}
    for i = 1, 3 do
        local press = UI.Button(block, { kind = "ghost", height = M.PRESS, font = "small",
            justify = "LEFT",
            onClick = function() V.reveal(block.ids ~= nil and block.ids[i] or nil) end })
        if press ~= nil then
            press.figure = UI.Label(press, { font = "small", color = "text.hi", justify = "RIGHT",
                point = { "RIGHT", press, "RIGHT", -M.PAD, 0 } })
            press.figure:SetResolver(function() return press.figureText end)
            local caption = press:EnsureCaption()
            call(caption, "ClearAllPoints")
            call(caption, "SetPoint", "LEFT", press, "LEFT", M.PAD, 0)
            call(caption, "SetPoint", "RIGHT", press.figure, "LEFT", -M.PAD, 0)
            setShown(press, false)
            block.lines[i] = press
        end
    end
    setShown(block, false)
    return block
end

-- The rows of map `map`'s routes, in the list's order whether or not the list shows them: those "Fits
-- me" allows, or all of them where it allows none.
function V.loopsOf(map)
    local all, out = V.vm ~= nil and V.vm.routes ~= nil and V.vm.routes[map] or {}, {}
    local fitting = V.filters ~= nil and V.filters.fits == true
    for _, row in ipairs(all) do
        if not (fitting and row.fits == false) then out[#out + 1] = row end
    end
    return #out > 0 and out or all
end

function V.paintRoutes(block, rows, zone)
    if block == nil then return 0 end
    block.ids = {}
    block.headText = (#rows > 0) and BBB.FormatLabel("FARMS_ROUTES_IN", "Routes in %s", W.zone(zone)) or nil
    block.head:SetUntrusted(block.headText)
    -- Two routes of one length are told apart by their spot counts.
    local lengths = {}
    for _, row in ipairs(rows) do lengths[row.minutes] = (lengths[row.minutes] or 0) + 1 end
    for i, press in ipairs(block.lines) do
        local row = rows[i]
        block.ids[i] = row and row.id or nil
        if row ~= nil then
            local words = BBB.FormatLabel("FARM_ROUTE_MINUTES", "%d-min route", row.minutes)
            if lengths[row.minutes] > 1 and type(row.spots) == "number" then
                words = BBB.FormatLabel("FARMS_NAME_BAND", "%s (%s)", words,
                    BBB.FormatLabel("FARM_ROUTE_SPOTS", "%d spots", row.spots))
            end
            local where = row.where
            if type(where) == "table" and where.x ~= nil then
                words = BBB.FormatLabel("FARM_ROUTE_LINE", "%s · around %d, %d", words, where.x, where.y)
            end
            call(press, "SetWords", function() return words end)
            local coins = W.exact(W.rounded(row.copper))
            press.figureText = coins and BBB.FormatLabel("FARMS_UP_TO", "Up to %s", coins) or nil
            press.figure:Refresh()
        end
        setShown(press, row ~= nil)
    end
    setShown(block, #rows > 0)
    return #rows
end

function V.buildBody(host)
    local body = UI.Frame(host, { height = 1 })
    if body == nil then return nil end
    body.items = UI.List(body, { sectionId = SECTION_ID, selectionMode = "none",
        emptyState = V.EMPTY })
    body.rare = UI.List(body, { sectionId = SECTION_ID, selectionMode = "none",
        emptyState = V.EMPTY })
    body.routes = V.buildRoutes(body)
    body.counts = { items = 0, rare = 0, routes = 0 }
    function body:SetTextWidth(width) self.width = width end
    function body:ContentHeight() return V.layBody(self) end
    return body
end

local function placeList(body, list, x, y, w, h)
    if list == nil then return end
    setShown(list, h > 0)
    if h <= 0 then return end
    call(list, "ClearAllPoints")
    call(list, "SetPoint", "TOPLEFT", body, "TOPLEFT", x, -y)
    if callable(list.SetListSize) then pcall(list.SetListSize, list, w, h) end
end

local function textWidth(region)
    if region == nil or not callable(UI.TextWidth) then return 0 end
    local ok, w = pcall(UI.TextWidth, region, 0)
    w = ok and BBB.PlainValue(w) or nil
    return type(w) == "number" and w or 0
end

-- Two columns from `TWO` units up when the right one holds anything, else one. Answers the height.
function V.layBody(body)
    local width = body.width
    if type(width) ~= "number" or width <= 0 then return 0 end
    local n = body.counts
    local itemsH = n.items > 0 and (M.HEADER + n.items * M.ROW) or 0
    local routesH = n.routes > 0 and (M.HEAD_LINE + n.routes * M.PRESS) or 0
    local rareH = n.rare > 0 and (M.HEADER + n.rare * M.ROW) or 0
    local right = routesH + rareH + ((routesH > 0 and rareH > 0) and M.PAD or 0)
    local two = width >= M.TWO and right > 0 and itemsH > 0
    local leftW = floor(width * M.LEFT)
    for i = 1, n.routes do
        local press = body.routes.lines[i]
        local need = math.ceil(textWidth(press.caption) + textWidth(press.figure)) + 3 * M.PAD + M.GAP
        leftW = math.min(leftW, width - M.COLUMN_GAP - need)
    end
    if leftW < floor(M.TWO * M.LEFT) then two = false end
    if not two then leftW = width end
    local x = two and (leftW + M.COLUMN_GAP) or 0
    local rightW = two and (width - x) or width
    placeList(body, body.items, 0, 0, leftW, itemsH)
    local y = two and 0 or (itemsH > 0 and itemsH + M.PAD or 0)
    local block = body.routes
    if block ~= nil then
        setShown(block, routesH > 0)
        if routesH > 0 then
            call(block, "ClearAllPoints")
            call(block, "SetPoint", "TOPLEFT", body, "TOPLEFT", x, -y)
            call(block, "SetSize", rightW, routesH)
            for i, press in ipairs(block.lines) do
                call(press, "ClearAllPoints")
                call(press, "SetPoint", "TOPLEFT", block, "TOPLEFT", 0, -(M.HEAD_LINE + (i - 1) * M.PRESS))
                call(press, "SetSize", rightW, M.PRESS)
            end
            y = y + routesH + (rareH > 0 and M.PAD or 0)
        end
    end
    placeList(body, body.rare, x, y, rightW, rareH)
    local height = two and math.max(itemsH, right) or (y + rareH)
    if not two and rareH == 0 and routesH == 0 then height = itemsH end
    call(body, "SetHeight", math.max(1, height))
    return height
end

-- ── The head band ───────────────────────────────────────────────────────────

-- A farm's head band: its name, its figure with that figure's age, and its press in Row A; in
-- Row B its creatures or level band and how far it lies. The route's is FarmRouteView.lua's card.
function V.buildHead(host)
    local band = UI.Frame(host, { height = M.BAND })
    if band == nil then return nil end
    band.rowA = UI.Frame(band, { height = 24 })
    band.rowB = UI.Frame(band, { height = M.BAND - 24 - M.GAP })
    call(band.rowA, "SetPoint", "TOPLEFT", band, "TOPLEFT", 0, 0)
    call(band.rowA, "SetPoint", "TOPRIGHT", band, "TOPRIGHT", 0, 0)
    call(band.rowB, "SetPoint", "TOPLEFT", band.rowA, "BOTTOMLEFT", 0, -M.GAP)
    call(band.rowB, "SetPoint", "TOPRIGHT", band.rowA, "BOTTOMRIGHT", 0, -M.GAP)
    band.go = UI.Button(band.rowA, { kind = "primary", height = M.PRESS, font = "small", fit = true,
        key = "FARMS_DIRECTIONS", fallback = "Directions",
        point = { "RIGHT", band.rowA, "RIGHT", 0, 0 }, onClick = function() V.headPress() end })
    if band.go ~= nil then
        band.go._hintFn = function() return band.goTip and band.goTip() or nil end
    end
    setShown(band.go, false)
    band.title = UI.Label(band.rowA, { font = "head", color = "text.head",
        point = { "LEFT", band.rowA, "LEFT", 0, 0 } })
    band.hero = UI.Label(band, { font = "head", color = "text.hi",
        point = { "LEFT", band.rowA, "LEFT", 0, 0 } })
    band.hero:SetResolver(function() return V.heroText end)
    band.unit = UI.Label(band, { font = "small", color = "text.mid",
        point = { "LEFT", band.rowA, "LEFT", 0, 0 } })
    band.unit:SetResolver(function()
        if not V.heroText then return nil end
        if V.heroDungeon then return label("FARMS_HERO_HOUR_RUNS", "an hour, resets included") end
        return label("FARMS_HERO_HOUR", "an active hour")
    end)
    band.mark = UI.Label(band, { font = "small", color = "text.mid",
        point = { "LEFT", band.rowA, "LEFT", 0, 0 } })
    band.mark:SetResolver(function() return V.heroText and V.heroMark or nil end)
    -- How old its oldest price is; it gives way first where the band is short of room.
    band.age = UI.Label(band, { font = "small", color = "text.low",
        point = { "LEFT", band.rowA, "LEFT", 0, 0 } })
    band.age:SetResolver(function() return V.heroText and W.aged(V.heroStamp) or nil end)
    band.facts = UI.Label(band.rowB, { font = "small", color = "text.mid",
        point = { "LEFT", band.rowB, "LEFT", 0, 0 } })
    band.heroHover = V.hoverOver(band, band.hero, function()
        local tip = V.heroDungeon and (W.KIND_TIP.farm() .. "\n" .. W.dungeonTip(V.heroMethod)) or W.GOLD_TIP()
        local oldest = W.oldest(V.heroStamp)
        if oldest then tip = tip .. "\n" .. oldest end
        if V.boundTip then tip = tip .. "\n" .. V.boundTip end
        if V.lowered then tip = tip .. "\n" .. V.lowered end
        if V.unpricedTip then tip = tip .. "\n" .. V.unpricedTip end
        return tip
    end)
    band.titleHover = UI.Frame(band.rowA, {})
    if band.titleHover ~= nil then
        call(band.titleHover, "SetPoint", "TOPLEFT", band.title, "TOPLEFT", 0, 0)
        call(band.titleHover, "SetPoint", "BOTTOMRIGHT", band.title, "BOTTOMRIGHT", 0, 0)
        call(band.titleHover, "EnableMouse", true)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(band.titleHover, { captionFn = function()
                local ok, cut = call(band.title, "IsTruncated")
                return ok and BBB.PlainValue(cut) == true and V.titleText or nil
            end })
        end
    end
    -- The place line's hover: a kill area's creatures with their shares, else the line whole where
    -- it is cut; then what the line leaves out and why it wears the caution ink (V.factsBody).
    band.factsHover = UI.Frame(band, {})
    call(band.factsHover, "EnableMouse", true)
    if callable(UI.AttachTooltip) and band.factsHover ~= nil then
        UI.AttachTooltip(band.factsHover, {
            captionFn = function()
                if #V.shares() > 0 then return W.KIND.k() end
                local ok, cut = call(band.facts, "IsTruncated")
                return ok and BBB.PlainValue(cut) == true and V.factsText or nil
            end,
            bodyFn = V.factsBody,
        })
    end
    function band:SetTextWidth(width)
        if type(width) == "number" then self.width = width end
        V.layHead(self)
    end
    setShown(band, false)
    return band
end

local function textHeight(region)
    if region == nil or not callable(UI.TextHeight) then return 0 end
    local ok, h = pcall(UI.TextHeight, region, 0)
    h = ok and BBB.PlainValue(h) or nil
    return type(h) == "number" and h or 0
end

function V.layHead(band)
    if band == nil or not callable(BBB.FarmBandLay) then return end
    BBB.FarmBandLay({ width = band.width, rowA = band.rowA, rowB = band.rowB, name = band.title,
        figure = { band.hero, band.mark, band.unit, band.age }, yields = band.age, facts = band.facts,
        say = V.sayFacts, presses = { band.go } })
    local figure = textWidth(band.hero) + textWidth(band.mark) + textWidth(band.unit) + 2 * M.GAP
    local okAge, aged = call(band.age, "IsShown")
    if okAge and BBB.PlainValue(aged) ~= false then figure = figure + textWidth(band.age) + M.GAP end
    call(band.heroHover, "ClearAllPoints")
    call(band.heroHover, "SetPoint", "TOPLEFT", band.hero, "TOPLEFT", 0, 0)
    call(band.heroHover, "SetPoint", "BOTTOMLEFT", band.hero, "BOTTOMLEFT", 0, 0)
    call(band.heroHover, "SetWidth", math.max(1, math.min(figure, band.width or figure)))
    local ok0, heroShown = call(band.hero, "IsShown")
    setShown(band.heroHover, V.heroText ~= nil and ok0 and BBB.PlainValue(heroShown) ~= false)
    call(band.factsHover, "ClearAllPoints")
    call(band.factsHover, "SetPoint", "TOPLEFT", band.facts, "TOPLEFT", 0, 0)
    call(band.factsHover, "SetPoint", "BOTTOMLEFT", band.facts, "BOTTOMLEFT", 0, 0)
    local ok, room = call(band.facts, "GetWidth")
    room = ok and BBB.PlainValue(room) or nil
    local facts = textWidth(band.facts)
    if type(room) == "number" and room < facts then facts = room end
    call(band.factsHover, "SetWidth", math.max(1, facts))
end

function V.buildPane(host, container)
    local pane = UI.Panel(host, {})
    if pane == nil then return nil end
    local function atHead(band)
        if band == nil then return end
        call(band, "ClearAllPoints")
        call(band, "SetPoint", "TOPLEFT", pane, "TOPLEFT", M.PAD, -M.PAD)
        call(band, "SetPoint", "TOPRIGHT", pane, "TOPRIGHT", -M.PAD, -M.PAD)
        call(band, "SetHeight", M.BAND)
    end
    container.detail = V.buildHead(pane)
    atHead(container.detail)
    if callable(BBB.FarmRouteCard) then
        container.card = BBB:FarmRouteCard(pane, function(uiMap, id)
            V.ride(("r:%s:%s"):format(tostring(uiMap), tostring(id)))
        end)
        atHead(container.card)
    end
    local flow = UI.Stack(pane, { gap = M.PAD, padding = M.PAD, scroll = true, scrollBand = "auto",
        point = { { "TOPLEFT", pane, "TOPLEFT", 0, -(M.PAD + M.BAND) },
            { "BOTTOMRIGHT", pane, "BOTTOMRIGHT", 0, 0 } } })
    container.scroll = flow
    if flow ~= nil then
        local sh = flow:Host()
        container.kpi = V.buildKpi(sh)
        if container.kpi ~= nil then flow:Add(container.kpi, { measure = true }) end
        container.body = V.buildBody(sh)
        if container.body ~= nil then flow:Add(container.body, { measure = true }) end
    end
    call(pane, "HookScript", "OnSizeChanged", function() if not pcall(V.layPane) then V.fail() end end)
    return pane
end

-- The pane is laid twice: one pass of its stack leaves a table it just filled short of its rows.
function V.layOut()
    V.layPane()
    call(V.stack, "Reflow")
    V.layPane()
    V.renamed()
end

function V.layMoved()
    if V.listHeight ~= (V.listSpec and V.listSpec.height) then call(V.stack, "Reflow") end
end

function V.layPane()
    local container = V.container
    if container == nil or container.pane == nil then return end
    local ok, w = call(container.pane, "GetWidth")
    w = ok and BBB.PlainValue(w) or nil
    if type(w) == "number" and w > 0 then
        local inner = w - 2 * M.PAD
        if container.detail ~= nil then container.detail:SetTextWidth(inner) end
        if container.card ~= nil then container.card:SetTextWidth(inner) end
    end
    call(container.scroll, "Reflow")
end

-- ── The bar ─────────────────────────────────────────────────────────────────

V.ALL_ZONES = "all"

function V.buildBar(host)
    local bar = UI.Frame(host, { height = M.BAR })
    if bar == nil then return nil end
    -- One kind at a time; a route counts as mining.
    bar.kind = UI.ChipGroup(bar, {
        chips = {
            { id = "all", text = function() return label("FARMS_KIND_ALL", "All") end },
            { id = "k", text = W.KIND.k },
            { id = "m", text = W.KIND.m },
            { id = "h", text = W.KIND.h },
            { id = "d", text = W.KIND.d },
        },
        selected = "all",
        onSelect = function(id)
            if not id then return end
            V.wantReveal = true
            if not BBB:FarmsSetKind(id) then V.repaintBar() end
        end,
    })
    if bar.kind ~= nil and callable(bar.kind.SetChipShown) then
        bar.kind:SetChipShown("d", false)
    end
    if callable(UI.Dropdown) then
        bar.zone = UI.Dropdown(bar, {
            dynamic = true, width = M.ZONES_MIN, popupWidth = M.ZONES_POPUP, height = M.BAR,
            maxRows = M.ZONES_ROWS,
            onSelect = function(id)
                if id == nil then return end
                V.wantReveal = true
                if not BBB:FarmsSetZone(id ~= V.ALL_ZONES and id or nil) then V.repaintBar() end
            end,
        })
    end
    bar.fits = UI.CheckBox(bar, { row = true, fit = true, key = "FARMS_FITS",
        fallback = "Fits me", checked = true,
        onToggle = function(on)
            V.wantReveal = true
            if not BBB:FarmsSetFits(on) then V.repaintBar() end
        end })
    if bar.fits ~= nil then
        bar.fits._hintFn = function()
            return label("FARMS_FITS_TIP", "Hides farms above your level, skill or class.")
        end
    end
    bar.basis = UI.ChipGroup(bar, {
        chips = {
            { id = "market", text = function() return label("MARKET_COL_MARKET", "Market value") end },
            { id = "buyout", text = function() return label("MARKET_COL_BUYOUT", "Min buyout") end },
        },
        selected = "market",
        onSelect = function(id)
            if not id then return end
            V.wantReveal = true
            if not BBB:FarmsSetBasis(id) then V.repaintBar() end
        end,
    })
    -- Kind, zone and box wrap left to right; the basis stands at the right end of the last line, or
    -- on a line of its own.
    function bar:Lay(width)
        local line, x = 0, 0
        local function place(frame, w)
            if frame == nil or w <= 0 then return end
            if x > 0 and type(width) == "number" and x + M.BAR_GAP + w > width then line, x = line + 1, 0 end
            if x > 0 then x = x + M.BAR_GAP end
            call(frame, "ClearAllPoints")
            call(frame, "SetPoint", "TOPLEFT", self, "TOPLEFT", x, -line * (M.BAR + M.GAP))
            x = x + w
        end
        place(self.kind, self.kind ~= nil and self.kind:Layout() or 0)
        if self.zone ~= nil then
            local zoneW = V.zoneWidth or M.ZONES_MIN
            call(self.zone, "SetWidth", zoneW)
            place(self.zone, zoneW)
        end
        if self.fits ~= nil then
            local fitsW = self.fits:Measure() + M.SLACK
            call(self.fits, "SetWidth", fitsW)
            place(self.fits, fitsW)
        end
        if self.basis ~= nil then
            local basisW = self.basis:Layout()
            call(self.basis, "ClearAllPoints")
            if type(width) == "number" and x + M.BAR_GAP + basisW > width then
                line = line + 1
                call(self.basis, "SetPoint", "TOPLEFT", self, "TOPLEFT", 0, -line * (M.BAR + M.GAP))
            else
                call(self.basis, "SetPoint", "TOPRIGHT", self, "TOPRIGHT", 0, -line * (M.BAR + M.GAP))
            end
        end
        self.lines = line + 1
        self.height = self.lines * M.BAR + line * M.GAP
        call(self, "SetHeight", self.height)
        return self.height
    end
    function bar:SetTextWidth(width) self.width = width end
    function bar:ContentHeight() return self:Lay(self.width) end
    return bar
end

-- Puts the bar back to what is stored after a press that could not be saved.
function V.repaintBar()
    local container = V.container
    if container ~= nil then V.paintBar(container.bar, BBB:FarmsFilters(V.vm and V.vm.dungeons), V.vm) end
end

function V.paintBar(bar, filters, vm)
    if bar == nil then return end
    if bar.kind ~= nil then
        local dungeons = type(vm) == "table" and vm.dungeons == true
        if callable(bar.kind.SetChipShown) then bar.kind:SetChipShown("d", dungeons) end
        bar.kind:Select(filters.kind or "all", true)
    end
    if bar.fits ~= nil then bar.fits:SetChecked(filters.fits) end
    if bar.basis ~= nil then
        bar.basis:Select(filters.basis, true)
        local held = type(vm) ~= "table" or vm.prices == "priced"
        V.basisWhy = not held and V.causeOf(vm) or nil
        for _, id in ipairs({ "market", "buyout" }) do
            local chip = bar.basis:Chip(id)
            if chip ~= nil then
                if held then
                    chip:SetReason(nil)
                else
                    chip:SetReason("FARMS_STAMP_VENDOR", function() return V.basisWhy end)
                end
            end
        end
    end
    V.paintZones(bar, vm, filters)
end

function V.causeOf(vm)
    if vm.prices == "unavailable" then
        return BBB.FormatLabel("FARMS_STAMP_UNREAD", "Vendor value only: %s not read", W.missing(vm.missing))
    end
    return W.cause(vm.cause)
end

-- Sized to the longest of the old world's zone names, never to the data's, so the bar keeps one
-- shape in every state.
M.ZONE_SAMPLE = "Western Plaguelands"

function V.zoneWidthNow()
    if V.zoneW ~= nil then return V.zoneW end
    local widest = 0
    for _, words in ipairs({ label("FARMS_ZONE_ALL", "All zones"), M.ZONE_SAMPLE }) do
        if V.probe ~= nil and callable(UI.TextWidth) then
            V.probe:SetResolver(function() return words end)
            local ok, w = pcall(UI.TextWidth, V.probe, 0)
            w = ok and BBB.PlainValue(w) or nil
            if type(w) == "number" and w > widest then widest = w end
        end
    end
    if V.probe ~= nil then V.probe:Clear() end
    if widest <= 0 then return M.ZONES_MIN end
    V.zoneW = math.min(M.ZONES_MAX, math.max(M.ZONES_MIN, math.ceil(widest) + 2 * M.PAD + 20 + M.SLACK))
    return V.zoneW
end

function V.paintZones(bar, vm, filters)
    local chooser = bar and bar.zone
    if chooser == nil then return end
    local items = { { id = V.ALL_ZONES, key = "FARMS_ZONE_ALL", fallback = "All zones" } }
    local signature = {}
    for _, zone in ipairs(type(vm) == "table" and vm.zones or {}) do
        local name = W.zone(zone.name)
        items[#items + 1] = { id = zone.map, untrusted = name, maxBytes = M.ZONE_BYTES }
        signature[#signature + 1] = zone.map .. "=" .. name
    end
    signature = table.concat(signature, "\n")
    local picked = filters and filters.zone or V.ALL_ZONES
    if V.zonesSignature ~= signature then
        V.zonesSignature = signature
        chooser:SetItems(items, picked)
    end
    V.zoneWidth = V.zoneWidthNow()
    chooser:Select(picked, true)
end

-- ── The stamp line ──────────────────────────────────────────────────────────

-- The line under the title, STAMP units tall in every state, so the bar never moves: how many
-- rows show, after the item the list is held to, which a small cross lets go, and before both,
-- with the warn mark, what keeps the figures back; its hover the cause, the oldest price of the
-- whole list, the counts, the table's date and the realm.
function V.buildStamp(host)
    local stamp = UI.Frame(host, { height = M.STAMP })
    if stamp == nil then return nil end
    stamp.mark = callable(UI.Badge) and UI.Badge(stamp, { width = M.MARK, height = M.STAMP, state = "warn",
        point = { "LEFT", stamp, "LEFT", 0, 0 } }) or nil
    stamp.text = UI.Label(stamp, { font = "body", color = "text.mid" })
    call(stamp.text, "SetWordWrap", false)
    -- Never shown: it measures the height of one line of the body face.
    stamp.probe = UI.Label(stamp, { font = "body", hideOnRefusal = false })
    stamp.probe:SetResolver(function() return "Ag" end)
    call(stamp.probe, "Hide")
    stamp.hover = UI.Frame(stamp, {})
    if stamp.hover ~= nil then
        call(stamp.hover, "SetPoint", "TOPLEFT", stamp.text, "TOPLEFT", 0, 0)
        call(stamp.hover, "SetPoint", "BOTTOMRIGHT", stamp.text, "BOTTOMRIGHT", 0, 0)
        call(stamp.hover, "EnableMouse", true)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(stamp.hover, { captionFn = function() return stamp.said end,
                bodyFn = function() return stamp.tip end })
        end
    end
    -- The cross that lists every farm again stands after the words, past the line's hover, and
    -- takes a click GAP units round it.
    stamp.letGo = callable(UI.IconButton) and UI.IconButton(stamp, { glyph = "close", size = M.STAMP, glyphSize = 10,
        tooltipFn = function() return label("FARMS_SHOW_ALL", "Show all") end,
        onClick = function()
            V.wantReveal = true
            BBB:FarmsSetItem(nil)
        end }) or nil
    call(stamp.letGo, "SetHitRectInsets", -M.GAP, -M.GAP, -M.GAP, -M.GAP)
    setShown(stamp.letGo, false)
    -- `held`: the list is held to an item, so the cross stands. A client's word may be in `text`.
    function stamp:Say(text, tip, warn, held)
        self.said, self.tip = text, tip
        self.marked = warn == true and text ~= nil and self.mark ~= nil
        self.held = held == true and self.letGo ~= nil
        self.text:SetUntrusted(text)
        self:Place()
        setShown(self.hover, text ~= nil)
    end
    function stamp:Place()
        local left, line = self.marked and (M.MARK + M.GAP) or 0, self:ContentHeight()
        call(self.text, "ClearAllPoints")
        call(self.text, "SetPoint", "LEFT", self, "LEFT", left, 0)
        call(self.text, "SetHeight", line)
        if self.held then
            local words = math.ceil(textWidth(self.text)) + M.SLACK
            if self.width ~= nil then words = math.max(1, math.min(words, self.width - left - line)) end
            call(self.text, "SetWidth", words)
            call(self.letGo, "SetSize", line, line)
            call(self.letGo, "ClearAllPoints")
            call(self.letGo, "SetPoint", "LEFT", self.text, "RIGHT", 0, 0)
        else
            call(self.text, "SetPoint", "RIGHT", self, "RIGHT", 0, 0)
        end
        setShown(self.mark, self.marked)
        setShown(self.letGo, self.held)
    end
    function stamp:SetTextWidth(width)
        if type(width) == "number" and width > 0 then self.width = width end
        self:Place()
    end
    function stamp:ContentHeight()
        local line = math.ceil(textHeight(self.probe))
        return line > M.STAMP and line or M.STAMP
    end
    stamp:Say(nil)
    return stamp
end

-- The stamp line's words, whether they warn, and its hover. A price warning first (the prices
-- switched off or a source closed, the realm, region or faction not read, vendor value only);
-- then the item the list is held to; then, past a row shown, how many show; then, where the
-- character is not read, that. The hover holds each warning's cause and the list's oldest price;
-- each farm's own age stands beside its figure in the pane and on its row's hover.
function V.stampModel(vm)
    local header = vm.header or {}
    local shown, stamp = header.shown or 0, header.stamp
    local any = vm.state ~= "no_farms"
    local price
    if any and (vm.prices == "off" or vm.prices == "closed") then
        price = { W.cause(vm.cause) }
    elseif any and vm.prices == "unavailable" then
        price = { V.causeOf(vm) }
    elseif any and vm.prices == "vendor_only" then
        price = { label("FARMS_STAMP_VENDOR", "Vendor value only"), W.cause(vm.cause) }
    elseif type(stamp) == "table" and stamp.vendor and shown > 0 then
        price = { label("FARMS_STAMP_VENDOR", "Vendor value only") }
    end
    local clause = price ~= nil and price[1] or nil
    if vm.item ~= nil then
        local item = W.itemName(vm.item, V.scheduleNames)
        clause = clause and BBB.FormatLabel("FARMS_STAMP_THEN", "%s · %s", clause, item) or item
    end
    if shown > 0 then
        clause = clause and BBB.FormatLabel("FARMS_STAMP_SHOWN", "%s · %d shown", clause, shown)
            or BBB.FormatLabel("FARMS_STAMP_ROWS", "%d shown", shown)
    end
    local lines = {}
    if price ~= nil and price[2] ~= nil then lines[#lines + 1] = price[2] end
    local unread = vm.fit == "unknown"
    if unread then
        local words = label("FARMS_FIT_UNKNOWN", "Cannot read your character")
        clause = clause ~= nil and BBB.FormatLabel("FARMS_STAMP_THEN", "%s · %s", clause, words) or words
        lines[#lines + 1] = BBB.FormatLabel("FARMS_FIT_UNKNOWN_TIP", "Not read: %s.", W.missing(vm.fitMissing))
    end
    local oldest = price == nil and W.oldest(stamp) or nil
    if oldest then lines[#lines + 1] = oldest end
    local rest = V.stampTipText(vm)
    if rest ~= nil then lines[#lines + 1] = rest end
    return clause, price ~= nil or unread, #lines > 0 and table.concat(lines, "\n") or nil
end

-- The stamp line said from the last paint's model.
function V.sayStamp(vm)
    local warn
    V.stampText, warn, V.stampTip = V.stampModel(vm)
    local stamp = V.container and V.container.stamp
    if stamp ~= nil then stamp:Say(V.stampText, V.stampTip, warn, vm.item ~= nil) end
end

-- ── The withheld line ───────────────────────────────────────────────────────

-- Shown only while routes are held back. Before the client has folded the text it measures zero, so
-- it claims one line for the list to leave room.
function V.buildWithheld(host)
    if not callable(UI.TextBlock) then return nil end
    local line = UI.TextBlock(host, { font = "body", color = "text.mid", maxLines = 2 })
    if line == nil then return nil end
    line:SetResolver(function() return line.said end)
    local measured = line.ContentHeight
    function line:ContentHeight()
        local h = measured(self)
        if h <= 0 and self.said ~= nil then return M.STAMP end
        return h
    end
    setShown(line, false)
    return line
end

function V.paintWithheld(line)
    if line == nil then return end
    local why = BBB:FarmRouteWithheld()
    line.said = why ~= nil and W.WITHHELD[why] ~= nil and W.WITHHELD[why]() or nil
    line:Refresh()
    setShown(line, line.said ~= nil)
end

-- ── The Now line ────────────────────────────────────────────────────────────

-- Stands in for the row's name while a sentence is put together, so the sentence can be split round
-- it in any language's word order.
W.NAME = "\001"

V.PRESS_WORDS = {
    stop = function() return label("FARM_ROUTE_STOP", "Stop") end,
    directions = function() return label("FARMS_DIRECTIONS", "Directions") end,
    ride = function() return label("FARM_ROUTE_RIDE", "Ride") end,
    pin = function() return label("TRAVEL_PIN", "Map pin") end,
}

-- What Directions, Ride and Map pin do, a few words on their hover.
V.PRESS_TIPS = {
    directions = function() return label("FARMS_DIRECTIONS_TIP", "The arrow leads you to this farm.") end,
    ride = function() return label("FARM_ROUTE_RIDE_TIP", "The arrow leads you round this route.") end,
    pin = function() return label("FARMS_PIN_TIP", "Puts your map pin on this farm.") end,
}

-- Stands in the header's status slot, so nothing under it moves when it comes or goes.
function V.buildNow(host)
    local now = UI.Frame(host, { height = UI.SECTION_TITLE_ROW or 24 })
    if now == nil then return nil end
    now.mark = callable(UI.Badge) and UI.Badge(now, { width = M.MARK, state = "ok" }) or nil
    now.lead = UI.Label(now, { font = "small", color = "text.mid" })
    now.lead:SetResolver(function() return now.leadText end)
    now.name = UI.Label(now, { font = "small", color = "text.hi" })
    now.tail = UI.Label(now, { font = "small", color = "text.mid" })
    now.tail:SetResolver(function() return now.tailText end)
    for _, region in ipairs({ now.lead, now.name, now.tail }) do call(region, "SetWordWrap", false) end
    now.hover = UI.Frame(now, {})
    if now.hover ~= nil then
        call(now.hover, "EnableMouse", true)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(now.hover, { captionFn = function() return now.cut and now.whole or nil end,
                bodyFn = function() return now.tip end })
        end
    end
    -- The name takes a press: a frame over its words and above the line's hover, since a text
    -- region takes no pointer.
    now.pick = UI.Frame(now, { kind = "Button" })
    if now.pick ~= nil then
        call(now.pick, "SetPoint", "TOP", now, "TOP", 0, 0)
        call(now.pick, "SetPoint", "BOTTOM", now, "BOTTOM", 0, 0)
        call(now.pick, "SetPoint", "LEFT", now.name, "LEFT", 0, 0)
        call(now.pick, "SetPoint", "RIGHT", now.name, "RIGHT", 0, 0)
        call(now.pick, "EnableMouse", true)
        local ok, level = call(now, "GetFrameLevel")
        level = ok and BBB.PlainValue(level) or nil
        if type(level) == "number" then call(now.pick, "SetFrameLevel", level + 2) end
        call(now.pick, "SetScript", "OnClick", function() V.showRunning() end)
        if callable(UI.AttachTooltip) then
            UI.AttachTooltip(now.pick, {
                captionFn = function()
                    local okCut, cut = call(now.name, "IsTruncated")
                    return (now.nameCut or (okCut and BBB.PlainValue(cut) == true)) and now.nameText or nil
                end,
                bodyFn = function() return label("FARMS_NOW_ROW_TIP", "Select it in the list.") end,
            })
        end
    end
    now.press = UI.Button(now, { kind = "secondary", height = M.PRESS, font = "small", fit = true,
        key = "FARM_ROUTE_STOP", fallback = "Stop", point = { "RIGHT", now, "RIGHT", 0, 0 },
        onClick = function() V.nowPress() end })
    if now.press ~= nil then
        now.press._hintFn = function()
            local tip = now.model ~= nil and V.PRESS_TIPS[now.model.press] or nil
            return tip and tip() or nil
        end
    end
    function now:SetTextWidth(width)
        if type(width) == "number" then self.width = width end
        V.layNow(self)
    end
    now.model = nil
    V.layNow(now)
    return now
end

function V.splitName(words)
    local at = words:find(W.NAME, 1, true)
    if at == nil then return words, nil, false end
    return words:sub(1, at - 1), words:sub(at + #W.NAME), true
end

V.NOW_PARTS = { "mark", "lead", "name", "tail", "pick", "hover", "press" }

-- When room is short, This session goes first, then the name is cut in its middle, then the clause.
-- Each part keeps the room a wider typeface would take, so none runs into the next.
function V.layNow(now)
    local model, width = now.model, now.width
    local drawn = model ~= nil and type(width) == "number" and width > 1
    if not drawn then
        now.leadText, now.tailText, now.nameText, now.tip, now.nameCut = nil, nil, nil, nil, nil
        now.lead:Refresh()
        now.tail:Refresh()
        now.name:SetUntrusted(nil)
        for _, key in ipairs(V.NOW_PARTS) do setShown(now[key], false) end
        return
    end
    local right = width
    local pressed = model.press ~= nil and now.press ~= nil
    if pressed then
        call(now.press, "SetWords", V.PRESS_WORDS[model.press])
        local ok, pw = call(now.press, "FitWidth")
        pw = ok and BBB.PlainValue(pw) or nil
        if type(pw) == "number" and pw > 0 then call(now.press, "SetWidth", pw) end
        call(now.press, "ClearAllPoints")
        call(now.press, "SetPoint", "RIGHT", now, "RIGHT", 0, 0)
        right = right - (type(pw) == "number" and pw or 0) - M.GAP
    end
    setShown(now.press, pressed)
    local markW = now.mark ~= nil and (M.MARK + M.GAP) or 0
    local room = right - markW
    now.nameText = model.name
    now.name:SetUntrusted(model.name)
    local function wide(region) return math.ceil(textWidth(region)) end
    local function past(w) return UI.FaceRoom(w) end
    local function span(w) return w + past(w) end
    local lw, nw, tw, named = 0, 0, 0, false
    for _, words in ipairs({ model.words, model.short }) do
        if type(words) == "string" then
            local lead, tail
            lead, tail, named = V.splitName(words)
            now.leadText, now.tailText = lead, tail
            now.lead:Refresh()
            now.tail:Refresh()
            lw, tw = wide(now.lead), wide(now.tail)
            nw = named and wide(now.name) or 0
            if span(lw) + span(nw) + span(tw) <= room then break end
        end
    end
    -- The name gives way to `NOW_NAME`, then to its ellipsis (`NOW_LEAST`), and only then the
    -- clause.
    local nameW, tailW = named and nw or 0, tw
    for _, least in ipairs({ M.NOW_NAME, M.NOW_LEAST }) do
        if named and span(lw) + span(nameW) + span(tailW) > room then
            nameW = math.max(math.min(nameW, least), room - span(lw) - span(tailW) - past(nameW))
        end
    end
    if span(lw) + span(nameW) + span(tailW) > room then
        tailW = math.max(1, room - span(lw) - span(nameW) - past(tw))
    end
    now.nameCut = nil
    if named and nameW < nw and callable(UI.MiddleCut) and UI.MiddleCut(now.name, model.name, nameW) ~= nil then
        now.nameCut = true
        nameW = math.min(nameW, wide(now.name))
    end
    now.cut = (named and nameW < nw) or tailW < tw
    now.whole = (model.words or ""):gsub(W.NAME, function() return model.name or "" end)
    local x = math.max(markW, right - span(lw) - span(nameW) - span(tailW))
    if now.mark ~= nil then
        now.mark:SetState(model.state or "ok")
        call(now.mark, "ClearAllPoints")
        call(now.mark, "SetPoint", "LEFT", now, "LEFT", x - markW, 0)
        setShown(now.mark, true)
    end
    local ink = model.warn and "warn" or "text.mid"
    local function at(region, from, w, pad)
        call(region, "ClearAllPoints")
        call(region, "SetPoint", "LEFT", now, "LEFT", from, 0)
        call(region, "SetWidth", math.max(1, math.min(w + pad, right - from)))
        setShown(region, w > 0)
    end
    at(now.lead, x, lw, past(lw))
    at(now.name, x + span(lw), nameW, past(nameW))
    at(now.tail, x + span(lw) + span(nameW), tailW, past(tailW))
    V.ink(now.lead, ink)
    V.ink(now.tail, ink)
    if now.pick ~= nil then
        call(now.pick, "ClearAllPoints")
        call(now.pick, "SetPoint", "TOPLEFT", now, "TOPLEFT", x + span(lw), 0)
        call(now.pick, "SetPoint", "BOTTOMLEFT", now, "BOTTOMLEFT", x + span(lw), 0)
        call(now.pick, "SetWidth", math.max(1, nameW))
    end
    setShown(now.pick, named and nameW > 0)
    now.tip = model.tip
    if now.hover ~= nil then
        call(now.hover, "ClearAllPoints")
        call(now.hover, "SetPoint", "TOPLEFT", now.tail, "TOPLEFT", 0, 0)
        call(now.hover, "SetPoint", "BOTTOMRIGHT", now.tail, "BOTTOMRIGHT", 0, 0)
        setShown(now.hover, tailW > 0 and (model.tip ~= nil or now.cut))
    end
end

-- ── What runs ───────────────────────────────────────────────────────────────

function V.rowName(id)
    if id ~= nil and V.rowNames ~= nil and V.rowNames[id] ~= nil then return V.rowNames[id] end
    local detail = V.memo ~= nil and BBB:FarmsDetail(id, V.memo) or nil
    if detail ~= nil then return (W.name(detail, V.scheduleNames, V.dropSaid())) end
    local kind, num = tostring(id):match("^(%a):(%d+):")
    local map = kind == "d" and ("i:" .. num) or tonumber(num)
    return map and W.zone(V.zoneOf(map)) or nil
end

function V.nowSession(row)
    local vm = V.vm
    if vm == nil or V.memo == nil or vm.prices == "off" or vm.prices == "closed" then return nil end
    local yours = BBB:FarmYours(row, V.memo)
    local words = W.session(yours)
    if words == nil then return nil end
    local stamp = yours.stamp
    return words, W.sessionTip(yours), type(stamp) == "table" and stamp.text ~= nil, yours
end

function W.sessionTip(yours)
    local tip = W.YOURS_TIP.node()
    local oldest = W.oldest(type(yours) == "table" and yours.stamp or nil)
    return oldest and (tip .. "\n" .. oldest) or tip
end

function V.tripRead()
    local state, map, x, y = F.shared("FarmTripState")
    if type(state) ~= "string" or state == "" then return nil end
    return state, map, x, y
end

function V.clock()
    local read, t = F.ask("GetTime")
    return read == "read" and type(t) == "number" and t or nil
end

-- Until Ferryman has reported this trip, a trip elsewhere is the one it held before.
function V.tripsPlace(trip, map, x, y)
    return map == trip.map and type(x) == "number" and type(y) == "number"
        and math.abs(x - trip.x) < 1e-4 and math.abs(y - trip.y) < 1e-4
end

-- Where a farm's trip stands: "leading" while it waits for its frame, while Ferryman holds it
-- under the farms' source and it is not over or may keep it for after what it leads to now, or while
-- it was asked for under SETTLE seconds ago and Ferryman reports no trip of its place over (nothing
-- decided in the frame it was asked for, when Ferryman still holds what it held before); once it is
-- over, "at" while the player stands on the farm's map within NEAR yards of its centre, else "ended";
-- nil once the player has left the farm the trip reached, and for one gone from Ferryman while the
-- page was closed (`unseen`), as one that reached the farm is. A trip seen over is stopped once, so
-- Ferryman forgets it and the same press again is a new trip.
function V.tripPhase(trip)
    if trip.pending then return "leading" end
    if not trip.ended then
        local t = V.clock()
        local fresh = not trip.seen and type(trip.at) == "number" and t ~= nil and t >= trip.at
            and t - trip.at < M.SETTLE
        if fresh and t == trip.at then return "leading" end
        local state, map, x, y = V.tripRead()
        if state == "aside" then return "leading" end
        local ours = state ~= nil and (trip.seen or V.tripsPlace(trip, map, x, y))
        if ours and not BBB:FarmTripOver(state) then
            trip.seen = true
            return "leading"
        end
        if fresh and not ours then return "leading" end
        trip.ended, trip.failed = true, (ours and state == "failed") or nil
        BBB:FarmTripStop()
        trip.arrived = V.atFarm(trip) or nil
        if trip.arrived then return "at" end
        if trip.unseen and not ours then
            V.trip = nil
            return nil
        end
        return "ended"
    end
    -- Passing the farm later is no arrival.
    if not trip.arrived then return "ended" end
    if V.atFarm(trip) then return "at" end
    V.trip = nil
    return nil
end

function V.atFarm(trip)
    local yards = BBB:FarmsPlayerMap() == trip.map and F.shared("FarmPlaceYards", trip.map, trip.x, trip.y) or nil
    return type(yards) == "number" and yards <= M.NEAR
end

function W.ended(failed)
    if failed then return BBB.FormatLabel("FARMS_NOW_FAILED", "Trip failed: %s", W.NAME) end
    return BBB.FormatLabel("FARMS_NOW_ENDED", "Trip ended: %s", W.NAME)
end

-- Nil while nothing runs. Else `words` with the name as `W.NAME`, `short` without This session,
-- `press` ("stop", "directions", "ride" or nil), and `figure` where an auction figure was drawn.
function V.nowModel()
    local refused = V.refused
    -- Where the map took no pin, the farm's place on it stands after the name, which gives way first;
    -- a pin set while the game's map could not open, in a fight above all, is said as set.
    if refused ~= nil and refused.pin == "none" then
        return { kind = "refused", row = refused.id, name = refused.name, state = "warn", warn = true,
            words = BBB.FormatLabel("TRAVEL_PIN_REFUSED", "No map pin here: %s",
                BBB.FormatLabel("FARMS_NAME_COORDS", "%s · %d, %d", W.NAME, refused.x, refused.y)) }
    elseif refused ~= nil and refused.pin == "set" then
        return { kind = "pinned", row = refused.id, name = refused.name, state = "ok",
            words = BBB.FormatLabel("FARMS_NOW_PINNED", "Map pin set: %s", W.NAME) }
    end
    if refused ~= nil and refused.why == "gone" then
        return { kind = "refused", row = refused.id, name = refused.name, state = "warn", warn = true,
            words = BBB.FormatLabel("FARM_ROUTE_GONE", "Route not available: %s", W.NAME) }
    end
    if refused ~= nil then
        local words = BBB.FormatLabel("FARMS_TRIP_REFUSED", "Trip refused: %s", W.NAME)
        local why = refused.why ~= nil and W.WAIT[refused.why] or nil
        if why ~= nil then words = BBB.FormatLabel("FARMS_NOW_WAIT", "%s · %s", W.NAME, why()) end
        return { kind = "refused", row = refused.id, name = refused.name, words = words,
            press = refused.route and "ride" or "directions", state = "warn", warn = true }
    end
    local pending = V.pendingRide
    if pending ~= nil then
        return { kind = "leading", row = pending.id, name = pending.name, press = "stop", state = "ok",
            words = BBB.FormatLabel("FARMS_NOW_LEADING", "Leading you to %s", W.NAME) }
    end
    local map, routeId = BBB:FarmRouteRiding()
    if map ~= nil then
        local row = ("r:%s:%s"):format(tostring(map), tostring(routeId))
        local name = V.riddenName(row)
        local word = BBB:FarmRouteWaiting()
        if word == "trip" then
            return { kind = "leading", row = row, name = name, press = "stop", state = "ok",
                words = BBB.FormatLabel("FARMS_NOW_LEADING", "Leading you to %s", W.NAME) }
        end
        local riding = BBB.FormatLabel("FARM_ROUTE_STRIP_BARE", "Riding %s", W.NAME)
        -- The ride was left far behind and Ferryman takes trips: Ride leads back to the route.
        if (word == "far" or word == "away") and BBB:FarmRouteDirectionsOffered(map, routeId) then
            return { kind = "away", row = row, name = name, press = "ride", state = "info",
                words = riding, short = riding }
        end
        local wait = word ~= nil and W.WAIT[word] or nil
        if wait ~= nil then
            return { kind = "waiting", row = row, name = name, press = "stop",
                state = W.WARN[word] and "warn" or "info", warn = W.WARN[word] == true,
                words = BBB.FormatLabel("FARMS_NOW_WAIT", "%s · %s", riding, wait()) }
        end
        local model = { kind = "riding", row = row, name = name, press = "stop", state = "ok",
            words = riding, short = riding }
        local session, tip, figure, yours = V.nowSession(row)
        if session ~= nil then
            model.words = BBB.FormatLabel("FARMS_NOW_YOURS", "%s · %s", riding, session)
            model.tip, model.figure, model.yours = tip, figure, yours
        end
        return model
    end
    local endedMap, endedId, failed = BBB:FarmRouteEnded()
    if endedMap ~= nil then
        local row = ("r:%s:%s"):format(tostring(endedMap), tostring(endedId))
        return { kind = "ended", row = row, name = V.rowName(row), press = "ride", state = "info",
            words = W.ended(failed) }
    end
    local trip = V.trip
    local phase = trip ~= nil and V.tripPhase(trip) or nil
    if phase == "leading" then
        trip.unseen = nil
        return { kind = "leading", farm = true, row = trip.id, name = trip.name, press = "stop", state = "ok",
            words = BBB.FormatLabel("FARMS_NOW_LEADING", "Leading you to %s", W.NAME) }
    elseif phase == "at" then
        return { kind = "at", farm = true, row = trip.id, name = trip.name, state = "ok",
            words = BBB.FormatLabel("FARMS_NOW_AT", "At %s", W.NAME) }
    elseif phase == "ended" then
        return { kind = "ended", farm = true, row = trip.id, name = trip.name, press = "directions",
            state = "info", words = W.ended(trip.failed) }
    end
    return nil
end

-- Answers whether an auction figure was drawn.
function V.paintNow(container)
    local model = V.nowModel()
    V.now = model
    V.led = model ~= nil and model.farm and (model.kind == "leading" or model.kind == "at") and model.row or nil
    V.nowKey = model and table.concat({ model.kind, model.row, model.words, model.press or "" }, "|") or nil
    local now = container and container.now
    if now ~= nil then
        now.model = model
        V.layNow(now)
    end
    V.armNow()
    return model ~= nil and model.figure == true
end

-- Polled, since neither the trip's end nor the player leaving the farm raises an event here.
function V.armNow()
    local trip = V.trip
    if V.nowArmed or not V.shown or trip == nil or (trip.ended and not trip.arrived) then return end
    V.nowArmed = true
    if F.ask("C_Timer.After", M.TICK, V.nowTick) ~= "read" then V.nowArmed = false end
end

function V.nowTick()
    V.nowArmed = false
    if not pcall(V.nowLook) then V.fail() end
end

function V.nowLook()
    if not V.shown or V.container == nil or V.vm == nil or not V.visible() then return end
    local before = V.nowKey
    local model = V.nowModel()
    local key = model and table.concat({ model.kind, tostring(model.row), model.words or "", model.press or "" }, "|") or nil
    if key ~= before then
        V.refreshDetail()
    else
        V.armNow()
    end
end

-- The Now line's name: its row shown.
function V.showRunning() V.reveal(V.now ~= nil and V.now.row or nil) end

-- Row `id` selected and scrolled to. Where a filter hides it, the kind and the zone go back to all,
-- the item the list is held to is let go, and Fits me goes off where the row does not fit, and the
-- paint shows it.
function V.reveal(id)
    if id == nil then return end
    if V.provider ~= nil and V.provider.ordOf[id] ~= nil then return V.select(id) end
    V.revealRow, V.wantReveal = id, true
    BBB:FarmsSetItem(nil)
    local filters = BBB:FarmsFilters()
    local detail = V.memo ~= nil and BBB:FarmsDetail(id, V.memo) or nil
    if detail ~= nil and detail.fits == false and filters.fits then BBB:FarmsSetFits(false) end
    if filters.kind ~= "all" then BBB:FarmsSetKind("all") end
    if filters.zone ~= nil then BBB:FarmsSetZone(nil) end
end

function V.nowPress()
    local model = V.now
    if model == nil then return end
    if model.press == "stop" then
        V.stop()
    elseif model.press == "directions" then
        V.go(model.row)
    elseif model.press == "ride" then
        V.ride(model.row)
    end
end

function V.stop()
    V.refused, V.pendingRide = nil, nil
    if V.trip ~= nil then
        if not V.trip.ended and not V.trip.pending then BBB:FarmTripStop() end
        V.trip = nil
    end
    if BBB:FarmRouteRiding() ~= nil then BBB:FarmRouteStop() else BBB:FarmRouteForgetEnded() end
    V.afterPress()
end

-- `fn` two frames later, past what another file left for the next one: the client runs two zero-delay
-- timers in no promised order. Answers whether it waits; without a timer it runs in the call.
function V.twoFrames(fn)
    if F.ask("C_Timer.After", 0, function()
        if F.ask("C_Timer.After", 0, fn) ~= "read" then fn() end
    end) == "read" then
        return true
    end
    fn()
    return false
end

-- Ferryman applies the last trip call of a frame alone: where a stop this press made waits for
-- its frame (BBB:FarmTripStopWaits), `fn` asks for the next trip after it, so both stand. Answers
-- whether it waits.
function V.later(fn)
    if callable(BBB.FarmTripStopWaits) and BBB:FarmTripStopWaits() == true then return V.twoFrames(fn) end
    fn()
    return false
end

--- Answers what it stopped: "ride", "trip" or nil.
function BBB:FarmsStop()
    local what = nil
    local trip = V.trip
    if BBB:FarmRouteRiding() ~= nil or V.pendingRide ~= nil then
        what = "ride"
    elseif trip ~= nil and not trip.ended then
        -- A trip Ferryman no longer runs, such as one the player replaced with their own, is not
        -- reported as stopped.
        if trip.pending or BBB:FarmTripStop() == true then what = "trip" end
        trip.ended = true
    end
    V.stop()
    return what
end

-- The window out of the way once a press set the player off: the road is what they look at now.
-- Leaving the page keeps what runs, which the next opening says. A press that waited for its frame
-- closes no page the player has turned to meanwhile.
function V.leave()
    if V.shown then call(V.window, "Hide") end
end

-- The same after a ride of route `size` of `map` began: at once where a trip leads there, else once the
-- follower's first look, a frame on, finds nothing that keeps it from leading. What it finds is said on
-- the page alone, which then stays.
function V.leaveRiding(map, size)
    if BBB:FarmRouteWaiting() == "trip" then return V.leave() end
    V.twoFrames(function()
        local ridingMap, ridingId = BBB:FarmRouteRiding()
        local word = BBB:FarmRouteWaiting()
        if ridingMap == map and ridingId == size and (word == nil or word == "trip") then V.leave() end
    end)
end

function V.detailOf(id)
    if V.detail ~= nil and V.detail.id == id then return V.detail end
    return V.memo ~= nil and BBB:FarmsDetail(id, V.memo) or nil
end

-- Set the player off to farm `id` by the way V.wayOf names, read again from where they now stand.
function V.go(id)
    local detail = V.detailOf(id)
    local way, route = V.wayOf(detail)
    if way == "ride" then return V.ride(route) end
    if way == "pin" then return V.pin(detail) end
    V.directions(id)
end

-- The game's own map pin on farm `detail`, in the place of whichever pin the map holds. Off the
-- player's own map the game's map opens on it, since the game marks a pin over the world only near
-- the player. A pin the map does not take, and one no map could show, leave the page open and say so.
function V.pin(detail)
    V.refused, V.pendingRide = nil, nil
    BBB:FarmRouteForgetEnded()
    local where, name = detail.where, V.rowName(detail.id)
    local taken, seen = F.shared("PinPlace", { name = "", zone = W.zone(detail.name and detail.name.zone),
        uiMapID = where.map, x = where.x / 100, y = where.y / 100 }, true)
    if taken == true and seen == true then return V.leave() end
    V.refused = { id = detail.id, name = name, x = where.x, y = where.y, pin = taken == true and "set" or "none" }
    V.afterPress()
end

-- Directions to farm `id`: read again from where the player now stands, then the trip to its
-- centre under its name; a ride stops first, as one thing runs at a time, and so does a trip of
-- the farms' that Ferryman still holds over, which the same trip asked again would be taken
-- for. A trip Ferryman takes closes the window, and is the page's to say until it ends; one it
-- refuses is said in its place.
function V.directions(id)
    V.refused, V.pendingRide = nil, nil
    BBB:FarmRouteForgetEnded()
    local detail = V.detailOf(id)
    if detail == nil or V.wayOf(detail) ~= "directions" then return V.afterPress() end
    if BBB:FarmRouteRiding() ~= nil then BBB:FarmRouteStop() end
    local state = V.tripRead()
    if state ~= nil and BBB:FarmTripOver(state) then BBB:FarmTripStop() end
    local where, name = detail.where, V.rowName(id)
    local prev = V.trip
    local replaces = prev ~= nil and not prev.ended and not prev.pending
    local trip = { id = id, map = where.map, x = where.x / 100, y = where.y / 100, name = name, pending = true }
    V.trip = trip
    local waits = V.later(function()
        if V.trip ~= trip then return end
        trip.pending = nil
        local taken = BBB:FarmTripTo(trip.map, trip.x, trip.y, name)
        if taken == true then
            trip.at = V.clock()
            return V.leave()
        else
            V.trip = nil
            if taken == false then
                V.refused = { id = id, name = name }
                -- The trip this one would have replaced stops with the refusal: nothing runs.
                if replaces then BBB:FarmTripStop() end
            end
        end
        V.afterPress()
    end)
    if waits then V.afterPress() end
end

-- Ride route row `id`, or Stop it where it is ridden, or, ridden and left far where Ferryman
-- takes trips, hand Ferryman a trip back to it. Far from it where Ferryman takes trips,
-- the press hands Ferryman the trip there and the ride follows on arrival; a farm's trip stops
-- first, and so does another route ridden whose own trip leads, and where a stop waits for its
-- frame the ride starts the frame after. A ride that leads closes the window (V.leaveRiding). What
-- the game or Ferryman refuses is said in the Now line, and a refused switch leaves the route ridden
-- as it was.
function V.ride(id)
    local map, size = tostring(id):match("^r:(%d+):(%a+)$")
    map = tonumber(map)
    if map == nil then return end
    V.refused, V.pendingRide = nil, nil
    if V.trip ~= nil then
        if not V.trip.ended and not V.trip.pending then BBB:FarmTripStop() end
        V.trip = nil
    end
    local ridingMap, ridingId = BBB:FarmRouteRiding()
    if ridingMap == map and ridingId == size then
        if not BBB:FarmRouteDirectionsOffered(map, size) then
            BBB:FarmRouteStop()
            return V.afterPress()
        end
    elseif ridingMap ~= nil and BBB:FarmRouteWaiting() == "trip" then
        BBB:FarmRouteStop()
    end
    local name = V.rowName(id)
    local pending = { id = id, name = name }
    V.pendingRide = pending
    local waits = V.later(function()
        if V.pendingRide ~= pending then return end
        V.pendingRide = nil
        local ok, why
        if BBB:FarmRouteDirectionsOffered(map, size) then
            local taken
            taken, why = BBB:FarmRouteDirectionsTo(map, size, name)
            ok = taken ~= false
        else
            ok, why = BBB:FarmRouteRide(map, size)
        end
        if ok then return V.leaveRiding(map, size) end
        V.refused = { id = id, name = name, route = true, why = why ~= "trip" and why or nil }
        V.afterPress()
    end)
    if waits then V.afterPress() end
end

function V.afterPress()
    V.refreshDetail()
end

-- ── Build ───────────────────────────────────────────────────────────────────

function V.build(container, win)
    V.container, V.window = container, win
    if not (callable(UI.Stack) and callable(UI.SectionHeader) and callable(UI.List)) then return true end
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
    container.header = header
    stack:Add(header, { measure = true })
    container.now = V.buildNow(header)
    if container.now ~= nil and callable(header.Mount) then header:Mount("status", container.now) end
    container.stamp = V.buildStamp(host)
    if container.stamp ~= nil then stack:Add(container.stamp, { measure = true }) end
    container.bar = V.buildBar(host)
    if container.bar ~= nil then stack:Add(container.bar, { measure = true }) end
    container.withheld = V.buildWithheld(host)
    if container.withheld ~= nil then stack:Add(container.withheld, { measure = true }) end
    container.list = UI.List(host, { sectionId = SECTION_ID, emptyState = V.EMPTY, stateFill = true,
        selectionMode = "single", itemHover = false, onSelectionChanged = V.pick,
        keepsPick = function() return true end })
    local laid = container.list ~= nil and container.list.SetListSize or nil
    if callable(laid) then
        -- The list lays its columns for a new width on the frame after it, and the names follow them.
        function container.list:SetListSize(...)
            local done = laid(self, ...)
            V.renamed()
            return done
        end
    end
    V.listSpec = { height = M.HEADER + M.LEAST * M.ROW }
    if container.list ~= nil then stack:Add(container.list, V.listSpec) end
    V.probe = UI.Label(host, { hideOnRefusal = false })
    call(V.probe, "Hide")
    V.probeSmall = UI.Label(host, { font = "small", hideOnRefusal = false })
    call(V.probeSmall, "Hide")
    container.pane = V.buildPane(host, container)
    if container.pane ~= nil then stack:Add(container.pane, { fill = true, min = 2 * M.PAD + M.BAND }) end
    V.provider = V.makeProvider()
    V.itemProvider = V.makeItemProvider(function() return container.body and container.body.items end)
    V.rareProvider = V.makeRareProvider()
    -- The interface was hidden and shown with the section open: paint what changed before the frame
    -- draws.
    call(container, "HookScript", "OnShow", function()
        if V.dirty and V.shown and not pcall(V.refresh) then V.fail() end
    end)
    call(container, "HookScript", "OnSizeChanged", function() if not pcall(V.relayout) then V.fail() end end)
    return true
end

-- The height of everything over the list, gaps included.
function V.aboveList()
    local container = V.container
    local above = 0
    local ok, width = call(container, "GetWidth")
    width = ok and BBB.PlainValue(width) or nil
    for _, key in ipairs({ "header", "stamp", "bar", "withheld" }) do
        local child = container[key]
        local okShown, isShown = call(child, "IsShown")
        local shown = child ~= nil and (not okShown or BBB.PlainValue(isShown) ~= false)
        local h = 0
        if shown and child == container.bar and type(width) == "number" then
            -- A resize lays the list before the stack tells the bar its new width.
            h = child:Lay(width)
        elseif shown and callable(child.ContentHeight) then
            local fine, value = pcall(child.ContentHeight, child)
            value = fine and BBB.PlainValue(value) or nil
            h = type(value) == "number" and value or 0
        end
        if h > 0 then above = above + h + M.GAP end
    end
    return above + M.GAP
end

-- The list keeps its height however few rows it holds, so the pane never moves. With no row, the
-- list's own state fills the page.
function V.layList(ranked)
    local spec, container = V.listSpec, V.container
    if spec == nil then return end
    local ok, h = call(container, "GetHeight")
    h = ok and BBB.PlainValue(h) or nil
    local above = V.aboveList()
    if not ranked and type(h) == "number" then
        spec.height = math.max(M.HEADER + M.LEAST * M.ROW, floor(h - above))
        return
    end
    local rows
    if type(h) == "number" and h >= M.TALL then
        rows = floor((h - above - M.PANE - M.HEADER) / M.ROW)
    else
        local bar = container.bar
        rows = M.SHORT - math.max(0, (bar ~= nil and bar.lines or 1) - 1)
    end
    spec.height = M.HEADER + math.max(M.LEAST, rows) * M.ROW
end

-- ── Paint ───────────────────────────────────────────────────────────────────

function V.stampTipText(vm)
    local header, lines = vm.header or {}, {}
    local routes = header.loops or 0
    local farms = (header.shown or 0) - routes
    local counts = {}
    if farms > 0 then
        counts[#counts + 1] = farms == 1 and label("FARMS_STAMP_ONE", "1 farm")
            or BBB.FormatLabel("FARMS_STAMP_COUNT", "%d farms", farms)
    end
    if routes > 0 then
        counts[#counts + 1] = routes == 1 and label("FARMS_STAMP_ONE_ROUTE", "1 route")
            or BBB.FormatLabel("FARMS_STAMP_ROUTES", "%d routes", routes)
    end
    if #counts == 2 then
        lines[#lines + 1] = BBB.FormatLabel("FARMS_STAMP_BOTH", "%s, %s", counts[1], counts[2])
    elseif #counts == 1 then
        lines[#lines + 1] = counts[1]
    end
    if type(header.to) == "string" then
        lines[#lines + 1] = BBB.FormatLabel("FARMS_STAMP_TABLE", "Measured to %s", W.shortDate(header.to))
    end
    -- The realm as the game spells it for a player, never the key the prices are filed under.
    if vm.auction == true and type(header.display) == "string" and type(header.faction) == "string" then
        local faction = header.faction == "Horde" and label("FARMS_FACTION_HORDE", "Horde")
            or label("FARMS_FACTION_ALLIANCE", "Alliance")
        lines[#lines + 1] = BBB.FormatLabel("FARMS_STAMP_FOR", "Prices for %s, %s", header.display, faction)
    end
    return #lines > 0 and table.concat(lines, "\n") or nil
end

-- Reads the date as a UTC day; answers it as written where it cannot be formatted.
function W.shortDate(text)
    local y, m, d = tostring(text):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if y == nil or m == nil or d == nil or not callable(UI.ShortDate) then return text end
    if m <= 2 then y = y - 1 end
    local era = floor(y / 400)
    local yoe = y - era * 400
    local doy = floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
    local days = era * 146097 + yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy - 719468
    local ok, words = pcall(UI.ShortDate, days * 86400 + 43200, "!")
    words = ok and BBB.PlainValue(words) or nil
    return type(words) == "string" and words ~= "" and words or text
end

function V.clear()
    -- First, so that a raise while clearing cannot leave a rank running or a pane owed.
    V.job, V.paneOwed = nil, nil
    pcall(BBB.FarmsPainted, BBB, nil)
    local container = V.container
    if container == nil then return end
    if V.provider ~= nil then
        V.fill(V.provider, nil)
        call(container.list, "SetProvider", V.provider)
    end
    V.paintPane(container, nil)
    V.layPane()
    V.detail = nil
    if container.stamp ~= nil then container.stamp:Say(nil) end
    if container.now ~= nil then
        container.now.model = nil
        V.layNow(container.now)
    end
    V.now, V.led = nil, nil
    V.stampText, V.stampTip = nil, nil
    V.vm, V.memo, V.loading, V.detailMemo, V.paneHeld, V.paneDrew = nil, nil, nil, nil, nil, nil
end

function W.hero(copper)
    local shown = W.rounded(copper)
    if shown == nil then return nil end
    local text = F.shared("FormatMoneyIcons", shown)
    if type(text) ~= "string" or text == "" then return nil end
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", "")
    if callable(UI.CompactMoney) and callable(UI.CoinSize) then
        text = UI.CompactMoney(text, UI.CoinSize(M.HERO_COIN), true) or text
    end
    return BBB.FormatLabel("FARMS_ABOUT", "About %s", text)
end

function W.where(where)
    where = where or {}
    if where.x ~= nil and where.y ~= nil then
        return BBB.FormatLabel("FARMS_WHERE", "Around %d, %d", where.x, where.y)
    end
    return nil
end

-- Whether the player stands in the zone of gathering farm `detail`, whose middle holds nothing.
function V.inZone(detail)
    return (detail.kind == "m" or detail.kind == "h") and detail.where ~= nil
        and BBB:FarmsPlayerMap() == detail.where.map
end

-- How far the farm lies: its yards, or that it is on another continent. Where the player's place is
-- not read, and in the zone of a gathering farm, its centre. The second answer says whether it is that.
function V.placeWords(detail)
    local where = detail.where
    if where == nil or where.x == nil or where.y == nil then return nil, false end
    if not V.inZone(detail) then
        local yards, far = F.shared("FarmPlaceYards", where.map, where.x / 100, where.y / 100)
        if type(yards) == "number" and yards == yards and yards >= 0 and yards < 1e6 then
            return BBB.FormatLabel("TRAVEL_YARDS", "%s yd", BBB.GroupDigits(("%.0f"):format(yards))), false
        end
        if far == "far" then return label("FARMS_PLACE_FAR", "On another continent"), false end
    end
    return W.where(where), true
end

-- A kill area's level band in words, nil for any other farm.
function W.levels(detail)
    local band = detail.kind == "k" and type(detail.fit) == "table" and W.band(detail.fit.min, detail.fit.max) or nil
    return band and BBB.FormatLabel("FARMS_LEVELS", "Levels %s", band) or nil
end

-- The line under the farm's name, answered whole and kept in its forms, the fullest first: a kill
-- area's creatures past the one its name says, one fewer each time, then its level band where the name
-- says none or it does not fit this character; and with each how far it lies, last of all alone. A
-- dungeon's is the level it needs. With `onArrive` a creature's name not held yet is asked for.
function V.factsOf(detail, onArrive)
    local forms, place = {}, nil
    local function add(what, levels)
        local text = (what and place) and BBB.FormatLabel("FARMS_FACTS", "%s · %s", what, place) or what or place
        if text ~= nil then forms[#forms + 1] = { text = text, levels = levels } end
    end
    V.factsForms = forms
    if detail.kind == "d" then place = W.needs(detail) else place, V.placeCentre = V.placeWords(detail) end
    if place == "" then place = nil end
    if detail.kind == "k" then
        local names, said = {}, {}
        if V.titleCreature ~= nil then said[V.titleCreature] = true end
        for i, each in ipairs(detail.creatures or {}) do
            local name = i <= M.ASKED and W.creature(each.id, onArrive) or nil
            if name ~= nil and not said[name] and #names < M.MORE then
                names[#names + 1], said[name] = name, true
            end
        end
        for n = #names, 1, -1 do add(table.concat(names, ", ", 1, n)) end
        local levels = (V.titleCreature == nil or detail.fits == false) and W.levels(detail) or nil
        if levels ~= nil then add(levels, true) end
    end
    add(nil)
    return forms[1] and forms[1].text or nil
end

-- That line drawn `step` forms shorter; answers false, with nothing drawn, past the shortest.
function V.sayFacts(step)
    local form = V.factsForms ~= nil and V.factsForms[step + 1] or nil
    if form == nil then return false end
    V.levelsSaid = form.levels == true
    V.container.detail.facts:SetUntrusted(form.text)
    return true
end

-- The shown kill area's creatures as its hover lists them, each with its share of the kills; empty
-- where the client has named none. The ones past the first few are asked for here, as the pointer comes.
function V.shares()
    local lines = {}
    for _, each in ipairs(V.headDetail ~= nil and V.headDetail.creatures or {}) do
        local name = W.creature(each.id, V.scheduleNames)
        if name ~= nil then
            lines[#lines + 1] = BBB.FormatLabel("FARMS_NAME", "%s · %s", name,
                BBB.FormatLabel("MARKET_PERCENT", "%d%%", each.pct))
        end
    end
    return lines
end

-- The hover's lines: those creatures, what the line leaves out of the level band and the place on the
-- map, and why the line wears the caution ink.
function V.factsBody()
    local lines, detail = V.shares(), V.headDetail
    if detail ~= nil then
        local levels = not V.levelsSaid and W.levels(detail) or nil
        local place = not V.placeCentre and W.where(detail.where) or nil
        lines[#lines + 1] = (levels and place) and BBB.FormatLabel("FARMS_FACTS", "%s · %s", levels, place)
            or levels or place
    end
    if V.factsTip ~= nil then lines[#lines + 1] = V.factsTip end
    return #lines > 0 and table.concat(lines, "\n") or nil
end

function V.clearHead(band)
    V.titleText, V.heroText, V.factsText, V.factsTip, V.lowered = nil, nil, nil, nil, nil
    V.heroMark, V.unpricedTip, V.heroDungeon, V.heroMethod, V.boundTip = nil, nil, nil, nil, nil
    V.titleCreature, V.heroStamp, V.headDetail, V.placeCentre, V.levelsSaid = nil, nil, nil, nil, nil
    V.factsForms = nil
    if band == nil then return end
    band.title:SetUntrusted(nil)
    band.facts:SetUntrusted(nil)
    for _, region in ipairs({ band.hero, band.unit, band.mark, band.age }) do region:Refresh() end
    setShown(band.go, false)
    setShown(band.heroHover, false)
end

-- The selected farm's band: its name, its figure and its press; under them its creatures or level
-- band and how far it lies, in the caution ink where it does not fit or its creatures are above
-- the character, the reasons on hover.
function V.paintHead(band, detail)
    setShown(band, detail ~= nil)
    if detail == nil then
        V.clearHead(band)
        return
    end
    local named = {}
    for k, v in pairs(detail) do named[k] = v end
    named.name = { zone = detail.name and detail.name.zone, lead = detail.name and detail.name.lead }
    local listed = (detail.kind == "m" or detail.kind == "h" or detail.kind == "d") and V.rowNames
        and V.rowNames[detail.id] or nil
    V.headDetail = detail
    V.titleText, V.titleCreature = listed, nil
    if listed == nil then V.titleText, V.titleCreature = W.name(named, V.scheduleNames, V.dropSaid()) end
    band.title:SetUntrusted(V.titleText)
    local figures = detail.prices ~= "off" and detail.prices ~= "closed"
    V.heroDungeon = detail.kind == "d"
    V.heroMethod = V.heroDungeon and detail.method or nil
    V.heroText = figures and W.hero(detail.copper) or nil
    V.boundTip = figures and W.boundTip(detail) or nil
    V.lowered = figures and (detail.adjPct or 100) <= M.LOWERED and W.LOWERED(100 - detail.adjPct) or nil
    V.unpricedTip = figures and detail.unpriced and W.UNPRICED_TIP() or nil
    V.heroMark = figures and W.markOf(detail) or nil
    V.heroStamp = figures and detail.stamp or nil
    V.factsText = V.factsOf(detail, V.scheduleNames)
    local unfit = detail.fits == false and W.UNFIT[detail.reason] or nil
    local notes = {}
    if unfit then notes[#notes + 1] = unfit() end
    if V.heroDungeon then notes[#notes + 1] = W.dungeonTip(detail.method) end
    if detail.elite and not (unfit and detail.reason == "elite") then notes[#notes + 1] = W.ELITE_TIP() end
    local over = type(detail.fit) == "table" and detail.fit.over == true
    if over then notes[#notes + 1] = W.DANGER_TIP() end
    V.factsTip = #notes > 0 and table.concat(notes, "\n") or nil
    V.factsWarn = (unfit ~= nil and (detail.kind == "k" or V.heroDungeon)) or over
    V.layTrip(V.container.detail, detail)
end

-- What the farm's one press does, nil for none. "ride" and the row of the route it rides: a mining
-- farm whose zone has routes, the first of them (V.loopsOf), since the middle of a zone holds
-- nothing to mine. Else to the farm's centre: "directions", a trip, where Ferryman takes one, and
-- "pin", the game's own map pin, where none does. None there for a farm with no centre, for one the
-- player stands at (on its map within NEAR yards of its centre), and for a gathering farm in whose
-- zone they stand.
function V.wayOf(detail)
    if type(detail) ~= "table" or detail.kind == "d" then return nil end
    local route = detail.kind == "m" and V.loopsOf(detail.map)[1] or nil
    if route ~= nil then return "ride", route.id end
    local where = detail.where
    if where == nil or where.x == nil or where.y == nil or V.inZone(detail) then return nil end
    if BBB:FarmsPlayerMap() == where.map then
        local yards = F.shared("FarmPlaceYards", where.map, where.x / 100, where.y / 100)
        if type(yards) == "number" and yards <= M.NEAR then return nil end
    end
    if callable(BBB.FarmTripOffered) and BBB:FarmTripOffered() then return "directions" end
    return F.shared("PinOffered") == true and "pin" or nil
end

-- Whether row `id` runs with Stop, read from what runs and never from the Now line's words:
-- its farm's trip leads or waits for its frame, its route is about to ride, or it is ridden and
-- not left far where a trip back to it is offered. A mining farm runs with any route of its zone,
-- since its press rides one.
function V.running(id)
    if id == nil then return false end
    local trip = V.trip
    if trip ~= nil and trip.id == id and not trip.ended then return true end
    local mined = type(id) == "string" and id:match("^m:(%d+):") or nil
    local function of(route) return route == id or (mined ~= nil and route:match("^r:(%d+):") == mined) end
    if V.pendingRide ~= nil then return of(V.pendingRide.id) end
    local map, size = BBB:FarmRouteRiding()
    if map == nil or not of(("r:%s:%s"):format(tostring(map), tostring(size))) then return false end
    local word = BBB:FarmRouteWaiting()
    return not ((word == "far" or word == "away") and BBB:FarmRouteDirectionsOffered(map, size))
end

-- The press at Row A's right end: Stop while the farm is led to or ridden, else what V.wayOf
-- answers, and none where it answers nothing.
function V.layTrip(band, detail)
    if band == nil then return end
    if band.go ~= nil then
        local does = V.running(detail.id) and "stop" or V.wayOf(detail)
        band.goTip = does ~= nil and V.PRESS_TIPS[does] or nil
        if does ~= nil then
            call(band.go, "SetWords", V.PRESS_WORDS[does])
            local ok, w = call(band.go, "FitWidth")
            w = ok and BBB.PlainValue(w) or nil
            if type(w) == "number" and w > 0 then call(band.go, "SetWidth", w) end
        end
        setShown(band.go, does ~= nil)
    end
    band.facts:SetUntrusted(V.factsText)
    for _, region in ipairs({ band.hero, band.unit, band.mark, band.age }) do region:Refresh() end
    V.ink(band.facts, V.factsWarn and "warn" or "text.mid")
    V.layHead(band)
end

-- The selected row's band as time and the player move on: its figure's age where that changed
-- (`dated`), and how far a farm lies and what its press does.
function V.sayHead(container, dated)
    local detail = V.detail
    if detail.kind == "r" then
        if dated and container.card ~= nil then container.card:Paint(V.loopOf(detail), V.running(detail.id)) end
        return
    end
    local facts = V.factsOf(detail)
    if not dated and facts == V.factsText then return end
    V.factsText = facts
    V.layTrip(container.detail, detail)
    V.paneHeld = V.paneKey(V.memo, detail.id)
end

-- The farm band's press: Stop what it leads to, or the way there.
function V.headPress()
    local detail = V.detail
    if detail == nil then return end
    if V.running(detail.id) then V.stop() else V.go(detail.id) end
end

function V.loopOf(detail)
    local figures = detail.prices ~= "off" and detail.prices ~= "closed"
    local tip = W.KIND_TIP.route()
    local measured = W.measured(detail)
    if measured ~= nil and (figures or detail.measured == false) then tip = tip .. "\n" .. measured end
    local oldest = figures and W.oldest(detail.hover) or nil
    if oldest then tip = tip .. "\n" .. oldest end
    return { map = detail.map, id = detail.route,
        name = V.rowNames and V.rowNames[detail.id] or (W.name(detail, V.scheduleNames, V.dropSaid())),
        lap = detail.lap, spots = detail.spots, copper = figures and detail.copper or nil,
        age = figures and W.aged(detail.stamp) or nil, where = W.where(detail.where), tip = tip }
end

-- Answers whether it drew an auction figure that the list does not carry.
function V.paintPane(container, detail)
    local loop = detail ~= nil and detail.kind == "r"
    V.paintHead(container.detail, (detail ~= nil and not loop) and detail or nil)
    local drew = false
    if container.card ~= nil then
        drew = container.card:Paint(loop and V.loopOf(detail) or nil, loop and V.running(detail.id)) == true
    end
    V.paintKpi(container.kpi, detail)
    if V.sessionDrew(container, detail) then drew = true end
    local body = container.body
    if body ~= nil then
        local figures = detail ~= nil and detail.prices ~= "off" and detail.prices ~= "closed"
        body.counts.items = V.fillItems(V.itemProvider, detail)
        if body.items ~= nil then body.items:SetProvider(V.itemProvider) end
        for _, id in ipairs(V.itemProvider.index) do
            if V.itemProvider.full[id] and not V.itemProvider.names[id] and V.itemProvider.each[id] then drew = true end
            if V.itemProvider.auction[id] then drew = true end
        end
        body.counts.rare = V.fillRare(V.rareProvider, (detail ~= nil and not loop) and detail or nil, figures)
        if body.rare ~= nil then body.rare:SetProvider(V.rareProvider) end
        body.counts.routes = V.paintRoutes(body.routes,
            (detail ~= nil and detail.kind == "m") and V.loopsOf(detail.map) or {},
            detail and detail.name and detail.name.zone)
    end
    setShown(container.pane, detail ~= nil)
    return drew
end

function V.sessionDrew(container, detail)
    local yours = detail ~= nil and detail.yours or nil
    return container.kpi ~= nil and container.kpi.sessionShown == true and type(yours) == "table"
        and type(yours.stamp) == "table" and yours.stamp.text ~= nil
end

function V.riddenName(rowId)
    if rowId ~= nil and V.rowNames ~= nil and V.rowNames[rowId] ~= nil then return V.rowNames[rowId] end
    local map, id = BBB:FarmRouteRiding()
    if map == nil then return nil end
    local detail = V.memo ~= nil and BBB:FarmsDetail(("r:%s:%s"):format(tostring(map), tostring(id)), V.memo) or nil
    if detail ~= nil then return (W.name(detail, V.scheduleNames, V.dropSaid())) end
    return W.zone(V.zoneOf(map))
end

-- What the pane shows rests on: its row and the name the list gives it, its paint's memo and that
-- memo's state, the item the list is held to, what runs on the row or its press does, and a mining
-- farm's routes; a paint where none moved leaves the pane as it stands.
function V.paneKey(memo, id)
    local detail = V.detail ~= nil and V.detail.id == id and V.detail or nil
    local parts = { tostring(id), tostring(memo and memo.broken), tostring(V.riddenId), tostring(V.led),
        tostring(id ~= nil and V.running(id)), tostring(id ~= nil and V.rowNames[id]),
        tostring((V.wayOf(detail))), tostring(V.vm ~= nil and V.vm.item) }
    local map = type(id) == "string" and tonumber(id:match("^m:(%d+):")) or nil
    if map ~= nil then
        for _, row in ipairs(V.loopsOf(map)) do parts[#parts + 1] = row.id end
    end
    return table.concat(parts, "|")
end

-- Answers whether an auction figure is drawn.
function V.paint(memo, vm)
    V.paintList(memo, vm)
    return V.paintPaneOf(memo)
end

function V.paintList(memo, vm)
    local container = V.container
    vm = vm or BBB:FarmsViewModel(memo)
    if type(vm) ~= "table" or vm.state == "error" then error("the farm list could not be ranked", 0) end
    V.loading = nil
    V.vm, V.memo = vm, memo
    BBB:FarmsPainted(memo)
    V.filters = BBB:FarmsFilters(vm.dungeons)
    V.paintBar(container.bar, V.filters, vm)
    V.sayStamp(vm)
    V.paintWithheld(container.withheld)
    local provider, list = V.provider, container.list
    V.fill(provider, vm)
    V.riddenId = V.riddenRow(provider)
    if vm.state ~= "ranked" then V.emptyTitle, V.emptyBecause = V.emptyWords(vm.state) end
    V.EMPTY.action = V.EMPTY_ACTIONS[vm.state]
    V.nowDrew = V.paintNow(container)
    V.listHeight = V.listSpec and V.listSpec.height
    V.layList(vm.state == "ranked")
    list:SetProvider(provider)
    if V.revealRow ~= nil and provider.ordOf[V.revealRow] ~= nil then
        V.selected, V.revealRow, V.wantReveal = V.revealRow, nil, true
        V.paneTop()
    end
    V.choose(vm, provider)
    if V.atTop then
        V.atTop = nil
        if callable(list.ScrollTo) then pcall(list.ScrollTo, list, 1) end
    end
    local reveal = V.wantReveal == true
    V.wantReveal = nil
    if reveal then V.paneTop() end
    V.mirror(list, provider, reveal)
end

function V.paintPaneOf(memo)
    local container, vm, selected = V.container, V.vm, V.selected
    local key = V.paneKey(memo, selected)
    if V.detail ~= nil and rawequal(V.detailMemo, memo) and V.paneHeld == key then
        -- A filter's paint of the row already shown: with the list's height unmoved, nothing is
        -- laid again.
        if V.listHeight == (V.listSpec and V.listSpec.height) then
            return vm.auction == true or V.paneDrew == true or V.nowDrew == true
        end
    else
        local detail = selected and BBB:FarmsDetail(selected, memo) or nil
        V.detail, V.detailMemo = detail, memo
        V.paneDrew = V.paintPane(container, detail)
        V.paneHeld = V.paneKey(memo, selected)
    end
    V.layOut()
    return vm.auction == true or V.paneDrew == true or V.nowDrew == true
end

-- While auction figures show, the end of their price window repaints the page at once and their
-- ages tick.
function V.armRetraction(drew)
    local owner = V.container
    if owner == nil then return end
    V.dated = drew == true
    if drew then BBB:FarmsFiguresShown() end
    if drew and callable(UI.ArmPriceRetraction) then
        pcall(UI.ArmPriceRetraction, owner, V.retract, true)
        V.armAges()
    elseif callable(UI.StandDownPriceRetraction) then
        pcall(UI.StandDownPriceRetraction, owner)
    end
end

function V.retract() return V.refresh(true) end

-- ── The age tick ────────────────────────────────────────────────────────────

-- While a dated figure shows, every AGES seconds the stamp line's hover, the selected row's own age
-- and its breakdown's, and This session's words are said again as the clock reads them
-- (BBB:FarmsReword), from the figures the last paint read, and how far the farm lies from where
-- the player now stands: nothing is ranked or rebuilt, and no price is read.
function V.armAges()
    if V.agesArmed or not V.shown or not V.dated then return end
    V.agesArmed = true
    if F.ask("C_Timer.After", M.AGES, V.agesTick) ~= "read" then V.agesArmed = false end
end

function V.agesTick()
    V.agesArmed = false
    if not pcall(V.agesLook) then V.fail() end
end

function V.agesLook()
    local container, vm = V.container, V.vm
    if not V.shown or container == nil or vm == nil or V.memo == nil or not V.visible() then return end
    -- The price switch going off takes every figure back at once.
    if BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= true then return V.refresh(true) end
    local said, shown, dated = false, false, false
    if V.job == nil then said, shown, dated = BBB:FarmsReword(vm, V.detail) end
    if said then V.sayStamp(vm) end
    if V.detail ~= nil then V.sayHead(container, dated) end
    local body = container.body
    if shown and V.detail ~= nil and body ~= nil then
        body.counts.items = V.fillItems(V.itemProvider, V.detail)
        if body.items ~= nil then body.items:SetProvider(V.itemProvider) end
    end
    local now = V.now
    if V.job == nil and now ~= nil and type(now.yours) == "table" then
        BBB:FarmsReword(nil, { yours = now.yours })
        now.tip = W.sessionTip(now.yours)
        if container.now ~= nil and container.now.model == now then container.now.tip = now.tip end
    end
    V.armAges()
end

function V.fail()
    pcall(V.clear)
    V.armRetraction(false)
    V.errored = true
    local win = V.window
    if win ~= nil and callable(win.SetSectionState) then pcall(win.SetSectionState, win, SECTION_ID, "error") end
end

-- Off screen, it marks the page to be painted when shown.
function V.visible()
    local ok, visible = call(V.container, "IsVisible")
    if ok and BBB.PlainValue(visible) == true then return true end
    V.dirty = true
    return false
end

-- The switched-off page, with the press that turns Farms on again.
V.OFF = {
    titleResolver = function() return "" end,
    becauseResolver = function() return label("FARMS_SWITCHED_OFF", "Farms are off.") end,
    action = { captionResolver = function() return label("FARMS_TURN_ON", "Turn on") end,
        onClick = function() BBB:FarmsSetOn(true) end },
}

-- Taken down by the farm off list or on Hardcore: the same state with no press to turn it on.
V.WITHHELD = { titleResolver = V.OFF.titleResolver, becauseResolver = V.OFF.becauseResolver }

-- Whether the page is off, and whether by the farm off list or Hardcore.
function V.isOff()
    local withheld = BBB:FarmsWithheld() or not BBB:FarmsOffered()
    return BBB:FarmsOn() == false or withheld, withheld
end

-- Three states are kept apart, so that a move between "off" and "withheld" redraws the page.
-- Answers whether it is off.
function V.offState()
    local off, withheld = V.isOff()
    local state = withheld and "withheld" or (off and "off") or "on"
    if state == (V.off or "on") then return off end
    V.off = state
    local win = V.window
    if off then
        pcall(V.clear)
        V.armRetraction(false)
        if win ~= nil and callable(win.SetSectionState) then
            pcall(win.SetSectionState, win, SECTION_ID, "empty", withheld and V.WITHHELD or V.OFF)
        end
    elseif win ~= nil and callable(win.ClearSectionState) then
        pcall(win.ClearSectionState, win, SECTION_ID)
    end
    return off
end

--- The rank runs in turns a frame apart while the last paint stays up. `now`, for a price window's
--- end, runs every turn at once so no figure outlives its source.
function V.refresh(now)
    V.armed = false
    local container = V.container
    if container == nil then return false end
    if V.offState() then
        V.job = nil
        return true
    end
    if V.errored then
        V.errored = false
        local win = V.window
        if win ~= nil and callable(win.ClearSectionState) then pcall(win.ClearSectionState, win, SECTION_ID) end
    end
    if not V.visible() then return false end
    V.dirty = false
    local ok, job = pcall(function()
        local memo = BBB:FarmsPaintMemo()
        return type(memo) == "table" and BBB:FarmsJob(memo) or nil
    end)
    if not ok or type(job) ~= "table" then
        V.job = nil
        V.fail()
        return false
    end
    V.job = job
    local done, answer = pcall(now == true and V.finish or V.turn, now == true and job or true)
    if not done then
        V.job = nil
        V.fail()
        return false
    end
    return answer
end

function V.turn(first)
    local job = V.job
    if job == nil or not V.visible() then return false end
    local ok, state, vm = pcall(BBB.FarmsJobTurn, BBB, job)
    if not ok or state == "error" then
        V.job = nil
        V.fail()
        return false
    end
    -- Prices that closed, or that may no longer be read, take every figure back in this frame,
    -- whether the rank is done or not.
    if V.lapsed(job) then return V.finish(job) end
    if state == "done" then
        if first == true then
            V.job = nil
            return V.paintWith(job.memo, vm)
        end
        -- A rank of several turns paints the list and the pane in frames of their own.
        if not job.painting then
            job.painting = true
        elseif not job.listed then
            job.listed = true
            if not pcall(V.paintList, job.memo, vm) then
                V.job = nil
                V.fail()
                return false
            end
            -- The new list never stands beside the last rank's pane: the pane is empty for this
            -- frame.
            V.detail, V.detailMemo, V.paneHeld = nil, nil, nil
            V.paintPane(V.container, nil)
            V.layMoved()
        else
            V.job = nil
            return V.paneWith(job.memo)
        end
        return V.armTurn()
    end
    if V.vm == nil then V.reading() end
    return V.armTurn()
end

function V.armTurn()
    if V.turnArmed then return true end
    V.turnArmed, V.turnFor = true, V.job
    if F.ask("C_Timer.After", 0, V.turnTick) ~= "read" then
        V.turnArmed, V.turnFor = false, nil
        return V.finish(V.job)
    end
    return true
end

-- Skips where a whole repaint is on its way, and waits a frame where a newer rank already took its
-- first turn in this one.
function V.turnTick()
    local job = V.turnFor
    V.turnArmed, V.turnFor = false, nil
    if V.armed then return end
    if job ~= V.job then
        if V.job ~= nil then V.armTurn() end
        return
    end
    if not pcall(V.turn) then
        V.job = nil
        V.fail()
    end
end

function V.finish(job)
    if job == nil then return false end
    while true do
        local ok, state, vm = pcall(BBB.FarmsJobTurn, BBB, job)
        if not ok or state == "error" then
            V.job = nil
            V.fail()
            return false
        end
        if state == "done" then
            if V.job == job then V.job = nil end
            return V.paintWith(job.memo, vm)
        end
    end
end

-- Whether a price source the last paint drew from has closed since.
function V.lapsed(job)
    local memo = job.memo
    if memo.broken then return true end
    -- No figure may be read now, yet the page draws one.
    local drawn = V.dated or (V.vm ~= nil and V.vm.prices ~= "off" and V.vm.prices ~= "closed")
    if memo.gated == false and drawn then return true end
    local was, now = V.memo and V.memo.open, memo.open
    if type(was) ~= "table" or type(now) ~= "table" then return false end
    return (was.delivered and not now.delivered) or (was.scan and not now.scan) or (was.peer and not now.peer)
        or false
end

function V.reading()
    local container = V.container
    if V.loading or container == nil then return end
    V.loading = true
    V.fill(V.provider, nil)
    V.EMPTY.action = nil
    V.layList(false)
    call(container.list, "SetProvider", V.provider)
    setShown(container.pane, false)
    call(V.stack, "Reflow")
end

-- A price source that closed during the paint's last reads takes back what its first ones drew: one
-- more paint on the same memo, which now reads as closed.
function V.paintWith(memo, vm)
    local painted, drew = pcall(V.paint, memo, vm)
    if painted and memo.broken and V.vm ~= nil and V.vm.prices ~= "closed" then
        painted, drew = pcall(V.paint, memo)
    end
    if not painted then
        V.fail()
        return false
    end
    V.armRetraction(drew == true)
    V.watchIdentity()
    return true
end

function V.paneWith(memo)
    local painted, drew = pcall(V.paintPaneOf, memo)
    if painted and memo.broken and V.vm ~= nil and V.vm.prices ~= "closed" then
        painted, drew = pcall(V.paint, memo)
    end
    if not painted then
        V.fail()
        return false
    end
    V.armRetraction(drew == true)
    V.watchIdentity()
    return true
end

-- A filter reuses the last paint's rank; only a new basis, a rank under way or no paint yet takes a
-- whole repaint.
function V.filtersSoon()
    if V.armed or V.filtersArmed then return true end
    V.filtersArmed = true
    if F.ask("C_Timer.After", 0, V.filtersNow) ~= "read" then V.filtersNow() end
    return true
end

function V.filtersNow()
    V.filtersArmed = false
    if V.armed then return end
    if not pcall(V.refilter) then V.fail() end
end

function V.refilter()
    local memo = V.memo
    if V.job ~= nil or memo == nil or V.vm == nil or V.filters == nil or BBB:FarmsBasis() ~= V.filters.basis then
        return V.refresh()
    end
    if not V.visible() then return false end
    V.dirty = false
    if not pcall(V.paintList, memo) then
        V.fail()
        return false
    end
    -- The press's own frame draws the list alone and the pane follows in the next, so no figure
    -- stays drawn for a row no longer listed.
    if V.paneKey(memo, V.selected) ~= V.paneHeld and F.ask("C_Timer.After", 0, V.paneSoon) == "read" then
        V.paneOwed = memo
        V.detail, V.paneHeld = nil, nil
        V.paintPane(V.container, nil)
        V.layMoved()
        return true
    end
    return V.paneWith(memo)
end

function V.paneSoon()
    local memo = V.paneOwed
    V.paneOwed = nil
    if memo == nil or not rawequal(memo, V.memo) or not V.visible() then return end
    if not pcall(V.paneWith, memo) then V.fail() end
end

function V.refreshDetail()
    local container, memo = V.container, V.memo
    if container == nil or V.vm == nil or memo == nil then return V.refresh() end
    if not V.visible() then return false end
    local painted, drew = pcall(function()
        V.riddenId = V.provider and V.riddenRow(V.provider) or nil
        local nowDrew = V.paintNow(container)
        call(container.list, "Refresh")
        local detail = V.selected and BBB:FarmsDetail(V.selected, memo) or nil
        V.detail = detail
        local drawn = V.paintPane(container, detail)
        V.detailMemo, V.paneHeld, V.paneDrew = memo, V.paneKey(memo, V.selected), drawn
        V.layOut()
        return drawn or nowDrew or V.vm.auction == true
    end)
    if not painted then
        V.fail()
        return false
    end
    if memo.broken and V.vm.prices ~= "closed" then return V.paintWith(memo) end
    V.armRetraction(drew == true)
    return true
end

function V.refreshRoutes()
    local container = V.container
    if container == nil or V.vm == nil then return V.schedule() end
    if not V.visible() then return false end
    local painted, drew = pcall(function()
        V.riddenId = V.provider and V.riddenRow(V.provider) or nil
        local shown = V.paintNow(container)
        call(container.list, "Refresh")
        if container.card ~= nil and V.detail ~= nil and V.detail.kind == "r" then
            if container.card:Paint(V.loopOf(V.detail), V.running(V.detail.id)) == true then shown = true end
        end
        if V.detail ~= nil and V.detail.kind ~= "r" then V.layTrip(container.detail, V.detail) end
        if V.detail ~= nil then
            V.paintKpi(container.kpi, V.detail)
            if V.sessionDrew(container, V.detail) then shown = true end
            V.paneHeld = V.paneKey(V.memo, V.detail.id)
        end
        V.layOut()
        return shown or V.vm.auction == true
    end)
    if not painted then
        V.fail()
        return false
    end
    if V.memo ~= nil and V.memo.broken and V.vm.prices ~= "closed" then return V.paintWith(V.memo) end
    V.armRetraction(drew == true)
    return true
end

function V.relayout()
    if V.vm == nil or V.container == nil then return end
    V.layList(V.vm.state == "ranked")
    call(V.stack, "Reflow")
    V.layPane()
end

function V.zoneOf(map)
    if map == nil then return nil end
    for _, row in ipairs(V.vm and V.vm.rows or {}) do
        if row.map == map and row.name then return row.name.zone end
    end
    return BBB:FarmsZoneName(map)
end

-- At most one repaint a frame.
function V.runScheduled()
    if V.armed and not pcall(V.refresh) then V.fail() end
end

function V.schedule()
    if V.armed then return true end
    V.armed = true
    local state = F.ask("C_Timer.After", 0, V.runScheduled)
    if state ~= "read" then V.refresh() end
    return true
end

function V.yoursSoon()
    if V.yoursArmed then return end
    V.yoursArmed = true
    if F.ask("C_Timer.After", 0, V.yoursNow) ~= "read" then V.yoursNow() end
end

function V.yoursNow()
    V.yoursArmed = false
    if V.shown then V.refreshDetail() end
end

-- Item and creature names that arrived: the names drawn again from the last paint, once for a
-- batch, nothing ranked or read again.
function V.scheduleNames()
    if V.namesArmed then return true end
    V.namesArmed = true
    local state = F.ask("C_Timer.After", M.NAMES, V.redrawNames)
    if state ~= "read" then V.redrawNames() end
    return true
end

function V.redrawNames()
    local container, vm = V.container, V.vm
    if container == nil or vm == nil or not V.visible() then
        V.namesArmed = false
        return
    end
    local painted = pcall(function()
        V.fill(V.provider, vm)
        for _, key in ipairs({ "trip", "refused", "pendingRide" }) do
            local held = V[key]
            if held ~= nil and V.rowNames[held.id] ~= nil then held.name = V.rowNames[held.id] end
        end
        container.list:SetProvider(V.provider)
        V.mirror(container.list, V.provider)
        if vm.item ~= nil then V.sayStamp(vm) end
        V.paintNow(container)
        if V.detail ~= nil then
            V.paintPane(container, V.detail)
            V.paneHeld = V.paneKey(V.memo, V.detail.id)
        end
        V.layOut()
        -- The place line's hover lists a kill area's creatures: a name that came joins it.
        if callable(UI.RefreshTooltip) and container.detail ~= nil then UI.RefreshTooltip(container.detail.factsHover) end
    end)
    V.namesArmed = false
    if not painted then V.fail() end
end

-- Asks for realm, region and faction again while prices are unavailable for want of them.
function V.watchIdentity()
    if V.identityArmed or not V.shown or V.vm == nil or V.vm.prices ~= "unavailable" then return end
    V.identityArmed = true
    if F.ask("C_Timer.After", M.IDENTITY, V.identityTick) ~= "read" then V.identityArmed = false end
end

function V.identityTick()
    V.identityArmed = false
    if not pcall(V.identityLook) then V.fail() end
end

function V.identityLook()
    local vm = V.vm
    if not V.shown or vm == nil or vm.prices ~= "unavailable" or not V.visible() then return end
    if BBB:FarmsIdentityMissing() ~= table.concat(vm.missing or {}, ",") then
        V.refresh()
    else
        V.watchIdentity()
    end
end

-- ── Registration ────────────────────────────────────────────────────────────

local entry = {
    build = function(container, win) return V.build(container, win) end,
    -- Asked as the sidebar is built and by V.rowArrives. `BBB:FarmsPageHolds` opens the yields
    -- document, so a document refused on reading gives the page no row.
    navShown = function()
        local ok, shown = pcall(function()
            return BBB:FarmsOffered() and BBB:FarmsOn() ~= false and not BBB:FarmsWithheld() and BBB:FarmsPageHolds()
        end)
        return ok and shown == true
    end,
    activate = function()
        V.shown, V.opened = true, true
        return V.refresh()
    end,
    refresh = function() return V.refresh() end,
    deactivate = function()
        -- What ended or was refused has been said; what still runs is said again on the next open.
        V.shown, V.refused, V.revealRow, V.job = false, nil, nil, nil
        if V.trip ~= nil and V.trip.ended and not V.trip.arrived then V.trip = nil end
        if V.trip ~= nil then V.trip.unseen = true end
        BBB:FarmsSetItem(nil)
        BBB:FarmRouteForgetEnded()
        pcall(V.clear)
        V.dirty = true
        if V.container ~= nil and callable(UI.StandDownPriceRetraction) then
            pcall(UI.StandDownPriceRetraction, V.container)
        end
        return true
    end,
}
BBB.FARMS_VIEW = { M = M, V = V, W = W, F = F }

V.themeListener = {
    OnThemeChanged = function(_, kind)
        if kind == nil or kind == "scale" then V.kpiWidths, V.zoneW = nil, nil end
    end,
}
if callable(UI.OnThemeChange) then UI.OnThemeChange(V.themeListener) end

-- The page's row in a sidebar that was built before the page was offered or Farms came on.
function V.rowArrives()
    if callable(UI.SectionRowArrived) then pcall(UI.SectionRowArrived, SECTION_ID) end
end

-- Reads only the yields document's header, nothing decoded. Asked at load and again when routes are
-- offered or identity may have changed, since the desktop app's copy can arrive after load.
function V.offer()
    if V.registered or not callable(UI.RegisterSection) or not BBB:FarmsOffered() then return false end
    if BBB:FarmsWithheld() then return false end
    if not (BBB:FarmsListed() or BBB:FarmRouteOffered()) then return false end
    local ok, held = pcall(UI.RegisterSection, SECTION_ID, entry)
    V.registered = ok and held == true
    if V.registered then V.rowArrives() end
    return V.registered
end

--- The one test for the Settings row, the help's route row, `/bbb route` and the status row.
--- `BBB:FarmsOffered` is asked again because a Hardcore reading can arrive after login.
function BBB:FarmsPageOffered()
    return V.registered == true and BBB:FarmsOffered() and not BBB:FarmsWithheld() and BBB:FarmsPageHolds()
end

--- Whether a press elsewhere may bring the page up on the farms that give `item`: the page offered,
--- Farms on, the section not hidden, and a farm or a route giving it (BBB:FarmsGive).
function BBB:FarmsLeadTo(item)
    return BBB:FarmsPageOffered() and BBB:FarmsOn() ~= false and UI.SectionReachable(SECTION_ID) == true
        and BBB:FarmsGive(item)
end

--- Only from the player's press, with the window open: the page held to the farms that give `item`,
--- the most of it an active hour first, "Fits me" as the player left it. Answers whether it shows.
function BBB:FarmsShowItem(item)
    if not BBB:FarmsLeadTo(item) or not BBB:FarmsSetItem(item) then return false end
    if UI.ShowSection(SECTION_ID) == true then return true end
    BBB:FarmsSetItem(nil)
    return false
end

--- Opens the yields document where it is not open yet.
function BBB:FarmsPageHolds() return BBB:FarmRouteOffered() or BBB:FarmsHoldFarm() end

--- The page opened on `row` (a view model's: its id, kind and map), one that fits this character: a
--- kind or a zone picked that hides it goes back to all. Answers whether the page is on screen.
function BBB:FarmsShowRow(row)
    if type(row) ~= "table" or type(row.id) ~= "string" or not callable(UI.ShowSection) then return false end
    -- As stored: before the page has ranked this session, a choice of dungeons reads as all.
    local filters = BBB:FarmsFilters(true)
    if not filters.kinds[row.kind == "r" and "m" or row.kind] then BBB:FarmsSetKind("all") end
    if filters.zone ~= nil and filters.zone ~= row.map then BBB:FarmsSetZone(nil) end
    if UI.ShowSection(SECTION_ID) ~= true then return false end
    -- An opening starts on its first row; this one starts on `row`, drawn already or once ranked.
    V.opened = false
    if V.job == nil and V.provider ~= nil and V.provider.ordOf ~= nil and V.provider.ordOf[row.id] ~= nil then
        V.select(row.id)
    else
        V.revealRow, V.wantReveal = row.id, true
    end
    return true
end

BBB:FarmsListen(function(reason, map)
    if reason == "yours" then
        local ridden = BBB:FarmRouteRiding()
        if V.shown and ((V.detail ~= nil and V.detail.map == map) or ridden == map) then V.yoursSoon() end
        return
    end
    if not V.registered and reason == "identity" then V.offer() end
    if reason == "farms" or reason == "ruleset" then
        -- Taken down, it forgets what it led to: `FarmRoute.lua` stops the trip itself.
        if V.isOff() then V.trip, V.refused, V.pendingRide = nil, nil, nil end
        V.rowArrives()
        if V.container == nil then return end
        if V.shown then
            V.refresh()
        else
            V.offState()
            V.dirty = true
        end
        return
    end
    if V.shown then
        if reason == "filters" then V.filtersSoon() else V.schedule() end
    end
end)
BBB:FarmRouteListen(function(what)
    if what == "offered" then
        V.offer()
        return
    end
    if what == "ride" or what == "waiting" then V.refused = nil end
    if not V.shown then return end
    if what == "ride" or what == "waiting" then V.refreshRoutes() else V.schedule() end
end)
V.offer()
