-- CraftFavor.lua — WoW Forever: what a Waylaid Crate costs for each Merchant's Favor it pays
-- and what a Craftsman's Writ costs for each point of reputation, worked out here alone for the
-- item tooltip's block (WaylaidTooltip.lua), Crafting's Favor tab (UI/FavorFrame.lua) and the
-- gold a recipe sold for Favor comes to (CraftLearn.lua); and what the crates in the bags take, as
-- the character's own need (Needs.lua). It takes the table WaylaidData_Camelot.lua leaves at load.
-- Every figure is CraftQueue.lua's quote through the caller's memo, so this file names no price
-- reader: it prices only the crates, bundles, writs and ordered items that table lists and what a
-- recipe the character knows makes them from. A crate is trusted only while its own text, as the
-- client words it, lists the table's bundles.
-- Its one write is the player's own shopping list, from their press; which writs this character has
-- handed in it hands to CraftQueue.lua's copy of it. It searches nothing and buys nothing.
local _, BBB = ...

local label = BBB.LocaleLabel

local MAX_BUNDLES = 8
local MAX_LINES = 30
local FAVOR_CURRENCY = 3402
-- The least a max price stands over the price counted: listings climb within what one crate
-- takes, and a next crate a few copper dearer must not stop the purchase.
local CAP_MARGIN = 1.15

local function callable(value) return type(value) == "function" end

local function fieldOf(object, key) return object[key] end

local function count(value)
    return type(value) == "number" and value >= 1 and value < 2 ^ 31 and value == math.floor(value)
end

local function share(value) return type(value) == "number" and value > 0 and value < 1 end

-- One function of a client table, tested for at the call, or nil.
local function client(space, name)
    local ns = rawget(_G, space)
    if type(ns) ~= "table" then return nil end
    local ok, fn = pcall(fieldOf, ns, name)
    if ok and callable(fn) then return fn end
    return nil
end

-- The first answer of a client call as a plain value: nil for a call that is missing, raises
-- or answers a secret.
local function asked(fn, ...)
    if not callable(fn) then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

-- One plain field of a client answer, or nil.
local function plainField(object, key)
    if type(object) ~= "table" or BBB.PlainValue(object) == nil then return nil end
    local ok, value = pcall(fieldOf, object, key)
    if not ok then return nil end
    return BBB.PlainValue(value)
end

-- ── The shipped table ───────────────────────────────────────────────────────

-- The rows this file may trust, each poisoned one left out: a crate's array is item and
-- quantity pairs, a writ its rank's place in `ranks` and three counts.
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

--- Whether this client has the crates: WoW Forever, with the table that lists them.
function BBB:FavorOffered() return next(D.crates) ~= nil end

--- What the table holds item `id` as: "crate", "writ" or "sealed", or nil.
function BBB:FavorKind(id)
    if D.crates[id] ~= nil then return "crate" end
    if D.writs[id] ~= nil then return "writ" end
    if D.sealed[id] ~= nil then return "sealed" end
    return nil
end

--- What a writ of rank `rank` (1 to 3) pays: `{ reputation, coins }`, `coins` the most its pouch
--- holds in copper, nil where not known; nil for no such rank.
function BBB:FavorRankPays(rank) return D.ranks[rank] end

-- ── The currency ────────────────────────────────────────────────────────────

local function favorInfo()
    local info = asked(client("C_CurrencyInfo", "GetCurrencyInfo"), FAVOR_CURRENCY)
    return type(info) == "table" and info or nil
end

local favorName = nil

--- Merchant's Favor as the client spells it, kept once read; the locale's word otherwise.
function BBB:FavorWord()
    if favorName ~= nil then return favorName end
    local name = plainField(favorInfo(), "name")
    if type(name) == "string" and name ~= "" and #name <= 64 and not name:find("|", 1, true) then
        favorName = name
        return name
    end
    return label("WAYLAID_FAVOR", "Merchant's Favor")
end

--- The Merchant's Favor this character holds, as the client counts it now, or nil.
function BBB:FavorHeld()
    local held = plainField(favorInfo(), "quantity")
    if type(held) ~= "number" or held < 0 or held >= 2 ^ 31 or held ~= math.floor(held) then
        return nil
    end
    return held
end

-- ── A crate's own lines ─────────────────────────────────────────────────────

-- The bundle lines last read, refilled at each reading: each quantity and the game's words.
local quantities, words = {}, {}
-- The client's names for those bundles, lower-cased.
local names = {}

