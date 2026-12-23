-- MarketDeals.lua — the Market's deal rule (Retail and WoW Forever). The Market's model
-- (UI/Market.lua) hands it each item's quote; it answers whether the held min buyout pays
-- the player's minimum profit as a flip (the market value after the house's cut, less the
-- min buyout) or to a vendor (what a merchant pays, less the min buyout), and turns picked
-- deals into Shopping lines. It reads no price of its own. Only the player's own half of a
-- quote is judged, never a guildmate's figure nor one BootyBayBroker Data carried; a
-- leading figure older than the freshness floor is held back; a min buyout far under its
-- own reading's level is marked and ranked after every other row; an item whose versions
-- differ is left out, since its held figure is the cheapest of any version.
local _, BBB = ...

-- The oldest a deal's min buyout may be, in seconds (read through StoredBound).
BBB.MARKET_DEALS_FRESH_SECONDS = BBB.MARKET_DEALS_FRESH_SECONDS or 3600

local R = {}
BBB.MarketDeals = R

-- Watch Deals' bounds where AHWatchDeals.lua loaded, else the same numbers.
R.MIN_PROFIT_DEFAULT = 1000
R.MIN_PROFIT_MAX = 10000000
R.CUT_BPS = 500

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

--- The minimum profit a deal needs, in copper, and whether it is the shipped default: Watch
--- Deals' own setting, one value for both, read from its store where AHWatchDeals.lua did
--- not load.
function R.minProfit(addon)
    addon = addon or BBB
    if callable(addon.WatchDealsMinProfit) then
        local copper, isDefault = ask(addon, "WatchDealsMinProfit")
        copper = whole(copper, 1, R.MIN_PROFIT_MAX)
        if copper ~= nil then return copper, isDefault == true end
    end
    local default = whole(BBB.AHW_DEALS_MIN_PROFIT_DEFAULT, 1, R.MIN_PROFIT_MAX)
        or R.MIN_PROFIT_DEFAULT
    local ok, stored = pcall(function() return addon.db.profile.watch.deals.minProfit end)
    stored = ok and whole(stored, 1, whole(BBB.AHW_DEALS_MIN_PROFIT_MAX, 1, 2 ^ 53)
        or R.MIN_PROFIT_MAX) or nil
    if stored ~= nil then return stored, false end
    return default, true
end

