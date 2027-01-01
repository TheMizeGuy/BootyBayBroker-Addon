-- MarketDeals.lua — the Market's deal rule (Retail and WoW Forever). The Market's model
-- (UI/Market.lua) hands it each item's quote; it answers whether the held min buyout pays
-- the player's minimum profit as a flip (the market value after the house's cut, less the
-- min buyout), to a vendor (what a merchant pays, less the min buyout) or broken down (what its
-- materials bring after the cut, less the min buyout; WoW Forever), and turns picked
-- deals into Shopping lines. It reads no price of its own. Only the player's own half of a
-- quote is judged, never a guildmate's figure nor one BootyBayBroker Data carried; a flip
-- stands only on a market value something supports, a fifth or more over the min buyout, and
-- never higher than the player's own scan of today puts a good at, which stands for it where
-- none is held; a piece to break down only where the results that are not rare pay as well; a
-- min buyout older than the freshness floor is held back; one far under its own reading's level
-- is marked and ranked after every row that is not, and a flip that listings alone vouch for
-- (`unbacked`) after those. A good that pays the minimum only by the stack is one too, its figures
-- still one unit's. An item whose versions differ is judged one version at a time, on that version's
-- own figures, since the item's are the cheapest of any version; without them it is left out. The
-- auction house's Deals tab (UI/HouseFeeds.lua) has a row judged again on what the house just
-- answered for it, by the same rule (`item.live`).
local _, BBB = ...

-- The oldest a deal's min buyout may be, and the market value beside it, in seconds (both read
-- through StoredBound).
BBB.MARKET_DEALS_FRESH_SECONDS = BBB.MARKET_DEALS_FRESH_SECONDS or 3600
BBB.MARKET_DEALS_VALUE_SECONDS = BBB.MARKET_DEALS_VALUE_SECONDS or 36000

local R = {}
BBB.MarketDeals = R

