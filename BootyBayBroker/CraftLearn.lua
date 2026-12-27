-- CraftLearn.lua — Retail and WoW Forever: the recipes this character could learn, each
-- priced as a known recipe is, with what learning it costs and the crafts that pay that
-- back; and on WoW Forever the rows a recipe item's tooltip carries for the craft it
-- teaches.
--
-- Where they come from: on WoW Forever the shipped recipe book through Leveling.lua's
-- LevelingLearnable, the leveling route's own learn rules, for every profession the character has
-- once one of them was opened (`WITNESS`); on Retail the recipes the
-- character's own profession window listed as not learned this session (CraftQueue.lua's
-- CraftLiveUnlearned). Nothing here is stored. It names no price reader: every figure is
-- CraftQueue.lua's CraftQuote or CraftRowMath under the caller's memo, and a figure is
-- kept only while that memo is usable.
local _, BBB = ...

local label = BBB.LocaleLabel

-- Keeps a product of two values exact in a double.
local MAX_WHOLE = 2 ^ 52
local RECIPE_CLASS = 9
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

-- ── The client's word on a recipe ───────────────────────────────────────────
-- Whether the client says this character knows a recipe's spell, a second witness under the stored
-- recipe index (Leveling.lua's LevelingLearnable), so that a profession whose window never opened is
-- listed too. Its readers in turn, the one Blizzard's recipe tracker asks first, each believed only
-- where it agrees with the index of the professions that were opened. What one said is kept until the
-- character learns something: one listing asks after every recipe of the book.
BBB.CRAFT_LEARN_SPELL_WITNESS = true

local WITNESS = { said = {}, EVENTS = { "NEW_RECIPE_LEARNED", "LEARNED_SPELL_IN_SKILL_LINE", "SPELLS_CHANGED" } }

-- Drop what was said whenever the character's spells move; without that nothing is kept.
function WITNESS.listen()
    if WITNESS.frame ~= nil then return WITNESS.frame ~= false end
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) then ok, frame = pcall(create, "Frame") end
    WITNESS.frame = ok and type(frame) == "table" and callable(frame.SetScript)
        and callable(frame.RegisterEvent) and frame or false
    if not WITNESS.frame then return false end
    frame:SetScript("OnEvent", function() WITNESS.said = {} end)
    for _, event in ipairs(WITNESS.EVENTS) do
        if not pcall(frame.RegisterEvent, frame, event) and event == WITNESS.EVENTS[1] then
            WITNESS.frame = false
        end
    end
    return WITNESS.frame ~= false
end

