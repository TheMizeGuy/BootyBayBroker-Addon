-- CraftLearn.lua — Retail and WoW Forever: the recipes this character could learn, each
-- priced as a known recipe is, with what learning it costs and the crafts that pay that
-- back; and on WoW Forever the rows a recipe item's tooltip carries for the craft it
-- teaches.
--
-- Where they come from: on WoW Forever the shipped recipe book through Leveling.lua's
-- LevelingLearnable, the leveling route's own learn rules; on Retail the recipes the
-- character's own profession window listed as not learned this session (CraftQueue.lua's
-- CraftLiveUnlearned). Nothing here is stored. It names no price reader: every figure is
-- CraftQueue.lua's CraftQuote or CraftRowMath under the caller's memo, and a figure is
-- kept only while that memo is usable.
local _, BBB = ...

local label = BBB.LocaleLabel

-- Whole copper and counts are held under this, so a product of two stays exact.
local MAX_WHOLE = 2 ^ 52
-- Enum.ItemClass.Recipe on every client.
local RECIPE_CLASS = 9
-- How long one recipe item's figures serve its tooltip's re-dispatches.
local CACHE_SECONDS = 1

local function callable(value) return type(value) == "function" end

local function ask(fn, ...)
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c
end

local function whole(value, low)
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 or value > MAX_WHOLE then
        return nil
    end
    if low ~= nil and value < low then return nil end
    return value
end

local function gameVersion() return (ask(BBB.GetGameVersion, BBB)) end

local function usable(self, memo) return ask(self.CraftQuotesUsable, self, memo) == true end

local function grouped(n)
    local text = ("%.0f"):format(n)
    local out = ask(BBB.GroupDigits, text)
    return type(out) == "string" and out or text
end

-- The client's own word that this character knows a recipe's spell: a second witness under
-- the stored recipe index, which Leveling.lua's LevelingLearnable ranks below it. This one
-- switch turns it on.
BBB.CRAFT_LEARN_SPELL_WITNESS = false