-- The same numbers as Watch Deals', for where `AHWatchDeals.lua` did not load.
R.MIN_PROFIT_DEFAULT = 1000
R.MIN_PROFIT_MAX = 10000000
R.CUT_BPS = 500
-- What a market value a deal stands on needs: this many auctions of the good, and on WoW Forever
-- more than the lowest confidence a delivered price has (Retail's rows state none). And the most
-- of it a deal pays, in percent: a fifth or more under.
R.MIN_AUCTIONS = 2
R.MIN_CONFIDENCE = 2
R.MOST_PERCENT = 80
-- A result of a disenchant that comes this many times in a hundred or fewer pays for no deal.
R.RARE_PERCENT = 10

local function callable(value)
    return type(value) == "function"
end

local function whole(value, low, high)
    if type(value) ~= "number" or value ~= value or value ~= math.floor(value) then return nil end
    if value < low or value > high then return nil end
    return value
end

local function positive(value)
    if type(value) ~= "number" or value ~= value or value <= 0 or value >= 2 ^ 53 then return nil end
    return math.floor(value)
end

local function ask(addon, name, ...)
    local fn = addon[name]
    if not callable(fn) then return nil end
    local ok, a, b, c = pcall(fn, addon, ...)
    if not ok then return nil end
    return a, b, c
end

-- ── The minimum profit ──────────────────────────────────────────────────────
--
-- One setting for the Market's Deals and Watch's (`profile.watch.deals.minProfit`): through
-- Watch's own calls where AHWatchDeals.lua loaded, else in the same store under the same bounds.

function R.minProfitDefault()
    return whole(BBB.AHW_DEALS_MIN_PROFIT_DEFAULT, 1, R.MIN_PROFIT_MAX) or R.MIN_PROFIT_DEFAULT
end

local function minProfitMost()
    return whole(BBB.AHW_DEALS_MIN_PROFIT_MAX, 1, 2 ^ 53) or R.MIN_PROFIT_MAX
end

-- The stored amount written, or with nil let go; whether that landed.
local function storeMinProfit(addon, copper)
    return (pcall(function()
        local profile = addon.db.profile
        if profile.watch == nil then profile.watch = {} end
        if profile.watch.deals == nil then profile.watch.deals = {} end
        profile.watch.deals.minProfit = copper
    end))
end

--- Set the minimum profit, in copper: whether it was taken, and why not. Refused, never clamped.
function R.setMinProfit(addon, copper)
    addon = addon or BBB
    if callable(addon.SetWatchDealsMinProfit) then
        local done, _, refusal = ask(addon, "SetWatchDealsMinProfit", copper)
        return done == true, refusal
    end
    if whole(copper, 1, minProfitMost()) == nil then
        return false, BBB.LocaleLabel("AUC_DEFAULT_REFUSED_INVALID",
            "That is not a value this setting takes. Nothing was changed.")
    end
    return storeMinProfit(addon, copper)
end

--- Put the shipped minimum back.
function R.resetMinProfit(addon)
    addon = addon or BBB
    if callable(addon.ResetWatchDealsMinProfit) then return ask(addon, "ResetWatchDealsMinProfit") == true end
    return storeMinProfit(addon, nil)
end

--- The minimum profit a deal needs, in copper, and whether it is the shipped default.
function R.minProfit(addon)
    addon = addon or BBB
    if callable(addon.WatchDealsMinProfit) then
        local copper, isDefault = ask(addon, "WatchDealsMinProfit")
        copper = whole(copper, 1, R.MIN_PROFIT_MAX)
        if copper ~= nil then return copper, isDefault == true end
    end
    local ok, stored = pcall(function() return addon.db.profile.watch.deals.minProfit end)
    stored = ok and whole(stored, 1, minProfitMost()) or nil
    if stored ~= nil then return stored, false end
    return R.minProfitDefault(), true
end

--- The auction house's cut in basis points.
function R.cutBps(addon)
    addon = addon or BBB
    for _, name in ipairs({ "AHPostVendorCutBps", "CraftCutBps" }) do
        local bps = whole(ask(addon, name), 0, 9999)
        if bps ~= nil then return bps end
    end
    return R.CUT_BPS
end

function R.afterCut(copper, bps)
    copper = positive(copper)
    bps = whole(bps, 0, 9999)
    if copper == nil or bps == nil then return nil end
    -- Split by 10,000 so that every product stays exact below 2^53.
    local q = math.floor(copper / 10000)
    local r = copper - q * 10000
    return copper - (q * bps + math.floor(r * bps / 10000))
end

--- When the min buyout was read. The fetch time stands in only for a delivered figure with no date
--- of its own; nil where no age can be stated.
function R.ownStamp(q)
    if type(q) ~= "table" then return nil end
    local at = whole(q.ownAsOf, 1, 2 ^ 53)
    if at == nil and q.ownSource == "delivered" then at = whole(q.fetchedAt, 1, 2 ^ 53) end
    return at
end

function R.marketStamp(q)
    if type(q) ~= "table" then return nil end
    return whole(q.marketAsOf or q.fetchedAt, 1, 2 ^ 53)
end

--- Whether the market value in `q` is one a deal may stand on: a supported one of the player's own
--- that can be dated, over MIN_AUCTIONS auctions and at MIN_CONFIDENCE where one is stated.
function R.valueStands(q)
    return positive(q.market) ~= nil and q.packaged ~= true and q.marketUnsupported ~= true
        and R.marketStamp(q) ~= nil and (whole(q.auctions, 0, 2 ^ 31) or 0) >= R.MIN_AUCTIONS
        and (q.confidence == nil or q.confidence >= R.MIN_CONFIDENCE)
end

--- The most a deal pays for one worth `copper`.
function R.mostFor(copper)
    return math.floor(copper * R.MOST_PERCENT / 100)
end

local function finite(value)
    return type(value) == "number" and value == value and value < math.huge and value > -math.huge
end

-- Whether what was read at `at` is at most `limit` seconds old at `now`; false where nothing says.
local function within(now, at, limit)
    return at ~= nil and finite(now) and finite(limit) and limit >= 0 and now - at <= limit
end

--- Whether the player's own min buyout in `q` is one a deal may stand on by its age alone.
function R.isFresh(q, ctx)
    return within(ctx.now, R.ownStamp(q), ctx.fresh or 3600)
end

--- Whether a scan of the player's could show a listing too old to stand again, `q` a quote or a row
--- of one: not one of a version a delivery prices, which no scan displaces, nor one that his own
--- scan of the last hour did not list.
function R.renewable(q, ctx, now)
    if q.ownFromScan == true then return true end
    return q.variantExact ~= true and q.variant == nil
        and not within(now or ctx.now, ctx.scanAt, ctx.fresh or 3600)
end

-- The own scan's no of a good: ten auctions or more ask about what the cheapest does.
local function scanSaysNo(q, ctx)
    return q.ownFromScan == true and ctx.levels == true and q.ownLevel == false
end

--- What a flip of an item of version kind `kind` is judged against: its market value, as
--- `copper, at, limit, fromScan`, `limit` the oldest it may be; nil where nothing says. Beside a
--- min buyout the player's own scan read, that scan's level of the good (`q.ownLevel`) stands
--- where it is the lower or the only one, and a good it says no of has none. While
--- `ctx.levels` is false the scan's goods are not read yet, so a good's market value must be as
--- fresh as its listing.
function R.usual(q, ctx, kind)
    if kind == "retail" then
        local at = whole(q.usualAsOf or (not q.ownFromScan and q.rowAsOf), 1, 2 ^ 53)
        local limit = ctx.fresh or 3600
        if q.variantExact ~= true or q.packaged or q.notListed or q.fromPeer
            or (whole(q.auctions, 0, 2 ^ 31) or 0) < R.MIN_AUCTIONS or not within(ctx.now, at, limit)
            or at > ctx.now then return nil end
        return positive(q.usualBuyout), at, limit, false
    end
    local good = kind == "item" and q.ownFromScan == true
    local levelAt = q.levelAt or R.ownStamp(q)
    local level = good and ctx.levels == true and q.ownLevel or nil
    if good and scanSaysNo(q, ctx) then return nil end
    if q.levelAt ~= nil and not within(ctx.now, q.levelAt, ctx.fresh or 3600) then level = nil end
    local limit = good and ctx.levels == false and (ctx.fresh or 3600) or ctx.valueFresh or 36000
    local market, at = nil, nil
    if R.valueStands(q) then market, at = positive(q.market), R.marketStamp(q) end
    if market ~= nil and not within(ctx.now, at, limit) then market = nil end
    level = positive(level)
    if level ~= nil and (market == nil or level < market) then
        return level, levelAt, ctx.fresh or 3600, true
    end
    if market == nil then return nil end
    return market, at, limit, false
end

-- The most a flip by the own scan's level (`fromScan`) pays by the value held beside it, nil where none is.
local function heldMost(q, fromScan)
    local held = fromScan and positive(q.market) or nil
    return held and R.mostFor(held)
end

--- Whether listings alone say what a flip at `buyout` would bring, which one seller can make up: the good has no
--- history, or the own scan's level stands over a value held at which it would pay nothing.
function R.unbacked(q, itemId, buyout, fromScan)
    local most = heldMost(q, fromScan)
    return most ~= nil and buyout > most or ask(BBB, "ItemWithoutHistory", itemId) == true
end

--- Whether that is known now, the own scan's no included: where it is not, no flip is no word that one is over.
function R.valued(q, ctx, kind)
    return R.usual(q, ctx, kind) ~= nil or kind == "item" and scanSaysNo(q, ctx)
end

--- The player's own min buyout in `q` where it is a listing he could buy, else nil: one the
--- delivered row's verdict supports, his own (BootyBayBroker Data's are a delivery's), and not of
--- a row nothing lists now.
function R.listing(q)
    local buyout = positive(q.ownBuyout)
    if buyout == nil or q.ownBuyoutUnsupported == true then return nil end
    if q.ownFromScan ~= true and (q.packaged == true or q.notListed == true) then return nil end
    return buyout
end

--- What one of a material is sure to bring before the cut, and the last second that holds: the
--- lower of its min buyout and what a flip of it would be judged against, or the latter where the
--- min buyout is one far cheaper listing. nil where its listing is too old, or nothing but a
--- listing or two says what it is worth.
function R.sure(q, ctx)
    local buyout = type(q) == "table" and R.listing(q) or nil
    if buyout == nil or not R.isFresh(q, ctx) then return nil end
    local last = R.ownStamp(q) + (ctx.fresh or 3600)
    local usual, at, limit = R.usual(q, ctx, "item")
    if usual == nil then
        if scanSaysNo(q, ctx) then return buyout, last end
        return nil
    end
    if q.ownBuyoutFarUnder ~= true and buyout < usual then usual = buyout end
    return usual, math.min(last, at + limit)
end

--- What breaking a piece down is sure to bring after the cut, and the last second that holds:
--- `made` is BBB:DisenchantFigures' answer and `sure(id)` R.sure's of a material. nil for a piece
--- with no figure, and where a result that is not rare has no sure price.
function R.sureNet(made, ctx, sure)
    if type(made) ~= "table" or positive(made.net) == nil or type(made.parts) ~= "table" then return nil end
    local sum, ends = 0, nil
    for _, part in ipairs(made.parts) do
        if part.chance > R.RARE_PERCENT then
            local unit, last = sure(part.itemId)
            if unit == nil then return nil end
            sum = sum + unit * part.chance * (part.min + part.max)
            if ends == nil or last < ends then ends = last end
        end
    end
    -- The chance is in percent and the average amount half the sum of the least and the most.
    return R.afterCut(math.floor(sum / 200), ctx.cut), ends
end

--- Whether a character of the player's on this side can disenchant (WoW Forever).
function R.canDisenchant(addon)
    if not callable(addon.CanDisenchant) then return false end
    if ask(addon, "CanDisenchant") == true then return true end
    local own = ask(addon, "OwnCharacters")
    for _, character in ipairs(type(own) == "table" and own or {}) do
        if type(character) == "table" and character.canDisenchant == true then return true end
    end
    return false
end

-- Uses `GetItemInfoInstant`, which asks the server nothing.
function R.instantClass(id)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemInfoInstant or nil
    if not callable(read) then read = rawget(_G, "GetItemInfoInstant") end
    if not callable(read) then return nil end
    local ok, class = pcall(function() return select(6, read(id)) end)
    if not ok then return nil end
    return whole(BBB.PlainValue(class), 0, 254)
end

--- Whether an item comes in versions: "gear" differs by level, "pet" by species, "versions" is WoW
--- Forever's own reading; nil where the class cannot be read.
function R.kindOf(addon, id, classOf)
    addon = addon or BBB
    if callable(addon.ItemVersionKind) then
        local ok, kind = pcall(addon.ItemVersionKind, addon, id)
        return ok and kind or nil
    end
    local pets = BBB.AH_SEARCH_VARIANT_ITEM_IDS
    if type(pets) == "table" and pets[id] then return "pet" end
    local class = (classOf or R.instantClass)(id)
    if class == nil then return nil end
    if class == 2 or class == 4 or class == 19 then return "gear" end
    if class == 17 then return "pet" end
    return "item"
end

--- Such an item's held figure is the cheapest of any version and describes none of them. False
--- where the class cannot be read.
function R.versionsDiffer(addon, id)
    local kind = R.kindOf(addon, id)
    return kind == "versions" or kind == "gear" or kind == "pet"
end

--- The pass's own readings: the cut, the minimum, the clock, the floor and a market value's, what
--- the carried bags say no merchant buys, `refusalsListed`: whether such goods are listed for
--- this game, so that the game's vendor price needs no sale of the player's behind
--- it, `levels`: BBB:ScanLevelsRead's answer, with `reading` where it is under way and `scanAt`
--- when that scan was made, and `disenchants`: R.canDisenchant's. `lifted`: the player asked for
--- what pays less, so a row need only pay something (`least` 1, `minimum` the player's own still).
function R.context(addon, now, lifted)
    addon = addon or BBB
    ask(addon, "ReadMerchantRefusals")
    local least = R.minProfit(addon)
    if now == nil then now = ask(addon, "ServerNow") end
    local levels, reading, scanAt = ask(addon, "ScanLevelsRead")
    return { cut = R.cutBps(addon), least = lifted and 1 or least, minimum = least,
        lifted = lifted == true, now = tonumber(now),
        fresh = BBB.StoredBound(BBB.MARKET_DEALS_FRESH_SECONDS, 3600),
        valueFresh = BBB.StoredBound(BBB.MARKET_DEALS_VALUE_SECONDS, 36000),
        levels = levels, reading = levels == false and reading == true, scanAt = scanAt,
        refusalsListed = ask(addon, "MerchantRefusalsListed") == true,
        disenchants = R.canDisenchant(addon) }
end

-- Whether the quote's figures describe what a line buys: an item whose versions differ (a WoW
-- Forever green, Retail gear and pets, an unread class) is not judged, one version of it is.
-- Answers the suffix a line names (0 for WoW Forever's plain gear), else nil, and whether to judge.
function R.lineVersion(item)
    if item.kind == "retail" then
        return nil, type(item.variant) == "string" and type(BBB.RetailVariantItemId) == "function"
            and BBB.RetailVariantItemId(item.variant) == item.itemId
    end
    if item.kind == "item" then return nil, true end
    if item.kind == "plain" then return 0, true end
    if item.kind == "version" then
        local suffix = whole(item.suffix, 1, 999999)
        return suffix, suffix ~= nil
    end
    return nil, false
end

-- How many of a cheap good one purchase could bring: a full stack once the client says what that
-- is, at most the units the player's own scan saw at a price that pays and the ones a line still asks for
-- (`item.wanted`), and one where a single far cheaper listing is all that is known.
local function stackOf(q, item)
    local stack = item.kind == "item" and callable(item.stackOf)
        and whole(item.stackOf(item.itemId), 1, 2 ^ 31) or 1
    stack = math.min(stack, whole(item.wanted, 1, 2 ^ 31) or stack)
    local seen = whole(q.ownUnits, 1, 2 ^ 53)
    if seen ~= nil then return math.min(stack, seen) end
    return q.ownBuyoutFarUnder == true and 1 or stack
end

-- ── What the house answers ──────────────────────────────────────────────────

--- What bounds the price a flip brings once its cheapest `taken` units are bought (one where nil), the
--- dearest of them at `paid`: the lowest price left among the answer's `steps` (BBB:PriceStepsOf), `paid`
--- itself too where another seller has one left there; of the player's own only those over it. A few
--- undercuts do not hold a good down: for one it is the level of what is left, a sweep's rule
--- (ScanStore.lua hands it over as `R.slice`), where that is higher. nil where nothing is left.
function R.nextUp(steps, paid, good, taken)
    local low, rows = nil, {}
    taken = taken or 1
    for _, step in ipairs(type(steps) == "table" and steps or {}) do
        local own = step.own or 0
        local gone = math.min(step.units - own, taken)
        taken = taken - gone
        local left = step.units - gone - (step.unit > paid and 0 or own)
        if left > 0 then
            low = low or step.unit
            rows[#rows + 1] = { false, left, step.unit }
        end
    end
    if low == nil or not good or not callable(R.slice) then return low end
    return math.max(low, R.slice(rows) or 0)
end

-- The quote a row is judged by on such an answer: the listing just read stands in the held min
-- buyout's place, read now; the own scan's level of the good keeps that scan's date.
local function liveQuote(q, live, now)
    local out = {}
    for key, value in pairs(q) do out[key] = value end
    out.levelAt, out.ownBuyout, out.ownAsOf = R.ownStamp(q), live.unit, now
    out.ownBuyoutUnsupported, out.ownBuyoutFarUnder, out.notListed = nil, nil, nil
    return out
end

-- One way to sell exactly what the press would buy, for exactly what it would pay.
local function liveWay(kind, ctx, live, sells, most, proven)
    local gain = sells * live.quantity - live.total
    if gain < 1 or (most ~= nil and live.dearest > most) then return nil end
    if gain < ctx.least or (not proven and live.quantity > 1) then return nil, "less" end
    return { kind = kind, profit = math.floor(gain / live.quantity), sells = sells, proven = proven,
        stack = live.quantity, maxPrice = live.dearest }
end

-- One way to sell what is bought at `buyout`, each bringing `sells`, or nil and, where it earns
-- something but under the minimum even by the stack, "less". `most`, where there is one, is what
-- a line may pay whatever the minimum says. A figure not `proven` is good for one unit alone.
local function way(kind, ctx, q, item, buyout, sells, most, proven)
    if item.live ~= nil then return liveWay(kind, ctx, item.live, sells, most, proven) end
    local gain = sells - buyout
    if gain < 1 or (most ~= nil and buyout > most) then return nil end
    local minimum = ctx.minimum or ctx.least
    local stack = proven and gain < minimum and stackOf(q, item) or 1
    if gain * stack < ctx.least then return nil, "less" end
    -- Listed under the minimum on the player's own ask, a line keeps the profit the row shows.
    local cap = gain * stack >= minimum and sells - math.ceil(minimum / stack) or buyout
    return { kind = kind, profit = gain, sells = sells, proven = proven, stack = stack,
        maxPrice = math.min(cap, most or cap) }
end

--- One item's deal as a row, or nil and why not: "versions", "own", "stale" (only its min buyout is
--- too old, so a scan may show it again), "less" (it earns under the minimum) or "short".
--- `item.vendor` is what a merchant pays for one; `item.proven` says this character has sold one at
--- that price; `item.broken` is what its materials bring; `item.live`, the house's answer just now,
--- takes the held min buyout's place. In the row, `sells` is what one brings after the cut, `stack`
--- how many to buy to earn the minimum, `maxPrice` the most a line may pay and still earn it,
--- always under what a merchant sells it for, and `endsAt` the last second its figures are fresh
--- enough.
function R.judge(q, ctx, item)
    if type(q) ~= "table" or type(ctx) ~= "table" or type(item) ~= "table" then return nil end
    local suffix, judged = R.lineVersion(item)
    if not judged then return nil, "versions" end
    if item.kind == "retail" then
        local scanned = q.ownSource == "scan" and q.rowFromScan and q.ownFromScan and q.rowSource == "scan"
        if not q.variantExact or not R.listing(q) or (q.ownSource ~= "delivered" and not scanned)
            or q.ownBuyout ~= q.buyout or q.ownAsOf ~= q.rowAsOf or not R.isFresh(q, ctx)
            or q.ownAsOf == nil or q.ownAsOf > ctx.now then return nil, "own" end
        if item.live ~= nil and item.live.retailKey ~= item.variant then return nil, "versions" end
    end
    if item.live ~= nil then q = liveQuote(q, item.live, ctx.now) end
    local buyout = R.listing(q)
    if buyout == nil then return nil, "own" end
    local market, marketAt, limit, fromScan = R.usual(q, ctx, item.kind)
    local bound = item.live ~= nil and item.live.next or nil
    local net = market ~= nil and R.afterCut(math.min(market, bound or market), ctx.cut) or nil
    local flip, broken, vendor, why, most
    local less = false
    if net ~= nil then
        -- While its first unit pays by a lower value held too, no unit is paid past that one.
        local held = heldMost(q, fromScan)
        most = R.mostFor(market)
        if held ~= nil and buyout <= held then most = math.min(most, held) end
        flip, why = way("flip", ctx, q, item, buyout, net, most, true)
        less = less or why == "less"
    end
    local average = type(item.broken) == "table" and positive(item.broken.net) or nil
    if average ~= nil and positive(item.broken.sure) ~= nil then
        -- Judged on what is sure, shown at the average every other surface gives.
        broken, why = way("disenchant", ctx, q, item, buyout, item.broken.sure,
            R.mostFor(item.broken.sure), true)
        less = less or why == "less"
        if broken ~= nil and average - buyout < ctx.least then broken = nil end
        if broken ~= nil then broken.sells, broken.profit = average, average - buyout end
    end
    local unit = whole(item.vendor, 1, 2 ^ 53)
    if unit ~= nil and item.kind ~= "retail" then
        vendor, why = way("vendor", ctx, q, item, buyout, unit, nil,
            item.proven == true or ctx.refusalsListed == true)
        less = less or why == "less"
    end
    -- A Retail version's usual buyout takes three days of lows, which no listing of today makes up.
    local unbacked = flip ~= nil and item.kind ~= "retail" and R.unbacked(q, item.itemId, buyout, fromScan)
    if unbacked and (broken or vendor) ~= nil then flip = nil end
    local pick = flip
    if broken ~= nil and (pick == nil or broken.profit > pick.profit) then pick = broken end
    if vendor ~= nil and (pick == nil or (vendor.proven and vendor.profit >= pick.profit)) then
        pick = vendor
    end
    -- Goods a merchant sells for as much or less are bought from him.
    local his = (pick ~= nil or less) and item.kind ~= "retail" and (suffix or 0) == 0 and callable(item.merchant)
        and whole(item.merchant(item.itemId), 1, 2 ^ 53) or nil
    if his ~= nil and (item.live ~= nil and item.live.dearest or buyout) >= his then return nil, "short" end
    local fresh = R.isFresh(q, ctx)
    if pick == nil then
        -- Where only the dearer units of the house's answer cost too much, the last answer is where a press stops.
        local stops = item.live ~= nil and most ~= nil and buyout <= most and item.live.dearest > most
        return nil, less and fresh and "less" or "short", stops and most or nil
    end
    if not fresh then return nil, R.renewable(q, ctx) and "stale" or "short" end
    local row = {
        itemId = item.itemId, kind = pick.kind, profit = pick.profit, buyout = buyout,
        ratio = pick.profit / buyout, stack = pick.stack,
        sells = pick.sells, maxPrice = his and math.min(pick.maxPrice, his - 1) or pick.maxPrice,
        proven = pick.proven,
        unconfirmed = q.ownBuyoutFarUnder == true,
        endsAt = R.ownStamp(q) + (ctx.fresh or 3600), auctions = q.auctions, suffix = suffix,
        variant = (item.kind == "version" or item.kind == "retail") and item.variant or nil,
        retailKey = item.kind == "retail" and item.variant or nil,
        ownSource = q.ownSource, ownAsOf = q.ownAsOf, ownFromScan = q.ownFromScan == true,
        rowSource = q.rowSource, rowAsOf = q.rowAsOf, fetchedAt = q.fetchedAt,
        rowFromScan = q.rowFromScan == true,
    }
    if pick == flip then
        row.unbacked = unbacked or nil
        row.endsAt = math.min(row.endsAt, marketAt + limit)
        row.market, row.marketFromScan = market, fromScan
        row.marketSource = fromScan and q.ownSource or q.marketSource
        row.marketAsOf = fromScan and marketAt or q.marketAsOf
        if row.retailKey then row.marketSource, row.marketAsOf = "delivered", marketAt end
        row.marketAt = marketAt
        if fromScan then row.value, row.valueSource, row.valueAsOf = positive(q.market), q.marketSource, q.marketAsOf end
    elseif pick == broken then
        row.endsAt = math.min(row.endsAt, item.broken.endsAt)
        row.madeAt = item.broken.at
    end
    -- A listing read at the house just now is no scan's.
    if item.live ~= nil then
        row.ownFromScan = false
        if row.ownSource == "scan" then row.ownSource = "delivered" end
    end
    return row
end

-- The figure a row is ordered by under a column: profit, its min buyout or the return on it.
local SORT_FIELDS = { profit = "profit", buyout = "buyout", percent = "ratio" }
local DOUBTS = { "unbacked", "unconfirmed" }

function R.sortable(key)
    return SORT_FIELDS[key] ~= nil
end

--- Whatever the column, a min buyout far under the item's usual level sorts after the rows that are not, and a
--- flip that listings alone vouch for after every other row.
function R.before(a, b, key, dir)
    for _, doubt in ipairs(DOUBTS) do
        local ad, bd = a[doubt] == true, b[doubt] == true
        if ad ~= bd then return not ad end
    end
    local field = SORT_FIELDS[key] or "profit"
    local desc = dir ~= "asc"
    if key == nil then desc = true end
    local fa, fb = a[field], b[field]
    if fa ~= fb then
        if desc then return fa > fb end
        return fa < fb
    end
    if a.profit ~= b.profit then return a.profit > b.profit end
    if a.itemId == b.itemId then return (a.retailKey or "") < (b.retailKey or "") end
    return a.itemId < b.itemId
end

function R.sort(rows, key, dir)
    table.sort(rows, function(a, b) return R.before(a, b, key, dir) end)
    return rows
end

--- The Shopping lines a press makes of `rows` (in the order given): one a row, its max
--- price the row's `maxPrice` and its quantity the row's `stack`, and at most one vendor row not
--- `proven`, none where `held` (the deals list already holds such a line not yet bought).
--- Answers the lines and the rows left out.
function R.lines(rows, now, held)
    local out, left, unproven = {}, {}, held == true
    for _, row in ipairs(rows or {}) do
        local cap = whole(row.maxPrice, 1, 2 ^ 53)
        local take = cap ~= nil
        if take and row.kind == "vendor" and not row.proven then
            if unproven then take = false else unproven = true end
        end
        if take then
            local setAt = row.kind == "flip" and whole(row.marketAt, 1, 2 ^ 53) or nil
            local finiteNow = type(now) == "number" and now == now
                and now ~= math.huge and now ~= -math.huge
            if setAt ~= nil and (not finiteNow or setAt > now) and now ~= nil then
                setAt = nil
            end
            out[#out + 1] = { itemId = row.itemId, qty = whole(row.stack, 1, 2 ^ 31) or 1,
                capCopper = cap, basis = row.kind == "flip" and "market" or "manual", capSetAt = setAt,
                suffix = row.suffix, retailKey = row.retailKey }
        else
            left[#left + 1] = row
        end
    end
    return out, left
end