local function uncoloured(text)
    return (text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", ""))
end

-- Adds the bundle lines `text` holds after the `n` already read; answers the new count. A
-- line is "- <quantity> <name>", "-: …" in one German line, and no space after the quantity
-- in Chinese.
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

-- The client's own name for `item`, in its own language, or nil where it has not loaded it
-- yet: the client is then asked to, so a later reading can.
local function clientName(item)
    local read = client("C_Item", "GetItemNameByID") or rawget(_G, "GetItemInfo")
    local name = asked(read, item)
    if type(name) == "string" and name ~= "" then return name end
    local load = client("C_Item", "RequestLoadItemDataByID")
    if load ~= nil then pcall(load, item) end
    return nil
end

-- Whether the client reads English, where a crate's lines carry the item names verbatim:
-- kept once read, as the client's language does not change in a session.
local english = nil
local function englishClient()
    if english ~= nil then return english end
    local locale = asked(rawget(_G, "GetLocale"))
    if type(locale) ~= "string" then return false end
    english = locale == "enUS" or locale == "enGB"
    return english
end

-- Whether the client's names leave the `n` lines read agreeing with `row`; nil while one of
-- them is not loaded. A line holding another bundle's name is a reorder in every language. On
-- an English client, where the lines hold the names verbatim, a line holding none beside one
-- holding its own is another item in a bundle's place; elsewhere a line can inflect its name (a
-- plural, an adjective's ending, a case), so a line holding none is read by its quantity alone.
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

-- How many bundle lines the lines of tooltip data `data` hold, or nil where they cannot be read.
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

-- Whether the `n` bundle lines last read are `row`'s.
local function bundlesAgree(row, n)
    if n * 2 ~= #row then return false end
    for i = 1, n do
        if quantities[i] ~= row[2 * i] then return false end
    end
    return namesAgree(row, n)
end

--- Whether tooltip data `data` lists crate `id`'s bundles as the table has them, its quantities
--- in its order and no others, under the client's names for its items: equal quantities turned
--- round, or another item at a bundle's quantity, would otherwise price a line by another item's
--- figure. True, false, or nil while a bundle's name is not loaded. `lineText`, a text of the
--- data's, must hold every bundle by itself where given.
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

--- The game's own words for bundle `i` of the crate FavorTextAgrees last read ("20 Tin Ore").
function BBB:FavorLineWords(i) return words[i] end

--- The sentence `text` opens with where bundle lines, and nothing else, follow it: nil otherwise.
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

-- The crates whose own text has agreed this session: the client's text does not change in one.
local agreed = {}

-- Whether crate `id`'s own text, read from the client with no hover, still lists the table's
-- bundles; nil while the client has not shown what fills it, or a bundle's name.
local function crateAgrees(id)
    if agreed[id] then return true end
    local n = readBundles(asked(client("C_TooltipInfo", "GetItemByID"), id))
    if n == nil or n == 0 then return nil end
    local answer = bundlesAgree(D.crates[id], n)
    if answer then agreed[id] = true end
    return answer
end

-- ── What one crate or writ costs ────────────────────────────────────────────

-- How many of `item` the character carries, as the client counts its bags and reagent bag
-- (never a bank), one item at a time so no draw walks the bags: a whole count, and none for
-- anything else.
local function carriedOf(item)
    local n = asked(client("C_Item", "GetItemCount") or rawget(_G, "GetItemCount"), item)
    return count(n) and n or 0
end

-- The min buyout beside a market value figure, or nil where nobody lists the item.
local function listedAt(figure) return type(figure.quote) == "table" and figure.quote.buyout or nil end

-- Whether a figure is only what a thing nobody lists would be worth.
local function unlisted(figure) return figure.basis == "market" and listedAt(figure) == nil end

-- Whether `quantity` of a thing can be had at `figure` now: at its min buyout, from a merchant,
-- at a market value something stands listed no dearer than, or made from materials that each can
-- be had or are held (`holds(item)`). A market value beside no listing, or beside a listing
-- nothing supports the price of, is a worth and no offer.
local function forSale(figure, quantity, holds)
    if type(figure) ~= "table" then return false end
    if figure.basis == "made" then
        local crafts = math.ceil(quantity / (tonumber(figure.makes) or 1))
        for _, part in ipairs(type(figure.parts) == "table" and figure.parts or {}) do
            local wanted = (tonumber(part.qty) or 1) * crafts
            if not forSale(part.figure, wanted, holds)
                and holds(part.pricedId or part.itemId) < wanted then
                return false
            end
        end
        return true
    end
    if figure.basis ~= "market" then return true end
    local buyout = listedAt(figure)
    return buyout ~= nil and buyout <= figure.copper
end

-- What making one `item` costs by a recipe the character knows, whatever it costs to buy, or nil.
local function madeOf(self, item, memo)
    local part = self:CraftRowMath({ reagents = { { itemId = item, qty = 1 } } }, memo).parts[1]
    return part and part.made or nil
end

-- The figure `quantity` of `item` can be had at: the cheaper of bought and made, or the other of
-- the two where that one cannot be had now. Where neither can, what it would be worth, or false.
local function figureOf(self, item, quantity, memo, holds)
    local figure = self:CraftQuote(item, memo, true, true) or false
    if not figure or quantity <= 0 or forSale(figure, quantity, holds) then return figure end
    if figure.basis == "made" then return self:CraftQuote(item, memo, true) or false end
    local made = madeOf(self, item, memo)
    return made ~= nil and forSale(made, quantity, holds) and made or figure
end

local function rounded(copper) return math.max(1, math.floor(copper + 0.5)) end

--- A round sum of coins with no empty coin after it, "2s 50c" or "1g": what a crate or a writ's
--- pouch pays back. Nil where it cannot be written.
function BBB:FavorCoins(copper)
    local text = self:FormatMoneyIcons(copper)
    if type(text) ~= "string" then return nil end
    text = text:gsub(" 0|TInterface\\MoneyFrame\\UI%-CopperIcon[^|]*|t$", "")
    return (text:gsub(" 0|TInterface\\MoneyFrame\\UI%-SilverIcon[^|]*|t$", ""))
end

--- A thing's words with where its figure comes from, where that is not a min buyout.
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

-- Whether bundle `i` is a cheaper fill than bundle `j`: worth less whole, every unit at its
-- figure, held ones too (what is held could be sold), or as much and more of it held.
local function cheaper(into, i, j)
    if into.whole[i] ~= into.whole[j] then return into.whole[i] < into.whole[j] end
    return into.have[i] * into.quantity[j] > into.have[j] * into.quantity[i]
end

local PARTS = { "item", "quantity", "figure", "have", "stand", "whole", "cost" }

-- An empty reading for FavorCost to fill.
local function reading()
    local into = {}
    for _, part in ipairs(PARTS) do into[part] = {} end
    return into
end

-- One thing a crate can be filled with or a writ asks for, into place `i` of `into`: `stand`
-- "held" (all of it), "none" where nobody lists it, the figure's basis otherwise ("buyout",
-- "vendor", "made" or "market"), or false where nothing prices it; `cost` what is left to buy at
-- its figure; and `whole` the worth of all of it, held units too, false for a thing that cannot
-- be had at its figure.
local function take(self, into, i, item, quantity, memo, holds)
    local have = math.min(quantity, holds(item))
    local figure = figureOf(self, item, quantity - have, memo, holds)
    local stand = false
    if have == quantity then
        stand = "held"
    elseif figure then
        stand = unlisted(figure) and "none" or figure.basis
    end
    local cost = figure and stand ~= "none" and figure.copper * (quantity - have) or false
    if stand == "held" then cost = 0 end
    into.item[i], into.quantity[i], into.figure[i], into.have[i] = item, quantity, figure, have
    into.stand[i], into.cost[i] = stand, cost
    into.whole[i] = figure and (stand == "held" or forSale(figure, quantity - have, holds))
        and figure.copper * quantity or false
