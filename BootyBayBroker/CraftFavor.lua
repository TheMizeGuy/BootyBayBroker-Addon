-- CraftFavor.lua — WoW Forever: what a Waylaid Crate costs for each Merchant's Favor it pays, less
-- the coins it pays back, and what a Craftsman's Writ costs for each point of reputation, worked out
-- here alone for the item tooltip's block (WaylaidTooltip.lua), Crafting's Favor tab
-- (UI/FavorFrame.lua) and the gold a recipe sold for Favor comes to (CraftLearn.lua); and what the
-- crates in the bags take, as the character's own need (Needs.lua). What is listed in fewer units than
-- it takes (ListedUnits.lua) is no way to fill one. It takes the table WaylaidData_Camelot.lua leaves
-- at load.
-- Every figure is CraftQueue.lua's quote through the caller's memo, so this file names no price
-- reader: it prices only the crates, bundles, writs and ordered items that table lists and what a
-- recipe the character knows makes them from. A crate is trusted only while its own text, as the
-- client words it, lists the table's bundles.
-- It writes the character's own list of crates and writs, from the player's press and down again as goods
-- come in, and with the character what that list is for; which writs it has handed in it hands to
-- CraftQueue.lua's copy of it. It searches nothing and buys nothing.
local _, BBB = ...

local label = BBB.LocaleLabel

local MAX_BUNDLES = 8
local MAX_LINES = 30
local FAVOR_CURRENCY = 3402
-- A max price stands at least this far over the price counted: listings climb while one crate is
-- filled, and a few copper must not stop the purchase.
local CAP_MARGIN = 1.15

local function callable(value) return type(value) == "function" end

local function fieldOf(object, key) return object[key] end

local function count(value)
    return type(value) == "number" and value >= 1 and value < 2 ^ 31 and value == math.floor(value)
end

local function share(value) return type(value) == "number" and value > 0 and value < 1 end

local function client(space, name)
    local ns = rawget(_G, space)
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(fieldOf, ns, name)
    if ok and callable(fn) then return fn end
    return nil
end

