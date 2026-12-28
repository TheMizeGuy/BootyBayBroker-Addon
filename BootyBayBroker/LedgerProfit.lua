-- LedgerProfit.lua — Retail and WoW Forever (`_Mainline.toc` alone lists it): what this character's
-- goods cost it and what trading them earned, from its own records alone, never a market price. It
-- walks Ledger.lua's rows, the loot, the crafts, the removals and the mail history's letters in one
-- order, and keeps in `ledgerCost` what those stop saying: the loot, the crafts, and what goods cost
-- whose rows have left the Ledger. The Ledger's Profit view, LedgerHoldings.lua, the Market's item
-- page, the posting list and the minimap button read it.

local _, BBB = ...

local shared = rawget(BBB, "_ledgerShared")
BBB._ledgerShared = nil
if type(shared) ~= "table" then return end

-- What `ledgerCost` holds at most; the SavedVariables budget reads each off its declaration.
local MAX_LEDGER_COST_GOODS = 600
local MAX_LEDGER_COST_LOOT = 1200
local MAX_LEDGER_COST_CRAFTS = 200
local MAX_LEDGER_COST_HELD = 300
local MAX_LEDGER_COST_ROWS = 2000
local MAX_LEDGER_COST_MATERIALS = 8
local MAX_LEDGER_COST_ALLOCATED = 12
-- Of its four strings together, which the other three may fill: the rows have the room those leave.
local MAX_LEDGER_COST_BYTES = 120000

local DAY_SECONDS = 24 * 60 * 60
local MAX_ID = 2147483647
local MAX_QTY = 1000000
-- What a kept good's units and copper are written up to.
local MAX_UNITS, MAX_COPPER = 9999999999, 2 ^ 53 - 1

local P = {
    KEY = "ledgerCost",
    SHAPE = 1,
    -- Where a unit came from: first those with a cost on record, then those without. A split's
    -- leftover unit goes to the first of these on a tie. A looted unit is neither: it cost nothing.
    COSTED = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame", "vendor", "crafted" },
    BOUGHT = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame", "vendor" },
    UNKNOWN = { "crafted", "mailed", "unpriced" },
    -- The same in the saved record, a letter each.
    COSTED_MARK = { shopping = "s", watch = "w", watch_deals = "d", market_deals = "m", house = "h",
        frame = "f", vendor = "v", crafted = "c" },
    FREE_MARK = { looted = "L", crafted = "C", mailed = "M", unpriced = "U" },
    -- Beside the made units of a good into which something looted went, and, with the moment it was sent,
    -- beside those of a letter that may still come back.
    LOOSE_MARK = "l", AWAY_MARK = "P",
    -- What a row that left is, saved as its place here, so never move one; and the figure kept beside its units.
    ROWS = {
        { kind = "purchase_observed", copper = "purchase" },
        { kind = "vendor_purchase_observed", copper = "purchase" },
        { kind = "sale_invoice_observed", copper = "purchase", buyer = true },
        { kind = "sale_invoice_recovered", copper = "purchase", buyer = true },
        { kind = "sale_invoice_observed", copper = "sale", buyer = false },
        { kind = "sale_invoice_recovered", copper = "sale", buyer = false },
        { kind = "vendor_sale_observed", copper = "sale" },
        { kind = "post_observed", copper = "fee" },
        { kind = "cancel_observed", copper = "returned" },
        { kind = "mail_sent_observed" },
        { kind = "craft_observed" },
    },
    -- The origins that are the auction house, which the Bought view lists by, and the one that is not.
    AUCTION = { "shopping", "watch", "watch_deals", "market_deals", "house", "frame" },
    MERCHANT = { "vendor" },
    -- One auction's goods can come back in several letters: they are taken less than the shortest
    -- auction apart.
    SPLIT_SECONDS = 12 * 60 * 60,
    -- How long after its last cast our own press books the crafts it made.
    CRAFT_SLACK = 120,
    -- How far a cast and the game's word on what it made may stand apart.
    RESULT_SECONDS = 3,
    -- How far the records of one sent mail may stand apart, and how long one may take to come back: thirty
    -- days in the other's mailbox, then thirty in the player's own.
    MAIL_SECONDS = 30, AWAY_SECONDS = 62 * DAY_SECONDS,
    -- Moves whenever the record changes.
    serial = 0,
    -- Each open craft entry, by its recipe and what it made.
    open = {},
    rolls = {},
    versions = {},
}

-- ── Small helpers ───────────────────────────────────────────────────────────

local function whole(value, lo, hi)
    local n = tonumber(value)
    if n == nil or n ~= n or n < lo or n > hi or n ~= math.floor(n) then return nil end
    return n
end

-- One of the addon's own answers, or nothing where it has none or it raised.
local function ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn, BBB, ...)
    if not ok then return nil end
    return a, b
end

-- The player's local day of an instant (GoldSeries.lua's), else its UTC day.
function P.day(at)
    if type(BBB.LocalDayIndex) == "function" then
        local ok, day = pcall(BBB.LocalDayIndex, at)
        if ok and type(day) == "number" then return day end
    end
    return math.floor(at / DAY_SECONDS)
end

-- A day index (days since 1970-01-01) as its year, month and day of the month: the proleptic
-- Gregorian calendar, by arithmetic alone.
function P.civil(day)
    local z = day + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524)
        - math.floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400
    if m <= 2 then y = y + 1 end
    return { year = y, month = m, day = d, dayIndex = day }
end