end

--- What item `id`, a crate or a writ, costs under `memo`, in `into` (an answer of this call to
--- write over, or nil for a fresh one): its things in the game's order (`n` of them, a writ one),
--- each `item`, `quantity`, `figure`, `have`, `stand`, `whole` and `cost` by place (`take`);
--- `best`, the least worth whole among those that can be had, which the cost for each Favor or
--- point is worked from; `mark`, `best` where it also costs least to buy now, two or more can be
--- had and something is left to buy; `own`, the crate's or writ's own figure; `pays` and `each`,
--- what it pays and what one of that costs with its own figure, in copper before rounding (nil
--- where neither the pay nor a thing to fill it with is known); `coins` what it pays back, the
--- most of it for a writ. `holds(item)` counts what the character holds (the client's own count
--- of the bags where nil).
function BBB:FavorCost(id, memo, into, holds)
    into = into or reading()
    holds = holds or carriedOf
    local crate, writ = D.crates[id], D.writs[id]
    local n, odd
    if crate ~= nil then
        n, odd = #crate / 2, crate.odd
        into.pays, into.coins = crate.favor, crate.coins
        for i = 1, n do take(self, into, i, crate[2 * i - 1], crate[2 * i], memo, holds) end
    elseif writ ~= nil then
        local rank = D.ranks[writ[1]]
        n, into.pays, into.coins = 1, rank.reputation, rank.coins
        take(self, into, 1, writ[2], writ[4], memo, holds)
    else
        return nil
    end
    for i = n + 1, #into.item do
        for _, part in ipairs(PARTS) do into[part][i] = nil end
    end
    into.n, into.best, into.mark, into.each = n, nil, nil, nil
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
        local total = into.whole[best] + (into.own and into.own.copper or 0)
        if total > 0 then into.each = total / into.pays end
    end
    return into
end