function WITNESS.readers()
    local book, banks = rawget(_G, "C_SpellBook"), rawget(_G, "Enum")
    if type(book) ~= "table" then book = {} end
    banks = type(banks) == "table" and banks.SpellBookSpellBank or nil
    local player = type(banks) == "table" and BBB.PlainValue(banks.Player) or nil
    local out = {}
    local function add(name, fn, ...)
        if not callable(fn) then return end
        local more = { ... }
        out[#out + 1] = { name = name, ask = function(spell) return pcall(fn, spell, more[1], more[2]) end }
    end
    -- Without its overrides, as the tracker asks.
    add("book", rawget(book, "IsSpellInSpellBook"), player, false)
    add("known", rawget(book, "IsSpellKnown"), player)
    add("player", rawget(_G, "IsPlayerSpell"))
    add("spell", rawget(_G, "IsSpellKnown"))
    return out
end

-- One reader's plain word on a spell, or nil for a raise and for an answer the client keeps to itself.
function WITNESS.word(reader, spell)
    local said = WITNESS.said[reader.name]
    if said == nil then
        said = {}
        WITNESS.said[reader.name] = said
    end
    if said[spell] == nil then
        local ok, known = reader.ask(spell)
        if ok then known = BBB.PlainValue(known) end
        said[spell] = "unread"
        if ok and type(known) == "boolean" then said[spell] = known end
    end
    if said[spell] == "unread" then return nil end
    return said[spell]
end

-- Whether `word` agrees with every profession of the character's that was opened: a yes to each recipe its
-- index names, and in one of them a taught recipe among those and a no to another.
function WITNESS.proved(self, professions, word)
    local proved = false
    for _, p in ipairs(professions) do
        local known, line = {}, ask(self.LevelingBookLine, self, p.line)
        for _, entry in ipairs(type(p.name) == "string" and ask(self.CraftKnownRecipes, self, p.name) or {}) do
            if type(entry) == "table" and type(entry.key) == "string" then known[entry.key] = true end
        end
        local taught, denied = false, false
        for _, r in ipairs(next(known) ~= nil and type(line) == "table" and line.recipes or {}) do
            local says = word(r.spell)
            if known["s:" .. r.spell] then
                if says ~= true then return false end
                taught = taught or not r.auto
            elseif says == false then
                denied = true
            end
        end
        proved = proved or (taught and denied)
    end
    return proved
end

-- The witness for one listing, or nil where it is off or no reader proves right.
function WITNESS.of(self, professions)
    if BBB.CRAFT_LEARN_SPELL_WITNESS ~= true or #professions == 0 then return nil end
    if not WITNESS.listen() then WITNESS.said = {} end
    for _, reader in ipairs(WITNESS.readers()) do
        local function word(spell) return WITNESS.word(reader, spell) end
        if WITNESS.proved(self, professions, word) then return word end
    end
    return nil
end

local function spellName(spellId)
    local spells = rawget(_G, "C_Spell")
    local name = BBB.PlainValue((ask(type(spells) == "table" and rawget(spells, "GetSpellName")
        or nil, spellId)))
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

function BBB:CraftLearnOffered()
    local version = gameVersion()
    return version == "retail" or version == "forever"
end

--- WoW Forever ships the whole recipe book; Retail lists only what an open profession window
--- showed.
function BBB:CraftLearnBookOffered()
    return gameVersion() == "forever" and callable(self.LevelingLearnable)
end

-- `Enum.ItemBind.OnAcquire`
local BIND_ON_PICKUP = 1

--- nil while the client has not loaded the item's data.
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

--- Where this character has `item`, a recipe's or another it needs once, and so pays nothing for: "bags" by
--- a CraftCarried() reading, else "bank" or "mail" by `places`, BBB:CraftStoredPlaces' answer for it; nil for
--- none. The lists to learn, the item's tooltip and the leveling routes (Leveling.lua) all ask it.
function BBB.CraftHeldAt(item, carried, places)
    local byId = type(carried) == "table" and carried.byId or nil
    local count = type(byId) == "table" and tonumber(byId[item]) or nil
    if count ~= nil and count > 0 then return "bags" end
    return type(places) == "table" and places[item] or nil
end

-- How a recipe item teaches: the one learn table the To learn rows and the item's tooltip
-- both price. `held` where this character has it (`at`, BBB.CraftHeldAt's), `place` "bank" or "mail" where
-- that is not in its bags.
local function itemLearn(skill, item, at, bop)
    return { kind = "item", skill = skill, item = item, held = at ~= nil,
        place = at ~= "bags" and at or nil, bop = bop == true or nil }
end

-- A recipe item is bought once: a paint prices it at what one costs now (CraftQuoteMemo's "once"),
-- whatever basis prices the materials.
local ONCE = setmetatable({}, { __index = function(held, item)
    held[item] = ask(BBB.LevelingBookRecipeOfItem, BBB, item) ~= nil and "once" or false
    return held[item]
end })

local function priceOnce(memo)
    if type(memo) == "table" and memo.basisFor == nil then memo.basisFor = ONCE end
end

local function pairsOf(list)
    local out = {}
    for i, g in ipairs(list) do out[i] = { itemId = g.item or g[1], qty = g.qty or g[2] } end
    return out
end

local function bookSource(p, entry)
    local r, learn = entry.recipe, entry.learn or {}
    local how
    if learn.kind == "trainer" then
        how = { kind = "trainer", skill = entry.from, seen = learn.seen == true,
            fee = learn.fee, at = learn.at, shared = learn.shared == true or nil }
    elseif learn.kind == "scroll" then
        how = itemLearn(entry.from, learn.item, learn.held and (learn.place or "bags") or nil, learn.bop)
    end
    local output = r.output
    return { key = "s:" .. entry.spell, name = spellName(entry.spell),
        resultItemId = output and (output.item or output[1]) or nil,
        resultQty = output and (output.qty or output[2]) or nil,
        reagents = pairsOf(r.reagents), produces = output and "item" or nil, profession = p.name,
        learn = how, state = entry.state, from = entry.from, skill = p.skill,
        yellow = r.yellow, grey = r.grey, scroll = r.scroll ~= nil and r.scroll.item or nil,
        -- By the way he can learn it, else by the book, where one whose recipe item is gone counts as an item's.
        taught = how ~= nil and how.kind or (r.scroll ~= nil or r.orphan == true) and "item" or "trainer" }
end

local function copyList(list)
    if type(list) ~= "table" then return nil end
    local out = {}
    for key, value in pairs(list) do out[key] = value end
    return out
end

-- Leaves out a row whose product or materials the window did not name.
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
    return { key = row.key, name = row.name,
        resultItemId = row.resultItemId, resultQty = row.resultQty,
        qtyUnknown = row.qtyUnknown == true, optionalSlot = row.optionalSlot == true,
        reagents = reagents, produces = "item", profession = line }
end

local function bookSources(self, memo, carried, out, all)
    local professions = ask(self.LevelingProfessions, self)
    professions = type(professions) == "table" and professions or {}
    local opts = { all = all, witness = WITNESS.of(self, professions) }
    local lists, unread, more = 0, 0, { next = {} }
    priceOnce(memo)
    for _, p in ipairs(professions) do
        local list, soonest, sure = ask(self.LevelingLearnable, self, p.line, memo, carried, opts)
        if type(list) == "table" then
            lists = lists + 1
            if soonest ~= nil and p.name ~= nil then more.next[p.name] = { skill = soonest, sure = sure == true } end
            for _, entry in ipairs(list) do out[#out + 1] = bookSource(p, entry) end
        else
            unread = unread + 1
            if more.unread == nil and ask(self.LevelingComesWithRecipe, self, p.line) then more.unread = p.name end
        end
    end
    return lists, unread, more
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

--- Returns sources, how many professions are known here, how many are not and, on WoW Forever,
--- `more`: `unread`, the first of the latter whose recipes are read once its window is opened, and
--- `next`, by profession name the skill its next recipe comes at (LevelingLearnable's last two
--- answers). On Retail a source has no `learn`: nothing there says what learning costs. `all` (WoW
--- Forever) lists the whole book, known recipes and those with no product or source included.
function BBB:CraftLearnSources(memo, carried, all)
    local out = {}
    if not self:CraftLearnOffered() then return out, 0, 0 end
    if callable(self.LevelingLearnable) then
        if type(carried) ~= "table" then carried = ask(self.CraftCarried, self) end
        return out, bookSources(self, memo, carried, out, all == true)
    end
    return out, windowSources(self, out)
end

-- ── Cost and payback ────────────────────────────────────────────────────────

-- What a merchant asks for recipe item `itemId` in Merchant's Favor, as gold: that Favor times
-- what one costs this character now (CraftFavor.lua), which is nothing where a crate pays back more
-- than it costs, `from` the figure that dates it. nil where no merchant showed it or nothing prices a
-- crate.
local function favorCost(self, itemId, memo)
    local count = whole((ask(self.LevelingFavorFact, self, itemId)), 1)
    if count == nil then return nil end
    local each, from = ask(self.FavorUnitCost, self, memo)
    if whole(each, 0) == nil then return nil end
    return { copper = each * count, basis = "favor", favor = count, from = from }
end

--- What learning costs, as a figure `{ copper, basis, at?, quote? }`, or nil: the fee a trainer asked
--- this character (basis "trainer", dated by that visit); for a recipe item nothing where he has it
--- ("held", with its `place`), else the cheaper of a merchant's price one of the player's characters saw
--- and the item's cheapest listing, since one is bought once, else what its Merchant's Favor comes to
--- ("favor"). Where nothing says a cost, as for every Retail source, the second answer is why: "trainer"
--- (none showed his fee), "favor" (the third is how much, worth no known gold), "sold" (by a merchant, at a
--- price nobody of the player's was told), "binds" (when picked up), "none" (nobody lists one) or nil.
function BBB:CraftLearnCost(learn, memo)
    if type(learn) ~= "table" then return nil end
    if learn.kind == "trainer" then
        local fee = learn.seen == true and whole(learn.fee, 0) or nil
        if fee == nil then return nil, "trainer" end
        return { copper = fee, basis = "trainer", at = whole(learn.at, 1),
            shared = learn.shared == true or nil }
    end
    if learn.kind ~= "item" then return nil end
    if learn.held == true then return { copper = 0, basis = "held", place = learn.place } end
    local item = whole(learn.item, 1)
    if item == nil then return nil end
    if type(memo) ~= "table" then memo = self:CraftQuoteMemo() end
    priceOnce(memo)
    local figure = ask(self.CraftQuote, self, item, memo, true)
    if type(figure) == "table" and whole(figure.copper, 0) ~= nil then return figure end
    figure = favorCost(self, item, memo)
    if figure ~= nil then return figure end
    local favor = whole((ask(self.LevelingFavorFact, self, item)), 1)
    if favor ~= nil then return nil, "favor", favor end
    if ask(self.SellerKnown, self, item) == true then return nil, "sold" end
    if learn.bop == true then return nil, "binds" end
    if type(memo.unlisted) == "table" and memo.unlisted[item] then return nil, "none" end
    return nil
end

-- What the Learn cost cell says in a figure's place, by CraftLearnCost's answers, or nil: where the
-- recipe item is held, its Merchant's Favor, or why nothing says a cost.
local WHY = {
    trainer = function() return label("CRAFT_LEARN_FILTER_TRAINER", "Trainer") end,
    sold = function() return label("VENDOR_COL_MERCHANT", "Merchant") end,
    binds = function() return label("CRAFT_LEARN_BINDS", "Bind on pickup") end,
    none = function() return label("CRAFT_NONE_LISTED", "none listed") end,
}

local function costWord(figure, why, favor)
    if figure ~= nil and figure.basis == "held" then return BBB.CraftHeldText(figure.place) end
    if figure ~= nil and figure.basis == "favor" then favor = figure.favor end
    if favor ~= nil then return BBB.FormatLabel("CRAFT_LEARN_FAVOR_CELL", "%s Favor", grouped(favor)) end
    return WHY[why] ~= nil and WHY[why]() or nil
end

--- A Merchant's Favor cost as one line: its words ("240 Merchant's Favor, about"), the gold to two
--- figures, since the crates past the first cost more, and the figure that dates it. The Favor alone,
--- with no gold to date, where a crate pays for itself.
function BBB:CraftLearnFavorLine(figure)
    local words = BBB.FormatLabel("CRAFT_LEVEL_FAVOR_COST", "%s Merchant's Favor", grouped(figure.favor))
    if figure.copper == 0 then return words, nil, nil end
    return BBB.FormatLabel("CRAFT_LEARN_FAVOR_ABOUT", "%s, about", words),
        ask(BBB.FarmRound, figure.copper) or figure.copper, figure.from
end

function BBB:CraftPaybackCrafts(cost, profit)
    cost, profit = whole(cost, 0), whole(profit, 1)
    if cost == nil or profit == nil then return nil end
    local crafts = math.floor(cost / profit)
    if crafts * profit < cost then crafts = crafts + 1 end
    if crafts < 1 then crafts = 1 end
    return crafts
end

-- False means unknown or free; "never" means a craft earns nothing.
local function paybackOf(self, cost, profit)
    if whole(cost, 1) == nil or type(profit) ~= "number" or profit ~= profit then return false end
    if profit <= 0 then return "never" end
    return self:CraftPaybackCrafts(cost, profit) or false
end

-- The recipe, plus one camp station where the craft needs one the character lacks. nil if either
-- has no price.
local function paidFor(figure, station, price)
    if type(figure) ~= "table" or (station ~= nil and type(price) ~= "table") then return nil end
    return figure.copper + (station ~= nil and price.copper or 0)
end

--- Where a To learn row's recipe item is, for its hover: "In your bags", "In your bank" or "In your
--- mail" where the character has it (and so pays nothing to learn it), else what a merchant last asked
--- for it in Merchant's Favor alone (in tokens, never gold), else nil.
function BBB:CraftLearnHeldText(row)
    local learn = type(row) == "table" and row.learn or nil
    if type(learn) ~= "table" or learn.kind ~= "item" then return nil end
    if learn.held == true then return BBB.CraftHeldText(learn.place) end
    return self:CraftLearnFavorText(learn.item)
end

-- ── Recipes behind a side, a standing or Merchant's Favor (WoW Forever) ──────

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
--- the side its recipe or recipe item is for, the standing and faction a reputation asks (the
--- client's own words), the specialisation or the character level its recipe item asks; nil where
--- none holds it back, or while the client has not named the specialisation. `row` carries
--- `spellId`, or a `key` "s:<spell>", and its `learn` for the item's name.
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
    if gate.kind == "spec" then
        local called = spellName(gate.spell)
        return called ~= nil and BBB.FormatLabel("TOOLTIP_RECIPE_STATION", "needs %s", called) or nil
    end
    if gate.kind == "level" then
        local item = type(row.learn) == "table" and row.learn.item or nil
        return item ~= nil and BBB.FormatLabel("CRAFT_LEVEL_HOW_LEVEL", "%s needs character level %d.",
            self:CraftReagentName({ itemId = item }), gate.level) or nil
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

function BBB:CraftLearnPaybackText(row)
    local payback = type(row) == "table" and row.payback or nil
    if payback == "never" then return label("CRAFT_LEARN_PAYBACK_NEVER", "Never") end
    if whole(payback, 1) == nil then return nil end
    if payback == 1 then return label("CRAFT_LEARN_PAYBACK_ONE", "1 craft") end
    return BBB.FormatLabel("CRAFT_LEARN_PAYBACK", "%s crafts", grouped(payback))
end

local function stampOf(figure)
    if figure.basis == "trainer" then return whole(figure.at, 1) end
    return (ask(BBB.CraftFigureStamp, BBB, figure))
end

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
        consider(BBB.CraftSaleFigure(sums))
    end
    consider(extra)
    consider(more)
    return oldest
end

--- Fills the learn half of a priced Recipes row (`row.math`, `row.profit`). It sets no figure
--- unless `memo` is still usable after the reads: a price source that closed between two of them
--- would mix figures of two sources. `learnWhy` is why there is no cost, `learnWord` what the cell
--- says in a figure's place ("240 Favor"), and `station` a camp station the craft needs and this
--- character lacks, whose price `payback` counts.
function BBB:CraftLearnAttach(row, memo, learn)
    if type(row) ~= "table" then return nil end
    if learn == nil then learn = row.learn end
    row.learn = type(learn) == "table" and learn or nil
    row.learnFigure, row.learnCost, row.payback, row.ageText, row.ageSaid = nil, false, false, nil, nil
    row.learnWhy, row.learnWord, row.station, row.stationFigure = nil, nil, nil, nil
    if not usable(self, memo) then return row end
    local figure, why, favor = self:CraftLearnCost(row.learn, memo)
    local station, price = ask(self.CraftStationLacked, self, row.lacks, memo)
    if not usable(self, memo) then return row end
    if figure ~= nil then row.learnFigure, row.learnCost = figure, figure.copper end
    row.learnWhy, row.learnWord = why, costWord(figure, why, favor)
    row.station, row.stationFigure = station, price
    row.payback = paybackOf(self, paidFor(figure, station, price), row.profit)
    -- A craft with an unknown cost shows no price in the row, so its parts must not date it.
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

--- The craft `itemId` teaches, priced through `memo`, or nil where it cannot be priced whole.
--- `known` is nil while the profession's recipes were never read. `profit` is nil where the product
--- binds when picked up and no merchant buys it; the cost is then all there is. `another`: what the
--- player's other characters make of the item (`RecipeItemCharacters`); set, this character needs
--- no such profession.
function BBB:RecipeItemCraft(itemId, memo, carried, another)
    local lineId, r = ask(self.LevelingBookRecipeOfItem, self, itemId)
    if lineId == nil or type(r) ~= "table" or r.output == nil then return nil end
    if another == nil and whole((ask(self.LevelingSkill, self, lineId)), 0) == nil then return nil end
    local known = knownIn(self, (ask(self.LevelingLineName, self, lineId)), r.spell)
    if type(memo) ~= "table" then memo = self:CraftQuoteMemo() end
    -- `make = false`: every material counts as bought, over the caller's own reads.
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
        local at = BBB.CraftHeldAt(itemId, carried)
            or BBB.CraftHeldAt(itemId, nil, (ask(self.CraftStoredPlaces, self, { [itemId] = true })))
        cost = self:CraftLearnCost(itemLearn(nil, itemId, at), memo)
        payback = paybackOf(self, paidFor(cost, station, price), sums.profit)
    end
    if not usable(self, memo) then return nil end
    return { known = known, math = sums, profit = sums.profit, station = station, stationFigure = price,
        cost = cost, payback = payback, oldest = oldestOf(sums, cost, price) }
end

-- ── Which of the player's other characters it is for ────────────────────────

-- nil where nothing can be said: no such profession, recipes never read, or a recipe that also asks
-- a reputation, a specialisation or a level, which cannot be checked for another character.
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

--- One line such as "Brenna can learn it · Cora needs skill 185 · +1", then "learn" if any of them
--- still lacks the recipe, else "knows". nil for an item that binds when picked up or that this
--- side cannot learn.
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

-- The client fills one tooltip many times over, so the last item's figures and words serve for
-- `CACHE_SECONDS`.
local held = { item = nil, basis = nil, at = nil, generation = nil, craft = nil, who = nil, seller = nil }
local generation = 0

local function forget() held.item = nil end

-- Who sells the recipe item elsewhere, in one line, while this character or, by `another`, one of the
-- player's others could still learn it: for gold where a merchant's price is what it costs.
local function sellerOf(self, itemId, another, memo)
    local lineId, r = ask(self.LevelingBookRecipeOfItem, self, itemId)
    local side = lineId ~= nil and r.scroll.side or nil
    if lineId == nil or (side ~= nil and side ~= ask(self.GetUploadFaction, self)) then return nil end
    if another ~= "learn" and (whole((ask(self.LevelingSkill, self, lineId)), 0) == nil
        or knownIn(self, (ask(self.LevelingLineName, self, lineId)), r.spell) ~= false) then
        return nil
    end
    local cost = self:CraftLearnCost(itemLearn(nil, itemId), memo)
    return (ask(self.SellerLine, self, itemId, forget, true, cost ~= nil and cost.basis == "vendor"))
end

local function frameTime()
    local now = BBB.PlainValue((ask(rawget(_G, "GetTime"))))
    if type(now) == "number" and now == now then return now end
    return nil
end

local function heldCraft(self, itemId)
    local basis, now = ask(self.CraftOverlayBasis, self), frameTime()
    if held.item == itemId and held.basis == basis and held.generation == generation
        and now ~= nil and held.at ~= nil and now >= held.at and now - held.at < CACHE_SECONDS then
        return held.craft, held.who, held.seller
    end
    local who, another = ask(self.RecipeItemCharacters, self, itemId)
    local memo = self:CraftQuoteMemo(basis, nil, true)
    local craft = self:RecipeItemCraft(itemId, memo, nil, another)
    -- A recipe already known, and of no use to another character, needs no figures.
    if craft ~= nil and craft.known == true and who == nil then craft = nil end
    held.item, held.basis, held.at = itemId, basis, now
    held.generation, held.craft, held.who = generation, craft, who
    held.seller = sellerOf(self, itemId, another, memo)
    return craft, who, held.seller
end

-- Only a clear no from the client counts; without one the recipe book decides.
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
    local craft, who, seller = heldCraft(BBB, itemId)
    if who ~= nil then write.note(who) end
    if seller ~= nil then write.note(seller) end
    if craft == nil then return end
    local profit, sums = craft.profit, craft.math
    if sums.never and sums.cost and (profit == nil or profit < 0) then
        -- A product that binds when picked up is worn or used, so what it costs is the useful
        -- figure.
        write.figure(label("TOOLTIP_RECIPE_COST", "cost per craft"), sums.cost)
    else
        local words = profit >= 0 and label("TOOLTIP_RECIPE_PROFIT", "profit per craft")
            or label("TOOLTIP_RECIPE_LOSS", "loss per craft")
        local way = BBB.CraftSaleWord(sums)
        if way ~= nil then words = BBB.FormatLabel("CRAFT_FIGURE_BASIS_AGED", "%s · %s", words, way) end
        write.figure(words, math.abs(profit))
    end
    if craft.cost and craft.cost.basis == "favor" then
        local words, copper = BBB:CraftLearnFavorLine(craft.cost)
        if copper ~= nil then write.figure(words, copper) else write.note(words) end
    end
    -- Left out until the client has loaded the station's name, which this hover asked for.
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

-- A client that cannot name its build while the files load reads as Retail until it can. Hook then
-- too: `RecipeTooltipOffered` asks again at each fill.
local hooked = false
if BBB.HAS_MODERN_TOOLTIP and (gameVersion() == "forever" or rawget(BBB, "INTERFACE") == nil) then
    hooked = ask(BBB.RegisterTooltipRows, BBB, recipeRows) == true
    local function sourcesMoved() generation = generation + 1 end
    ask(BBB.RegisterPriceSourcesListener, BBB, sourcesMoved)
    -- The player's own scan moves the figures but tells only this registry.
    ask(BBB.RegisterScanSnapshotListener, BBB, sourcesMoved)
end

function BBB:RecipeTooltipOffered()
    return hooked and gameVersion() == "forever"
end