--- The house's cut in basis points: the one every comparison with what a vendor pays
--- assumes (AHPost.lua's), else the crafting rule's reading of the house, else the common cut.
function R.cutBps(addon)
    addon = addon or BBB
    for _, name in ipairs({ "AHPostVendorCutBps", "CraftCutBps" }) do
        local bps = whole(ask(addon, name), 0, 9999)
        if bps ~= nil then return bps end
    end
    return R.CUT_BPS
end

--- What one of `itemId` brings after a cut of `bps`, as the posting rule takes it.
function R.afterCut(copper, bps)
    copper = positive(copper)
    bps = whole(bps, 0, 9999)
    if copper == nil or bps == nil then return nil end
    -- Split by 10,000 so every intermediate product stays exact below 2^53.
    local q = math.floor(copper / 10000)
    local r = copper - q * 10000
    return copper - (q * bps + math.floor(r * bps / 10000))
end

--- When the player's own min buyout in `q` was read: its own stamp, else a delivery's fetch
--- where nothing else dates it. nil where no age can be stated.
function R.ownStamp(q)
    if type(q) ~= "table" then return nil end
    local at = whole(q.ownAsOf, 1, 2 ^ 53)
    if at == nil and q.ownSource == "delivered" then at = whole(q.fetchedAt, 1, 2 ^ 53) end
    return at
end

--- When the market value in `q` was read, by the same rule; nil where no age can be stated.
function R.marketStamp(q)
    if type(q) ~= "table" then return nil end
    return whole(q.marketAsOf or q.fetchedAt, 1, 2 ^ 53)
end

-- The item's class from the client's own data, with no server read, or nil.
function R.instantClass(id)
    local items = _G.C_Item
    local read = type(items) == "table" and items.GetItemInfoInstant or nil
    if not callable(read) then read = rawget(_G, "GetItemInfoInstant") end
    if not callable(read) then return nil end
    local ok, class = pcall(function() return select(6, read(id)) end)
    if not ok then return nil end
    return whole(BBB.PlainValue(class), 0, 254)
end

--- An item's version kind: WoW Forever's own reading where it loaded, else the class alone.
--- Retail's weapons, armor and profession equipment differ by level ("gear"), its battle
--- pets and the Pet Cage by species ("pet"); nil where the class is unread. `classOf` reads
--- the class (R.instantClass where nil).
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

--- Whether an item is known to come in versions whose figures differ, so a figure held for
--- the item is the cheapest of any version and describes none of them: false for an item
--- whose class is unread.
function R.versionsDiffer(addon, id)
    local kind = R.kindOf(addon, id)
    return kind == "versions" or kind == "gear" or kind == "pet"
end

--- The pass's own readings: the cut, the minimum, the clock, the floor, what the carried bags
--- say no merchant buys, and `refusalsListed`: whether such goods are listed for this game
--- (WoW Forever), so that the game's vendor price needs no sale of the player's behind it.
function R.context(addon, now)
    addon = addon or BBB
    ask(addon, "ReadMerchantRefusals")
    local least = R.minProfit(addon)
    local fresh = BBB.StoredBound and BBB.StoredBound(BBB.MARKET_DEALS_FRESH_SECONDS, 3600)
        or 3600
    if now == nil then now = ask(addon, "ServerNow") end
    return { cut = R.cutBps(addon), least = least, now = tonumber(now), fresh = fresh,
        refusalsListed = ask(addon, "MerchantRefusalsListed") == true }
end

-- Whether an item's held figure describes what a line buys: an item whose versions differ
-- (a WoW Forever green, Retail gear and pets, an unread class) is not judged. Answers the
-- suffix a line names (0 for WoW Forever's plain gear), else nil, and whether to judge.
function R.lineVersion(kind)
    if kind == "item" then return nil, true end
    if kind == "plain" then return 0, true end
    return nil, false
end

--- One item's deal, or nil and why not ("versions", "own", "stale", "short"). `q` is the
--- item's quote; `item` carries `itemId`, `kind` (the item's version kind: "item", "plain",
--- "versions", "gear", "pet" or nil), `vendor` (what a merchant pays for one, nil where
--- unread) and `proven` (that figure is a sale of this character's). A row is `{ itemId,
--- kind ("flip" or "vendor"), profit, buyout, sells, maxPrice, proven, unconfirmed, stamp,
--- auctions, suffix, marketAsOf }`: `sells` what the row sells one at (after the cut for a
--- flip), `maxPrice` the most a line pays and still keeps the minimum, `proven` false for a
--- vendor figure that waits on a sale (never where `ctx.refusalsListed`), `stamp` the older of
--- the figures the profit stands on (a flip's min buyout and market value), which the
--- freshness floor holds and whose source and age `source`, `asOf`, `fromScan` and
--- `fetchedAt` name; `own*`, `market*` and `row*` carry each figure's own provenance.
function R.judge(q, ctx, item)
    if type(q) ~= "table" or type(ctx) ~= "table" or type(item) ~= "table" then return nil end
    local suffix, judged = R.lineVersion(item.kind)
    if not judged then return nil, "versions" end
    local buyout = positive(q.ownBuyout)
    if buyout == nil or q.ownBuyoutUnsupported == true then return nil, "own" end
    -- BootyBayBroker Data's figures are shown as a delivery's, never judged as the player's.
    local packaged = q.packaged == true
    if packaged and q.ownFromScan ~= true then return nil, "own" end
    -- A delivered row nothing lists now holds no listing to buy.
    if q.notListed == true and q.ownFromScan ~= true then return nil, "own" end
    local least, cut = ctx.least, ctx.cut
    local flip, vendor
    local market = positive(q.market)
    if market ~= nil and not packaged and q.marketUnsupported ~= true
        and whole(q.marketAsOf or q.fetchedAt, 1, 2 ^ 53) then
        local net = R.afterCut(market, cut)
        if net ~= nil and net - buyout >= least then
            flip = { profit = net - buyout, sells = net }
        end
    end
    local unit = whole(item.vendor, 1, 2 ^ 53)
    if unit ~= nil and unit - buyout >= least then
        vendor = { profit = unit - buyout, sells = unit,
            proven = item.proven == true or ctx.refusalsListed == true }
    end
    if not flip and not vendor then
        return nil, "short"
    end
    local now = ctx.now
    local fresh = ctx.fresh == nil and 3600 or ctx.fresh
    local finiteClock = type(now) == "number" and now == now
        and now ~= math.huge and now ~= -math.huge
        and type(fresh) == "number" and fresh == fresh
        and fresh ~= math.huge and fresh ~= -math.huge and fresh >= 0
    -- Only a deal is held to the floor, so "stale" counts deals a fresher reading may show.
    -- Judge each candidate's own freshness before picking so a stale flip never hides a fresh
    -- vendor deal.
    local ownAt = R.ownStamp(q)
    local marketAt = flip and R.marketStamp(q) or nil
    local flipStamp = (ownAt ~= nil and marketAt ~= nil)
        and (marketAt < ownAt and marketAt or ownAt) or nil
    local flipFresh = flip ~= nil and finiteClock and flipStamp ~= nil
        and (now - flipStamp) <= fresh
    local vendorFresh = vendor ~= nil and finiteClock and ownAt ~= nil
        and (now - ownAt) <= fresh
    local pick
    if flipFresh and vendorFresh then
        pick = (vendor.proven and vendor.profit >= flip.profit) and "vendor" or "flip"
    elseif flipFresh then
        pick = "flip"
    elseif vendorFresh then
        pick = "vendor"
    else
        return nil, "stale"
    end
    local stamp = pick == "flip" and flipStamp or ownAt
    local marketOlder = pick == "flip" and marketAt < ownAt
    local chosen = pick == "flip" and flip or vendor
    local row = {
        itemId = item.itemId, kind = pick, profit = chosen.profit, buyout = buyout,
        sells = chosen.sells, maxPrice = chosen.sells - least,
        proven = pick == "flip" or chosen.proven == true,
        unconfirmed = q.ownBuyoutFarUnder == true,
        stamp = stamp, auctions = q.auctions, suffix = suffix,
        marketAsOf = pick == "flip" and (q.marketAsOf or q.fetchedAt) or nil,
        ownSource = q.ownSource, ownAsOf = q.ownAsOf, ownFromScan = q.ownFromScan == true,
        market = pick == "flip" and market or nil, marketSource = q.marketSource,
        rowSource = q.rowSource, rowAsOf = q.rowAsOf, fetchedAt = q.fetchedAt,
    }
    -- The figure the row is dated by, in the player's words.
    if marketOlder then
        row.source, row.asOf, row.fromScan = q.marketSource, q.marketAsOf, false
    else
        row.source, row.asOf, row.fromScan = row.ownSource, row.ownAsOf, row.ownFromScan
    end
    return row
end

-- The figure a row is ordered by under a column: profit or its min buyout.
local SORT_FIELDS = { profit = "profit", buyout = "buyout" }

function R.sortable(key)
    return SORT_FIELDS[key] ~= nil
end

--- The order rows stand in: a far-under min buyout after every other row, whatever the
--- column; then the column's figure in its direction (profit, most first, by default);
--- then the larger profit; then the item id. Never a guildmate's figure or a delivered sales
--- cell: a row holds neither.
function R.before(a, b, key, dir)
    local au, bu = a.unconfirmed == true, b.unconfirmed == true
    if au ~= bu then return not au end
    local field = SORT_FIELDS[key] or "profit"
    local desc = dir ~= "asc"
    if key == nil then desc = true end
    local fa, fb = a[field], b[field]
    if fa ~= fb then
        if desc then return fa > fb end
        return fa < fb
    end
    if a.profit ~= b.profit then return a.profit > b.profit end
    return a.itemId < b.itemId
end

function R.sort(rows, key, dir)
    table.sort(rows, function(a, b) return R.before(a, b, key, dir) end)
    return rows
end

--- The Shopping lines a press makes of `rows` (in the order given): one a row, its max
--- price the row's `maxPrice` and its quantity one, and at most one vendor row not `proven`,
--- none where `held` (the deals list already holds such a line not yet bought). Answers the
--- lines and the rows left out.
function R.lines(rows, now, held)
    local out, left, unproven = {}, {}, held == true
    for _, row in ipairs(rows or {}) do
        local cap = whole(row.maxPrice, 1, 2 ^ 53)
        local take = cap ~= nil
        if take and row.kind == "vendor" and not row.proven then
            if unproven then take = false else unproven = true end
        end
        if take then
            local setAt = row.kind == "flip" and whole(row.marketAsOf, 1, 2 ^ 53) or nil
            local finiteNow = type(now) == "number" and now == now
                and now ~= math.huge and now ~= -math.huge
            if setAt ~= nil and (not finiteNow or setAt > now) and now ~= nil then
                setAt = nil
            end
            out[#out + 1] = { itemId = row.itemId, qty = 1, capCopper = cap,
                basis = row.kind == "flip" and "market" or "manual", capSetAt = setAt,
                suffix = row.suffix }
        else
            left[#left + 1] = row
        end
    end
    return out, left
end