--- A cost for each Favor or point (FavorCost's `each`) as every surface draws it: whole copper,
--- never under one.
function BBB:FavorEach(cost)
    return type(cost) == "table" and cost.each and rounded(cost.each) or nil
end

-- ── The tab's rows ──────────────────────────────────────────────────────────

-- The quests of writs this session saw handed in: the client's own answer can trail its event.
local handedIn = {}

--- Whether this character has handed writ `id` in: true only where the client plainly says so. A
--- writ is done once a character.
function BBB:FavorDone(id)
    local writ = D.writs[id]
    if writ == nil then return false end
    return handedIn[writ[3]] == true
        or asked(client("C_QuestLog", "IsQuestFlaggedCompleted"), writ[3]) == true
end

-- The writs a text of BBB:FavorWritsText names, as a set; none for a text of another shape.
local function writsIn(text)
    local done = {}
    local first, digits = (type(text) == "string" and text or ""):match("^(%d+):([01]+)$")
    for i = 1, first and math.min(#digits, 1000) or 0 do
        local id = tonumber(first) + i - 1
        if digits:sub(i, i) == "1" and D.writs[id] ~= nil then done[id] = true end
    end
    return done
end

--- Every writ this character has handed in, with those `before` (such a text) names, for the copy the
--- player's other characters read (CraftQueue.lua): the first one's item id, then a digit for each
--- item id from it on, 1 for one done. nil for none.
function BBB:FavorWritsText(before)
    local done, first, last = writsIn(before), math.huge, 0
    for id in pairs(D.writs) do
        if done[id] or self:FavorDone(id) then
            done[id], first, last = true, math.min(first, id), math.max(last, id)
        end
    end
    local digits = {}
    for id = first, last do digits[#digits + 1] = done[id] and "1" or "0" end
    return #digits > 0 and ("%d:%s"):format(first, table.concat(digits)) or nil
end

-- The player's other characters of this side that have handed writs in, last seen first: `{ name,
-- done }`, `done` a set of writs.
local function othersDone(self)
    local out = {}
    for _, c in ipairs(callable(self.OwnCharacters) and self:OwnCharacters() or {}) do
        local text = not c.self and callable(self.CraftKnownWrits) and self:CraftKnownWrits(c.key) or nil
        if text ~= nil then out[#out + 1] = { name = c.name, done = writsIn(text) } end
    end
    return out
end

-- Whether this character has taken writ `id`'s quest: true only where the client plainly says so.
local function accepted(id)
    local writ = D.writs[id]
    return writ ~= nil and asked(client("C_QuestLog", "IsOnQuest"), writ[3]) == true
end

local function characterLevel()
    local level = asked(rawget(_G, "UnitLevel"), "player")
    return type(level) == "number" and level or nil
end

-- What this character holds past its bags: its banks and mailbox as CraftStoredCounts reads
-- them, never another character's, or what it bought and has not received where that is more; and
-- a writ whose quest it has taken (`accepted`), whatever the client did with the item.
local function storedOf(self, wanted)
    local stored = callable(self.CraftStoredCounts) and self:CraftStoredCounts(wanted) or {}
    local coming = callable(self.BoughtComingItems) and self:BoughtComingItems() or {}
    local out = {}
    for id in pairs(wanted) do
        local place = type(stored[id]) == "table" and stored[id] or {}
        local taken = accepted(id)
        out[id] = { bank = math.max(tonumber(place.bank) or 0, tonumber(coming[id]) or 0) + (taken and 1 or 0),
            alts = 0, accepted = taken }
    end
    return out
end

local function inBags(carried, item)
    return type(carried.byId) == "table" and tonumber(carried.byId[item]) or 0
end

-- Units a fill can use now: the bags' less the ones in stacks the player locked.
local function free(carried, item)
    local locked = type(carried.heldById) == "table" and tonumber(carried.heldById[item]) or 0
    return math.max(0, inBags(carried, item) - locked)
end

-- One row of the tab: `kind`, `id`, `cost` (FavorCost over everything the character holds),
-- `holds(item)` (what the character holds of anything on the list), `held` (crates or writs),
-- `ready` (how many can be filled or handed in from the bags), `pick` (the thing counted: one the
-- bags hold whole, else one held whole elsewhere, else the best), `had` (whether both halves can be
-- had), `unlisted` (whether nobody lists one: the crate or writ itself, or anything it takes), `each`
-- (what the row costs for each Favor or point, whole copper, only where both can), `above` (its
-- level is over the character's) and `agrees` (whether a crate's own text still lists its
-- bundles: true, false, or nil while the client loads it).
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
    row.had = cost.best ~= nil and (row.held > 0 or forSale(cost.own, 1, holds))
    local unsold = 0
    for i = 1, cost.n do unsold = unsold + (cost.stand[i] == "none" and 1 or 0) end
    row.unlisted = unsold == cost.n or row.held == 0 and type(cost.own) == "table" and unlisted(cost.own)
    if row.agrees == false then
        row.ready = 0
    elseif row.had then
        row.each = self:FavorEach(cost)
    end
    return row
end

-- Ready first, then the cheapest for each Favor or point, then those with a half nobody sells,
-- and above the character's level last; the writs another character has done stand after them all
-- on one that has done none itself; the item id settles a tie.
local function before(a, b)
    if a.behind ~= b.behind then return b.behind == true end
    if a.above ~= b.above then return b.above end
    if (a.ready > 0) ~= (b.ready > 0) then return a.ready > 0 end
    if (a.each ~= nil) ~= (b.each ~= nil) then return a.each ~= nil end
    if a.each ~= nil and a.cost.each ~= b.cost.each then return a.cost.each < b.cost.each end
    return a.id < b.id
end

--- The rows of the Favor tab's list `kind` ("crate", every one of them, or "writ", those this
--- character has not handed in) in the order it lists them, for one paint: `memo` its price memo
--- (a fresh one where nil), left on `rows.memo`, `carried` its CraftCarried() reading.
--- `rows.figures`, whether prices may be shown (no row then has an `each`); for writs, `rows.done`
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
        for _, row in ipairs(rows) do row.each = nil end
    end
    table.sort(rows, before)
    return rows
end

--- The Favor tab's row of the crate whose Merchant's Favor costs this character least now, among
--- those it can use that have a price of their own, or nil. Worked out once for a `memo` (a paint's
--- or a tooltip's), and only when asked: it reads every crate and its goods.
function BBB:FavorCheapest(memo)
    -- "None" is an answer too (false): it is kept as the figure is.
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

--- What one Merchant's Favor costs this character now, whole copper: that crate's, and the oldest
--- figure it is worked from; nil with none.
function BBB:FavorUnitCost(memo)
    local row = self:FavorCheapest(memo)
    if row == nil then return nil end
    return row.each, self:FavorOldest(row)
end

--- The oldest of the figures a row's cost for each Favor or point is worked from, or nil.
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
--- beside that place), or nil.
function BBB:FavorCamp()
    local camp = D.camps[self:GetUploadFaction() or ""]
    if camp == nil then return nil end
    local place = placeName(asked(client("C_Map", "GetAreaInfo"), camp.area))
    local zone = placeName(plainField(asked(client("C_Map", "GetMapInfo"), camp.map), "name"))
    if place == nil and zone == nil then return nil end
    return { name = place or "", zone = zone, uiMapID = camp.map, x = camp.x, y = camp.y,
        near = camp.near == true }
end

--- The camp in one clause, "Hand in at Three Corners, Redridge Mountains", or nil.
function BBB:FavorCampText(camp)
    if camp == nil or not callable(self.PlaceWhereText) then return nil end
    local where = self:PlaceWhereText(camp)
    if where == nil then return nil end
    if camp.near then return BBB.FormatLabel("WAYLAID_HAND_IN_NEAR", "Hand in near %s", where) end
    return BBB.FormatLabel("WAYLAID_HAND_IN", "Hand in at %s", where)
end

-- ── Shop this ───────────────────────────────────────────────────────────────

--- The shopping list a crate or writ and its goods go on: one of its own, so what the craft
--- queue wrote on the crafting menu's is never counted as this errand's.
function BBB:FavorListName() return label("WAYLAID_FAVOR", "Merchant's Favor") end

-- What Shop this was last pressed for this session, by crate or writ: how many (`times`), the thing
-- they take (`item`, `quantity` of it for one) and the `figure` it was counted at.
local errands = {}
-- The list lines those presses wrote, by line id: `rev`, the line's revision after the last of them
-- (false for a line the player made or changed), and `by`, what of it stands for each errand. The
-- revisions are Bought.lua's marks, which outlast the session; what stands for which errand does not.
local written = {}

-- What the player's own list `listName` asks for by item: `left` units to buy, `typed` where its max
-- price, or having none, is the player's own, and the `line` a press can raise; then the list's id.
local function listed(self, listName)
    local held, listId = {}, nil
    for id, mark in pairs(callable(self.BoughtLineMarks) and self:BoughtLineMarks() or {}) do
        written[id] = written[id] or { rev = mark.rev, by = {} }
    end
    for _, list in ipairs(self:ShoppingLocalLists()) do
        if listId == nil and list.name:lower() == listName:lower() then
            listId = list.id
            for _, line in ipairs(list.lines) do
                local entry = held[line.itemId] or { left = 0 }
                entry.left = entry.left + (tonumber(line.remaining) or 0)
                local mark = written[line.id]
                entry.typed = entry.typed or line.capBasis == "manual"
                    or (line.capCopper ~= nil and not (mark and mark.rev == line.rev))
                if line.suffix == nil then entry.line = line end
                held[line.itemId] = entry
            end
        end
    end
    return held, listId
end

-- What `times` of errand `e` (`errands`) take, drawn from `left` (item -> units held, less what was
-- drawn before): `{ itemId, short, figure, goods, cost }` a line still lacking, the crate or writ
-- first and then the goods (`goods` true), or what a made one is made from; `cost` is false for a
-- line nobody lists and nil for one that cannot be had at its figure or that nothing prices.
local function drawn(self, id, e, times, left, memo)
    local recipe = { reagents = { { itemId = id, qty = 1 }, { itemId = e.item, qty = e.quantity } } }
    local sums = { parts = { { itemId = e.item, qty = e.quantity, figure = e.figure or nil } } }
    local stock = { byId = left }
    local rows, covered = self:CraftMakeRows(recipe, times, sums, stock)
    local needs = self:CraftNeeds({ rows = rows, carried = stock, memo = memo })
    local lines = {}
    for _, line in ipairs(needs.lines) do
        local figure, short = line.figure, line.short
        left[line.itemId] = (left[line.itemId] or 0) - (line.need - short)
        if short > 0 and not covered[line.itemId] then
            local entry = { itemId = line.pricedId or line.itemId, short = short, figure = figure,
                goods = line.itemId ~= id }
            if figure and unlisted(figure) then
                entry.cost = false
            elseif figure and forSale(figure, short) then
                entry.cost = figure.copper * short
            end
            lines[#lines + 1] = entry
        end
    end
    return lines
end

-- The errands but `own` that still have a line in `on` (`listed`), lowest id first: one the player
-- took off the list is over.
local function others(on, own)
    local seen, ids = { [own] = true }, {}
    for _, entry in pairs(on) do
        local mark = entry.line and written[entry.line.id]
        for id in pairs(mark and mark.by or {}) do
            if not seen[id] then seen[id], ids[#ids + 1] = true, id end
        end
    end
    table.sort(ids)
    return ids
end

-- What this character holds of everything `row` can ask for, less what the session's other errands
-- take of it first (`left`, item -> units); what of each item the list asks for on their account
-- (`theirs`), and what more their presses put there than they lack now (`spare`): stock and list
-- serve each errand once. Read once a `memo`.
local function stockFor(self, row, memo, carried)
    local held = memo.favorStock
    if held ~= nil and held.id == row.id then return held end
    local wanted = { [row.id] = true }
    local function reach(item, figure)
        wanted[item] = true
        for id in pairs(self:CraftMadeItems({ parts = { { itemId = item, qty = 1, figure = figure } } })) do
            wanted[id] = true
        end
    end
    for i = 1, row.cost.n do reach(row.cost.item[i], madeOf(self, row.cost.item[i], memo)) end
    local on = next(errands) ~= nil and listed(self, self:FavorListName()) or {}
    local ids = others(on, row.id)
    for _, id in ipairs(ids) do
        wanted[id] = true
        reach(errands[id].item, errands[id].figure or nil)
    end
    local stored = storedOf(self, wanted)
    held = { id = row.id, left = {}, theirs = {}, spare = {} }
    local lacking = {}
    for id in pairs(wanted) do held.left[id] = inBags(carried, id) + stored[id].bank end
    for _, id in ipairs(ids) do
        -- Those handed in since take nothing any more.
        local times = math.min(errands[id].times, held.left[id] + (on[id] and on[id].left or 0))
        for _, line in ipairs(times > 0 and drawn(self, id, errands[id], times, held.left, memo) or {}) do
            lacking[line.itemId] = (lacking[line.itemId] or 0) + line.short
        end
    end
    for item, entry in pairs(on) do
        local mark, put = entry.line and written[entry.line.id], 0
        for _, id in ipairs(ids) do put = put + (mark and mark.by[id] or 0) end
        held.theirs[item] = math.min(lacking[item] or 0, put, entry.left)
        held.spare[item] = put - held.theirs[item]
    end
    memo.favorStock = held
    return held
end

--- What `times` of `row` with its thing at place `pick` still lack, past everything this character
--- holds and no other errand of the session takes: a line each as `drawn` answers them, whether the
--- goods are made or bought judged at that number; then the figure the goods are counted at and the
--- units this row may take of what is held, by item. With no `pick`, the row's own; and nothing lacks
--- where the bags fill that many with several things.
function BBB:FavorShopLines(row, times, pick, memo, carried)
    if not count(times) or (pick == nil and row.ready >= times) then return {} end
    local cost = row.cost
    local item, quantity = cost.item[pick or row.pick], cost.quantity[pick or row.pick]
    if item == nil then return {} end
    local own, left = stockFor(self, row, memo, carried).left, {}
    for id, units in pairs(own) do left[id] = units end
    local function holds(id) return own[id] or 0 end
    local figure = figureOf(self, item, quantity * times - holds(item), memo, holds)
    local errand = { item = item, quantity = quantity, figure = figure }
    return drawn(self, row.id, errand, times, left, memo), figure, own
end

-- Whether another player's scan is behind a figure, or behind one it is made from.
local function theirs(figure)
    if type(figure) ~= "table" then return false end
    for _, part in ipairs(figure.basis == "made" and figure.parts or {}) do
        if theirs(part.figure) then return true end
    end
    return type(figure.quote) == "table" and figure.quote.fromPeer == true
end

-- The most one unit of the goods may cost before another way is the better buy: the price at
-- which `row` would come to what the next cheapest crate or writ costs for each Favor or point,
-- or this one filled another way; nil where there is none, where its own price is not known, or
-- where any figure compared is another player's, which is shown and never paid by.
local function nextBest(row, pick, rows)
    local cost = row.cost
    if not cost.own or not cost.pays or theirs(cost.own) then return nil end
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
            consider(cost.whole[i] and (cost.whole[i] + cost.own.copper) / cost.pays)
        end
    end
    if least == nil then return nil end
    return math.floor((least * cost.pays - cost.own.copper) / cost.quantity[pick])
end

-- The list lines with a purchase the client has not answered yet, by key.
local function purchasing(self)
    local out = {}
    for _, row in ipairs(callable(self.AHBuyPending) and self:AHBuyPending() or {}) do
        if type(row) == "table" and row.taskUid ~= nil then out[row.taskUid] = true end
    end
    return out
end

-- Books what errand `id` now asks of each item (`asks`) on the lines of its list, `ahead` what
-- those were ahead of the press (`listed`). A line the player made or changed keeps no revision.
local function book(self, id, asks, ahead)
    for item, entry in pairs((listed(self, self:FavorListName()))) do
        local line, was = entry.line, ahead[item]
        local mark = line and written[line.id]
        if line ~= nil and (asks[item] or mark) then
            local ours = was == nil or was.line == nil or (mark ~= nil and mark.rev == was.line.rev)
            mark = mark or { by = {} }
            mark.rev, mark.by[id] = ours and line.rev, asks[item]
            written[line.id] = mark
            local moved = was == nil or was.line == nil or was.line.rev ~= line.rev
            if ours and moved and callable(self.BoughtSetLineMark) then
                self:BoughtSetLineMark(line.id, item, line.rev)
            end
        end
    end
end

--- "Shop this": bring the player's Merchant's Favor list to what `times` of the crate or writ `id`
--- with the goods at place `pick` (the row's own where nil) still lack, past what this character
--- holds. The press changes only its own errand's share of the list: what is missing is added, and
--- what its last press of the session asked for past that goes, but for a line the player changed or
--- bought from. So a second press writes nothing, and another filling takes the first one's place.
--- Read again from the game in the press. A max price stands on the goods alone, the crate's own
--- price being what it is: at least CAP_MARGIN over the player's own figure for them (none where
--- they have none), or up to where another crate would be the better buy or a purchase would stop to
--- ask about it, and never over one the player typed; one it set follows the market at each press.
--- Answers the list's id, how many lines it wrote and every line wanted, or nil, a code and a
--- sentence: "changed" where a crate's own text no longer lists its bundles, "held" where nothing is
--- lacking.
function BBB:FavorShop(kind, id, times, pick)
    if not (callable(self.ShoppingLocalAddItems) and callable(self.ShoppingLocalLists)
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
    if #lines == 0 then return nil, "held" end
    pick = pick or row.pick
    local goods, asks = 0, {}
    for _, line in ipairs(lines) do
        asks[line.itemId] = line.short
        if line.goods then goods = goods + 1 end
    end
    local name, beside = self:FavorListName(), stockFor(self, row, memo, carried)
    local on, listId = listed(self, name)
    -- What the list asks for of `item` past what the other errands lack.
    local function mineOf(item) return (on[item] and on[item].left or 0) - (beside.theirs[item] or 0) end
    local ceiling = callable(self.ShoppingLocalCapCeiling) and self:ShoppingLocalCapCeiling() or nil
    local add, caps, cut, waiting = {}, {}, {}, purchasing(self)
    for _, line in ipairs(lines) do
        local held = on[line.itemId]
        local wanted = line.short - mineOf(line.itemId)
        -- "manual", the store's own word for no max price, is the player's alone.
        local entry = { itemId = line.itemId, qty = wanted, basis = line.goods and "buyout" or nil }
        local own, basis, worth = nil, nil, nil
        if line.goods and not (held and held.typed) then
            own, basis, worth = self:CraftOwnFigure(line.itemId, line.figure)
        end
        if own then
            local most = math.ceil(own * CAP_MARGIN)
            -- The room up to the next best buy is one sum, so it is the one line's where the
            -- goods are one line, and nobody's where they are several.
            local room = goods == 1 and line.itemId == row.cost.item[pick] and nextBest(row, pick, rows)
            local bound = BBB.PriceStepBuyBound(worth, BBB.AH_BUY_CAP_HELD_MULTIPLIER)
            if room and bound and room > bound then room = bound end
            if room and room > most then most = room end
            if ceiling and most > ceiling then most = ceiling end
            entry.capCopper, entry.basis = most, basis
        end
        if wanted > 0 then
            add[#add + 1] = entry
        elseif own and held and held.line and held.line.capCopper ~= entry.capCopper then
            caps[#caps + 1] = { key = held.line.key, capCopper = entry.capCopper, basis = entry.basis }
        end
    end
    for item, held in pairs(on) do
        local line = held.line
        local mark = line and written[line.id]
        -- Units held that this errand gives up can serve another, whose line this one never wrote.
        local put = mark and (mark.by[id] or 0)
        local over = put and math.min(mineOf(item) - (asks[item] or 0), put + (beside.spare[item] or 0)) or 0
        if over > 0 and mark.rev == line.rev and line.bought == 0 and not waiting[line.key] then
            cut[#cut + 1] = { key = line.key, qty = line.qty - over }
        end
    end
    if #add > 0 then
        local ok, list, code, sentence = pcall(self.ShoppingLocalAddItems, self, name, add)
        if not ok then return nil, "store_unreadable" end
        if list == nil then return nil, code, sentence end
        listId = list
    end
    for _, line in ipairs(caps) do
        self:ShoppingLocalSetLine(line.key, { capCopper = line.capCopper, basis = line.basis })
    end
    for _, line in ipairs(cut) do
        if line.qty > 0 then
            self:ShoppingLocalSetLine(line.key, { qty = line.qty })
        else
            self:ShoppingLocalRemoveLine(line.key)
        end
    end
    errands[id] = { item = row.cost.item[pick], quantity = row.cost.quantity[pick], figure = figure, times = times }
    book(self, id, asks, on)
    return listId, #add + #caps + #cut, lines
end

-- ── What carried crates take ────────────────────────────────────────────────

--- What the Waylaid Crates in this character's bags still need kept for them (Needs.lua), `{ [itemId]
--- = units }`: each crate the filling the character carries most of, one carried whole first. None
--- for a crate with nothing of it carried, nor for one whose own text no longer lists the table's
--- things. By the client's own counts: no bag is walked.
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
-- login, when the client first says its quests are read: the login's own may come before that.
do
    local quests = {}
    for _, writ in pairs(D.writs) do quests[writ[3]] = true end
    local create = rawget(_G, "CreateFrame")
    local ok, frame = false, nil
    if callable(create) and next(quests) ~= nil then ok, frame = pcall(create, "Frame") end
    if ok and type(frame) == "table" and callable(frame.SetScript) and callable(frame.RegisterEvent) then
        -- The crates the bags held last: one coming or going is told to the lists (Needs.lua).
        local crates = {}
        frame:SetScript("OnEvent", function(self, event, quest)
            if event == "BAG_UPDATE_DELAYED" then
                local moved = false
                for id in pairs(D.crates) do
                    local n = carriedOf(id)
                    if crates[id] ~= n then crates[id], moved = n, true end
                end
                if moved and callable(BBB.NeedsChanged) then BBB:NeedsChanged() end
                return
            elseif event == "QUEST_TURNED_IN" then
                quest = BBB.PlainValue(quest)
                if quest == nil or not quests[quest] then return end
                handedIn[quest] = true
            else
                if not callable(BBB.KnownCharacterKey) or BBB:KnownCharacterKey() == nil then return end
                self:UnregisterEvent(event)
            end
            if callable(BBB.CraftKnownMirror) then BBB:CraftKnownMirror() end
        end)
        pcall(frame.RegisterEvent, frame, "QUEST_TURNED_IN")
        pcall(frame.RegisterEvent, frame, "QUEST_LOG_UPDATE")
        pcall(frame.RegisterEvent, frame, "BAG_UPDATE_DELAYED")
    end
end

-- ── Crafting's Favor tab ────────────────────────────────────────────────────

-- The tab UI/FavorFrame.lua left at load with the window's other files, on a client that has the
-- crates.
do
    local pane = rawget(BBB, "_favorPane")
    BBB._favorPane = nil
    if type(pane) == "table" and BBB:FavorOffered() and callable(BBB.RegisterCraftingPane) then
        BBB:RegisterCraftingPane(pane)
    end
end