-- The first answer of a client call, or nil where the call is missing, raises or answers a secret.
local function asked(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

local function plainField(object, key)
    if type(object) ~= "table" or BBB.PlainValue(object) == nil then return nil end
    local ok, value = pcall(fieldOf, object, key)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

-- ── The shipped table ───────────────────────────────────────────────────────

-- Leaves out every malformed row. A crate row is item and quantity pairs; a writ row is rank, item,
-- quest and quantity.
local function takeData(data)
    local out = { crates = {}, writs = {}, sealed = {}, camps = {}, ranks = {} }
    if type(data) ~= "table" then return out end
    if type(data.crates) == "table" then
        for id, row in pairs(data.crates) do
            local n = type(row) == "table" and #row or 0
            local whole = count(id) and n >= 2 and n <= 2 * MAX_BUNDLES and n % 2 == 0
                and (row.favor == nil or count(row.favor)) and (row.coins == nil or count(row.coins))
                and (row.level == nil or count(row.level))
                and (row.odd == nil or type(row.odd) == "table")
                and (row.trades == nil or type(row.trades) == "table")
            for i = 1, n do whole = whole and count(row[i]) end
            if whole then out.crates[id] = row end
        end
    end
    for index, rank in ipairs(type(data.ranks) == "table" and data.ranks or {}) do
        if type(rank) ~= "table" or not count(rank.reputation) then break end
        out.ranks[index] = { reputation = rank.reputation, coins = count(rank.coins) and rank.coins or nil,
            level = count(rank.level) and rank.level or nil }
    end
    if type(data.writs) == "table" then
        for id, row in pairs(data.writs) do
            if count(id) and type(row) == "table" and out.ranks[row[1]] ~= nil and count(row[2])
                and count(row[3]) and count(row[4]) then
                out.writs[id] = row
            end
        end
    end
    for _, id in ipairs(type(data.sealed) == "table" and data.sealed or {}) do
        if count(id) then out.sealed[id] = true end
    end
    for side, camp in pairs(type(data.camps) == "table" and data.camps or {}) do
        if type(side) == "string" and type(camp) == "table" and count(camp.map) and count(camp.area)
            and share(camp.x) and share(camp.y) then
            out.camps[side] = camp
        end
    end
    return out
end

local D
do
    local ok, held = pcall(takeData, rawget(BBB, "_waylaidData"))
    D = ok and held or takeData(nil)
end
BBB._waylaidData = nil

--- True on WoW Forever alone, the one client that ships the table.
function BBB:FavorOffered() return next(D.crates) ~= nil end

function BBB:FavorKind(id)
    if D.crates[id] ~= nil then return "crate" end
    if D.writs[id] ~= nil then return "writ" end
    if D.sealed[id] ~= nil then return "sealed" end
    return nil
end

-- The most units one crate or writ takes of each item; a crate counts as several, since a player
-- fills any number of them.
local mostTaken = {}
do
    local function takes(item, units) mostTaken[item] = math.max(mostTaken[item] or 0, units) end
    for id, crate in pairs(D.crates) do
        takes(id, 2)
        for i = 1, #crate, 2 do takes(crate[i], crate[i + 1]) end
    end
    for id, writ in pairs(D.writs) do
        takes(id, 1)
        takes(writ[2], writ[4])
    end
end

--- That table, for ListedUnits.lua, which counts how many of each stand listed. Shared: read it only.
function BBB:FavorGoods() return mostTaken end

--- `rank` is 1 to 3. `coins` is the most the writ's pouch holds, in copper, or nil where not known.
function BBB:FavorRankPays(rank) return D.ranks[rank] end

-- ── The currency ────────────────────────────────────────────────────────────

local function favorInfo()
    local info = asked(client("C_CurrencyInfo", "GetCurrencyInfo"), FAVOR_CURRENCY)
    return type(info) == "table" and info or nil
end

local favorName = nil

--- The currency's name as the client spells it, or the locale's word until the client answers.
function BBB:FavorWord()
    if favorName ~= nil then return favorName end
    local name = plainField(favorInfo(), "name")
    if type(name) == "string" and name ~= "" and #name <= 64 and not name:find("|", 1, true) then
        favorName = name
        return name
    end
    return label("WAYLAID_FAVOR", "Merchant's Favor")
end

function BBB:FavorHeld()
    local held = plainField(favorInfo(), "quantity")
    if type(held) ~= "number" or held < 0 or held >= 2 ^ 31 or held ~= math.floor(held) then
        return nil
    end
    return held
end

-- ── A crate's own lines ─────────────────────────────────────────────────────

-- The bundle lines last read, overwritten by each reading: the quantities and the game's own words.
local quantities, words = {}, {}
-- The client's names for those bundles, lower-cased.
local names = {}

local function uncoloured(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", ""))
end

-- Adds the bundle lines in `text` after the `n` already read and answers the new count. A line is
-- "- 20 Tin Ore"; one German line opens with "-:", and Chinese has no space after the quantity.
local function addPieces(text, n)
    for piece in uncoloured(text):gmatch("[^\r\n]+") do
        local quantity = piece:match("^%s*%-:?%s*(%d+)%s*[^%s%d]")
        if quantity then
            n = n + 1
            if n > MAX_BUNDLES then return n end
            quantities[n] = tonumber(quantity)
            words[n] = piece:match("^%s*%-:?%s*(.-)%s*$")
        end
    end
    return n
end

-- Nil for a name the client has not loaded yet. It is asked to load it, so a later reading can
-- succeed.
local function clientName(item)
    local read = client("C_Item", "GetItemNameByID") or rawget(_G, "GetItemInfo")
    local name = asked(read, item)
    if type(name) == "string" and name ~= "" then return name end
    local load = client("C_Item", "RequestLoadItemDataByID")
    if load ~= nil then pcall(load, item) end
    return nil
end

-- Only an English client's crate text carries item names verbatim. Kept once read: the language
-- cannot change in a session.
local english = nil
local function englishClient()
    if english ~= nil then return english end
    local locale = asked(rawget(_G, "GetLocale"))
    if type(locale) ~= "string" then return false end
    english = locale == "enUS" or locale == "enGB"
    return english
end

-- Nil while a name is not loaded. In every language, a line holding another bundle's name means the
-- order differs. On an English client, a line with no name beside a line with its own means another
-- item stands there. Elsewhere names are inflected, so a line with no name is judged by its
-- quantity alone.
local function namesAgree(row, n)
    local loaded = true
    for i = 1, n do
        local name = clientName(row[2 * i - 1])
        names[i] = name and name:lower() or false
        if not name then loaded = false end
    end
    if not loaded then return nil end
    local own, bare = 0, 0
    for i = 1, n do
        local text = words[i]:lower()
        if text:find(names[i], 1, true) then
            own = own + 1
        else
            for j = 1, n do
                if j ~= i and text:find(names[j], 1, true) then return false end
            end
            bare = bare + 1
        end
    end
    return own == 0 or bare == 0 or not englishClient()
end

-- Answers the number of bundle lines, or nil where the tooltip data cannot be read.
local function readBundles(data)
    local lines, n = plainField(data, "lines"), 0
    if type(lines) ~= "table" then return nil end
    for i = 1, MAX_LINES do
        local okLine, raw = pcall(fieldOf, lines, i)
        if not okLine then return nil end
        if type(raw) == "nil" then break end
        local line = BBB.PlainValue(raw)
        if type(line) ~= "table" then return nil end
        local okText, rawText = pcall(fieldOf, line, "leftText")
        if not okText then return nil end
        local text = BBB.PlainValue(rawText)
        if type(rawText) ~= "nil" and text == nil then return nil end
        if type(text) == "string" then
            n = addPieces(text, n)
            if n > MAX_BUNDLES then return n end
        end
    end
    return n
end

local function bundlesAgree(row, n)
    if n * 2 ~= #row then return false end
    for i = 1, n do
        if quantities[i] ~= row[2 * i] then return false end
    end
    return namesAgree(row, n)
end

--- True, false, or nil while a bundle's name is not loaded. Quantities alone are not enough: two
--- equal ones swapped, or another item at the same quantity, would price a line by the wrong item.
--- `lineText`, where given, must hold every bundle by itself.
function BBB:FavorTextAgrees(id, data, lineText)
    local row = D.crates[id]
    if row == nil then return false end
    local n
    if lineText ~= nil then
        n = type(lineText) == "string" and addPieces(lineText, 0) or nil
    else
        n = readBundles(data)
    end
    if n == nil then return false end
    return bundlesAgree(row, n)
end

--- Bundle `i` of the crate `FavorTextAgrees` last read, in the game's words ("20 Tin Ore").
function BBB:FavorLineWords(i) return words[i] end

--- The sentence `text` opens with where only bundle lines follow it, else nil.
function BBB:FavorLineLead(text)
    if type(text) ~= "string" then return nil end
    local lead = nil
    for piece in uncoloured(text):gmatch("[^\r\n]+") do
        local bundle = piece:find("^%s*%-:?%s*%d+%s*[^%s%d]") ~= nil
        if lead == nil then
            if bundle then return nil end
            lead = piece
        elseif not bundle and piece:find("%S") then
            return nil
        end
    end
    return lead
end

-- Crates whose text has agreed once: the client's text does not change in a session.
local agreed = {}

-- Nil while the client has not loaded the crate's text or a bundle's name.
local function crateAgrees(id)
    if agreed[id] then return true end
    local n = readBundles(asked(client("C_TooltipInfo", "GetItemByID"), id))
    if n == nil or n == 0 then return nil end
    local answer = bundlesAgree(D.crates[id], n)
    if answer then agreed[id] = true end
    return answer
end

-- ── What one crate or writ costs ────────────────────────────────────────────

-- The client counts the bags and the reagent bag, never a bank. Asking item by item means no draw
-- walks the bags.
local function carriedOf(item)
    local n = asked(client("C_Item", "GetItemCount") or rawget(_G, "GetItemCount"), item)
    return count(n) and n or 0
end

-- The min buyout beside a market value figure, or nil where nobody lists the item.
local function listedAt(figure) return type(figure.quote) == "table" and figure.quote.buyout or nil end

-- Whether a figure is only what an item nobody lists would be worth.
local function unlisted(figure) return figure.basis == "market" and listedAt(figure) == nil end

-- How many units of `item` stand listed, where fewer than `quantity` do, then when they were counted;
-- nil where enough do, where nothing as new as `figure` counted them, and for a merchant's goods.
local function fewer(self, item, figure, quantity)
    if type(figure.quote) ~= "table" or not callable(self.ListedUnits) then return nil end
    local n, at = self:ListedUnits(item, figure.quote)
    if n == nil or n >= quantity then return nil end
    return n, at
end

-- Whether `quantity` of `item` can be had at `figure` now: at its min buyout, from a merchant,
-- at a market value something stands listed no dearer than, or made from materials whose rest, past
-- what is held (`holds(item)`), each can be had. A market value beside no listing, or beside a listing
-- nothing supports the price of, is a worth and no offer, and so is a price fewer units stand at.
local function forSale(self, item, figure, quantity, holds)
    if type(figure) ~= "table" then return false end
    if figure.basis == "made" then
        local crafts = math.ceil(quantity / (tonumber(figure.makes) or 1))
        for _, part in ipairs(type(figure.parts) == "table" and figure.parts or {}) do
            local id = part.pricedId or part.itemId
            local short = (tonumber(part.qty) or 1) * crafts - holds(id)
            if short > 0 and not forSale(self, id, part.figure, short, holds) then return false end
        end
        return true
    end
    if figure.basis == "market" then
        local buyout = listedAt(figure)
        if buyout == nil or buyout > figure.copper then return false end
    end
    return fewer(self, item, figure, quantity) == nil
end

-- The cost of making one `item`, even where buying it is cheaper, or nil.
local function madeOf(self, item, memo)
    local part = self:CraftRowMath({ reagents = { { itemId = item, qty = 1 } } }, memo).parts[1]
    return part and part.made or nil
end

-- The cheaper of bought and made, `quantity` of it in whole crafts (BBB:CraftMadePays), or the other
-- one where the cheaper cannot be had now. Where neither can, what the item would be worth, or false.
local function figureOf(self, item, quantity, memo, holds)
    local figure = self:CraftQuote(item, memo, true, true) or false
    if not figure or quantity <= 0 then return figure end
    local bought = figure.basis == "made" and self:CraftQuote(item, memo, true) or nil
    if bought ~= nil and not self:CraftMadePays(figure, quantity, bought.copper * quantity, memo) then
        figure = bought
    end
    if forSale(self, item, figure, quantity, holds) then return figure end
    if figure.basis == "made" then return bought or false end
    local made = madeOf(self, item, memo)
    return made ~= nil and forSale(self, item, made, quantity, holds) and made or figure
end

--- Drops trailing zero coins, so a round sum reads "2s 50c" or "1g". Nil where it cannot be
--- written.
function BBB:FavorCoins(copper)
    local text = self:FormatMoneyIcons(copper)
    if type(text) ~= "string" then return nil end
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    return (text:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", ""))
end

function BBB:FavorBasisText(text, basis)
    if basis == "market" then
        return BBB.FormatLabel("WAYLAID_BASIS_MARKET", "%s · market value", text)
    elseif basis == "vendor" then
        return BBB.FormatLabel("WAYLAID_BASIS_VENDOR", "%s · vendor", text)
    elseif basis == "made" then
        return BBB.FormatLabel("WAYLAID_BASIS_MADE", "%s · made", text)
    end
    return text
end

-- Compares the worth of the whole bundle, held units included, because what is held could be sold.
-- On a tie, the bundle with the larger share already held is cheaper.
local function cheaper(into, i, j)
    if into.whole[i] ~= into.whole[j] then return into.whole[i] < into.whole[j] end
    return into.have[i] * into.quantity[j] > into.have[j] * into.quantity[i]
end

local PARTS = { "item", "quantity", "figure", "have", "stand", "whole", "cost", "few", "counted" }

local function reading()
    local into = {}
    for _, part in ipairs(PARTS) do into[part] = {} end
    return into
end

-- One thing a crate can be filled with or a writ asks for, into place `i` of `into`: `stand`
-- "held" (all of it), "none" where nobody lists it, "few" where fewer units are listed than are lacking
-- (`few` of them, `counted` then), the figure's basis otherwise ("buyout", "vendor", "made" or "market"),
-- or false where nothing prices it; `cost` what is left to buy at its figure; and `whole` the worth of all
-- of it, held units too, false for a thing that cannot be had at its figure.
local function take(self, into, i, item, quantity, memo, holds)
    local have = math.min(quantity, holds(item))
    local lacking = quantity - have
    local figure = figureOf(self, item, lacking, memo, holds)
    local stand, few, counted = false, nil, nil
    if lacking == 0 then
        stand = "held"
    elseif figure then
        few, counted = fewer(self, item, figure, lacking)
        stand = (few == 0 or unlisted(figure)) and "none" or few and "few" or figure.basis
    end
    local cost = figure and stand ~= "none" and stand ~= "few" and figure.copper * lacking or false
    if stand == "held" then cost = 0 end
    into.item[i], into.quantity[i], into.figure[i], into.have[i] = item, quantity, figure, have
    into.stand[i], into.cost[i] = stand, cost
    into.few[i], into.counted[i] = stand == "few" and few, stand == "few" and counted
    into.whole[i] = figure and (stand == "held" or forSale(self, item, figure, lacking, holds))
        and figure.copper * quantity or false
end

-- The coins that come off what a crate or a writ costs: a crate's. The most a writ's pouch can hold is
-- no promise, so none of it does.
local function comesOff(cost) return not cost.upTo and cost.coins or 0 end

--- Prices `times` (one where nil) of crate or writ `id`, reusing `into` where given; per-bundle
--- fields are `take`'s. `best` is the cheapest bundle that can be had, by whole worth. `mark` is
--- set only where `best` is also the least to buy now and there is a choice. `own` is one crate's
--- or writ's own figure. `coins` is nil where not known, and with `upTo` the most a writ's pouch
--- can hold. `each` is the unrounded copper for one of `pays`, under zero where a crate's coins
--- come to more.
function BBB:FavorCost(id, memo, into, holds, times)
    into = into or reading()
    holds, times = holds or carriedOf, times or 1
    local crate, writ = D.crates[id], D.writs[id]
    local n, odd
    if crate ~= nil then
        n, odd = #crate / 2, crate.odd
        into.pays, into.coins = crate.favor and crate.favor * times, crate.coins and crate.coins * times
        for i = 1, n do take(self, into, i, crate[2 * i - 1], crate[2 * i] * times, memo, holds) end
    elseif writ ~= nil then
        local rank = D.ranks[writ[1]]
        n, into.pays, into.coins = 1, rank.reputation * times, rank.coins and rank.coins * times
        take(self, into, 1, writ[2], writ[4] * times, memo, holds)
    else
        return nil
    end
    for i = n + 1, #into.item do
        for _, part in ipairs(PARTS) do into[part][i] = nil end
    end
    into.n, into.upTo = n, writ ~= nil
    into.best, into.mark, into.sum, into.each = nil, nil, nil, nil
    local least, ranked, buying = nil, 0, false
    for i = 1, n do
        if into.whole[i] then
            ranked = ranked + 1
            if into.cost[i] > 0 then buying = true end
            if least == nil or into.cost[i] < least then least = into.cost[i] end
            if into.best == nil or cheaper(into, i, into.best) then into.best = i end
        end
    end
    local best = into.best
    if ranked > 1 and buying and into.cost[best] == least then into.mark = best end
    into.own = self:CraftQuote(id, memo, true)
    if into.pays and best and not (odd and odd[into.item[best]]) then
        local total = into.whole[best] + (into.own and into.own.copper * times or 0)
        if total > 0 then into.sum, into.each = total, (total - comesOff(into)) / into.pays end
    end
    return into
end

--- A cost for each Favor or point (FavorCost's `each`) as every surface draws it: whole copper, a
--- cost never under one, and under nothing where the coins a crate pays back come to more.
function BBB:FavorEach(cost)
    local each = type(cost) == "table" and cost.each or nil
    if each == nil then return nil end
    local whole = math.floor(each + 0.5)
    return each > 0 and math.max(1, whole) or whole
end

--- The sum behind it in one clause: what the crate or writ and its goods come to, less a crate's coins
--- back, with the most a writ's pouch can hold, or that the coins are not known. With no such cost, the
--- coins alone; nil with neither.
function BBB:FavorSumText(cost)
    local sum = cost.sum and self:FavorCoins(math.floor(cost.sum + 0.5)) or nil
    local back = cost.coins and self:FavorCoins(cost.coins) or nil
    if back == nil then
        return sum and BBB.FormatLabel("WAYLAID_SUM_UNKNOWN", "%s in all · coins back: not known", sum) or nil
    elseif cost.upTo then
        return sum and BBB.FormatLabel("WAYLAID_SUM_UP_TO", "%s in all, up to %s back", sum, back)
            or BBB.FormatLabel("WAYLAID_COINS_UP_TO", "up to %s back", back)
    end
    return sum and BBB.FormatLabel("WAYLAID_SUM_BACK", "%s in all, less %s back", sum, back)
        or BBB.FormatLabel("WAYLAID_COINS_BACK", "%s back", back)
end

-- ── The tab's rows ──────────────────────────────────────────────────────────

-- Quests of writs handed in this session: `IsQuestFlaggedCompleted` can lag behind
-- `QUEST_TURNED_IN`.
local handedIn = {}

-- Whether this character has handed the writ of row `writ` in, as the client plainly says; else nil.
local function handed(writ)
    if handedIn[writ[3]] then return true end
    local says = asked(client("C_QuestLog", "IsQuestFlaggedCompleted"), writ[3])
    if type(says) == "boolean" then return says end
    return nil
end

--- A writ can be handed in once a character. True only where the client plainly says so.
function BBB:FavorDone(id)
    local writ = D.writs[id]
    return writ ~= nil and handed(writ) == true
end

local function characterLevel()
    local level = asked(rawget(_G, "UnitLevel"), "player")
    return type(level) == "number" and level or nil
end

-- The level the lowest writs ask for.
local LOWEST = math.huge
for _, rank in ipairs(D.ranks) do LOWEST = math.min(LOWEST, rank.level or math.huge) end

-- The first item id and the digits of a text of BBB:FavorWritsText; nil for a text of another shape.
local function digitsOf(text)
    local first, digits = (type(text) == "string" and text or ""):match("^(%d+):([01]+)$")
    return tonumber(first), digits
end

-- The writs such a text names, as a set.
local function writsIn(text)
    local done, first, digits = {}, digitsOf(text)
    for i = 1, first and math.min(#digits, 1000) or 0 do
        local id = first + i - 1
        if digits:sub(i, i) == "1" and D.writs[id] ~= nil then done[id] = true end
    end
    return done
end

--- Every writ this character has handed in, with those `before` (such a text) names, for the copy the
--- player's other characters read (CraftQueue.lua): the first one's item id, then a digit for each
--- item id from it on, 1 for one done. A single 0 where the client says it did none, so that a
--- character of a level that can do one is told from one never asked; nil for none on any other.
function BBB:FavorWritsText(before)
    local done, first, last, said = writsIn(before), math.huge, 0, true
    for id, writ in pairs(D.writs) do
        local has = done[id] or handed(writ)
        if has then
            done[id], first, last = true, math.min(first, id), math.max(last, id)
        elseif has == nil then
            said = false
        end
    end
    local digits = {}
    for id = first, last do digits[#digits + 1] = done[id] and "1" or "0" end
    if #digits > 0 then return ("%d:%s"):format(first, table.concat(digits)) end
    return said and (characterLevel() or 0) >= LOWEST and "1:0" or nil
end

--- Which of the player's characters of this side have handed writ `id` in and which have not yet, of
--- those whose level may take it: "Anna done · Brenna, Cora not yet". The one playing is named only
--- while it has not, since one it has done says so by itself. Nil where no other character's copy
--- says either.
function BBB:FavorWhoText(id)
    local writ = D.writs[id]
    if writ == nil or not callable(self.OwnCharacters) or not callable(self.CraftKnownWrits) then return nil end
    local list, others = self:OwnCharacters(), false
    if callable(self.CallOwnCharacters) then self:CallOwnCharacters(list) end
    local done, waiting = {}, {}
    for _, c in ipairs(list) do
        local has
        if c.self then
            has = handed(writ)
        else
            local first, digits = digitsOf(self:CraftKnownWrits(c.key))
            local at = first and id - first + 1 or nil
            if at ~= nil then has = at >= 1 and digits:sub(at, at) == "1" end
        end
        local into = has and done or nil
        if has == false and (c.level or 0) >= (D.ranks[writ[1]].level or 0) then into = waiting end
        if into ~= nil and not (c.self and has) then
            into[#into + 1] = BBB.SafeEcho(c.called or c.name, 48)
            others = others or not c.self
        end
    end
    if not others then return nil end
    local parts = {}
    if done[1] then
        parts[1] = BBB.FormatLabel("CRAFT_FAVOR_WHO_DONE", "%s done", table.concat(done, ", "))
    end
    if waiting[1] then
        parts[#parts + 1] = BBB.FormatLabel("CRAFT_FAVOR_WHO_WAITS", "%s not yet", table.concat(waiting, ", "))
    end
    return table.concat(parts, BBB.JoinSeparator())
end

-- The player's other characters of this faction that have handed writs in, last seen first.
local function othersDone(self)
    local out = {}
    for _, c in ipairs(callable(self.OwnCharacters) and self:OwnCharacters() or {}) do
        local text = not c.self and callable(self.CraftKnownWrits) and self:CraftKnownWrits(c.key) or nil
        if text ~= nil then out[#out + 1] = { name = c.name, done = writsIn(text) } end
    end
    return out
end

-- True only where the client plainly says the quest is taken.
local function accepted(id)
    local writ = D.writs[id]
    return writ ~= nil and asked(client("C_QuestLog", "IsOnQuest"), writ[3]) == true
end

-- What this character holds outside its bags: banks and mailbox, what it bought and has not collected
-- among it. A writ whose quest is taken counts as held, whatever the client did with the item.
local function storedOf(self, wanted)
    local stored = callable(self.CraftStoredCounts) and self:CraftStoredCounts(wanted) or {}
    local out = {}
    for id in pairs(wanted) do
        local place = type(stored[id]) == "table" and stored[id] or {}
        local taken = accepted(id)
        out[id] = { bank = (tonumber(place.bank) or 0) + (taken and 1 or 0), accepted = taken }
    end
    return out
end

local function inBags(carried, item)
    return type(carried.byId) == "table" and tonumber(carried.byId[item]) or 0
end

-- Units a fill can use now: stacks the player locked do not count.
local function free(carried, item)
    local locked = type(carried.heldById) == "table" and tonumber(carried.heldById[item]) or 0
    return math.max(0, inBags(carried, item) - locked)
end

-- One row of the tab. `ready` is how many can be filled or handed in from the bags; `pick` is the
-- bundle counted: one whole in the bags, else one held whole elsewhere, else the best, else the one
-- listed in nearly as many units as it takes. `few` is how many units of that are listed, and
-- `counted` when, where nothing else is missing. `had` is whether both the crate or writ and a
-- bundle can be had, and only then does `each` stand. `unlisted` means nobody lists the crate or
-- writ, or anything it takes. `agrees` is nil while the client loads the crate's text.
local function rowOf(self, id, memo, carried, stored, level)
    local crate, writ = D.crates[id], D.writs[id]
    local function holds(item)
        return inBags(carried, item) + (stored[item] and stored[item].bank or 0)
    end
    local row = { kind = crate and "crate" or "writ", id = id, holds = holds, held = holds(id),
        rank = writ and writ[1] or nil, level = crate and crate.level or nil }
    if writ then row.level = D.ranks[writ[1]].level end
    local cost = self:FavorCost(id, memo, nil, holds)
    row.cost, row.pick = cost, cost.best or 1
    row.above = level ~= nil and row.level ~= nil and level < row.level
    if crate then row.agrees = crateAgrees(id) else row.agrees = true end
    local function leads(i, over)
        return over == nil or (cost.whole[i] and cost.whole[over] and cheaper(cost, i, over))
    end
    local fills, readyAt, heldAt = 0, nil, nil
    for i = 1, cost.n do
        local whole = math.floor(free(carried, cost.item[i]) / cost.quantity[i])
        fills = fills + whole
        if whole > 0 and leads(i, readyAt) then readyAt = i end
        if cost.stand[i] == "held" and leads(i, heldAt) then heldAt = i end
    end
    row.ready = math.min(free(carried, id) + (stored[id].accepted and 1 or 0), fills)
    if writ then row.ready = math.min(row.ready, 1) end
    row.pick = readyAt or heldAt or row.pick
    local own = row.held > 0 or forSale(self, id, cost.own, 1, holds)
    if cost.best == nil and row.pick ~= readyAt and row.pick ~= heldAt then
        local nearest = 0
        for i = 1, cost.n do
            local near = cost.few[i] and cost.few[i] / (cost.quantity[i] - cost.have[i]) or 0
            if near > nearest then nearest, row.pick = near, i end
        end
        if own and nearest > 0 then row.few, row.counted = cost.few[row.pick], cost.counted[row.pick] end
    end
    row.had = cost.best ~= nil and own
    local unsold = 0
    for i = 1, cost.n do unsold = unsold + (cost.stand[i] == "none" and 1 or 0) end
    row.unlisted = unsold == cost.n or row.held == 0 and type(cost.own) == "table"
        and (unlisted(cost.own) or fewer(self, id, cost.own, 1) ~= nil)
    if row.agrees == false then
        row.ready, row.few, row.counted = 0, nil, nil
    elseif row.had then
        row.each = self:FavorEach(cost)
    end
    return row
end

-- Ready first, then the cheapest for each Favor or point, then those with a half nobody sells or
-- prices, those with too few of it listed after them, and above the character's level last; the writs
-- another character has done stand after them all on one that has done none itself; the item id settles
-- a tie.
local function before(a, b)
    if a.behind ~= b.behind then return b.behind == true end
    if a.above ~= b.above then return b.above end
    if (a.ready > 0) ~= (b.ready > 0) then return a.ready > 0 end
    if (a.each ~= nil) ~= (b.each ~= nil) then return a.each ~= nil end
    if (a.few ~= nil) ~= (b.few ~= nil) then return b.few ~= nil end
    if a.each ~= nil and a.cost.each ~= b.cost.each then return a.cost.each < b.cost.each end
    return a.id < b.id
end

--- The rows of the Favor tab's list `kind` ("crate", every one of them, or "writ", those this
--- character has not handed in) in the order it lists them, for one paint: `memo` its price memo
--- (a fresh one where nil), left on `rows.memo`, `carried` its CraftCarried() reading.
--- `rows.figures`, whether prices may be shown (no row then has an `each` or a `few`); for writs, `rows.done`
--- of `rows.total` are handed in, and a row's `doneBy` names another of the player's characters that
--- has.
function BBB:FavorRows(kind, memo, carried)
    memo = memo or self:CraftQuoteMemo()
    local rows = { done = 0, total = 0, figures = false, memo = memo }
    if type(carried) ~= "table" then return rows end
    local shipped = kind == "writ" and D.writs or D.crates
    local ids, wanted = {}, {}
    for id, row in pairs(shipped) do
        rows.total = rows.total + 1
        if kind == "writ" and self:FavorDone(id) then
            rows.done = rows.done + 1
        else
            ids[#ids + 1], wanted[id] = id, true
            if kind == "writ" then
                wanted[row[2]] = true
            else
                for i = 1, #row, 2 do wanted[row[i]] = true end
            end
        end
    end
    local stored, level = storedOf(self, wanted), characterLevel()
    for _, id in ipairs(ids) do rows[#rows + 1] = rowOf(self, id, memo, carried, stored, level) end
    for _, c in ipairs(kind == "writ" and othersDone(self) or {}) do
        for _, row in ipairs(rows) do
            if row.doneBy == nil and c.done[row.id] then
                row.doneBy, row.behind = c.name, rows.done == 0 or nil
            end
        end
    end
    rows.figures = self:CraftQuotesUsable(memo)
    if not rows.figures then
        for _, row in ipairs(rows) do row.each, row.few, row.counted = nil, nil, nil end
    end
    table.sort(rows, before)
    return rows
end

--- The row whose Favor costs this character least now, among crates within its level that have a
--- price of their own, or nil. It reads every crate and its goods, so it runs only when asked and
--- once a `memo`.
function BBB:FavorCheapest(memo)
    -- False means "none", so that answer is kept too.
    local held = nil
    if type(memo) == "table" then held = memo.favorUnit end
    if held == nil then
        held = false
        local rows = self:FavorOffered() and callable(self.CraftCarried)
            and self:FavorRows("crate", self:CraftQuoteMemo(), self:CraftCarried()) or {}
        for _, row in ipairs(rows) do
            if row.each ~= nil and row.cost.own and not row.above and (held == false or row.each < held.each) then
                held = row
            end
        end
        if type(memo) == "table" then memo.favorUnit = held end
    end
    return held or nil
end

--- What one Merchant's Favor costs this character now, whole copper: that crate's, nothing where it
--- pays back more than it costs, and the oldest figure it is worked from; nil with none.
function BBB:FavorUnitCost(memo)
    local row = self:FavorCheapest(memo)
    if row == nil then return nil end
    return math.max(0, row.each), self:FavorOldest(row)
end

function BBB:FavorOldest(row)
    local cost = row.cost
    local oldest, oldestAt = nil, nil
    for _, figure in ipairs({ cost.best and cost.figure[cost.best] or false, cost.own or false }) do
        local from = figure and figure.basis == "made" and figure.from or figure
        if from then
            local at = callable(self.CraftFigureStamp) and self:CraftFigureStamp(from) or nil
            if oldest == nil or (at ~= nil and (oldestAt == nil or at < oldestAt)) then
                oldest, oldestAt = from, at
            end
        end
    end
    return oldest
end

-- ── Where sealed crates go ──────────────────────────────────────────────────

local function placeName(value)
    if type(value) ~= "string" or value == "" or #value > 120 then return nil end
    return callable(BBB.SafeEcho) and BBB.SafeEcho(value, 120) or value
end

--- Where this character's side hands its sealed crates in, in the shape BBB:TravelTo and
--- BBB:PinPlace take (`name` and `zone` the client's own words, `near` true where the camp stands
--- beside that place, `who` the person there, once one of the player's characters handed one in), or nil.
function BBB:FavorCamp()
    local camp = D.camps[self:GetUploadFaction() or ""]
    if camp == nil then return nil end
    local place = placeName(asked(client("C_Map", "GetAreaInfo"), camp.area))
    local zone = placeName(plainField(asked(client("C_Map", "GetMapInfo"), camp.map), "name"))
    if place == nil and zone == nil then return nil end
    return { name = place or "", zone = zone, uiMapID = camp.map, x = camp.x, y = camp.y,
        near = camp.near == true, who = callable(self.CrateTaker) and placeName(self:CrateTaker()) or nil }
end

--- What a search finds `row` by that no name on it says, each on a line of its own: the professions that
--- gather or make what it takes, and for a crate the place and the zone it is handed in at.
function BBB:FavorElsewhere(row)
    local out, crate = {}, D.crates[row.id]
    local function trades(lines)
        for _, line in ipairs(lines or {}) do
            out[#out + 1] = callable(self.LevelingLineName) and self:LevelingLineName(line) or nil
        end
    end
    trades(crate and crate.trades)
    for i = 1, row.cost.n do
        trades(callable(self.LevelingBookLinesMaking) and self:LevelingBookLinesMaking(row.cost.item[i]) or nil)
    end
    local camp = crate and self:FavorCamp() or nil
    if camp ~= nil then out[#out + 1] = camp.name .. "\n" .. (camp.zone or "") end
    return table.concat(out, "\n")
end

--- The camp in one clause, "Hand in to Marcy Baker at Three Corners, Redridge Mountains", without the
--- person where not known, or nil.
function BBB:FavorCampText(camp)
    if camp == nil or not callable(self.PlaceWhereText) then return nil end
    local where = self:PlaceWhereText(camp)
    if where == nil then return nil end
    if camp.who and camp.near then
        return BBB.FormatLabel("WAYLAID_HAND_IN_TO_NEAR", "Hand in to %s near %s", camp.who, where)
    elseif camp.who then
        return BBB.FormatLabel("WAYLAID_HAND_IN_TO", "Hand in to %s at %s", camp.who, where)
    end
    if camp.near then return BBB.FormatLabel("WAYLAID_HAND_IN_NEAR", "Hand in near %s", where) end
    return BBB.FormatLabel("WAYLAID_HAND_IN", "Hand in at %s", where)
end

-- ── Shop this ───────────────────────────────────────────────────────────────

--- The shopping list this character's crates and writs and their goods go on: one of its own, so what the
--- craft queue wrote on the crafting menu's is never counted as this errand's.
function BBB:FavorListName()
    local name = label("WAYLAID_FAVOR", "Merchant's Favor")
    return callable(self.ShoppingPressList) and self:ShoppingPressList(name) or name
end

-- What Shop this was last pressed for, by crate or writ: how many (`times`), the thing they take (`item`,
-- `quantity` of it for one), the `figure` it was counted at, whether that was a made one (`made`) and whether
-- any of them was held or bought since (`had`): then none left means they are used. Kept with the character
-- as "id:times:item:flags", in the order of their presses, the oldest going past the cap; read once a
-- session, the figure of a made thing again as it is asked for.
local FAVOR_ERRANDS_MAX = 80
local ERRANDS_VERSION = 1
local kept = nil

local function errandStore(create)
    local ok, db = pcall(BBB.CharacterDb, create)
    if not ok or type(db) ~= "table" then return nil end
    local held = rawget(db, "favorErrands")
    if held == nil and create then
        held = { v = ERRANDS_VERSION }
        db.favorErrands = held
    end
    return type(held) == "table" and rawget(held, "v") == ERRANDS_VERSION and held or nil
end

-- How many of `item` one crate or writ `id` takes, or nil where that is nothing that fills it.
local function takenBy(id, item)
    local crate, writ = D.crates[id], D.writs[id]
    if writ ~= nil then return writ[2] == item and writ[4] or nil end
    for i = 1, crate ~= nil and #crate or 0, 2 do
        if crate[i] == item then return crate[i + 1] end
    end
    return nil
end

local function errands()
    if kept ~= nil then return kept end
    local held = errandStore(false)
    local text = held and rawget(held, "rows")
    kept = {}
    local n = 0
    for id, times, item, flags in (type(text) == "string" and text or ""):gmatch("(%d+):(%d+):(%d+):([0-3])") do
        id, times, item, flags = tonumber(id), tonumber(times), tonumber(item), tonumber(flags)
        local quantity = takenBy(id, item)
        if quantity ~= nil and count(times) and kept[id] == nil and n < FAVOR_ERRANDS_MAX then
            n = n + 1
            kept[id] = { seq = n, times = times, item = item, quantity = quantity, made = flags % 2 == 1, had = flags > 1 }
        end
    end
    return kept
end

local function saveErrands()
    local ids, rows = {}, {}
    for id in pairs(errands()) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return kept[a].seq < kept[b].seq end)
    while #ids > FAVOR_ERRANDS_MAX do kept[table.remove(ids, 1)] = nil end
    for i, id in ipairs(ids) do
        local e = kept[id]
        rows[i] = ("%d:%d:%d:%d"):format(id, e.times, e.item, (e.made and 1 or 0) + (e.had and 2 or 0))
    end
    local held = errandStore(#rows > 0)
    if held ~= nil then held.rows = #rows > 0 and table.concat(rows, ";") or nil end
end

-- One of crate or writ `id` is here: once none is left, what was shopped for is done with.
local function noteHad(id)
    local e = errands()[id]
    if e == nil or e.had then return end
    e.had = true
    saveErrands()
end

-- The player's own crates' list by item: `left` units to buy and the `line` a press can raise with its `mark`
-- (Bought.lua's); `typed`, whether its max price, or having none, is the player's own: a figure they typed,
-- or a line changed since a press of ours last wrote it.
local function listed(self)
    local held, listName, marks = {}, self:FavorListName(), self:BoughtLineMarks()
    for _, list in ipairs(self:ShoppingLocalLists()) do
        for _, line in ipairs(list.name:lower() == listName:lower() and list.lines or {}) do
            local entry = held[line.itemId] or { left = 0 }
            held[line.itemId] = entry
            entry.left = entry.left + (tonumber(line.remaining) or 0)
            if line.suffix == nil then
                local mark = marks[line.id]
                entry.line, entry.mark = line, mark
                entry.typed = mark == nil or mark.rev ~= line.rev
                    or (line.capCopper ~= nil and line.capBasis == "manual")
            end
        end
    end
    return held
end

-- Runs `write`, a write of ours to that list. It leaves each line it wrote marked at its new revision, by which
-- a max price of ours is told from the player's: one that was theirs is marked behind it. Answers the list as
-- it was, then what `write` does.
local function keepingPrices(self, write)
    local prior = listed(self)
    local a, b, c, d = write()
    for item, entry in pairs(listed(self)) do
        local mark, was = entry.mark, prior[item]
        if was ~= nil and was.typed and mark ~= nil and mark.rev == entry.line.rev and mark.rev > 0 then
            self:BoughtSetLineMark(entry.line.id, item, mark.rev - 1, mark.wrote, mark.had, mark.spare)
        end
    end
    return prior, a, b, c, d
end

-- Adds to `rows` (BBB:CraftMakeRows) the stations and tools their making needs and nobody of the
-- account holds, each once and none of `others` (a set of items), and answers which: one serves all.
local function withTools(self, rows, memo, others)
    local added = {}
    memo.carried = memo.carried or self:CraftCarried()
    for i = 2, #rows do
        for _, need in ipairs((self:CraftLacks(rows[i].maker, memo.carried))) do
            if not (added[need.itemId] or others[need.itemId]) and not need.bop
                and not self:CraftNeedStored(need, memo.carried) then
                added[need.itemId] = true
                rows[#rows + 1] = { recipe = { reagents = { { itemId = need.itemId, qty = 1 } } }, crafts = 1 }
            end
        end
    end
    return added
end

-- What `times` of errand `e` (errands) take, drawn from `left` (item -> units held, less what was
-- drawn before): `{ itemId, short, figure, goods, cost }` a line still lacking, the crate or writ
-- first and then the goods (`goods` true), or what a made one is made from; `cost` is false for a
-- line nobody lists and nil for one that cannot be had at its figure or that nothing prices, `few` of
-- it listed where that is why, `counted` then. `others`: the stations and tools another errand asks for;
-- the second answer is those this one does.
local function drawn(self, id, e, times, left, memo, others)
    local recipe = { reagents = { { itemId = id, qty = 1 }, { itemId = e.item, qty = e.quantity } } }
    local sums = { parts = { { itemId = e.item, qty = e.quantity, figure = e.figure or nil } } }
    local stock = { byId = left }
    local rows, covered = self:CraftMakeRows(recipe, times, sums, stock)
    local tools = withTools(self, rows, memo, others)
    local needs = self:CraftNeeds({ rows = rows, carried = stock, memo = memo })
    local lines = {}
    for _, line in ipairs(needs.lines) do
        local figure, short = line.figure, line.short
        left[line.itemId] = (left[line.itemId] or 0) - (line.need - short)
        if short > 0 and not covered[line.itemId] then
            local entry = { itemId = line.pricedId or line.itemId, short = short, figure = figure,
                goods = line.itemId ~= id }
            local few, counted = nil, nil
            if figure then few, counted = fewer(self, entry.itemId, figure, short) end
            if figure and (few == 0 or unlisted(figure)) then
                entry.cost = false
            elseif few ~= nil then
                entry.few, entry.counted = few, counted
            elseif figure and forSale(self, entry.itemId, figure, short, function(item) return left[item] or 0 end) then
                entry.cost = figure.copper * short
            end
            lines[#lines + 1] = entry
        end
    end
    return lines, tools
end

-- Marks in `into` what a filling with `item`, counted at `figure`, draws on: the thing and what a made one
-- is made from.
local function drawsOn(self, item, figure, into)
    into[item] = true
    for id in pairs(self:CraftMadeItems({ parts = { { itemId = item, qty = 1, figure = figure } } })) do
        into[id] = true
    end
end

-- What the thing errand `e` takes is made from, as it was counted, or nil for one bought; false while nothing
-- prices a made one, whose materials are then not known.
local function madeFrom(self, e, memo)
    if e.figure == nil and e.made then
        e.figure = madeOf(self, e.item, memo)
        if e.figure == nil and self:CraftMakers(e.item, memo)[1] ~= nil then return false end
    end
    return e.figure or nil
end

-- What this character holds of `wanted` (a set of items) and of all the errands but `own` take, each unit
-- serving one of them, the lowest id first: `left`, item -> units none of them takes; `lacks`, what they lack
-- of each item; `stands`, the goods beside that of a crate the player took off the list, none of which was
-- held yet: they stay on it, take nothing held and are never added; `over`, the errands that are done with,
-- their crates used or their lines taken off; `draws`, the items they are for; `tools`, the stations and tools
-- they ask for; and `unsure`, true where what one is made from is not known.
local function claims(self, wanted, own, memo, carried)
    local on, ids = next(errands()) ~= nil and listed(self) or {}, {}
    local out = { lacks = {}, stands = {}, over = {}, draws = {}, tools = {}, unsure = false }
    for id, e in pairs(errands()) do
        if id ~= own then
            local figure = madeFrom(self, e, memo)
            out.unsure = out.unsure or figure == false
            ids[#ids + 1], out.draws[id] = id, true
            drawsOn(self, e.item, figure or nil, out.draws)
        end
    end
    for item in pairs(out.draws) do wanted[item] = true end
    table.sort(ids)
    local stored, left, taken = storedOf(self, wanted), {}, {}
    for id in pairs(wanted) do left[id] = inBags(carried, id) + stored[id].bank end
    local function onList(item) return on[item] ~= nil and on[item].left > 0 end
    -- What errand `id` lacks for `times`, summed on `into` where a line of it is on the list still. A station or
    -- tool that is not there ends no errand whose goods are held, and is not asked for.
    local function draws(id, times, into, goodsOnly)
        local rest, lacking, wanting = {}, false, false
        for item, units in pairs(left) do rest[item] = units end
        local lines, tools = drawn(self, id, errands()[id], times, rest, memo, out.tools)
        for _, line in ipairs(lines) do
            lacking = lacking or not tools[line.itemId]
            wanting = wanting or onList(line.itemId)
        end
        if lacking and not wanting then
            out.over[#out.over + 1] = id
            return left
        end
        for _, line in ipairs(lines) do
            local tool = tools[line.itemId]
            if tool and onList(line.itemId) then out.tools[line.itemId] = true end
            if (line.goods or not goodsOnly) and (not tool or onList(line.itemId)) then
                into[line.itemId] = (into[line.itemId] or 0) + line.short
            end
        end
        return rest
    end
    for _, id in ipairs(ids) do
        local e, line = errands()[id], on[id]
        e.had = e.had or left[id] > 0 or (line ~= nil and line.line ~= nil and line.line.bought > 0)
        local times = math.min(e.times, left[id] + (line and line.left or 0))
        if times > 0 then
            left = draws(id, times, out.lacks, false)
        elseif e.had or (D.writs[id] ~= nil and handed(D.writs[id])) then
            out.over[#out.over + 1] = id
        else
            taken[#taken + 1] = id
        end
    end
    for _, id in ipairs(taken) do draws(id, errands()[id].times, out.stands, true) end
    out.left = left
    return out
end

-- The same past `row`'s own errand, for everything that can fill it. Read once a `memo`.
local function stockFor(self, row, memo, carried)
    local held = memo.favorStock
    if held ~= nil and held.id == row.id then return held end
    local wanted = { [row.id] = true }
    for i = 1, row.cost.n do drawsOn(self, row.cost.item[i], madeOf(self, row.cost.item[i], memo), wanted) end
    held = claims(self, wanted, row.id, memo, carried)
    held.id = row.id
    memo.favorStock = held
    return held
end

-- What the list is to keep of each item for the errands `state` (claims) speaks of. A line marked by a build
-- that kept no errands stands, unless one of these is for it.
local function wantedBy(self, state)
    local want = {}
    for _, units in ipairs({ state.lacks, state.stands }) do
        for item, n in pairs(units) do want[item] = (want[item] or 0) + n end
    end
    for item, entry in pairs(listed(self)) do
        if entry.mark ~= nil and entry.mark.wrote == nil and not state.draws[item] then want[item] = math.huge end
    end
    return want
end

--- What `times` of `row` cost (FavorCost) past everything this character holds and no other errand
--- takes, for the lines of what they take; then the place of the thing counted at that number: the
--- row's own, or where so many of it cannot be had the cheapest that can.
function BBB:FavorTimes(row, times, memo, carried)
    local left = stockFor(self, row, memo, carried).left
    local cost = self:FavorCost(row.id, memo, nil, function(item) return left[item] or 0 end, times)
    local pick = row.pick
    if row.ready < times and cost.stand[pick] ~= "held" and not cost.whole[pick] then pick = cost.best or pick end
    return cost, pick
end

--- What `times` of `row` with its thing at place `pick` still lack, past everything this character
--- holds and no other errand takes: a line each as `drawn` answers them, whether the
--- goods are made or bought judged at that number; then the figure the goods are counted at and the
--- units this row may take of what is held, by item. With no `pick`, the row's own; and nothing lacks
--- where the bags fill that many with several things.
function BBB:FavorShopLines(row, times, pick, memo, carried)
    if not count(times) or (pick == nil and row.ready >= times) then return {} end
    local cost = row.cost
    local item, quantity = cost.item[pick or row.pick], cost.quantity[pick or row.pick]
    if item == nil then return {} end
    local beside, left = stockFor(self, row, memo, carried), {}
    local own = beside.left
    for id, units in pairs(own) do left[id] = units end
    local function holds(id) return own[id] or 0 end
    local figure = figureOf(self, item, quantity * times - holds(item), memo, holds)
    local errand = { item = item, quantity = quantity, figure = figure }
    return (drawn(self, row.id, errand, times, left, memo, beside.tools)), figure, own
end

-- Whether another player's scan is behind a figure, or behind a material of it.
local function theirs(figure)
    if type(figure) ~= "table" then return false end
    for _, part in ipairs(figure.basis == "made" and figure.parts or {}) do
        if theirs(part.figure) then return true end
    end
    return type(figure.quote) == "table" and figure.quote.fromPeer == true
end

-- The unit price of the goods at which the next cheapest crate, writ or bundle becomes the better
-- buy. Nil where there is none or the row's own price is unknown, and where another player's scan
-- is behind any figure compared: such a price is shown but never paid by.
local function nextBest(row, pick, rows)
    local cost = row.cost
    if not cost.own or not cost.pays or theirs(cost.own) then return nil end
    -- What the sum holds beside the goods: the crate, less the coins it pays back.
    local beside = cost.own.copper - comesOff(cost)
    local least = nil
    local function consider(each)
        if each and (least == nil or each < least) then least = each end
    end
    for _, other in ipairs(rows) do
        if other.id ~= row.id and not other.above and not other.behind then
            local compared = other.cost
            if theirs(compared.own) then return nil end
            for i = 1, compared.n do
                if theirs(compared.figure[i]) then return nil end
            end
            consider(other.each and compared.each)
        end
    end
    for i = 1, cost.n do
        if i ~= pick then
            if theirs(cost.figure[i]) then return nil end
            consider(cost.whole[i] and (cost.whole[i] + beside) / cost.pays)
        end
    end
    if least == nil then return nil end
    return math.floor((least * cost.pays - beside) / cost.quantity[pick])
end

--- Every item the crates and writs shopped for take, `{ [itemId] = true }`, whether or not a line of it stands.
function BBB:FavorTakes()
    local out, memo = {}, self:CraftQuoteMemo()
    for id, e in pairs(errands()) do
        out[id] = true
        drawsOn(self, e.item, madeFrom(self, e, memo) or nil, out)
    end
    return out
end

--- What Shop this put on the list for the crates and writs of this character, lowered to what they still take
--- past what it holds, as the other presses' lists are (BBB:CraftSettleList): goods that came in and crates
--- filled since. Answers how many lines went down or away.
function BBB:FavorShopSettle()
    local name = self:FavorListName()
    if next(errands()) == nil or next((self:BoughtWanted(name))) == nil then return 0 end
    local carried = self:CraftCarried()
    if carried.readable ~= true then return 0 end
    local state = claims(self, {}, nil, self:CraftQuoteMemo(), carried)
    if state.unsure then return 0 end
    local want, rows = wantedBy(self, state), {}
    for item, units in pairs(state.lacks) do rows[#rows + 1] = { itemId = item, qty = units } end
    local _, moved = keepingPrices(self, function() return self:CraftSettleList(name, want, rows) end)
    -- An errand that is over is forgotten once its goods are off the list, which another list may hold up.
    local stands = false
    for _, units in pairs(want) do stands = stands or units == math.huge end
    for _, id in ipairs(stands and {} or state.over) do errands()[id] = nil end
    saveErrands()
    return tonumber(moved) or 0
end

--- Brings the Favor list to what `times` of `id`, filled with bundle `pick` (the row's own where
--- nil), still lack beside the other errands. What a press wrote that no errand lacks any more
--- goes, except a line whose quantity the player changed, so a second press writes nothing. Only
--- the goods get a max price; it follows the market at each press and never replaces one the player
--- typed. Answers the list's id, the lines written and the lines wanted; or nil, a code and a
--- sentence ("changed": the crate's text no longer lists its bundles; "held": nothing lacks).
function BBB:FavorShop(kind, id, times, pick)
    if not (callable(self.BoughtListWrite) and callable(self.ShoppingLocalLists)
        and callable(self.CraftCarried)) then
        return nil, "no_lists"
    end
    local memo, carried = self:CraftQuoteMemo(), self:CraftCarried()
    local rows = self:FavorRows(kind, memo, carried)
    local row = nil
    for _, entry in ipairs(rows) do
        if entry.id == id then row = entry end
    end
    if row == nil then return nil, "gone" end
    if row.agrees ~= true then return nil, "changed" end
    local lines, figure = self:FavorShopLines(row, times, pick, memo, carried)
    if #lines == 0 then
        self:FavorShopSettle()
        return nil, "held"
    end
    pick = pick or row.pick
    local beside, goods, asks = stockFor(self, row, memo, carried), 0, {}
    beside.draws[id] = true
    drawsOn(self, row.cost.item[pick], figure or nil, beside.draws)
    local want = wantedBy(self, beside)
    for i, line in ipairs(lines) do
        want[line.itemId] = (beside.lacks[line.itemId] or 0) + (beside.stands[line.itemId] or 0) + line.short
        asks[i] = { itemId = line.itemId, qty = (beside.lacks[line.itemId] or 0) + line.short }
        if line.goods then goods = goods + 1 end
    end
    local prior, listId, code, sentence = keepingPrices(self, function()
        return self:BoughtListWrite(self:FavorListName(), want, asks, beside.unsure)
    end)
    if listId == nil then return nil, code, sentence end
    local ceiling, now = callable(self.ShoppingLocalCapCeiling) and self:ShoppingLocalCapCeiling() or nil, listed(self)
    for _, line in ipairs(lines) do
        local entry, was = now[line.itemId], prior[line.itemId]
        local own, basis, worth = nil, nil, nil
        if line.goods and entry ~= nil and entry.line ~= nil and not (was ~= nil and was.typed) then
            own, basis, worth = self:CraftOwnFigure(line.itemId, line.figure)
        end
        if own then
            local most = math.ceil(own * CAP_MARGIN)
            -- The room up to the next best buy is one sum for all the goods, so it can raise a max
            -- price only where the goods are a single line.
            local room = goods == 1 and line.itemId == row.cost.item[pick] and nextBest(row, pick, rows)
            local bound = BBB.PriceStepBuyBound(worth, BBB.AH_BUY_CAP_HELD_MULTIPLIER)
            if room and bound and room > bound then room = bound end
            if room and room > most then most = room end
            if ceiling and most > ceiling then most = ceiling end
            if entry.line.capCopper ~= most
                and self:ShoppingLocalSetLine(entry.line.key, { capCopper = most, basis = basis }) then
                local mark = entry.mark or {}
                self:BoughtSetLineMark(entry.line.id, line.itemId, entry.line.rev + 1, mark.wrote, mark.had, mark.spare)
            end
        end
    end
    local held, last = errands(), 0
    for _, over in ipairs(beside.over) do held[over] = nil end
    for _, e in pairs(held) do last = math.max(last, e.seq) end
    held[id] = { seq = last + 1, item = row.cost.item[pick], quantity = row.cost.quantity[pick], times = times,
        figure = figure or nil, made = type(figure) == "table" and figure.basis == "made", had = row.held > 0 }
    saveErrands()
    -- The lines that are not as they were.
    local written, after = 0, listed(self)
    for item, entry in pairs(after) do
        local was, line = prior[item] and prior[item].line, entry.line
        if line ~= nil and (was == nil or was.qty ~= line.qty or was.capCopper ~= line.capCopper) then
            written = written + 1
        end
    end
    for item, entry in pairs(prior) do
        if entry.line ~= nil and (after[item] == nil or after[item].line == nil) then written = written + 1 end
    end
    return listId, written, lines
end

-- ── What carried crates take ────────────────────────────────────────────────

--- Units the crates in the bags still need, by item, so they are kept: each crate counts the bundle
--- the character carries most of. A crate with nothing carried for it needs nothing.
function BBB:CrateNeeds()
    local out = {}
    for id, crate in pairs(D.crates) do
        local crates, left = carriedOf(id), {}
        if crates > 0 and crateAgrees(id) ~= false then
            for i = 1, #crate, 2 do left[i] = carriedOf(crate[i]) end
        end
        for _ = 1, next(left) ~= nil and crates or 0 do
            local best, most = nil, 0
            for i = 1, #crate, 2 do
                local fills = left[i] / crate[i + 1]
                if fills > most then best, most = i, fills end
            end
            if best == nil then break end
            out[crate[best]] = (out[crate[best]] or 0) + crate[best + 1]
            left[best] = math.max(0, left[best] - crate[best + 1])
        end
    end
    return out
end

-- ── What this character hands in ────────────────────────────────────────────

-- The copy its others read is written as the client says a writ was handed in, and once more after
-- login, when the client first says its quests are read: the login's own may come before that. Who a
-- sealed crate is handed to is read off the hand-in's own page, and kept once a crate has left the bags
-- with its quest.
do
    local quests = {}
    -- That page: its `quest`, the person's `name`, the sealed `crates` carried then and, once the client
    -- says the quest is handed in, the frame time it did (`at`).
    local page = nil
    local PAGE_SECONDS = 10
    local function sealedCarried()
        local n = 0
        for id in pairs(D.sealed) do n = n + carriedOf(id) end
        return n
    end
    local function openPage()
        page = nil
        local crates, unit = sealedCarried(), rawget(_G, "UnitName")
        local name, quest = asked(unit, "questnpc") or asked(unit, "npc"), asked(rawget(_G, "GetQuestID"))
        if crates > 0 and type(name) == "string" and quest ~= nil then
            page = { quest = quest, name = name, crates = crates }
        end
    end
    local function crateTaken()
        if page == nil or page.at == nil then return end
        local time = asked(rawget(_G, "GetTime")) or page.at
        if time - page.at > PAGE_SECONDS then
            page = nil
        elseif sealedCarried() < page.crates then
            if callable(BBB.CrateTakerSeen) then BBB:CrateTakerSeen(page.name) end
            page = nil
        end
    end
    for _, writ in pairs(D.writs) do quests[writ[3]] = true end
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) and next(quests) ~= nil then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        -- Crates the bags held last, so `Needs.lua` hears of one coming or going.
        local crates = {}
        frame:SetScript("OnEvent", function(self, event, quest)
            if event == "BAG_UPDATE_DELAYED" then
                local moved = false
                for id in pairs(D.crates) do
                    local n = carriedOf(id)
                    if crates[id] ~= n then
                        crates[id], moved = n, true
                        if n > 0 then noteHad(id) end
                    end
                end
                if moved and callable(BBB.NeedsChanged) then BBB:NeedsChanged() end
                return crateTaken()
            elseif event == "QUEST_COMPLETE" then
                return openPage()
            elseif event == "QUEST_TURNED_IN" then
                quest = BBB.PlainValue(quest)
                if page ~= nil and page.quest == quest then
                    page.at = asked(rawget(_G, "GetTime")) or 0
                    crateTaken()
                end
                if quest == nil or not quests[quest] then return end
                handedIn[quest] = true
            else
                if not callable(BBB.KnownCharacterKey) or BBB:KnownCharacterKey() == nil then return end
                self:UnregisterEvent(event)
            end
            if callable(BBB.CraftKnownMirror) then BBB:CraftKnownMirror() end
        end)
        pcall(frame.RegisterEvent, frame, "QUEST_COMPLETE")
        pcall(frame.RegisterEvent, frame, "QUEST_TURNED_IN")
        pcall(frame.RegisterEvent, frame, "QUEST_LOG_UPDATE")
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    end
end

-- ── Crafting's Favor tab ────────────────────────────────────────────────────

-- `UI/FavorFrame.lua` leaves its pane here at load, and only a client with the crates registers it.
do
    local pane = rawget(BBB, "_favorPane")
    BBB._favorPane = nil
    if type(pane) == "table" and BBB:FavorOffered() and callable(BBB.RegisterCraftingPane) then
        BBB:RegisterCraftingPane(pane)
    end
end