-- The witness for one listing, or nil where it is off or the client asks nothing: only a
-- plain true from a reader is a yes.
local function spellWitness()
    if BBB.CRAFT_LEARN_SPELL_WITNESS ~= true then return nil end
    local readers = {}
    local function add(fn) if callable(fn) then readers[#readers + 1] = fn end end
    add(rawget(_G, "IsPlayerSpell"))
    local book = rawget(_G, "C_SpellBook")
    if type(book) == "table" then add(rawget(book, "IsSpellKnown")) end
    add(rawget(_G, "IsSpellKnown"))
    if #readers == 0 then return nil end
    return function(spell)
        for i = 1, #readers do
            local ok, known = pcall(readers[i], spell)
            if ok and BBB.PlainValue(known) == true then return true end
        end
        return false
    end
end

local function spellName(spellId)
    local spells = rawget(_G, "C_Spell")
    local name = BBB.PlainValue((ask(type(spells) == "table" and rawget(spells, "GetSpellName")
        or nil, spellId)))
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

--- Whether this client lists recipes to learn: Retail and WoW Forever.
function BBB:CraftLearnOffered()
    local version = gameVersion()
    return version == "retail" or version == "forever"
end

--- Whether the recipes to learn come from the shipped book, which also lists a profession's
--- every recipe and says how each is taught: WoW Forever.
function BBB:CraftLearnBookOffered()
    return gameVersion() == "forever" and callable(self.LevelingLearnable)
end

-- Enum.ItemBind.OnAcquire: the product binds when picked up.
local BIND_ON_PICKUP = 1

--- Whether `itemId` binds when picked up, as the client's item data says: true, false, or
--- nil where that data is not loaded yet or not readable.
function BBB:CraftLearnBindsOnPickup(itemId)
    if whole(itemId, 1) == nil then return nil end
    local items = rawget(_G, "C_Item")
    local reader = type(items) == "table" and rawget(items, "GetItemInfo") or nil
    if not callable(reader) then reader = rawget(_G, "GetItemInfo") end
    if not callable(reader) then return nil end
    local ok, name, _, _, _, _, _, _, _, _, _, _, _, _, bind = pcall(reader, itemId)
    name, bind = BBB.PlainValue(name), BBB.PlainValue(bind)
    if not ok or type(name) ~= "string" or type(bind) ~= "number" then return nil end
    return bind == BIND_ON_PICKUP
end

-- ── The sources ─────────────────────────────────────────────────────────────

-- Whether `item` is in the bags of a CraftCarried() reading: the Leveling route's own read
-- of a held recipe item.
local function heldIn(carried, item)
    local byId = type(carried) == "table" and carried.byId or nil
    local count = type(byId) == "table" and tonumber(byId[item]) or nil
    return count ~= nil and count > 0
end

-- How a recipe item teaches: the one learn table the To learn rows and the item's tooltip
-- both price.
local function itemLearn(skill, item, carried, bop)
    return { kind = "item", skill = skill, item = item, held = heldIn(carried, item),
        bop = bop == true or nil }
end

local function pairsOf(list)
    local out = {}
    for i, g in ipairs(list) do out[i] = { itemId = g.item or g[1], qty = g.qty or g[2] } end
    return out
end

-- One LevelingLearnable entry of profession `p` (a LevelingProfessions row) as a source.
local function bookSource(p, entry, carried)
    local r, learn = entry.recipe, entry.learn or {}
    local how
    if learn.kind == "trainer" then
        how = { kind = "trainer", skill = entry.from, seen = learn.seen == true,
            fee = learn.fee, at = learn.at, shared = learn.shared == true or nil }
    elseif learn.kind == "scroll" then
        how = itemLearn(entry.from, learn.item, carried, learn.bop)
    end
    local output = r.output
    return { key = "s:" .. entry.spell, spellId = entry.spell, name = spellName(entry.spell),
        resultItemId = output and (output.item or output[1]) or nil,
        resultQty = output and (output.qty or output[2]) or nil,
        reagents = pairsOf(r.reagents), produces = output and "item" or nil, profession = p.name,
        lineId = p.line, learn = how, state = entry.state, from = entry.from, skill = p.skill,
        yellow = r.yellow, grey = r.grey,
        taught = (r.scroll ~= nil or r.orphan == true) and "item" or "trainer" }
end

local function copyList(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for key, value in pairs(list) do out[key] = value end
    return out
end

-- One row a Retail window listed as not learned, as a source: only a recipe that makes an
-- item from materials the read could name.
local function windowSource(line, row)
    if type(row) ~= "table" or row.produces ~= "item" or row.reagentsUnreadable
        or row.tooManyReagents or type(row.key) ~= "string"
        or whole(row.resultItemId, 1) == nil or type(row.reagents) ~= "table"
        or #row.reagents == 0 then
        return nil
    end
    local reagents = {}
    for i, entry in ipairs(row.reagents) do
        reagents[i] = { itemId = entry.itemId, qty = entry.qty,
            alternatives = copyList(entry.alternatives), tierQty = copyList(entry.tierQty) }
    end
    return { key = row.key, spellId = row.recipeID, name = row.name,
        resultItemId = row.resultItemId, resultQty = row.resultQty,
        qtyUnknown = row.qtyUnknown == true, optionalSlot = row.optionalSlot == true,
        reagents = reagents, produces = "item", profession = line, family = "modern" }
end

local function bookSources(self, memo, carried, out, all)
    local read, unread = 0, 0
    local opts = { all = all, witness = spellWitness() }
    local professions = ask(self.LevelingProfessions, self)
    for _, p in ipairs(type(professions) == "table" and professions or {}) do
        local list = ask(self.LevelingLearnable, self, p.line, memo, carried, opts)
        if type(list) == "table" then
            read = read + 1
            for _, entry in ipairs(list) do out[#out + 1] = bookSource(p, entry, carried) end
        else
            unread = unread + 1
        end
    end
    return read, unread
end

local function windowSources(self, out)
    local lines = ask(self.CraftLiveUnlearned, self)
    local names = {}
    for line, rows in pairs(type(lines) == "table" and lines or {}) do
        if type(line) == "string" and type(rows) == "table" then names[#names + 1] = line end
    end
    table.sort(names)
    for _, line in ipairs(names) do
        for _, row in ipairs(lines[line]) do
            local source = windowSource(line, row)
            if source ~= nil then out[#out + 1] = source end
        end
    end
    return #names, 0
end

--- The recipes this character could learn, as the Recipes tab's rows are built from:
--- `sources, read, unread`. Each source carries `key` ("s:<spell>"), `spellId`, `name`
--- (the client's, where it reads), `resultItemId`, `resultQty`, `reagents` ({ itemId, qty }
--- each), `produces` "item", `profession` (the client's line name) and `learn`: on WoW
--- Forever { kind "trainer", skill, seen, fee?, at? } or { kind "item", skill, item, held,
--- bop? }, with `lineId` the book's line, `state` the book's word for how it is learned,
--- `from` the skill it is learned at, `skill` the character's, `yellow` and `grey` where it
--- turns those colours and `taught` "trainer" or "item"; on Retail none of those (nothing
--- says what learning costs there). `read` counts the professions whose recipes were read
--- (Retail: the windows walked this session), `unread` those never read (WoW Forever).
--- `all` (WoW Forever): every recipe of each profession's book instead, known ones and
--- those with no product or no source included, `learn` absent where the book names no
--- teaching item. Recipe items are priced through `memo`; built per call, never stored. An
--- empty list off Retail and WoW Forever.
function BBB:CraftLearnSources(memo, carried, all)
    local out = {}
    if not self:CraftLearnOffered() then return out, 0, 0 end
    local read, unread
    if callable(self.LevelingLearnable) then
        if type(carried) ~= "table" then carried = ask(self.CraftCarried, self) end
        read, unread = bookSources(self, memo, carried, out, all == true)
    else
        read, unread = windowSources(self, out)
    end
    return out, read, unread
end

-- ── Cost and payback ────────────────────────────────────────────────────────

-- What a merchant asks for recipe item `itemId` in Merchant's Favor, as gold: that Favor times
-- what one costs this character now (CraftFavor.lua), `from` the figure that dates it. nil where
-- no merchant showed it or nothing prices a crate.
local function favorCost(self, itemId, memo)
    local count = whole((ask(self.LevelingFavorFact, self, itemId)), 1)
    if count == nil then return nil end
    local each, from = ask(self.FavorUnitCost, self, memo)
    if whole(each, 1) == nil then return nil end
    return { copper = each * count, basis = "favor", favor = count, from = from }
end

--- What learning costs, as a figure `{ copper, basis, at?, quote? }`, or nil: the fee a trainer
--- asked this character (basis "trainer", dated by that visit), else for a recipe item the
--- character carries nothing (basis "held", as the Leveling route charges it), else the
--- cheaper of a merchant's price this character saw and the item's own figure under
--- `memo`'s basis (CraftQuote's rule for a material), else what its Merchant's Favor comes to
--- (basis "favor"). nil for a fee no trainer showed, an item nothing prices, and every Retail
--- source.
function BBB:CraftLearnCost(learn, memo)
    if type(learn) ~= "table" then return nil end
    if learn.kind == "trainer" then
        local fee = learn.seen == true and whole(learn.fee, 0) or nil
        if fee == nil then return nil end
        return { copper = fee, basis = "trainer", at = whole(learn.at, 1),
            shared = learn.shared == true or nil }
    end
    if learn.kind == "item" and learn.held == true then return { copper = 0, basis = "held" } end
    if learn.kind == "item" and whole(learn.item, 1) ~= nil then
        local figure = ask(self.CraftQuote, self, learn.item, memo, true)
        if type(figure) == "table" and whole(figure.copper, 0) ~= nil then return figure end
        return favorCost(self, learn.item, memo)
    end
    return nil
end

--- A Merchant's Favor cost as one line: its words ("240 Merchant's Favor, about"), the gold to two
--- figures, since the crates past the first cost more, and the figure that dates it.
function BBB:CraftLearnFavorLine(figure)
    return BBB.FormatLabel("CRAFT_LEARN_FAVOR_ABOUT", "%s, about",
        BBB.FormatLabel("CRAFT_LEVEL_FAVOR_COST", "%s Merchant's Favor", grouped(figure.favor))),
        ask(BBB.FarmRound, figure.copper) or figure.copper, figure.from
end

--- The whole crafts until `profit` a craft covers `cost`, at least one; nil for anything
--- but a whole cost of 0 or more and a whole profit above 0.
function BBB:CraftPaybackCrafts(cost, profit)
    cost, profit = whole(cost, 0), whole(profit, 1)
    if cost == nil or profit == nil then return nil end
    local crafts = math.floor(cost / profit)
    if crafts * profit < cost then crafts = crafts + 1 end
    if crafts < 1 then crafts = 1 end
    return crafts
end

-- Crafts, "never" at no profit, or false where the cost or the profit is missing or
-- nothing was paid, so there is nothing to pay back.
local function paybackOf(self, cost, profit)
    if whole(cost, 1) == nil or type(profit) ~= "number" or profit ~= profit then return false end
    if profit <= 0 then return "never" end
    return self:CraftPaybackCrafts(cost, profit) or false
end

-- What a recipe is paid back for: `figure`, its own cost, and one camp station where it needs one
-- that is not here (`station`), at its figure `price`. nil where either has no price.
local function paidFor(figure, station, price)
    if type(figure) ~= "table" or (station ~= nil and type(price) ~= "table") then return nil end
    return figure.copper + (station ~= nil and price.copper or 0)
end

--- Where a To learn row's recipe item is, for its hover: "In your bags" where the character
--- carries it (and so pays nothing to learn it), else what a merchant last asked for it in
--- Merchant's Favor alone (in tokens, never gold), else nil.
function BBB:CraftLearnHeldText(row)
    local learn = type(row) == "table" and row.learn or nil
    if type(learn) ~= "table" or learn.kind ~= "item" then return nil end
    if learn.held == true then return label("CRAFT_LEARN_HELD", "In your bags") end
    return self:CraftLearnFavorText(learn.item)
end

-- ── Recipes behind a side, a standing or Merchant's Favor (WoW Forever) ──────

--- What a merchant last asked this character for recipe item `itemId` in Merchant's Favor:
--- "Sold for 30 Merchant's Favor", with "not to you yet" where its window would not sell it
--- to this character; nil where none was seen.
function BBB:CraftLearnFavorText(itemId)
    local count, sold = ask(self.LevelingFavorFact, self, itemId)
    count = whole(count, 1)
    if count == nil then return nil end
    if sold == false then
        return BBB.FormatLabel("CRAFT_LEARN_FAVOR_REFUSED", "Sold for %s Merchant's Favor; not to you yet",
            grouped(count))
    end
    return BBB.FormatLabel("CRAFT_LEARN_FAVOR", "Sold for %s Merchant's Favor", grouped(count))
end

--- Why a book recipe cannot be learned by this character, in one clause, for a row's hover:
--- the side its recipe or recipe item is for, or the standing and faction a reputation asks
--- (the client's own words); nil where neither holds it back. `row` carries `spellId`, or a
--- `key` "s:<spell>".
function BBB:CraftLearnGateText(row)
    if type(row) ~= "table" then return nil end
    local spell = whole(row.spellId, 1)
        or (type(row.key) == "string" and whole(tonumber(row.key:match("^s:(%d+)$")), 1)) or nil
    local gate = spell and ask(self.LevelingRecipeGate, self, spell) or nil
    if type(gate) ~= "table" then return nil end
    if gate.kind == "side" then
        if gate.side == "Alliance" then
            return label("CRAFT_LEARN_SIDE_ALLIANCE", "Only the Alliance can learn it.")
        elseif gate.side == "Horde" then
            return label("CRAFT_LEARN_SIDE_HORDE", "Only the Horde can learn it.")
        end
        return nil
    end
    local words = {}
    for i, value in ipairs({ gate.label or false, gate.name or false }) do
        value = BBB.PlainValue(value)
        if type(value) == "string" and value ~= "" then
            words[i] = callable(BBB.SafeEcho) and BBB.SafeEcho(value, 120) or value
        end
    end
    if words[1] ~= nil and words[2] ~= nil then
        return BBB.FormatLabel("CRAFT_LEVEL_NEEDS_STANDING", "Needs %s with %s", words[1], words[2])
    end
    return label("CRAFT_LEVEL_NEEDS_REPUTATION", "Needs more reputation")
end

--- A row's payback in words: "1 craft", "<n> crafts" (grouped), "Never", or nil.
function BBB:CraftLearnPaybackText(row)
    local payback = type(row) == "table" and row.payback or nil
    if payback == "never" then return label("CRAFT_LEARN_PAYBACK_NEVER", "Never") end
    if whole(payback, 1) == nil then return nil end
    if payback == 1 then return label("CRAFT_LEARN_PAYBACK_ONE", "1 craft") end
    return BBB.FormatLabel("CRAFT_LEARN_PAYBACK", "%s crafts", grouped(payback))
end

-- When a figure's price was seen: a trainer's visit, else CraftFigureStamp's reading.
local function stampOf(figure)
    if figure.basis == "trainer" then return whole(figure.at, 1) end
    return (ask(BBB.CraftFigureStamp, BBB, figure))
end

-- The oldest figure behind a row's sums, `extra` and `more`, the one its age names.
local function oldestOf(sums, extra, more)
    local oldest, oldestAt = nil, nil
    local function consider(figure)
        if type(figure) == "table" and figure.basis == "favor" then figure = figure.from end
        if type(figure) ~= "table" or figure.basis == "held" then return end
        local at = stampOf(figure)
        if oldest == nil or (at ~= nil and (oldestAt == nil or at < oldestAt)) then
            oldest, oldestAt = figure, at
        end
    end
    if type(sums) == "table" then
        for _, part in ipairs(type(sums.parts) == "table" and sums.parts or {}) do
            if type(part) == "table" then consider(part.figure) end
        end
        -- A product counted at what a vendor pays is dated by nothing.
        if sums.sale ~= "vendor" then consider(sums.valueFigure) end
    end
    consider(extra)
    consider(more)
    return oldest
end

--- The learn half of a Recipes row the tab built from a source and priced (`row.math`,
--- `row.profit`): `learn` is the source's (the row's own where none is given). Sets
--- `row.learn`, `row.learnFigure` (CraftLearnCost's figure, or nil), `row.learnCost` (its copper,
--- or false), `row.learnFavor` (what its cell says where the cost is in Merchant's Favor, "240
--- Favor"), `row.station` and `row.stationFigure` (the camp station the craft needs and this
--- character lacks, `row.lacks`, and its figure), `row.payback` (whole crafts for the cost and one
--- such station, "never" at no profit, false where the cost or the profit is missing or the cost is
--- nothing) and `row.ageText` (the short source and age of the oldest figure behind all of them, or
--- nil) with `row.ageSaid`, its hover's words (BBB:CraftFigureAgeText). While `memo` is not usable (no
--- source open, one closed mid-paint, the kill switch) none is set. Answers the row.
function BBB:CraftLearnAttach(row, memo, learn)
    if type(row) ~= "table" then return nil end
    if learn == nil then learn = row.learn end
    row.learn = type(learn) == "table" and learn or nil
    row.learnFigure, row.learnCost, row.payback, row.ageText, row.ageSaid = nil, false, false, nil, nil
    row.learnFavor, row.station, row.stationFigure = nil, nil, nil
    if not usable(self, memo) then return row end
    local figure = self:CraftLearnCost(row.learn, memo)
    local station, price = ask(self.CraftStationLacked, self, row.lacks, memo)
    if not usable(self, memo) then return row end
    if figure ~= nil then row.learnFigure, row.learnCost = figure, figure.copper end
    if figure ~= nil and figure.basis == "favor" then
        row.learnFavor = BBB.FormatLabel("CRAFT_LEARN_FAVOR_CELL", "%s Favor", grouped(figure.favor))
    end
    row.station, row.stationFigure = station, price
    row.payback = paybackOf(self, paidFor(figure, station, price), row.profit)
    -- Prices of a craft whose cost is not known stand in no cell of the row, so they date none.
    local costed = type(row.math) == "table" and row.math.cost ~= nil
    local oldest = oldestOf(costed and row.math or nil, figure, costed and price or nil)
    if oldest ~= nil then row.ageText, row.ageSaid = ask(self.CraftFigureAgeText, self, oldest) end
    return row
end

-- ── The craft a recipe item teaches (WoW Forever) ───────────────────────────

local function knownIn(self, lineName, spell)
    if type(lineName) ~= "string" then return nil end
    local lines = ask(self.CraftKnownLines, self)
    local read = false
    for _, name in ipairs(type(lines) == "table" and lines or {}) do
        if name == lineName then read = true end
    end
    if not read then return nil end
    local key = "s:" .. spell
    local list = ask(self.CraftKnownRecipes, self, lineName)
    for _, entry in ipairs(type(list) == "table" and list or {}) do
        if type(entry) == "table" and entry.key == key then return true end
    end
    return false
end

--- The craft `itemId` teaches, priced through `memo`, for a profession this character has:
--- `{ spell, lineId, known, math, profit, station, stationFigure, cost, payback, oldest }`: `known`
--- true, false, or nil where that profession's recipes were never read; `station` the camp station
--- it is made at where this character lacks one, and its figure; `cost` the item's CraftLearnCost
--- figure and `payback` its crafts ("never", or false) only where `known` is false, by the To learn
--- row's own rule (a carried item costs nothing, one station counts on top); `oldest` the oldest
--- figure behind all of them. `carried` a CraftCarried() reading (walked where none is given).
--- `profit` is nil for a product that binds when picked up and no merchant buys, whose cost alone is
--- known. nil for an item that teaches no craft with a product, a profession the character lacks, a
--- craft not wholly priced, or a memo not usable. `another` says what others of the player's
--- characters make of the item (RecipeItemCharacters): the profession is then not asked of this one,
--- and at "learn" the payback is worked out whatever this one knows.
function BBB:RecipeItemCraft(itemId, memo, carried, another)
    local lineId, r = ask(self.LevelingBookRecipeOfItem, self, itemId)
    if lineId == nil or type(r) ~= "table" or r.output == nil then return nil end
    if another == nil and whole((ask(self.LevelingSkill, self, lineId)), 0) == nil then return nil end
    local known = knownIn(self, (ask(self.LevelingLineName, self, lineId)), r.spell)
    if type(memo) ~= "table" then memo = self:CraftQuoteMemo() end
    -- The craft prices its recipe's own items alone: `make` false, over the caller's reads.
    local bought = setmetatable({ make = false }, { __index = memo, __newindex = memo })
    local sums = ask(self.CraftRowMath, self, { reagents = pairsOf(r.reagents),
        outputItemId = r.output.item or r.output[1], outputQty = r.output.qty or r.output[2],
        outlet = true }, bought)
    if type(sums) ~= "table" then return nil end
    if sums.profit == nil and not (sums.never and whole(sums.cost, 1)) then return nil end
    if sums.profit ~= nil and (type(sums.profit) ~= "number" or whole(math.abs(sums.profit), 0) == nil) then
        return nil
    end
    if type(carried) ~= "table" then carried = ask(self.CraftCarried, self) end
    local station, price = ask(self.CraftStationLacked, self,
        (ask(self.CraftLacks, self, "s:" .. r.spell, carried)), memo)
    local cost, payback = nil, false
    if known == false or another == "learn" then
        cost = self:CraftLearnCost(itemLearn(nil, itemId, carried), memo)
        payback = paybackOf(self, paidFor(cost, station, price), sums.profit)
    end
    if not usable(self, memo) then return nil end
    return { spell = r.spell, lineId = lineId, known = known, math = sums, profit = sums.profit,
        station = station, stationFigure = price,
        cost = cost, payback = payback, oldest = oldestOf(sums, cost, price) }
end

-- ── Which of the player's other characters it is for ────────────────────────

-- What `who`, another of the player's characters of this side, makes of the recipe `r` of
-- profession `lineId`: "learn" where its skill is enough and it does not know it, "skill" where
-- skill alone is short, "knows"; nil where it lacks the profession, where its recipes were never
-- read, and for a recipe that asks a standing, a specialisation or a level too, of which only
-- "knows" can be said.
local function makesOf(who, lineId, r)
    local line = ask(BBB.LevelingLineName, BBB, lineId)
    if type(line) ~= "string" then return nil end
    local known = ask(BBB.CraftKnownOf, BBB, who.key, line, "s:" .. r.spell)
    if known == true then return "knows" end
    local skill, asks = type(who.skills) == "table" and who.skills[lineId] or nil, r.scroll
    if known ~= false or type(skill) ~= "table" or asks.rep or asks.spec or asks.level then return nil end
    return skill.rank >= asks.skill and "learn" or "skill"
end

local TURN = { learn = 1, skill = 2, knows = 3 }

local SAYS = {
    learn = function(who) return BBB.FormatLabel("TOOLTIP_RECIPE_CAN_LEARN", "%s can learn it", who.called) end,
    skill = function(who, asked)
        return BBB.FormatLabel("TOOLTIP_RECIPE_NEEDS_SKILL", "%s needs skill %d", who.called, asked)
    end,
    knows = function(who) return BBB.FormatLabel("TOOLTIP_RECIPE_KNOWS", "%s knows it", who.called) end,
}

--- Which of the player's other characters of this side the recipe item is for, in one line,
--- "Brenna can learn it · Cora needs skill 185 · +1": those who can learn it first, then the
--- nearest in skill, then those who know it, two at most. With it "learn" where one of them does not
--- know it yet, else "knows". nil where none has the profession, and for an item that binds as it is
--- picked up or that this side cannot learn, which none of them could use.
function BBB:RecipeItemCharacters(itemId)
    local lineId, r = ask(self.LevelingBookRecipeOfItem, self, itemId)
    if lineId == nil or r.scroll.bop
        or (r.scroll.side ~= nil and r.scroll.side ~= ask(self.GetUploadFaction, self)) then
        return nil
    end
    local list, another = {}, "knows"
    for _, who in ipairs(ask(self.OwnCharacters, self) or {}) do
        local makes = not who.self and type(who.name) == "string" and makesOf(who, lineId, r) or nil
        if makes ~= nil then
            if makes ~= "knows" then another = "learn" end
            local skill = type(who.skills) == "table" and who.skills[lineId] or nil
            list[#list + 1] = { name = who.name, makes = makes, rank = skill and skill.rank or 0 }
        end
    end
    if #list == 0 then return nil end
    table.sort(list, function(a, b)
        if a.makes ~= b.makes then return TURN[a.makes] < TURN[b.makes] end
        if a.rank ~= b.rank then return a.rank > b.rank end
        return a.name < b.name
    end)
    ask(self.CallOwnCharacters, self, list)
    local parts = {}
    for i = 1, math.min(2, #list) do
        list[i].called = list[i].called or list[i].name
        parts[i] = SAYS[list[i].makes](list[i], r.scroll.skill)
    end
    if #list > 2 then parts[3] = ("+%d"):format(#list - 2) end
    return table.concat(parts, BBB.JoinSeparator()), another
end

-- One recipe item's figures for its tooltip's re-dispatches: the item, the basis, the frame
-- time they were read at, the source generation, and the line that names the player's other
-- characters. A hit reads nothing else.
local held = { item = nil, basis = nil, at = nil, generation = nil, craft = nil, who = nil }
local generation = 0

local function frameTime()
    local now = BBB.PlainValue((ask(rawget(_G, "GetTime"))))
    if type(now) == "number" and now == now then return now end
    return nil
end

local function heldCraft(self, itemId)
    local basis, now = ask(self.CraftOverlayBasis, self), frameTime()
    if held.item == itemId and held.basis == basis and held.generation == generation
        and now ~= nil and held.at ~= nil and now >= held.at and now - held.at < CACHE_SECONDS then
        return held.craft, held.who
    end
    local who, another = ask(self.RecipeItemCharacters, self, itemId)
    local craft = self:RecipeItemCraft(itemId, self:CraftQuoteMemo(basis, nil, true), nil, another)
    -- The figures are there to decide whether to learn it: nobody asks of a recipe already known.
    if craft ~= nil and craft.known == true and who == nil then craft = nil end
    held.item, held.basis, held.at = itemId, basis, now
    held.generation, held.craft, held.who = generation, craft, who
    return craft, who
end

-- Whether the client says the item is no recipe; an answer it will not give leaves the
-- book to decide.
local function notARecipe(itemId)
    local items = rawget(_G, "C_Item")
    local instant = type(items) == "table" and rawget(items, "GetItemInfoInstant") or nil
    if not callable(instant) then return false end
    local ok, _, _, _, _, _, classID = pcall(instant, itemId)
    classID = ok and BBB.PlainValue(classID) or nil
    return type(classID) == "number" and classID ~= RECIPE_CLASS
end

local function recipeRows(tooltip, itemId, write, fill)
    if BBB:TooltipOwnerIsBare(tooltip) then return end
    if not BBB:RecipeTooltipOffered() or BBB:Preference("tooltip.recipe") ~= true then return end
    if notARecipe(itemId) then return end
    local craft, who = heldCraft(BBB, itemId)
    if who ~= nil then write.note(who) end
    if craft == nil then return end
    local profit, sums = craft.profit, craft.math
    if sums.never and sums.cost and (profit == nil or profit < 0) then
        -- A product that binds when picked up is made to be worn or used: what one costs counts.
        write.figure(label("TOOLTIP_RECIPE_COST", "cost per craft"), sums.cost)
    else
        local words = profit >= 0 and label("TOOLTIP_RECIPE_PROFIT", "profit per craft")
            or label("TOOLTIP_RECIPE_LOSS", "loss per craft")
        if sums.sale == "vendor" then
            words = BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", words,
                label("CRAFT_FIGURE_TO_VENDOR", "to a vendor"))
        end
        write.figure(words, math.abs(profit))
    end
    if craft.cost and craft.cost.basis == "favor" then write.figure(BBB:CraftLearnFavorLine(craft.cost)) end
    -- The station it is made at, where none is carried or stands here, with its price; left out until
    -- the client has its name, which this hover asked for.
    local called = craft.station ~= nil and BBB:CraftItemName(craft.station) or nil
    if called ~= nil then
        local needs = BBB.FormatLabel("TOOLTIP_RECIPE_STATION", "needs %s", called)
        if craft.stationFigure ~= nil then
            write.figure(needs, craft.stationFigure.copper)
        else
            write.note(needs)
        end
    end
    if craft.payback == 1 then
        write.note(label("TOOLTIP_RECIPE_PAYBACK_ONE", "pays for itself on the first craft"))
    elseif whole(craft.payback, 2) ~= nil then
        write.note(BBB.FormatLabel("TOOLTIP_RECIPE_PAYBACK", "pays for itself in %s crafts",
            grouped(craft.payback)))
    end
    local said, words = nil, nil
    if craft.oldest ~= nil then
        said, words = ask(BBB.CraftOldestText, BBB, { parts = { { figure = craft.oldest } } }, "bare")
    end
    if type(words) == "string" and words == fill.words then
        write.dated()
    elseif type(said) == "string" then
        write.age(said)
    end
end

-- A client that cannot name its build while the files load reads as Retail until it does
-- (Constants.lua), so the rows are hung then too and RecipeTooltipOffered asks the version
-- that stands at each fill. A client that named itself and is not WoW Forever takes no slot.
local hooked = false
if BBB.HAS_MODERN_TOOLTIP and (gameVersion() == "forever" or rawget(BBB, "INTERFACE") == nil) then
    hooked = ask(BBB.RegisterTooltipRows, BBB, recipeRows) == true
    local function sourcesMoved() generation = generation + 1 end
    ask(BBB.RegisterPriceSourcesListener, BBB, sourcesMoved)
    -- The player's own scan moves the figures too, and tells only this registry.
    ask(BBB.RegisterScanSnapshotListener, BBB, sourcesMoved)
end

--- Whether a recipe item's tooltip carries the craft it teaches: WoW Forever, with its rows
--- hung under the price block.
function BBB:RecipeTooltipOffered()
    return hooked and gameVersion() == "forever"
end