-- Take `n` of `total` units out of `tally` (origin to units, summing to `total`) in
-- proportion: whole units, the leftover by largest remainder, a tie to the earlier origin in
-- `order`. Answers what it took, origin to units.
function P.take(tally, total, n, order)
    local taken = {}
    if n <= 0 or total <= 0 then return taken end
    if n > total then n = total end
    local given, rests = 0, {}
    for i = 1, #order do
        local origin = order[i]
        local units = tally[origin] or 0
        if units > 0 then
            local share = math.floor(units * n / total)
            taken[origin] = share
            given = given + share
            rests[#rests + 1] = { origin = origin, rest = units * n - share * total, i = i }
        end
    end
    table.sort(rests, function(a, b)
        if a.rest ~= b.rest then return a.rest > b.rest end
        return a.i < b.i
    end)
    for k = 1, n - given do
        local origin = rests[k].origin
        taken[origin] = taken[origin] + 1
    end
    for origin, units in pairs(taken) do
        tally[origin] = tally[origin] - units
        if units == 0 then taken[origin] = nil end
    end
    return taken
end

-- `amount` split over `parts` (origin to units, summing to `total`) in whole copper, the
-- leftover by largest remainder in `order`; the parts sum to `amount`, signed as it is. The
-- amount is taken as whole multiples of `total` and a rest under it, so no product passes
-- 2^53 for a total under 2^26 units.
function P.split(amount, parts, total, order)
    local out = {}
    if total <= 0 then return out end
    local sign = amount < 0 and -1 or 1
    local size = sign * amount
    local rest = math.fmod(size, total)
    local each = (size - rest) / total
    local given, rests = 0, {}
    for i = 1, #order do
        local units = parts[order[i]] or 0
        if units > 0 then
            local part = math.floor(rest * units / total)
            out[order[i]] = each * units + part
            given = given + each * units + part
            rests[#rests + 1] = { origin = order[i], rest = rest * units - part * total, i = i }
        end
    end
    table.sort(rests, function(a, b)
        if a.rest ~= b.rest then return a.rest > b.rest end
        return a.i < b.i
    end)
    for k = 1, math.min(size - given, #rests) do
        out[rests[k].origin] = out[rests[k].origin] + 1
    end
    for origin, share in pairs(out) do out[origin] = sign * share end
    return out
end

-- `n` of `total` units' share of `copper`.
local function share(copper, n, total)
    if n >= total then return copper end
    return math.floor(copper * n / total + 0.5)
end

-- What the units of one draw that had a cost earned of the `brought` copper they fetched, by where they came
-- from: those the player made at their own cost, the bought ones at theirs, by their number.
function P.gains(took, brought)
    local bought = took.costed - took.made
    local fetched = bought > 0 and share(brought, bought, took.costed) or 0
    local out = P.split(fetched - (took.cost - took.madeCost), took.by, bought, P.BOUGHT)
    if took.made > 0 then out.crafted = brought - fetched - took.madeCost end
    return out
end

-- ── The names goods go by ───────────────────────────────────────────────────

-- What the game calls an item, else what the addon saved of it.
function P.nameOf(id)
    local items = rawget(_G, "C_Item")
    local name = BBB.PlainValue(BBB.ClientCall(type(items) == "table" and items.GetItemNameByID or nil, id))
    if type(name) ~= "string" or name == "" then name = ask("SavedItemName", id) end
    return type(name) == "string" and name ~= "" and name or nil
end

-- The words a link carries, without the marks the client draws among them.
function P.linkWords(link)
    link = BBB.PlainValue(link)
    local name = type(link) == "string" and link:match("|h%[(.-)%]|h") or nil
    if name == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", ""):match("^%s*(.-)%s*$")
    return name ~= "" and name or nil
end

-- Whether an item comes in versions ("of the Bear"): WoW Forever's own table (ItemSuffixes.lua).
function P.versioned(id)
    local held = P.rolls[id]
    if held == nil then
        held = ask("ItemRollsSuffixes", id) == true
        P.rolls[id] = held
    end
    return held
end

-- The item's own name inside `name`, where `name` is one of its versions', and that version's suffix; false
-- where it is none.
function P.baseOf(id, name)
    local memo = P.versions[id]
    if memo == nil then
        memo = {}
        P.versions[id] = memo
    end
    if memo[name] ~= nil then return memo[name].base, memo[name].suffix end
    local first, join = ask("ItemSuffixOrder")
    local list, base, of = {}, false, nil
    ask("ItemSuffixList", id, list)
    for _, suffix in ipairs(list) do
        local words = ask("ItemSuffixName", suffix)
        if type(words) == "string" and type(join) == "string" then
            local part = first and words .. join or join .. words
            if #name > #part then
                local rest = nil
                if first and name:sub(1, #part) == part then
                    rest = name:sub(#part + 1)
                elseif not first and name:sub(-#part) == part then
                    rest = name:sub(1, #name - #part)
                end
                if rest ~= nil and (base == false or #rest < #base) then base, of = rest, suffix end
            end
        end
    end
    memo[name] = { base = base, suffix = of }
    return base, of
end

--- Which version of an item a kept name spells, for a row that draws it: the name, safe to draw, that
--- version as the client's item string, and the end of the name that tells it from the others (nil where the
--- game's language puts that first). Nil for the item's own name and for an item of one version.
function BBB:LedgerVersion(itemId, name)
    local id = whole(itemId, 1, MAX_ID)
    if id == nil or type(name) ~= "string" or not P.versioned(id) then return nil end
    local base, suffix = P.baseOf(id, name)
    if not base then return nil end
    return BBB.SafeEcho(name, 255), ask("ItemVersionString", id, suffix),
        name:sub(1, #base) == base and name:sub(#base + 1) or nil
end

-- Whether `name` is a version's of the item called `base`. A name without the base in it is turned down before
-- any suffix is spelled.
function P.versionOf(id, base, name)
    return name:find(base, 1, true) ~= nil and P.baseOf(id, name) == base
end

-- Whether an auction letter's subject names the item in it: the game has sent letters that name
-- another. Nil for an item the client cannot name yet.
function P.fits(id, name)
    local own = P.nameOf(id)
    if own == nil then return nil end
    return own == name or P.baseOf(id, name) == own
        or (not P.versioned(id) and name:sub(1, #own + 1) == own .. " ")
end

-- Whether a row says whose its name is: a craft's is its recipe's.
function P.tells(row)
    return row.itemId ~= nil and row.itemName ~= nil and row.kind ~= "craft_observed"
end

-- The ids the names on record stand for. On WoW Forever any row, looted good or letter that has both
-- says one; on Retail the rows alone do, those that left among them (`learnt`), since quality tiers share a
-- name, and the others can only take one away. A name two ids share stands for neither. With `sure`, for what is
-- written down, a letter taken at its word says none.
function P.names(book, rows, letters, sure)
    local ctx = { idOf = {}, bases = {}, asked = {}, byName = ask("GetGameVersion") == "forever" }
    local function learn(id, name)
        if ctx.idOf[name] == nil then ctx.idOf[name] = id elseif ctx.idOf[name] ~= id then ctx.idOf[name] = false end
        if P.versioned(id) then
            local base = P.baseOf(id, name) or name
            if ctx.bases[base] == nil then
                ctx.bases[base] = id
            elseif ctx.bases[base] ~= id then
                ctx.bases[base] = false
            end
        end
    end
    local function other(id, name)
        if ctx.byName then return learn(id, name) end
        if ctx.idOf[name] ~= nil and ctx.idOf[name] ~= id then ctx.idOf[name] = false end
    end
    for _, good in ipairs(book.learnt) do learn(good.id, good.name) end
    for _, list in ipairs({ book.leaving, rows }) do
        for _, row in ipairs(list) do
            if P.tells(row) then learn(row.itemId, row.itemName) end
        end
    end
    for _, good in pairs(book.goods) do
        if good.id ~= nil and good.name ~= nil then other(good.id, good.name) end
    end
    for _, pair in ipairs(letters.names) do
        if not (sure and pair.unsure) then other(pair.id, pair.name) end
    end
    return ctx
end

-- The id a name stands for, a version's whole name by its item's; false where two ids share it.
function P.idFor(ctx, name)
    local id = ctx.idOf[name]
    if id ~= nil or not ctx.byName or ctx.asked[name] then return id end
    ctx.asked[name] = true
    for base, versioned in pairs(ctx.bases) do
        if versioned and P.versionOf(versioned, base, name) then
            if id ~= nil and id ~= versioned then
                id = false
                break
            end
            id = versioned
        end
    end
    ctx.idOf[name] = id
    return id
end

-- Which good an id and a name are: its id, the key its units are counted under, and, for a version,
-- its whole name. On WoW Forever a name no record gives an id is a good of its own.
function P.place(ctx, id, name)
    if id == nil and name ~= nil then
        id = P.idFor(ctx, name)
        if id == false then return nil end
        if id == nil then return nil, ctx.byName and "n:" .. name or nil end
    end
    if id == nil then return nil end
    if name ~= nil and P.versioned(id) and P.baseOf(id, name) then return id, id .. ":" .. name, name end
    return id, id
end

-- ── The record ──────────────────────────────────────────────────────────────
--
-- Read once, held, and written as the client shuts down, a /reload included (P.save): `goods`, an
-- item's id and the words its link carries, by index; `loot`, one entry a good and day; `made`, one
-- entry a run of a recipe; `held`, what the goods cost and where they came from as of `through`, those the
-- player made in an entry of their own, and those in a letter then on its way (`away`, when it was sent). Up
-- to that moment every record has been counted into `held`, and none is counted again; `rows` are those that
-- have left the Ledger and are still to be; `learnt`, the goods whose name a row gave, by their places.

-- One good for each item and the words its link carries.
function P.good(book, id, name)
    if name ~= nil and not shared.nameFits(name) then name = nil end
    local text = (id ~= nil and ("%.0f"):format(id) or "") .. ":" .. (name or "")
    local good = book.goods[text]
    if good == nil then
        good = { id = id, name = name, text = text }
        book.goods[text] = good
    end
    return good
end

function P.addLoot(book, at, good, qty)
    book.loot[#book.loot + 1] = { at = at, good = good, qty = qty }
    book.latest[good] = book.loot[#book.loot]
end

function P.load(stored)
    local book = { goods = {}, loot = {}, latest = {}, made = {}, held = {}, leaving = {}, learnt = {}, through = 0 }
    if stored == nil then return book end
    local list = {}
    local function text(value) return type(value) == "string" and value or "" end
    for i, entry in ipairs(type(stored.goods) == "table" and stored.goods or {}) do
        local id, name = text(entry):match("^(%d*):(.*)$")
        id = whole(id, 1, MAX_ID)
        if id ~= nil or text(name) ~= "" then list[i] = P.good(book, id, name ~= "" and name or nil) end
    end
    for at, g, qty in text(stored.loot):gmatch("(%d+):(%d+):(%d+)") do
        at, qty = whole(at, 1, 2 ^ 40), whole(qty, 1, MAX_QTY)
        local good = list[tonumber(g)]
        if at ~= nil and qty ~= nil and good ~= nil then P.addLoot(book, at, good, qty) end
    end
    for at, g, made, mats in text(stored.made):gmatch("(%d+):(%d*):(%d+):([%d%*,]*)") do
        local entry = { at = whole(at, 1, 2 ^ 40), good = list[tonumber(g)], made = whole(made, 0, MAX_QTY),
            mats = {} }
        for id, qty in mats:gmatch("(%d+)%*(%d+)") do
            entry.mats[#entry.mats + 1] = { id = whole(id, 1, MAX_ID) or 0, qty = whole(qty, 1, MAX_QTY) or 0 }
        end
        if entry.at ~= nil and entry.made ~= nil then book.made[#book.made + 1] = entry end
    end
    for g, units, cost, from, depUnits, deposit in
        text(stored.held):gmatch("(%d+):(%d+):(%d+):([%a%d]*):(%d+):(%d+)") do
        local held = { good = list[tonumber(g)], units = tonumber(units), cost = tonumber(cost), by = {},
            free = {}, depUnits = tonumber(depUnits), deposit = tonumber(deposit) }
        local sum = 0
        for mark, n in from:gmatch("(%a)(%d+)") do
            n = tonumber(n)
            for origin, letter in pairs(P.COSTED_MARK) do
                if letter == mark then held.by[origin], sum = n, sum + n end
            end
            for origin, letter in pairs(P.FREE_MARK) do
                if letter == mark then held.free[origin] = n end
            end
            held.loose = held.loose or mark == P.LOOSE_MARK
            if mark == P.AWAY_MARK then held.away = n end
        end
        -- One whose parts do not add up to its units is dropped, never repaired.
        if held.good ~= nil and sum == held.units then book.held[#book.held + 1] = held end
    end
    for what, at, ordinal, g, qty, copper in text(stored.rows):gmatch("(%d+):(%d+):(%d+):(%d+):(%d+):(%d+)") do
        local form, good = P.ROWS[tonumber(what)], list[tonumber(g)]
        at, qty, copper = whole(at, 1, 2 ^ 40), whole(qty, 1, MAX_UNITS), whole(copper, 0, MAX_COPPER)
        if form ~= nil and good ~= nil and at ~= nil and qty ~= nil and copper ~= nil then
            local row = { at = at, ordinal = tonumber(ordinal), kind = form.kind, buyer = form.buyer, itemId = good.id,
                itemName = good.name, qty = qty, outputQty = qty, purchase = 0, sale = 0, fee = 0, returned = 0 }
            if form.copper ~= nil then row[form.copper] = copper end
            book.leaving[#book.leaving + 1] = row
        end
    end
    for g in text(stored.learnt):gmatch("%d+") do
        local good = list[tonumber(g)]
        if good ~= nil and good.id ~= nil and good.name ~= nil then table.insert(book.learnt, good) end
    end
    book.through = whole(stored.through, 1, 2 ^ 40) or 0
    return book
end

-- This character's record. One another character's file brought is started anew; one a newer build
-- wrote is read as none and never written over.
function P.book()
    if BBB.LEDGER_ENABLED == false then return nil end
    local live = BBB.KeptOwner()
    if live == nil then return nil end
    local db = BBB.CharacterDb(false)
    local stored = type(db) == "table" and db[P.KEY] or nil
    local kept = P.kept
    if kept ~= nil and kept.stored == stored and kept.owner == live then return kept.book end
    local readable = type(stored) == "table" and stored.v == P.SHAPE
    local mine = readable and BBB.KeptStanding(stored.owner, live) == "mine"
    local book = P.load(mine and stored or nil)
    book.foreign = stored ~= nil and not readable
    P.kept = { stored = stored, owner = live, book = book }
    P.open, P.serial = {}, P.serial + 1
    return book
end

function P.touch(book)
    book.changed = true
    P.serial = P.serial + 1
end

-- A row that left as the record writes it, `g` placing its good: nil where that finds no room, and empty for a row
-- that says nothing of what goods cost.
function P.packRow(book, row, g)
    local crafted = row.kind == "craft_observed"
    local qty = tonumber(crafted and row.outputQty or not crafted and row.qty) or 0
    if qty <= 0 or row.depositUnread or (row.itemId == nil and row.itemName == nil) then return "" end
    for what, form in ipairs(P.ROWS) do
        if form.kind == row.kind and (form.buyer == nil or form.buyer == row.buyer) then
            local at = g(P.good(book, row.itemId, not crafted and row.itemName or nil))
            return at and ("%d:%.0f:%.0f:%d:%.0f:%.0f"):format(what, row.at, row.ordinal or 0, at,
                math.min(qty, MAX_UNITS), math.min(form.copper and row[form.copper] or 0, MAX_COPPER))
        end
    end
    return ""
end

-- The record as it is saved; then, where not all the rows that left find room, when the last one without is from.
function P.pack(book, owner)
    local goods, index = {}, {}
    local function g(good)
        if index[good] == nil then
            if #goods >= MAX_LEDGER_COST_GOODS then return nil end
            goods[#goods + 1] = good.text
            index[good] = #goods
        end
        return index[good]
    end
    local held, loot, made, learnt = {}, {}, {}, {}
    local function keep(lot)
        local at = #held < MAX_LEDGER_COST_HELD and g(lot.good) or nil
        if at == nil then return end
        local from = {}
        local function part(mark, units)
            if (units or 0) > 0 then from[#from + 1] = mark .. ("%.0f"):format(math.min(units, MAX_UNITS)) end
        end
        for _, origin in ipairs(P.COSTED) do part(P.COSTED_MARK[origin], lot.by[origin]) end
        if lot.loose then part(P.LOOSE_MARK, lot.units) end
        part(P.AWAY_MARK, lot.away)
        for _, origin in ipairs({ "looted", "crafted", "mailed", "unpriced" }) do
            part(P.FREE_MARK[origin], lot.free[origin])
        end
        held[#held + 1] = ("%d:%.0f:%.0f:%s:%.0f:%.0f"):format(at, math.min(lot.units, MAX_UNITS),
            math.min(lot.cost, MAX_COPPER), table.concat(from), math.min(lot.depUnits, MAX_UNITS),
            math.min(lot.deposit, MAX_COPPER))
    end
    for _, lot in ipairs(book.held) do if lot.away == nil then keep(lot) end end
    -- Taken from the newest on, so that what no longer fits is the oldest, and written oldest first.
    for i = #book.made, math.max(1, #book.made - MAX_LEDGER_COST_CRAFTS + 1), -1 do
        local entry = book.made[i]
        local at = entry.good ~= nil and g(entry.good) or nil
        if at ~= nil or entry.good == nil then
            local mats = {}
            for k, mat in ipairs(entry.mats) do mats[k] = ("%.0f*%.0f"):format(mat.id, mat.qty) end
            table.insert(made, 1, ("%.0f:%s:%.0f:%s"):format(entry.at, at or "", entry.made,
                table.concat(mats, ",")))
        end
    end
    for i = #book.loot, math.max(1, #book.loot - MAX_LEDGER_COST_LOOT + 1), -1 do
        local entry = book.loot[i]
        local at = g(entry.good)
        if at ~= nil then table.insert(loot, 1, ("%.0f:%d:%.0f"):format(entry.at, at, entry.qty)) end
    end
    for _, good in ipairs(book.learnt) do learnt[#learnt + 1] = g(good) end
    local left, rows, over = {}, {}, nil
    for i, row in ipairs(book.leaving) do
        local text = P.packRow(book, row, g)
        if text ~= "" then left[#left + 1] = { at = row.at, i = i, text = text } end
    end
    -- What letters hold comes last, in the room that is left: few of them ever come back.
    for _, lot in ipairs(book.held) do if lot.away ~= nil then keep(lot) end end
    local record = { v = P.SHAPE, owner = owner, goods = goods, loot = table.concat(loot, ";"),
        made = table.concat(made, ";"), held = table.concat(held, ";"), learnt = table.concat(learnt, ","),
        through = book.through }
    table.sort(left, function(a, b)
        if a.at ~= b.at then return a.at > b.at end
        return a.i > b.i
    end)
    local room = MAX_LEDGER_COST_BYTES - #record.loot - #record.made - #record.held
    for _, row in ipairs(left) do
        room = room - #(row.text or "") - 1
        if row.text == nil or room < 0 or #rows >= MAX_LEDGER_COST_ROWS then
            over = row.at
            break
        end
        table.insert(rows, 1, row.text)
    end
    record.rows = table.concat(rows, ";")
    return record, over
end

-- ── What came in: loot and crafts ───────────────────────────────────────────

-- Past the cap the older half's days of one good become one, so its units stay; then the oldest go.
function P.thin(book)
    if #book.loot <= MAX_LEDGER_COST_LOOT then return end
    local kept, first, half = {}, {}, math.floor(#book.loot / 2)
    for i, entry in ipairs(book.loot) do
        local into = i <= half and first[entry.good] or nil
        if into ~= nil then
            into.qty = math.min(into.qty + entry.qty, MAX_QTY)
            if book.latest[entry.good] == entry then book.latest[entry.good] = into end
        else
            if i <= half then first[entry.good] = entry end
            kept[#kept + 1] = entry
        end
    end
    while #kept > MAX_LEDGER_COST_LOOT do
        local gone = table.remove(kept, 1)
        if book.latest[gone.good] == gone then book.latest[gone.good] = nil end
    end
    book.loot = kept
end

-- Past the cap the older half's runs of one recipe are joined two by two, into the later one, since by then
-- the materials of both had come in; the oldest goes only where no two are alike.
function P.joinRuns(book)
    if #book.made <= MAX_LEDGER_COST_CRAFTS then return end
    local kept, waiting, joined = {}, {}, {}
    for i = 1, math.floor(#book.made / 2) do
        local entry = book.made[i]
        local key = entry.good ~= nil and entry.good.text or ""
        for _, mat in ipairs(entry.mats) do key = key .. "\30" .. mat.id end
        local earlier = waiting[key]
        waiting[key] = earlier == nil and entry or nil
        if earlier ~= nil then
            joined[earlier] = true
            entry.made = math.min(entry.made + earlier.made, MAX_QTY)
            for k, mat in ipairs(entry.mats) do mat.qty = math.min(mat.qty + earlier.mats[k].qty, MAX_QTY) end
        end
    end
    for _, entry in ipairs(book.made) do
        if not joined[entry] then kept[#kept + 1] = entry end
    end
    while #kept > MAX_LEDGER_COST_CRAFTS do table.remove(kept, 1) end
    book.made = kept
end

-- The item a loot credit's key names and what its link calls it, a WoW Forever version by its whole
-- name.
function P.lootOf(key)
    local id, variant = tostring(key):match("^(%d+):?(%d*)$")
    id, variant = whole(id, 1, MAX_ID), tonumber(variant)
    if id == nil then return nil end
    local suffix = variant ~= nil and ask("ItemSuffixOfBonus", variant) or nil
    local name = suffix ~= nil and ask("ItemVersionName", id, suffix) or nil
    return id, name or P.nameOf(id)
end

-- What the loot session heard looted (LootSession.lua), one entry a good and day, dated by its first.
-- Its counts are the only ones taken: the item-flow record counts disenchanted dust and what an
-- opened box held as loot too.
function P.heard(kind, key, count)
    if kind ~= "item" then return end
    local id, name = P.lootOf(key)
    local qty, now, book = whole(count, 1, MAX_QTY), shared.clock(), P.book()
    if id == nil or qty == nil or now == nil or book == nil then return end
    now = math.floor(now)
    local good = P.good(book, id, name)
    local entry = book.latest[good]
    if entry ~= nil and P.day(entry.at) == P.day(now) then
        entry.qty = math.min(entry.qty + qty, MAX_QTY)
    else
        P.addLoot(book, now, good, qty)
        P.thin(book)
    end
    P.touch(book)
end

-- The recipe a cast is, as `{ item, makes, mats = { { id, qty } } }`, or nil for any other spell. A slot
-- several items fill uses the confirmed allocation where the addon made the craft.
function P.recipe(spell, guid)
    local key = "s:" .. ("%.0f"):format(spell)
    local token = ask("CraftAllocationForCast", spell, guid)
    local row
    if token then
        local chosen = ask("CraftQualitySaved", key, token)
        if not chosen then return nil end
        row = { resultItemId = chosen.output, resultQty = chosen.makes, reagents = chosen.reagents,
            allocatedGrade = chosen.quality }
    else
        row = ask("CraftSchematicFor", key) or ask("CraftBookRow", key)
    end
    if type(row) ~= "table" or type(row.reagents) ~= "table" or #row.reagents == 0
        or #row.reagents > (token and MAX_LEDGER_COST_ALLOCATED or MAX_LEDGER_COST_MATERIALS) then
        return nil
    end
    local items = rawget(_G, "C_Item")
    local count = type(items) == "table" and items.GetItemCount or nil
    local mats = {}
    for i, reagent in ipairs(row.reagents) do
        local id, qty = whole(reagent.itemId, 1, MAX_ID), whole(reagent.qty, 1, MAX_QTY)
        if id == nil or qty == nil then return nil end
        if type(reagent.alternatives) == "table" then
            local slot = { id }
            for _, other in ipairs(reagent.alternatives) do slot[#slot + 1] = other end
            for _, each in ipairs(slot) do
                local held = tonumber((BBB.PlainValue(BBB.ClientCall(count, each, true, false, true, true))))
                if held ~= nil and held > 0 then
                    id = each
                    local counts = reagent.tierQty
                    qty = type(counts) == "table" and whole(counts[each], 1, MAX_QTY) or qty
                    break
                end
            end
        end
        mats[i] = { id = id, qty = qty }
    end
    local item = whole(row.resultItemId, 1, MAX_ID)
    return { item = item, makes = item ~= nil and (whole(row.resultQty, 1, MAX_QTY) or 1) or 0,
        mats = mats, allocatedGrade = row.allocatedGrade }
end

-- Whether a cast took the materials an entry counts: Retail's next quality tier is another item.
function P.sameMaterials(entry, cast)
    if #entry.mats ~= #cast.mats then return false end
    for i, mat in ipairs(entry.mats) do
        if mat.id ~= cast.mats[i].id then return false end
    end
    return true
end

-- The last cast heard, into its recipe's entry: one entry for as long as nothing is booked in the
-- Ledger in between, dated by its last cast, so that nothing bought or sold between two casts stands
-- on the wrong side of either.
function P.land()
    local cast, book = P.cast, P.book()
    P.cast = nil
    if cast == nil or book == nil then return end
    local key = cast.spell .. ":" .. tostring(cast.item)
    local entry = P.open[key]
    if entry == nil or entry.booked ~= cast.booked or not P.sameMaterials(entry, cast) then
        entry = { at = cast.at, made = 0, mats = {},
            good = cast.item ~= nil and P.good(book, cast.item, P.nameOf(cast.item)) or nil }
        for i, mat in ipairs(cast.mats) do entry.mats[i] = { id = mat.id, qty = 0 } end
        book.made[#book.made + 1] = entry
        P.joinRuns(book)
        P.open[key] = entry
    end
    entry.at, entry.booked = cast.at, cast.booked
    entry.made = math.min(entry.made + cast.makes, MAX_QTY)
    for i, mat in ipairs(entry.mats) do mat.qty = math.min(mat.qty + cast.mats[i].qty, MAX_QTY) end
    P.touch(book)
end

-- What the game says a craft made, which counts the extra it threw off and, on Retail, names the
-- item of the quality that came out and the materials it gave back.
function P.answered(result)
    local cast = P.cast
    if cast == nil or cast.answered or cast.item == nil
        or math.abs(result.at - cast.at) > P.RESULT_SECONDS then
        return false
    end
    if cast.allocatedGrade and (cast.item ~= result.item
        or (cast.allocatedGrade > 0 and result.grade ~= cast.allocatedGrade)) then return false end
    cast.answered, cast.item, cast.makes = true, result.item, result.qty
    for _, mat in ipairs(cast.mats) do mat.qty = math.max(0, mat.qty - (result.back[mat.id] or 0)) end
    return true
end

--- A cast of the player's while a profession window stands or just closed (Professions.lua). Answers
--- whether it is a recipe's, whose materials then leave the goods on record at what they cost, and what
--- it made carries that cost.
function BBB:LedgerCraftHeard(spellId, guid)
    local spell, now = whole(BBB.PlainValue(spellId), 1, MAX_ID), shared.clock()
    local recipe = spell ~= nil and now ~= nil and P.recipe(spell, guid) or nil
    if recipe == nil then return false end
    P.land()
    P.cast = { at = math.floor(now), spell = spell, item = recipe.item, makes = recipe.makes,
        mats = recipe.mats, allocatedGrade = recipe.allocatedGrade, booked = ask("LedgerRevision") }
    P.serial = P.serial + 1
    if P.result ~= nil and P.answered(P.result) then P.result = nil end
    return true
end

function P.onResult(data)
    data = BBB.PlainValue(data)
    local now = shared.clock()
    if type(data) ~= "table" or now == nil then return end
    local item, qty = whole(BBB.PlainValue(data.itemID), 1, MAX_ID), whole(BBB.PlainValue(data.quantity), 1, MAX_QTY)
    if item == nil or qty == nil then return end
    local result = { at = math.floor(now), item = item, qty = qty, back = {},
        grade = whole(BBB.PlainValue(data.craftingQuality), 1, 10) }
    local returned = BBB.PlainValue(data.resourcesReturned)
    for _, each in ipairs(type(returned) == "table" and returned or {}) do
        local reagent = BBB.PlainValue(each.reagent)
        local id = whole(BBB.PlainValue(type(reagent) == "table" and reagent.itemID or nil), 1, MAX_ID)
        local units = whole(BBB.PlainValue(each.quantity), 1, MAX_QTY)
        if id ~= nil and units ~= nil then result.back[id] = (result.back[id] or 0) + units end
    end
    P.result = not P.answered(result) and result or nil
end

--- Whether units of an item came or went between two moments by a way the Ledger has no row for: looted,
--- crafted, used in a craft, in a letter the player sent or got back, or as the item-flow record names it.
--- Ledger.lua asks before it joins two trades with merchants. Nil where no record can be read.
function BBB:LedgerGoodMoved(itemId, from, till)
    local book = P.book()
    if book == nil then return nil end
    local function within(at) return at >= from and at <= till end
    local function takes(mats)
        for _, mat in ipairs(mats) do if mat.id == itemId then return true end end
        return false
    end
    local cast = P.cast
    if cast ~= nil and within(cast.at) and (cast.item == itemId or takes(cast.mats)) then return true end
    for _, entry in ipairs(book.made) do
        if within(entry.at) and ((entry.good ~= nil and entry.good.id == itemId) or takes(entry.mats)) then
            return true
        end
    end
    for _, entry in ipairs(book.loot) do
        if within(entry.at) and entry.good.id == itemId then return true end
    end
    for _, letter in ipairs(P.letters().list) do
        if within(letter.at) and (letter.sent or letter.returned) then
            for _, item in ipairs(letter.items) do if item.itemId == itemId then return true end end
        end
    end
    -- The removals, letters that fell off the mail history among them: asked of pair after pair, so read once
    -- for as long as they stand.
    local mark, gone = shared.leavesMark(), P.gone
    if gone == nil or gone.mark ~= mark then
        gone = { mark = mark, list = shared.leaves(BBB.KeptOwner()) }
        P.gone = gone
    end
    for _, left in ipairs(gone.list) do
        if within(left.at) and left.itemId == itemId then return true end
    end
    return false
end

-- ── The letters ─────────────────────────────────────────────────────────────

-- The letters the mail history holds, opened and sent, read once for as long as it stands, oldest first:
-- `list` of what a walk counts, `names` of an item's id beside the words its letter spells, and by good how
-- many of its auctions sold (`sold`, by name) and ran out (`back`, by id, a version's by its whole name:
-- `expired`; a cancelled one is not counted). What came back is the letter's own attachment, never its
-- subject. Read again once the client names an item it could not (`unnamed`); `turn` counts the readings.
function P.letters()
    local db = BBB.CharacterDb(false)
    local store = type(db) == "table" and db.mailHistory or nil
    local rows = type(store) == "table" and store.rows or nil
    local count = type(rows) == "table" and #rows or 0
    local serial, held = ask("MailHistorySerial"), P.post
    local stands = held ~= nil and held.store == store and held.count == count and held.serial == serial
    for id in pairs(stands and held.unnamed or {}) do stands = stands and P.nameOf(id) == nil end
    if stands then return held end
    local out = { store = store, count = count, serial = serial, turn = (held and held.turn or 0) + 1, list = {},
        names = {}, unnamed = {}, sold = {}, back = {} }
    local letters, parts, sent = ask("MailHistoryRows") or {}, {}, {}
    for i = #letters, 1, -1 do P.readLetter(out, letters[i], parts, sent) end
    -- A mail history at its cap has let older letters go.
    local summary = ask("MailHistorySummary")
    if type(summary) == "table" and (tonumber(summary.held) or 0) >= (tonumber(summary.cap) or math.huge) then
        out.from = letters[#letters] and letters[#letters].at or nil
    end
    P.post = out
    return out
end

-- Whether the one item in a letter is the one its subject names, whose name that then is: taken at the
-- letter's word (`unsure`) until the client can name the item.
function P.learnName(out, item, name)
    if item == nil or name == nil then return false end
    local fits = P.fits(item.itemId, name)
    if fits == false then return false end
    out.names[#out.names + 1] = { id = item.itemId, name = name, unsure = fits == nil }
    if fits == nil then out.unnamed[item.itemId] = true end
    return true
end

-- The letter the player sent that `letter` brings back, whole or in part: the last with those goods still
-- away, one of the same subject before any other. Nil where none is held.
function P.sentAs(sent, letter)
    for _, alike in ipairs({ true, false }) do
        for i = #sent, 1, -1 do
            local rest = sent[i].rest
            local fits = not alike or sent[i].subject == letter.subject
            for _, item in ipairs(letter.items) do fits = fits and (rest[item.itemId] or 0) >= item.count end
            if fits then
                for _, item in ipairs(letter.items) do rest[item.itemId] = rest[item.itemId] - item.count end
                return sent[i]
            end
        end
    end
    return nil
end

function P.readLetter(out, letter, parts, sent)
    local items = type(letter.items) == "table" and letter.items or {}
    if letter.kind == "sent" then
        if #items == 0 then return end
        local rest = {}
        for _, item in ipairs(items) do rest[item.itemId] = item.count end
        sent[#sent + 1] = { at = letter.at, subject = letter.subject, rest = rest, counted = letter.counted }
        if letter.counted then out.list[#out.list + 1] = { at = letter.at, items = items, sent = true } end
        return
    end
    if letter.letterKind ~= "player" and letter.subject == BBB.PlainValue(rawget(_G, "RETRIEVING_DATA")) then
        -- The client had not loaded the item an auction letter names, and one with goods and no invoice brings an
        -- auction back; whether it ran out or was cancelled is not said.
        if #items > 0 and (letter.letterKind == "system" or letter.letterKind == "returned") then
            out.list[#out.list + 1] = { at = letter.at, ended = "unknown", items = items }
        end
        return
    end
    if letter.letterKind == "player" or letter.letterKind == "system" then
        if #items > 0 then out.list[#out.list + 1] = { at = letter.at, items = items } end
        return
    end
    if letter.letterKind == "sale" then
        local name = ask("MailHistoryAuctionItem", letter.subject, "sale")
        if name ~= nil then out.sold[name] = (out.sold[name] or 0) + 1 end
        return
    end
    local item = #items == 1 and items[1] or nil
    if letter.letterKind == "won" then
        P.learnName(out, item, (ask("MailHistoryAuctionItem", letter.subject, "won")))
        return
    end
    local fn = BBB.MailHistoryReturn
    if letter.letterKind ~= "returned" or type(fn) ~= "function" then return end
    local ok, ended, name, stated = pcall(fn, BBB, letter.subject)
    if not ok then return end
    if ended == nil then
        -- The player's own letter, which nobody took or its reader sent back. Goods of one that was not
        -- counted never left the record.
        local was = #items > 0 and P.sentAs(sent, letter) or nil
        if #items > 0 and (was == nil or was.counted) then
            out.list[#out.list + 1] = { at = letter.at, items = items, returned = true, sentAt = was and was.at }
        end
        return
    end
    local units = 0
    for _, each in ipairs(items) do units = units + each.count end
    local fits = P.learnName(out, item, name)
    -- Letters that name one count between them are one auction's, up to that count.
    local key = ended .. "\30" .. name .. "\30" .. stated
    local part, again = parts[key], false
    if fits and units < stated and part ~= nil and part.units + units <= stated
        and letter.at - part.at <= P.SPLIT_SECONDS then
        part.units, again = part.units + units, true
    elseif fits then
        parts[key] = { units = units, at = letter.at }
    end
    out.list[#out.list + 1] = { at = letter.at, ended = ended, items = items, name = fits and name or nil }
    for _, each in ipairs(items) do
        local back = out.back[each.itemId] or { expired = 0, names = {} }
        out.back[each.itemId] = back
        local own = fits and P.versioned(each.itemId) and P.baseOf(each.itemId, name) and name or nil
        local version = own ~= nil and (back.names[own] or { expired = 0 }) or nil
        if own ~= nil then back.names[own] = version end
        for _, tally in ipairs(ended == "expired" and not again and { back, version } or {}) do
            tally.expired = tally.expired + 1
        end
    end
end

-- The name an item's auctions go by in the letters, and whether that is one version's: the words its
-- link carries, else what the item's own link or name says.
function P.wordsOf(id, link)
    local name = P.linkWords(link)
    if name == nil and link ~= nil and P.versioned(id) then
        local of, suffix = ask("ItemVersionOfLink", link)
        name = of == id and suffix ~= nil and ask("ItemVersionName", id, suffix) or nil
    end
    name = name or P.nameOf(id)
    return name, name ~= nil and P.versioned(id) and P.baseOf(id, name) ~= false
end

-- Whether the auctions sold under `name` were this item's, by the walk's own rule (P.idFor). On Retail a
-- name no row gives an item may be another quality tier's.
function P.owns(ctx, id, name)
    local whose = P.idFor(ctx, name)
    return whose == id or (whose == nil and ctx.byName)
end

--- How often this character's auctions of an item came back unsold and how often they sold, over the
--- opened letters the mail history keeps: `{ back, sold }`, `back` those that ran out, never one the player
--- cancelled, `sold` nil where the sales under its name may be another item's; nil where the record cannot
--- say. For a WoW Forever green that comes in versions, those of the version `link` names. Asked at each
--- hover: whose a name is stands as the record was last walked.
function BBB:AuctionsCameBack(itemId, link)
    local id, post = whole(itemId, 1, MAX_ID), P.letters()
    if id == nil or post.count == 0 then return nil end
    local name, version = P.wordsOf(id, link)
    if name == nil or (P.versioned(id) and not version) then return nil end
    local back, sold = post.back[id], post.sold[name]
    if version then back = back and back.names[name] end
    local walked = sold ~= nil and (P.walked or P.read(self, false)) or nil
    if sold ~= nil and not (walked ~= nil and P.owns(walked.ctx, id, name)) then
        return { back = back and back.expired or 0 }
    end
    return { back = back and back.expired or 0, sold = sold or 0 }
end

-- ── The goods on record ─────────────────────────────────────────────────────

-- The units of one good: those bought by where they came from (`by`, summing to `units`, `cost` in all),
-- those the player made at what their materials cost (`made`, `madeCost`, `loose` where something looted went
-- into any), and those with no cost (`free`, summing to `freeUnits`).
function P.empty(id, key, name)
    return { key = key, id = id, name = name, units = 0, cost = 0, by = {}, made = 0, madeCost = 0, free = {},
        freeUnits = 0, at = 0 }
end

function P.lot(state, id, key, name)
    local lot = state.lots[key]
    if lot == nil then
        lot = P.empty(id, key, name)
        state.lots[key] = lot
        state.order[#state.order + 1] = lot
        if id ~= nil then
            state.family[id] = state.family[id] or {}
            table.insert(state.family[id], lot)
        end
    end
    -- What came by mail first names nothing.
    lot.name = lot.name or name
    return lot
end

function P.bring(lot, origin, units)
    lot.free[origin] = (lot.free[origin] or 0) + units
    lot.freeUnits = lot.freeUnits + units
end

function P.make(lot, units, cost, loose)
    lot.made, lot.madeCost, lot.loose = lot.made + units, lot.madeCost + cost, lot.loose or loose
end

-- The lots units of a good may come out of: its own; then, for a version, the units no record names
-- the version of, and for an item whose version is not named, each version, the first to come in first.
function P.sources(state, id, key)
    local out = { state.lots[key] }
    if id == nil or not P.versioned(id) then return out end
    if key ~= id then
        out[#out + 1] = state.lots[id]
        return out
    end
    for _, lot in ipairs(state.family[id] or {}) do
        if lot.key ~= key then out[#out + 1] = lot end
    end
    return out
end

local function into(sum, part)
    for origin, units in pairs(part) do sum[origin] = (sum[origin] or 0) + units end
end

-- Of the units bought from `origins`, at the average of every bought one, until `out` holds `n`.
function P.drawBought(sources, n, out, origins)
    for _, lot in ipairs(sources) do
        local held = 0
        for _, origin in ipairs(origins) do held = held + (lot.by[origin] or 0) end
        local units = math.min(n - out.costed - out.looted, held)
        if units > 0 then
            local cost = share(lot.cost, units, lot.units)
            local by = P.take(lot.by, held, units, origins)
            lot.units, lot.cost = lot.units - units, lot.cost - cost
            out.costed, out.cost = out.costed + units, out.cost + cost
            into(out.by, by)
            into(out.from, by)
        end
    end
end

-- The looted units, which cost nothing, until `out` holds `n`.
function P.drawLooted(sources, n, out)
    for _, lot in ipairs(sources) do
        local units = math.min(n - out.costed - out.looted, lot.free.looted or 0)
        if units > 0 then
            P.bring(lot, "looted", -units)
            out.looted = out.looted + units
            out.from.looted = (out.from.looted or 0) + units
        end
    end
end

-- Take `n` units out of `sources`: those bought at auction first, at the bought ones' average, then those the
-- player made, at theirs, then the looted ones, then a merchant's, then the rest. A merchant's food and drink
-- are bought to be used up, which no record hears of. Goods `given` away earn nothing their cost could be set
-- against, so of those the looted ones go first. `costed` counts the bought and the made, `made` the second
-- alone; `by` splits those over where they came from, `from` every unit taken. `loose` of the made ones, at
-- `looseCost`, may have cost less than they are worth.
function P.draw(sources, n, given)
    local out = { costed = 0, cost = 0, made = 0, madeCost = 0, looted = 0, other = 0, loose = 0, looseCost = 0,
        by = {}, from = {} }
    if given then P.drawLooted(sources, n, out) end
    P.drawBought(sources, n, out, P.AUCTION)
    for _, lot in ipairs(sources) do
        local units = math.min(n - out.costed - out.looted, lot.made)
        if units > 0 then
            local cost = share(lot.madeCost, units, lot.made)
            lot.made, lot.madeCost = lot.made - units, lot.madeCost - cost
            out.costed, out.cost = out.costed + units, out.cost + cost
            out.made, out.madeCost = out.made + units, out.madeCost + cost
            into(out.by, { crafted = units })
            into(out.from, { crafted = units })
            if lot.loose then out.loose, out.looseCost = out.loose + units, out.looseCost + cost end
            if lot.made == 0 then lot.loose = false end
        end
    end
    P.drawLooted(sources, n, out)
    P.drawBought(sources, n, out, P.MERCHANT)
    for _, lot in ipairs(sources) do
        local held = lot.freeUnits - (lot.free.looted or 0)
        local units = math.min(n - out.costed - out.looted - out.other, held)
        if units > 0 then
            into(out.from, P.take(lot.free, held, units, P.UNKNOWN))
            lot.freeUnits = lot.freeUnits - units
            out.other = out.other + units
        end
    end
    return out
end

-- What a draw took, into another lot as it was: where each unit came from and what it cost.
function P.put(lot, took)
    lot.units, lot.cost = lot.units + took.costed - took.made, lot.cost + took.cost - took.madeCost
    if took.made > 0 then P.make(lot, took.made, took.madeCost, took.loose > 0) end
    for origin, units in pairs(took.from) do
        local costed = took.by[origin] or 0
        if origin ~= "crafted" and costed > 0 then lot.by[origin] = (lot.by[origin] or 0) + costed end
        if units > costed then P.bring(lot, origin, units - costed) end
    end
end

-- What a letter sent at `at` holds of an item, all its stacks together, apart from the goods on record until
-- it comes back.
function P.parcel(state, id, at)
    local away = state.away[id] or {}
    state.away[id] = away
    for _, parcel in ipairs(away) do if parcel.at == at then return parcel end end
    local parcel = P.empty(id, id, nil)
    parcel.at, away[#away + 1] = at, parcel
    return parcel
end

function P.pay(state, id, units, copper)
    local pool = state.deposits[id] or { units = 0, copper = 0 }
    state.deposits[id] = pool
    pool.units, pool.copper = pool.units + units, pool.copper + copper
end

-- The deposits `units` auctioned of an item stand at, taken off what its posts paid. An item's versions
-- pay one deposit, so they share it.
function P.unpay(state, id, units)
    local pool = id ~= nil and state.deposits[id] or nil
    if pool == nil or pool.units <= 0 then return 0 end
    units = math.min(units, pool.units)
    local copper = share(pool.copper, units, pool.units)
    pool.units, pool.copper = pool.units - units, pool.copper - copper
    return copper
end

-- What the walk sums for an item, whatever its version (BBB:LedgerCostBasis).
function P.item(state, id, name)
    local item = state.items[id]
    if item == nil then
        item = { itemId = id, units = 0, cost = 0, made = 0, madeCost = 0, looted = 0, boughtSince = 0, left = 0,
            realised = 0, resold = 0, unmatched = 0 }
        state.items[id] = item
    end
    item.itemName = item.itemName or name
    return item
end

-- ── The steps of the walk ───────────────────────────────────────────────────
--
-- One for each kind of record, each `(state, record, at, quiet)`. `quiet` for a record that has left
-- the Ledger: its units and costs count on, its sums do not.

local STEP = {}

function STEP.loot(state, entry, at)
    local id, key, version = P.place(state.ctx, entry.good.id, entry.good.name)
    if key == nil then return end
    local lot = P.lot(state, id, key, version or entry.good.name)
    P.bring(lot, "looted", entry.qty)
    lot.at = at
end

-- What a letter from a player or the game brought: no record says what it cost.
function STEP.mailed(state, letter, at)
    for _, item in ipairs(letter.items) do
        local id, key = P.place(state.ctx, item.itemId, nil)
        local lot = P.lot(state, id, key, nil)
        P.bring(lot, "mailed", item.count)
        lot.at = at
    end
end

-- The materials leave at what they cost and the product carries it. A material with no cost on record
-- counts at what a merchant asks for it, where one sells it; where none does, the product's cost is not
-- known.
function STEP.craft(state, entry, at)
    local cost, known, loose = 0, true, false
    for _, mat in ipairs(entry.mats) do
        local id, key = P.place(state.ctx, mat.id, nil)
        local took = P.draw(P.sources(state, id, key), mat.qty)
        cost, loose = cost + took.cost, loose or took.looted + took.loose > 0
        local missing = mat.qty - took.costed - took.looted
        if missing > 0 then
            local price = whole(ask("MerchantPriceFor", mat.id), 1, 2 ^ 40)
            if price ~= nil then cost = cost + price * missing else known = false end
        end
        local item = state.items[mat.id]
        if item ~= nil then item.left = item.left + took.costed - took.made end
    end
    if entry.good == nil or entry.made <= 0 then return end
    local id, key, version = P.place(state.ctx, entry.good.id, entry.good.name)
    if key == nil then return end
    local lot = P.lot(state, id, key, version or entry.good.name)
    lot.at = at
    if not known then return P.bring(lot, "crafted", entry.made) end
    P.make(lot, entry.made, cost, loose)
end

-- Units that left with no sale: salvaged, opened, handed in or destroyed, or given away by `way`, "mail" or
-- "trade".
function P.used(state, id, key, qty, at, quiet, way)
    if key == nil or qty <= 0 then return end
    local took = P.draw(P.sources(state, id, key), qty, way ~= nil)
    local item = state.items[id]
    if item ~= nil then item.left = item.left + took.costed - took.made end
    if state.trail ~= nil and not quiet and at > state.from then
        table.insert(state.trail.leaves, { at = at, qty = qty })
    end
    if way == "mail" and id ~= nil then P.put(P.parcel(state, id, at), took) end
end

function STEP.left(state, removal, at)
    local id, key = P.place(state.ctx, removal.itemId, nil)
    P.used(state, id, key, removal.qty, at, false, removal.via)
end

function STEP.sent(state, letter, at, quiet)
    for _, item in ipairs(letter.items) do
        local id, key = P.place(state.ctx, item.itemId, nil)
        P.used(state, id, key, item.count, at, quiet, "mail")
    end
end

-- The parcels `count` units of an item that `letter` brought back can have been in: those sent at its `sentAt`;
-- or, where the letter sent has fallen off the mail history, the oldest sent `before` all that are still on it.
-- One that holds as many goes before one that holds fewer, some of whose goods were on no record.
function P.parcels(state, id, letter, count)
    local out, holdsAll = {}, false
    for _, parcel in ipairs(state.away[id] or {}) do
        local first, held = out[1], parcel.units + parcel.made + parcel.freeUnits
        local all = held >= count
        if letter.sentAt ~= nil then
            if math.abs(parcel.at - letter.sentAt) <= P.MAIL_SECONDS then out[#out + 1] = parcel end
        elseif held > 0 and parcel.at < (letter.before or 0)
            and (first == nil or (all and not holdsAll) or (all == holdsAll and parcel.at < first.at)) then
            out[1], holdsAll = parcel, all
        end
    end
    return out
end

-- A letter of the player's own that came back: its goods stand on record as before they went. Where no parcel
-- can have held them, no record says what they cost.
function STEP.returned(state, letter, at, quiet)
    for _, item in ipairs(letter.items) do
        local id, key = P.place(state.ctx, item.itemId, nil)
        local lot, sources = P.lot(state, id, key, nil), P.parcels(state, id, letter, item.count)
        lot.at = at
        if #sources == 0 then
            P.bring(lot, "mailed", item.count)
        else
            local took, sums = P.draw(sources, item.count), state.items[id]
            P.put(lot, took)
            if sums ~= nil then sums.left = sums.left - took.costed + took.made end
            if state.trail ~= nil and not quiet and at > state.from then
                table.insert(state.trail.leaves, { at = at, qty = -item.count })
            end
        end
    end
end

-- An auction of the player's own that ran out or was cancelled: what its deposit cost.
function STEP.back(state, letter, at)
    for _, item in ipairs(letter.items) do
        local id, key, version = P.place(state.ctx, item.itemId, letter.name)
        local copper = P.unpay(state, id, item.count)
        if state.trail ~= nil and at > state.from then
            table.insert(state.trail.lost, { at = at, key = key, itemId = id, version = version,
                itemName = version or letter.name, ended = letter.ended, units = item.count, copper = copper })
        end
    end
end

-- Where a purchase row's units came from: the press the record names, the auction house for a press
-- it does not name, the game's own window (or another addon) for a buyer's invoice no press of the
-- addon booked, a merchant for a vendor's.
function P.boughtVia(state, row)
    if row.kind == "vendor_purchase_observed" then return "vendor" end
    if row.kind == "purchase_observed" then return state.presses[row.at .. ":" .. row.ordinal] or "house" end
    return "frame"
end

function P.buy(state, row, id, key, name, qty)
    if key == nil then return end
    local lot = P.lot(state, id, key, name)
    lot.at = row.at
    if row.purchase > 0 then
        local origin = P.boughtVia(state, row)
        lot.units, lot.cost = lot.units + qty, lot.cost + row.purchase
        lot.by[origin] = (lot.by[origin] or 0) + qty
    else
        P.bring(lot, "unpriced", qty)
    end
    if id == nil then return end
    local item = P.item(state, id, row.itemName)
    if row.kind ~= "vendor_purchase_observed" then item.auction = true end
    if row.purchase > 0 then table.insert(state.buys, { id = id, at = row.at, qty = qty }) end
end

function P.sell(state, row, id, key, name, qty, quiet)
    local vendor = row.kind == "vendor_sale_observed"
    local took = P.draw(key ~= nil and P.sources(state, id, key) or {}, qty)
    -- The deposit a sale's mail brings back was the post's, so neither side counts it.
    if not vendor then P.unpay(state, id, qty) end
    if quiet then return end
    local proceeds = row.sale
    if row.kind == "sale_invoice_observed" then proceeds = proceeds - row.fee end
    local known = took.costed + took.looted
    local brought = known > 0 and share(proceeds, known, qty) or 0
    local costed = took.looted == 0 and brought or (took.costed > 0 and share(proceeds, took.costed, qty) or 0)
    -- What the goods that cost all they are earned, which a return is said of.
    local paid = took.costed - took.loose
    local earned = took.loose == 0 and costed or (paid > 0 and share(proceeds, paid, qty) or 0)
    local gains, resold, auctioned = P.gains(took, costed), 0, false
    for _, origin in ipairs(P.AUCTION) do
        resold, auctioned = resold + (gains[origin] or 0), auctioned or (took.by[origin] or 0) > 0
    end
    state.realised, state.resold = state.realised + brought - took.cost, state.resold + resold
    if key ~= nil then state.unmatched = state.unmatched + qty - known end
    if auctioned then state.resales = state.resales + 1 end
    if id ~= nil then
        local item = P.item(state, id, row.itemName)
        item.realised, item.resold = item.realised + brought - took.cost, item.resold + resold
        item.unmatched = item.unmatched + qty - known
    end
    if row.kind == "sale_invoice_observed" and key ~= nil then
        state.last[key] = { id = id, version = name, at = row.at, unit = math.floor(row.sale / qty) }
    end
    if state.trail == nil then return end
    if qty > known + took.other then took.from.none = qty - known - took.other end
    table.insert(state.trail.sales, { at = row.at, key = key or "n:" .. tostring(row.itemName), itemId = id,
        version = name, itemName = name or row.itemName, rowKey = row.itemKey, qty = qty,
        matched = took.costed, cost = took.cost, known = known, brought = brought, gain = costed - took.cost,
        free = known - paid, paid = took.cost - took.looseCost, earned = earned - took.cost + took.looseCost,
        proceeds = proceeds, fee = row.kind == "sale_invoice_observed" and row.fee or 0, from = took.from,
        gains = gains })
end

function STEP.row(state, row, at, quiet)
    local kind, qty = row.kind, tonumber(row.qty) or 0
    if kind == "craft_observed" then
        -- A craft no cast was heard of: its materials are not known.
        local made = tonumber(row.outputQty) or 0
        if row.itemId ~= nil and made > 0 and not state.heardCraft(at) then
            local id, key = P.place(state.ctx, row.itemId, nil)
            P.bring(P.lot(state, id, key, nil), "crafted", made)
        end
        return
    end
    local id, key, version = P.place(state.ctx, row.itemId, row.itemName)
    if kind == "post_observed" then
        if id ~= nil and qty > 0 and not row.depositUnread then P.pay(state, id, qty, row.fee) end
    elseif kind == "cancel_observed" then
        local pool = id ~= nil and state.deposits[id] or nil
        if pool ~= nil and row.returned > 0 then pool.copper = math.max(0, pool.copper - row.returned) end
        if row.fee > 0 and state.trail ~= nil and not quiet then
            table.insert(state.trail.lost, { at = at, key = key, itemId = id, version = version,
                itemName = version or row.itemName, ended = "cancelled", units = 0, copper = row.fee })
        end
    elseif qty <= 0 then
        return
    elseif kind == "mail_sent_observed" then
        P.used(state, id, key, qty, at, quiet, "mail")
    elseif row.purchase > 0 or row.buyer then
        P.buy(state, row, id, key, version or row.itemName, qty)
    elseif row.sale > 0 then
        P.sell(state, row, id, key, version, qty, quiet)
    end
end

-- ── The walk ────────────────────────────────────────────────────────────────

-- The Ledger's rows that are this character's: another's in the same file (a copied folder) are not
-- its goods.
function P.rows(self, live)
    local summary = self:LedgerSummary()
    if type(summary) ~= "table" then return nil end
    local rows, mine = {}, {}
    for _, row in ipairs(summary.rows) do
        local who = row.character
        if mine[who] == nil then mine[who] = live == nil or BBB.KeptStanding(who, live) == "mine" end
        if mine[who] then rows[#rows + 1] = row end
    end
    return rows
end

-- The last cast of the run whose row our own press booked at `at`; nil where no cast was heard.
function P.lastCast(book, at)
    local last = nil
    for _, entry in ipairs(book.made) do
        if entry.at <= at + 1 and at - entry.at <= P.CRAFT_SLACK then last = math.max(last or 0, entry.at) end
    end
    return last
end

-- What every record up to the book's last count left, with `trail` to follow each sale, each lost
-- auction and each unit that left after `from`, where a period's sums are wanted.
function P.newState(ctx, book, trail, from)
    local state = { ctx = ctx, lots = {}, order = {}, family = {}, away = {}, items = {}, deposits = {}, buys = {},
        last = {}, realised = 0, resold = 0, resales = 0, unmatched = 0, trail = trail, from = from or 0,
        presses = shared.presses() }
    function state.heardCraft(at) return P.lastCast(book, at) ~= nil end
    for _, held in ipairs(book.held) do
        local id, key, version = P.place(ctx, held.good.id, held.good.name)
        if key ~= nil then
            local lot = held.away ~= nil and id ~= nil and P.parcel(state, id, held.away)
                or P.lot(state, id, key, version or held.good.name)
            if held.by.crafted ~= nil then
                P.make(lot, held.units, held.cost, held.loose)
            else
                lot.units, lot.cost = lot.units + held.units, lot.cost + held.cost
                into(lot.by, held.by)
            end
            for origin, units in pairs(held.free) do P.bring(lot, origin, units) end
            if id ~= nil then
                if held.depUnits > 0 then P.pay(state, id, held.depUnits, held.deposit) end
                local bought = (held.free.unpriced or 0) > 0
                for _, origin in ipairs(P.AUCTION) do bought = bought or (held.by[origin] or 0) > 0 end
                if bought then P.item(state, id, held.good.name).auction = true end
            end
        end
    end
    return state
end

-- Every record after what the book has counted (`book.through`), in time order; at one second what came
-- in stands before what went out. `rows` are the Ledger's: each counts whatever its time, since it may have been
-- booked or have left late. With `upTo`, those up to that moment alone and of the rows only the ones that left.
function P.events(book, rows, letters, live, upTo)
    local events = {}
    local function add(at, rank, step, record, quiet)
        if (step ~= STEP.row and at <= book.through) or (upTo ~= nil and at > upTo) then return end
        events[#events + 1] = { at = at, rank = rank, seq = #events, step = step, record = record, quiet = quiet }
    end
    -- Up to three records tell of one mail the player sent: the Ledger's own row, which counts it whole, the
    -- item-flow record, stack by stack, and the letter. The first of them that is there counts.
    local mails, stacks = {}, {}
    local function note(of, id, at)
        of[id] = of[id] or {}
        table.insert(of[id], at)
    end
    local function told(of, id, at)
        for _, when in ipairs(of[id] or {}) do if math.abs(when - at) <= P.MAIL_SECONDS then return true end end
        return false
    end
    -- A Retail craft may consume a purchase stamped in the same server second.
    local retail = ask("GetGameVersion") == "retail"
    local function row(each, quiet)
        local bought = each.purchase > 0 or each.buyer
        local rank = bought and (retail and 2 or 3) or each.kind == "craft_observed" and 3 or 4
        if quiet or upTo == nil then add(each.at, rank, STEP.row, each, quiet) end
        if each.kind == "mail_sent_observed" and each.itemId ~= nil then note(mails, each.itemId, each.at) end
    end
    for _, entry in ipairs(book.loot) do add(entry.at, 1, STEP.loot, entry) end
    for _, entry in ipairs(book.made) do add(entry.at, retail and 3 or 2, STEP.craft, entry) end
    for _, each in ipairs(book.leaving) do row(each, true) end
    for _, each in ipairs(rows) do row(each) end
    -- A letter the mail history let go stands among the removals, each of its goods for itself.
    local posted = {}
    for _, removal in ipairs(shared.leaves(live)) do
        local via = removal.via
        if via == "letter" or via == "back" then
            posted[#posted + 1] = { at = removal.at, items = { { itemId = removal.itemId, count = removal.qty } },
                sent = via == "letter", returned = via == "back", before = removal.at }
        elseif not (via == "mail" and told(mails, removal.itemId, removal.at)) then
            add(removal.at, 5, STEP.left, removal)
            if via == "mail" then note(stacks, removal.itemId, removal.at) end
        end
    end
    for _, letter in ipairs(letters.list) do posted[#posted + 1] = letter end
    for _, letter in ipairs(posted) do
        if letter.sent then
            local items = {}
            for _, item in ipairs(letter.items) do
                if not told(mails, item.itemId, letter.at) and not told(stacks, item.itemId, letter.at) then
                    items[#items + 1] = item
                end
            end
            add(letter.at, 5, STEP.sent, { items = items })
        elseif letter.returned then
            add(letter.at, 1, STEP.returned, { items = letter.items, sentAt = letter.sentAt,
                before = letter.before or letters.from })
        elseif letter.ended ~= nil then
            add(letter.at, 6, STEP.back, letter)
        else
            add(letter.at, 1, STEP.mailed, letter)
        end
    end
    table.sort(events, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.seq < b.seq
    end)
    return events
end

function P.walk(self, deep)
    local live = BBB.KeptOwner()
    local rows = P.rows(self, live)
    if rows == nil then return nil end
    P.land()
    local book, letters = P.book() or P.load(nil), P.letters()
    local ctx, left = P.names(book, rows, letters), book.through
    for _, row in ipairs(book.leaving) do left = math.max(left, row.at) end
    local state = P.newState(ctx, book, deep and { sales = {}, lost = {}, leaves = {} } or nil, left)
    for _, event in ipairs(P.events(book, rows, letters, live)) do
        event.step(state, event.record, event.at, event.quiet)
    end
    for _, lot in ipairs(state.order) do
        if lot.id ~= nil and (lot.units > 0 or lot.made > 0 or state.items[lot.id] ~= nil) then
            local item = P.item(state, lot.id, lot.name)
            item.units, item.cost = item.units + lot.units, item.cost + lot.cost
            item.made, item.madeCost = item.made + lot.made, item.madeCost + lot.madeCost
            item.looted = item.looted + (lot.free.looted or 0)
        end
    end
    local oldest = nil
    for _, row in ipairs(rows) do
        if oldest == nil or row.at < oldest then oldest = row.at end
    end
    return { items = state.items, realised = state.realised, resold = state.resold, resales = state.resales,
        unmatched = state.unmatched, buys = state.buys, last = state.last, trail = state.trail, ctx = ctx,
        oldest = oldest, leftAt = left, lettersFrom = letters.from }
end

-- What any answer below may read differently by.
function P.mark(self)
    local revision = ask("LedgerRevision")
    P.book()
    return table.concat({ tostring(revision), P.serial, shared.leavesMark(), P.letters().turn }, "|")
end

-- The walk, read again only where something it stands on moved. `deep` also keeps each sale and each
-- auction that came back, for a period's sums, until BBB:LedgerProfitDone.
function P.read(self, deep)
    local mark, held = P.mark(self), P.walked
    if held ~= nil and held.mark == mark and (not deep or held.trail ~= nil) then return held end
    held = P.walk(self, deep)
    if held ~= nil then held.mark = P.mark(self) end
    P.walked = held
    return held
end

--- Each item this character's records trade, by average cost over everything on record; no market
--- price is read. Units that leave take the average with them, in P.draw's order. A sale books what
--- its units of known cost brought after the house's cut less that cost (nothing for looted ones);
--- nothing else books anything. `units` and `cost` are the bought ones still on record, beside
--- those `made` and `looted`; `left` are bought ones that went with no sale. `realised` is what all
--- of it earned, `resold` what goods bought at auction did. `boughtSince` counts units bought after
--- `since`.
function BBB:LedgerCostBasis(since)
    local walked = P.read(self, false)
    if walked == nil then return nil end
    local out = { items = {}, realised = walked.realised, resold = walked.resold, resales = walked.resales,
        unmatched = walked.unmatched }
    for id, item in pairs(walked.items) do
        local copy = {}
        for key, value in pairs(item) do copy[key] = value end
        out.items[id] = copy
    end
    for _, buy in ipairs(since ~= nil and walked.buys or {}) do
        if buy.at > since then out.items[buy.id].boughtSince = out.items[buy.id].boughtSince + buy.qty end
    end
    return out
end

--- What this character's own auctions of an item came to, for the Market's item page: how many `sold` and
--- how many `expired` over the letters kept, a cancelled one in neither, `sold` nil where those under its
--- name may be another item's; and the last auction sale the Ledger holds of it, `unit` in copper and `at`.
--- `link` names one version of a WoW Forever green; without it every version counts. Nil where neither
--- record knows the item.
function BBB:LedgerOwnAuctions(itemId, link)
    local id = whole(itemId, 1, MAX_ID)
    local walked = id ~= nil and P.read(self, false) or nil
    if walked == nil then return nil end
    local post, name, version = P.letters(), P.wordsOf(id, link)
    local out = { sold = 0, expired = 0 }
    for words, sold in pairs(post.sold) do
        if words == name or (name ~= nil and not version and P.versioned(id) and P.versionOf(id, name, words)) then
            out.sold = out.sold ~= nil and P.owns(walked.ctx, id, words) and out.sold + sold or nil
        end
    end
    local back = post.back[id]
    if version then back = back and back.names[name] end
    out.expired = back and back.expired or 0
    for _, lot in pairs(walked.last) do
        if lot.id == id and (not version or lot.version == name) and (out.at == nil or lot.at > out.at) then
            out.unit, out.at = lot.unit, lot.at
        end
    end
    if (out.sold or 0) == 0 and out.expired == 0 and out.at == nil then return nil end
    return out
end

-- ── A period's profit ───────────────────────────────────────────────────────

-- The day a period's figures run from where the record does not reach back over it: the oldest row the
-- Ledger still holds where its overflow took some, the day after the newest that left it, or the oldest
-- letter a full mail history holds, whichever is last, and never past today. Nil where the period stands
-- whole, as far as the record can say.
function P.heldFrom(self, walked, firstDay)
    local state = ask("LedgerState")
    if type(state) ~= "table" then state = {} end
    local day = firstDay
    if (tonumber(state.overflowSent) or 0) + (tonumber(state.overflowLost) or 0) > 0 then
        if walked.oldest == nil then return nil end
        day = math.max(day, P.day(walked.oldest))
        if type(state.overflowAt) == "number" then day = math.max(day, P.day(state.overflowAt) + 1) end
    end
    if walked.leftAt > 0 then day = math.max(day, P.day(walked.leftAt) + 1) end
    if walked.lettersFrom ~= nil then day = math.max(day, P.day(walked.lettersFrom)) end
    day = math.min(day, P.day(shared.clock() or 0))
    if day <= firstDay then return nil end
    return P.civil(day)
end

-- The sums and the goods of the sales and lost auctions from `since` (nil: everything kept) to before
-- `till` (nil: now).
function P.sum(walked, since, till)
    local out = { proceeds = 0, matchedCost = 0, unmatched = 0, realised = 0, earned = 0, paid = 0, lost = 0, cut = 0,
        sales = 0, units = 0, known = 0, free = 0, cameBack = 0, cancelled = 0, cancelledCopper = 0, used = 0,
        byOrigin = {}, items = {}, sold = {} }
    local function inside(at)
        if (since ~= nil and at < since) or (till ~= nil and at >= till) then return false end
        if out.oldest == nil or at < out.oldest then out.oldest = at end
        return true
    end
    local byKey = {}
    local function goods(record)
        local item = byKey[record.key]
        if item == nil then
            item = { key = record.key, itemId = record.itemId, itemName = record.itemName,
                version = record.version, units = 0, known = 0, cost = 0, brought = 0, proceeds = 0,
                realised = 0, earned = 0, paid = 0, lost = 0, cameBack = 0, cancelled = 0, sales = 0, from = {} }
            byKey[record.key] = item
            out.items[#out.items + 1] = item
        end
        item.itemName = item.itemName or record.itemName
        item.rowKey = item.rowKey or record.rowKey
        return item
    end
    local function earn(origin, copper)
        out.byOrigin[origin] = out.byOrigin[origin] or { realised = 0 }
        out.byOrigin[origin].realised = out.byOrigin[origin].realised + copper
    end
    for _, sale in ipairs(walked.trail.sales) do
        if inside(sale.at) then
            local booked, item = sale.brought - sale.cost, goods(sale)
            out.sold[#out.sold + 1] = sale
            for _, sum in ipairs({ out, item }) do
                sum.sales, sum.units, sum.known = sum.sales + 1, sum.units + sale.qty, sum.known + sale.known
                sum.proceeds, sum.realised = sum.proceeds + sale.proceeds, sum.realised + booked
                sum.earned, sum.paid = sum.earned + sale.earned, sum.paid + sale.paid
            end
            out.matchedCost, out.cut = out.matchedCost + sale.cost, out.cut + sale.fee
            out.unmatched = out.unmatched + sale.proceeds - sale.brought
            out.free = out.free + sale.free
            item.cost, item.brought = item.cost + sale.cost, item.brought + sale.brought
            into(item.from, sale.from)
            for origin, copper in pairs(sale.gains) do earn(origin, copper) end
            if sale.known > sale.matched then earn("looted", booked - sale.gain) end
        end
    end
    for _, back in ipairs(walked.trail.lost) do
        if inside(back.at) then
            for _, sum in ipairs(back.key ~= nil and { out, goods(back) } or { out }) do
                sum.lost = sum.lost + back.copper
                if back.ended == "expired" then
                    sum.cameBack = sum.cameBack + back.units
                elseif back.ended == "cancelled" then
                    sum.cancelled = sum.cancelled + back.units
                end
            end
            if back.ended == "cancelled" then out.cancelledCopper = out.cancelledCopper + back.copper end
        end
    end
    for _, leave in ipairs(walked.trail.leaves) do
        if inside(leave.at) then out.used = out.used + leave.qty end
    end
    -- What came back may have gone before the period.
    out.used = math.max(0, out.used)
    out.profit = out.realised - out.lost
    -- A good that was only cancelled, at no known cost, has nothing to say, and one whose sales all have no cost
    -- on record has no profit to say, whatever its deposits came to.
    local kept = {}
    for _, item in ipairs(out.items) do
        if item.known > 0 or (item.sales == 0 and item.lost > 0) then item.profit = item.realised - item.lost end
        if item.sales > 0 or item.cameBack > 0 or item.lost > 0 then kept[#kept + 1] = item end
    end
    out.items = kept
    return out
end

--- What this character's trading earned over the last `seconds` (nil: everything kept), from its
--- own records. `profit` is `proceeds`, after the house's `cut`, less `matchedCost`, `lost`
--- (deposits and cancel fees) and `unmatched`, what units with no cost on record brought. A return
--- is said of `earned` over `paid`, which leave out lost deposits and the `free` units, those
--- looted or with something looted made into them. `before` is the profit of as long a time before,
--- where the record reaches back over it; `period.heldFrom` is the day the record starts, where
--- that is later than the period.
function BBB:LedgerProfit(seconds)
    local now, span = shared.clock(), tonumber(seconds)
    if now == nil or (seconds ~= nil and (span == nil or span <= 0)) then return nil end
    local walked = P.read(self, true)
    if walked == nil then return nil end
    local since = span ~= nil and now - span or nil
    local out = P.sum(walked, since, nil)
    local first = P.day(since or walked.oldest or now)
    out.mark = walked.mark
    -- When the first of what it counts falls out of its time.
    out.standsTill = since ~= nil and out.oldest ~= nil and out.oldest + span or nil
    out.period = { first = P.civil(first), last = P.civil(P.day(now)),
        heldFrom = since ~= nil and P.heldFrom(self, walked, first) or nil }
    if since ~= nil and walked.oldest ~= nil and walked.oldest <= since - span
        and P.heldFrom(self, walked, P.day(since - span)) == nil then
        local before = P.sum(walked, since - span, since)
        if before.known > 0 then out.before = before.profit end
    end
    table.sort(out.items, function(a, b)
        if (a.profit ~= nil) ~= (b.profit ~= nil) then return a.profit ~= nil end
        if a.profit ~= b.profit then return a.profit > b.profit end
        if a.proceeds ~= b.proceeds then return a.proceeds > b.proceeds end
        if a.cameBack ~= b.cameBack then return a.cameBack > b.cameBack end
        if (a.itemName or "") ~= (b.itemName or "") then return (a.itemName or "") < (b.itemName or "") end
        return tostring(a.key) < tostring(b.key)
    end)
    return out
end

--- Whether `model` would be answered again as it is: nothing it was read from moved, nothing it counts has
--- fallen out of its time, and the day is the same.
function BBB:LedgerProfitStands(model)
    local now = shared.clock()
    return type(model) == "table" and now ~= nil and model.mark == P.mark(self)
        and P.day(now) == model.period.last.dayIndex and (model.standsTill == nil or now <= model.standsTill)
end

--- The Profit view was put away: what only it reads is let go.
function BBB:LedgerProfitDone()
    if P.walked ~= nil then P.walked.trail = nil end
end

--- The last seven days' profit for the minimap button's hover, or nil where nothing whose cost is known
--- sold in them or the records do not hold them whole. Read again when a record moved, and once in ten
--- minutes for the days that go by.
function BBB:LedgerProfitWeek()
    local now, mark = shared.clock(), P.mark(self)
    if now == nil then return nil end
    local held = P.week
    if held == nil or held.mark ~= mark or now - held.at >= 600 or now < held.at then
        local kept = P.walked ~= nil and P.walked.trail ~= nil
        local model = self:LedgerProfit(7 * DAY_SECONDS)
        if not kept then self:LedgerProfitDone() end
        local state = ask("LedgerState")
        local refused = type(state) == "table" and state.localOnly and tonumber(state.localRefused) or 0
        local said = model ~= nil and model.known > 0 and model.period.heldFrom == nil and refused == 0
        held = { mark = mark, at = now, profit = said and model.profit or nil }
        P.week = held
    end
    return held.profit
end

-- ── What goods cost whose rows have left the Ledger ─────────────────────────

--- A row leaves the Ledger for good (Ledger.lua), by age, for room or by the player's own Clear: what its
--- goods cost stays on record.
function BBB:LedgerRowLeft(row)
    local book, live = P.book(), BBB.KeptOwner()
    if type(row) ~= "table" or book == nil or BBB.KeptStanding(row.character, live) ~= "mine" then return end
    book.leaving[#book.leaving + 1] = row
    P.touch(book)
    -- Another file's work at the logout can still push a row out after the record was written.
    if P.closing and not P.saving then P.save(self) end
end

--- A letter leaves the mail history for good (MailHistory.lua), for room: the goods it took away or brought
--- back stand among the removals from then on.
function BBB:LedgerLetterLeft(letter)
    local book, list, gone = P.book(), {}, {}
    if type(letter) ~= "table" or book == nil or letter.at <= book.through then return end
    P.readLetter({ list = list, names = {}, unnamed = {}, sold = {}, back = {} }, letter, {}, {})
    for _, moved in ipairs(list) do
        local via = moved.sent and "letter" or moved.returned and "back" or nil
        for _, item in ipairs(via ~= nil and moved.items or {}) do
            gone[#gone + 1] = { at = moved.at, itemId = item.itemId, qty = item.count, via = via }
        end
    end
    shared.keepLeft(gone)
end

-- Up to when everything can be counted: the last row that left, or `aged`, where the days the Ledger keeps begin.
-- Never past an older row that stands, or what was made, sent or sold of its goods would be counted without them;
-- but one the count has passed holds back no row that left, nor does one rebuilt from a letter, which may never leave.
-- A craft's row stands since the last cast of its run: with that run counted, it would count as a craft of its own.
function P.countTo(book, rows, aged)
    local left, stands = 0, math.huge
    for _, row in ipairs(rows) do
        local at = row.at
        if row.kind == "craft_observed" then at = math.min(at, P.lastCast(book, at) or at) end
        aged = math.min(aged, at - 1)
        if at > book.through and row.kind ~= "sale_invoice_recovered" then stands = math.min(stands, at) end
    end
    for _, row in ipairs(book.leaving) do left = math.max(left, row.at) end
    return math.max(book.through, aged, math.min(left, stands - 1))
end

-- Count into `held` every record up to then, or up to `over` where that is later: from now on none is read again.
function P.carry(self, book, now, over)
    local live, letters = BBB.KeptOwner(), P.letters()
    -- Both reads can let rows go, so what left is counted after them.
    local state, rows = ask("LedgerState"), P.rows(self, live) or {}
    local days = type(state) == "table" and tonumber(state.retainDays) or nil
    local aged = days ~= nil and now ~= nil and math.floor(now - days * DAY_SECONDS) or 0
    local through = math.max(P.countTo(book, rows, aged), over or 0)
    local ctx, due = P.names(book, rows, letters, true), through > book.through
    -- A row may leave after later ones were counted, or beside one of its own second that was.
    for _, row in ipairs(book.leaving) do due = due or row.at <= through end
    if due then P.fold(book, P.newState(ctx, book), P.events(book, rows, letters, live, through), through) end
    P.learn(book, rows, ctx)
end

-- `events`, all there are up to `through`, on top of what `after` begins with, into `held`.
function P.fold(book, after, events, through)
    for _, event in ipairs(events) do event.step(after, event.record, event.at, true) end
    book.held = {}
    local function keep(lot, pool, away)
        if lot.units > 0 or lot.freeUnits > 0 or (pool ~= nil and pool.units > 0) then
            table.insert(book.held, { good = P.good(book, lot.id, lot.name), units = lot.units, cost = lot.cost,
                by = lot.by, free = lot.free, depUnits = pool and pool.units or 0, deposit = pool and pool.copper or 0,
                at = lot.at, away = away })
        end
        if lot.made > 0 then
            table.insert(book.held, { good = P.good(book, lot.id, lot.name), units = lot.made, cost = lot.madeCost,
                by = { crafted = lot.made }, loose = lot.loose, free = {}, depUnits = 0, deposit = 0, at = lot.at,
                away = away })
        end
    end
    for _, lot in ipairs(after.order) do
        -- A good's deposits stand with its first lot.
        local pool = lot.id ~= nil and after.deposits[lot.id] or nil
        if lot.id ~= nil then after.deposits[lot.id] = nil end
        keep(lot, pool, nil)
    end
    for _, parcels in pairs(after.away) do
        for _, parcel in ipairs(parcels) do
            if through - parcel.at <= P.AWAY_SECONDS then keep(parcel, nil, parcel.at) end
        end
    end
    for id, pool in pairs(after.deposits) do
        if pool.units > 0 then
            table.insert(book.held, { good = P.good(book, id, nil), units = 0, cost = 0, by = {}, free = {},
                depUnits = pool.units, deposit = pool.copper, at = 0 })
        end
    end
    -- What cost something first, then what moved last: what does not fit is the least worth.
    table.sort(book.held, function(a, b)
        if a.cost ~= b.cost then return a.cost > b.cost end
        if a.deposit ~= b.deposit then return a.deposit > b.deposit end
        if a.at ~= b.at then return a.at > b.at end
        return a.good.text < b.good.text
    end)
    local function later(list)
        local kept = {}
        for _, entry in ipairs(list) do if entry.at > through then kept[#kept + 1] = entry end end
        return kept
    end
    book.loot, book.made, book.leaving, book.through = later(book.loot), later(book.made), later(book.leaving), through
    book.latest = {}
    for _, entry in ipairs(book.loot) do book.latest[entry.good] = entry end
end

-- The names that keep their id once the row or the letter that gave it is gone: those of rows with a name alone, and
-- on Retail those of goods on record, by which they may still be sold; on WoW Forever such a good says its own. What
-- a row that stands says needs no keeping.
function P.learn(book, rows, ctx)
    local held, need = {}, {}
    for _, list in ipairs(ctx.byName and {} or { book.held, book.loot, book.made }) do
        for _, entry in ipairs(list) do
            if entry.good ~= nil and entry.good.id ~= nil then held[entry.good.id] = true end
        end
    end
    for name, id in pairs(ctx.idOf) do need[name] = id and held[id] and id or nil end
    for _, list in ipairs({ book.leaving, rows }) do
        for _, row in ipairs(list) do
            if row.itemId == nil and row.itemName ~= nil then need[row.itemName] = P.idFor(ctx, row.itemName) end
        end
    end
    for _, row in ipairs(rows) do
        if P.tells(row) then need[row.itemName] = nil end
    end
    book.learnt = {}
    for name, id in pairs(need) do
        local good = id and P.good(book, id, name)
        if good and good.name ~= nil then table.insert(book.learnt, good) end
    end
    table.sort(book.learnt, function(a, b) return a.text < b.text end)
end

-- The record written, as the client shuts down (a /reload too).
function P.save(self)
    P.land()
    local book = P.kept ~= nil and P.book() or nil
    if book == nil or not book.changed or book.foreign then return false end
    local db, live, record = BBB.CharacterDb(true), BBB.KeptOwner(), nil
    if type(db) ~= "table" or live == nil then return false end
    P.saving = true
    local ok = pcall(function()
        local over = nil
        -- A row that finds no room is counted ahead of its time, and what that adds may take room of another.
        for _ = 1, 3 do
            P.carry(self, book, shared.clock(), over)
            record, over = P.pack(book, live)
            if over == nil then break end
        end
    end)
    P.saving = false
    if not ok then return false end
    db[P.KEY] = record
    P.kept.stored = record
    book.changed = false
    P.serial = P.serial + 1
    return true
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

function P.onEvent(event, ...)
    if event == "PLAYER_LOGOUT" then
        P.closing = true
        P.save(BBB)
    elseif event == "TRADE_SKILL_ITEM_CRAFTED_RESULT" then
        P.onResult(...)
    end
end

do
    local frame = BBB.ClientCall(rawget(_G, "CreateFrame"), "Frame")
    if type(frame) == "table" and type(frame.SetScript) == "function" and type(frame.RegisterEvent) == "function" then
        frame:SetScript("OnEvent", function(_, event, ...) pcall(P.onEvent, event, ...) end)
        for _, event in ipairs({ "PLAYER_LOGOUT", "TRADE_SKILL_ITEM_CRAFTED_RESULT" }) do
            pcall(frame.RegisterEvent, frame, event)
        end
    end
    if type(BBB.LootSessionListen) == "function" then pcall(BBB.LootSessionListen, BBB, P.heard) end
end

-- The profit's pure split, for its property (BBB._introspect.LedgerProfitSplit).
BBB._seams.LedgerProfitSplit = function()
    return { split = P.split }
end
