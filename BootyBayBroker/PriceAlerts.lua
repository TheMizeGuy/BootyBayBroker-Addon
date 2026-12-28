-- PriceAlerts.lua — starred items and their price lines, on Retail and WoW Forever (the
-- Mainline manifest alone lists this file). A star puts an item on this market's Starred
-- list; a line under it or over it raises one toast (UI/AlertToast.lua) when a NEW figure of
-- the player's own reaches the one or passes the other: a delivery landing (a live slot, a
-- paste, the login's), the player's own scan, or a listing the auction house showed
-- (AHSeen.lua). The line under goes by the min buyout the item's page shows, a listing to buy;
-- the line over by the value rule, and never by what one seller asks for a version. A guildmate's
-- figure and one BootyBayBroker Data carried never fire one, no timer judges but the login's, and a
-- line fires once per crossing: the side it last stood on is kept with it. An alert sounds as its
-- toast comes up (AlertSounds.lua), or without one where the player switched the toast off.
-- ListAlerts.lua raises the same toast for a max price typed on a list. Nothing here moves money,
-- searches or prints.
--
--   BBB:AlertItemKey(itemId, variant) -> key       "<id>", or "<id>:<variant>" for a WoW
--                                                   Forever price variant (a bonus list id,
--                                                   as BBB:PriceVariantIds answers it); nil
--                                                   for an id or a variant out of bounds
--   BBB:IsStarred(key) -> boolean
--   BBB:SetStarred(key, on) -> ok, why             on = false also clears the key's lines
--   BBB:GetAlertLines(key) -> below, above         copper, or nil
--   BBB:SetAlertLines(key, below, above) -> ok, why    nil clears a side; a line stars the key
--   BBB:AlertRows() -> { { key, itemId, variant, below, above, reached }, ... }   every star of this
--                                                   market in the order starred; reached is "below" or
--                                                   "above", the line the newest figure stands across
--   BBB:AlertsUnseen() -> n                        keys a newer figure reached this session, not
--                                                   seen since; none he set beside that price
--   BBB:AlertsSeen()                               the player has seen them (the Market's Starred)
--   BBB:RegisterAlertsChanged(owner, fn)           fn() with nothing after any change
--
-- The store, `db.global.priceAlerts`, made on the first write: `{ v = 1, markets = {
-- [<Realm>-<Faction>] = { "<key>,<below>,<above>,<sides>,<at>", ... } } }`, one list an auction
-- house and one string a starred key in the order starred; `sides` one letter a line (u never judged, n not across,
-- c across) and `at` the instant of the newest figure judged. The player's own: never
-- evicted, refused past its caps, and a string it cannot read is kept and skipped.

local _, BBB = ...

BBB.PRICE_ALERTS_ENABLED = BBB.PRICE_ALERTS_ENABLED ~= false

-- File locals, so that AppData.lua cannot raise them.
local MAX_STARRED = 100
local MAX_MARKETS = 20

local A = { STORE = "priceAlerts", VERSION = 1, ITEM_MAX = 2147483647, VARIANT_MAX = 99999,
    MONEY_MAX = 50000000000, STAMP_MAX = 2 ^ 53, DAY = 86400, scratch = {}, before = {},
    changed = { order = {}, byOwner = {} }, unseen = {} }

local shared = {}

function A.callable(value) return type(value) == "function" end

-- A secret is no value.
function A.whole(value, lo, hi)
    value = tonumber(BBB.PlainValue(value))
    if not value or value ~= value or value < lo or value > hi or value ~= math.floor(value) then
        return nil
    end
    return value
end

function A.moneyMax()
    local most = tonumber(BBB.LOCAL_MAX_MONEY_COPPER)
    if most and most >= 1 and most < A.STAMP_MAX and most == math.floor(most) then return most end
    return A.MONEY_MAX
end

-- ── Keys ────────────────────────────────────────────────────────────────────
--
-- An item number, a WoW Forever item and bonus, or a canonical Retail gear or pet key.

function A.keyOf(id, variant)
    if variant == nil then return ("%d"):format(id) end
    return ("%d:%d"):format(id, variant)
end

-- A key's item id and variant, or nil for anything AlertItemKey would not have made.
function A.parseKey(key)
    if type(key) ~= "string" then return nil end
    if key:match("^[gp]:") then
        local itemId = A.callable(BBB.RetailVariantItemId) and BBB.RetailVariantItemId(key) or nil
        if itemId then return itemId, key end
        return nil
    end
    local id, variant = key:match("^(%d+):(%d+)$")
    if id == nil then id = key:match("^(%d+)$") end
    id = A.whole(id, 1, A.ITEM_MAX)
    if id == nil then return nil end
    if variant ~= nil then
        variant = A.whole(variant, 1, A.VARIANT_MAX)
        if variant == nil then return nil end
    end
    if key ~= A.keyOf(id, variant) then return nil end
    return id, variant
end

function BBB:AlertItemKey(itemId, variant)
    local id = A.whole(itemId, 1, A.ITEM_MAX)
    if id == nil then return nil end
    if type(variant) ~= "nil" and BBB.PlainValue(variant) == nil then return nil end
    variant = BBB.PlainValue(variant)
    if type(variant) == "string" and variant:match("^[gp]:") then
        return A.parseKey(variant) == id and variant or nil
    end
    if variant == nil or variant == 0 then return A.keyOf(id, nil) end
    variant = A.whole(variant, 1, A.VARIANT_MAX)
    if variant == nil then return nil end
    return A.keyOf(id, variant)
end

-- ── The store ───────────────────────────────────────────────────────────────
--
-- `markets[<Realm>-<Faction>]` holds "<key>,<below>,<above>,<sides>,<at>" strings in the order starred:
-- one list an auction house, under one of its names (A.nameIn). `sides` has one letter a line (u never
-- judged, n not across, c across), and `at` is the time of the newest figure judged. Nothing is ever
-- evicted, and a string that cannot be read is kept and skipped.

function A.parse(raw)
    if type(raw) ~= "string" then return nil end
    local key, below, above, sb, sa, at = raw:match("^([gp%d:]+),(%d*),(%d*),([unc])([unc]),(%d*)$")
    local id, variant = A.parseKey(key)
    if id == nil then return nil end
    local entry = { key = key, id = id, variant = variant, sb = sb, sa = sa }
    if below ~= "" then
        entry.below = A.whole(below, 1, A.moneyMax())
        if entry.below == nil then return nil end
    end
    if above ~= "" then
        entry.above = A.whole(above, 1, A.moneyMax())
        if entry.above == nil then return nil end
    end
    if entry.below ~= nil and entry.above ~= nil and entry.below >= entry.above then
        return nil
    end
    if at ~= "" then
        entry.at = A.whole(at, 1, A.STAMP_MAX - 1)
        if entry.at == nil then return nil end
    end
    return entry
end

function A.encode(entry)
    local function cell(n) return n == nil and "" or ("%.0f"):format(n) end
    return ("%s,%s,%s,%s%s,%s"):format(entry.key, cell(entry.below), cell(entry.above),
        entry.sb or "u", entry.sa or "u", cell(entry.at))
end

-- Nil while the realm is not known.
function A.market(self)
    if not A.callable(self.KnownMarketKey) then return nil end
    local ok, key = pcall(self.KnownMarketKey, self)
    if ok and type(key) == "string" and key ~= "" then return key end
    return nil
end

-- The auction house that `market` (`<Realm>-<Faction>`) is a name of: on WoW Forever one side's, whose characters
-- stand under several realm names, on Retail its realm's, which both factions share. The name itself for any other.
A.houses = {}
function A.house(self, market)
    if A.houses[market] ~= nil or type(market) ~= "string" then return A.houses[market] or market end
    local realm, faction = market:match("^(.+)%-(%a+)$")
    if faction ~= "Alliance" and faction ~= "Horde" and faction ~= "Neutral" then return market end
    local house = nil
    if self:GetGameVersion() == "retail" then
        house = realm
    elseif A.callable(self.KnownCharacterKey) and A.callable(self.CharacterSide) then
        local region = (self:KnownCharacterKey() or ""):match("^([^/]+)/")
        house = region and select(2, self:CharacterSide(region .. "/" .. realm .. "/-", faction)) or nil
    end
    A.houses[market] = house
    return house or market
end

-- The name that `markets` keeps this character's auction house under: `market`, its own, or the one another character
-- there left. What stood under several names of the house comes together under one, `join(its, another's)`.
A.names = setmetatable({}, { __mode = "k" })
function A.nameIn(self, markets, market, join)
    local house, known = A.house(self, market), A.names[markets]
    if known ~= nil and known.market == market and known.house == house then return known.name end
    local others = {}
    for key in pairs(markets) do
        if key ~= market and A.house(self, key) == house then others[#others + 1] = key end
    end
    table.sort(others)
    local name = markets[market] == nil and others[1] or market
    for _, key in ipairs(others) do
        if key ~= name then markets[name], markets[key] = join(markets[name], markets[key]), nil end
    end
    A.names[markets] = { market = market, house = house, name = name }
    return name
end

-- The stars of two lists of one house, `mine` first. An item on both keeps the lines it has there and takes the
-- other's where it has none, as long as the one below stays under the one above.
function A.join(mine, theirs)
    if type(mine) ~= "table" or type(theirs) ~= "table" then return type(mine) == "table" and mine or theirs end
    for _, raw in ipairs(theirs) do
        local entry, held, index = A.parse(raw), nil, nil
        if entry ~= nil then held, index = A.find(mine, entry.key) end
        if held == nil then
            mine[#mine + 1] = raw
        elseif held.below == nil and held.above == nil then
            mine[index] = raw
        elseif held.below == nil or held.above == nil then
            if held.below == nil then held.below, held.sb = entry.below, entry.sb end
            if held.above == nil then held.above, held.sa = entry.above, entry.sa end
            if held.below ~= nil and held.above ~= nil and held.below < held.above then
                mine[index] = A.encode(held)
            end
        end
    end
    return mine
end

-- Never creates the store; nil where there is none or it cannot be read.
function A.store(self)
    local db = self.db
    local ok, global = pcall(function() return db and db.global end)
    if not ok or type(global) ~= "table" then return nil end
    local store = rawget(global, A.STORE)
    if type(store) ~= "table" or store.v ~= A.VERSION or type(store.markets) ~= "table" then
        return nil
    end
    return store
end

function A.list(self)
    local market = A.market(self)
    local store = market and A.store(self)
    local list = store and store.markets[A.nameIn(self, store.markets, market, A.join)]
    if type(list) ~= "table" then list = nil end
    return market, list
end

function A.refuse(code)
    local words = {
        market = function()
            return BBB.LocaleLabel("ALERTS_REFUSE_MARKET",
                "Your realm is not known yet, so nothing changed.")
        end,
        store = function()
            return BBB.LocaleLabel("ALERTS_REFUSE_STORE",
                "Your starred items could not be read, so nothing changed.")
        end,
        full = function()
            return BBB.FormatLabel("ALERTS_REFUSE_FULL",
                "You have %d starred items here, the most kept. Unstar one first.", MAX_STARRED)
        end,
        markets = function()
            return BBB.FormatLabel("ALERTS_REFUSE_MARKETS",
                "Stars are kept on %d realms at most. Unstar everything on another first.",
                MAX_MARKETS)
        end,
        lines = function()
            return BBB.LocaleLabel("ALERTS_REFUSE_LINES",
                "Alert below must be lower than Alert above.")
        end,
        item = function()
            return BBB.LocaleLabel("ALERTS_REFUSE_ITEM", "That item cannot be starred.")
        end,
    }
    return false, (words[code] or words.item)()
end

-- Creates what is missing only with `make`; otherwise nil and the refusal's code.
function A.writable(self, make)
    local market = A.market(self)
    if market == nil then return nil, "market" end
    local db = self.db
    local ok, global = pcall(function() return db and db.global end)
    if not ok or type(global) ~= "table" then return nil, "store" end
    local store = rawget(global, A.STORE)
    if store == nil then
        if not make then return nil, nil end
        store = { v = A.VERSION, markets = {} }
        global[A.STORE] = store
    end
    if type(store) ~= "table" or store.v ~= A.VERSION or type(store.markets) ~= "table" then
        return nil, "store"
    end
    market = A.nameIn(self, store.markets, market, A.join)
    local list = store.markets[market]
    if list == nil then
        if not make then return nil, nil end
        local held = 0
        for _ in pairs(store.markets) do held = held + 1 end
        if held >= MAX_MARKETS then return nil, "markets" end
        list = {}
        store.markets[market] = list
    end
    if type(list) ~= "table" then return nil, "store" end
    return list, nil, store, market
end

function A.find(list, key)
    for i, raw in ipairs(list or {}) do
        local entry = A.parse(raw)
        if entry ~= nil and entry.key == key then return entry, i end
    end
    return nil
end

function A.notify()
    local order, byOwner = A.changed.order, A.changed.byOwner
    local run = {}
    for i = 1, #order do run[i] = byOwner[order[i]] end
    for i = 1, #run do
        if A.callable(run[i]) then pcall(run[i]) end
    end
end

-- ── The figures ─────────────────────────────────────────────────────────────

function A.stamp(at)
    return A.whole(at, 1, A.STAMP_MAX - 1)
end

-- An older one is no news.
function A.recent(figure)
    local now = BBB:ServerNow()
    return type(now) == "number" and now - figure.at <= A.DAY
end

-- Nil when the figure cannot be dated. `view` is what `PriceAgeText` needs to word its source and
-- age.
function A.figure(copper, source, asOf, fromScan, fetched, basis)
    copper = A.whole(copper, 1, A.STAMP_MAX - 1)
    if copper == nil or source == nil or source == "peer" then return nil end
    local at, fetchedAt = A.stamp(asOf), A.stamp(fetched)
    if at == nil and source == "delivered" then at = fetchedAt end
    if at == nil then return nil end
    return { copper = copper, at = at, basis = basis, view = { source = source, asOf = asOf,
        fromScan = fromScan, fetchedAt = fetchedAt } }
end

-- What the line over goes by: the item's value from the player's own sources. A guildmate's scan is
-- passed over, and a figure from BootyBayBroker Data does not count.
function A.worth(quote, copper, basis)
    local source, asOf, fromScan
    if quote.fromPeer == true then
        copper, basis = nil, nil
        local buyout = quote.ownBuyout
        if type(buyout) == "number" and buyout > 0 and quote.ownBuyoutUnsupported ~= true then
            copper = buyout
            if quote.ownBuyoutFarUnder == true then copper = quote.ownBuyoutLevel end
            if copper ~= nil then
                basis, source, asOf = "buyout", quote.ownSource, quote.ownAsOf
                fromScan = quote.ownFromScan == true
            end
        end
        if copper == nil and quote.market ~= nil and quote.marketUnsupported ~= true then
            copper, basis = quote.market, "market"
            source, asOf, fromScan = quote.marketSource, quote.marketAsOf, false
        end
    elseif basis == "market" then
        source, asOf, fromScan = quote.marketSource, quote.marketAsOf, false
    elseif basis == "buyout" then
        source, asOf, fromScan = quote.source, quote.asOf, quote.fromScan == true
    end
    if quote.packaged == true and not fromScan then return nil end
    return A.figure(copper, source, asOf, fromScan, quote.fetchedAt, basis)
end

-- When a reading found nobody listing the item, or nil. WoW Forever's server also leaves out a min
-- buyout for other reasons and keeps the row's old stamp, so there only `notListed` counts, dated
-- by the whole delivery.
function A.unlistedSince(self, quote)
    if quote.rowSource ~= "continuous" then return A.stamp(quote.rowAsOf) end
    if quote.notListed ~= true or not A.callable(self.DeliveredObservedAt) then return nil end
    local ok, at = pcall(self.DeliveredObservedAt, self)
    return ok and A.stamp(at) or nil
end

-- What the line under goes by: the min buyout on the item's page. `{ at }` without copper means
-- nobody lists it. A listing far under the usual price (`lone`) counts only from the player's own
-- scan, because a delivered one is likely gone.
function A.listing(self, quote)
    local scan, found = quote.ownFromScan == true, nil
    if quote.packaged == true and not scan then return nil end
    if A.whole(quote.ownBuyout, 1, A.STAMP_MAX - 1) == nil then
        local at = A.unlistedSince(self, quote)
        found = at ~= nil and { at = at } or nil
    elseif scan or quote.ownBuyoutFarUnder ~= true then
        found = A.figure(quote.ownBuyout, quote.ownSource, quote.ownAsOf, scan, quote.fetchedAt,
            "buyout")
        if found ~= nil then found.lone = quote.ownBuyoutFarUnder == true end
    end
    return found ~= nil and A.recent(found) and found or nil
end

-- When the player's own prices were read, `{ at, unknown, sure }`, where they hold no min buyout for
-- the item a quote is of; nil where they hold one, or an item's row whose min buyout the server keeps
-- back. An item with no row in the delivery was never listed here. The rest is `unknown`: a version
-- the delivery has none for, or an item that only the player's own scan lacks, which may have been
-- cut short, so it is not `sure`.
function A.lacks(self, quote, variant)
    local delivered = quote.deliveredOpen == true and quote.packaged ~= true
    local held = quote.ownBuyout ~= nil and (quote.ownFromScan == true or quote.packaged ~= true)
    -- A version's own row without one, or none beside its item's.
    local version = variant ~= nil and held ~= (quote.variantExact == true)
    if not version and (held or delivered and quote.rowSource ~= nil) then return nil end
    local function stampOf(name)
        if not A.callable(self[name]) then return nil end
        local ok, at = pcall(self[name], self)
        return ok and A.stamp(at) or nil
    end
    local at = delivered and (stampOf("DeliveredObservedAt") or A.stamp(quote.fetchedAt)) or nil
    if at ~= nil then return { at = at, unknown = version, sure = true } end
    at = quote.scanOpen == true and stampOf("GetLastScanAt") or nil
    return at ~= nil and { at = at, unknown = true } or nil
end

-- What the key's two lines are judged by, off one quote: `under`, `over`, either nil, and where
-- there is no `under`, `A.lacks`. A variant answers its own figures or none, and nobody lists it
-- where nobody lists any version.
function A.own(self, id, variant)
    local read = self.ItemUnitValue
    if not A.callable(read) then return nil end
    local ok, copper, basis, quote = pcall(read, self, id, A.scratch, variant)
    if not ok or type(quote) ~= "table" then return nil end
    if type(variant) == "string" then
        if quote.packaged or quote.fromPeer or quote.ownBuyout ~= quote.buyout then return nil end
        local at, now = A.stamp(quote.ownAsOf), A.stamp(self:ServerNow())
        if quote.buyout == nil then at = A.stamp(quote.retailAbsentAt) end
        if not at or not now or at > now or now - at > A.DAY then return nil end
        if quote.buyout == nil then return { at = at } end
        local scan = quote.ownSource == "scan" and quote.rowFromScan and quote.ownFromScan
            and quote.rowSource == "scan" and quote.rowAsOf == at
        if not quote.variantExact or quote.notListed
            or (quote.ownSource ~= "delivered" and not scan) then return nil end
        local listing = A.listing(self, quote)
        if listing == nil or (tonumber(quote.auctions) or 0) < 2 then return listing end
        return listing, A.worth(quote, quote.ownBuyout, "buyout")
    end
    if variant ~= nil and quote.variantExact ~= true then
        local none = quote.ownBuyout == nil and quote.notListed and A.listing(self, quote) or nil
        return none, nil, none == nil and A.lacks(self, quote, variant) or nil
    end
    local under, over = A.listing(self, quote), nil
    -- What one seller asks for a version is a listing to buy, and proves no worth of it.
    if variant == nil or basis == "market" or not self:QuoteOfOneSeller(quote) then
        over = A.worth(quote, copper, basis)
    end
    return under, over, under == nil and A.lacks(self, quote, variant) or nil
end

-- The same two from what the auction house showed this session. The line over skips a bait listing,
-- and a version's only one; the line under takes both.
function A.seen(self, id, variant)
    if type(variant) == "string" then return nil end
    local read = self.AHSeenPrice
    if not A.callable(read) then return nil end
    local ok, unit, at, cheapest, single = pcall(read, self, id, variant)
    if not ok then return nil end
    unit, at = A.whole(unit, 1, A.STAMP_MAX - 1), A.stamp(at)
    if unit == nil or at == nil then return nil end
    cheapest = A.whole(cheapest, 1, A.STAMP_MAX - 1)
    local under = { copper = cheapest or unit, at = at, basis = "buyout", seen = true, lone = cheapest ~= nil }
    if variant ~= nil and single == true then return under, nil end
    return under, { copper = unit, at = at, basis = "buyout", seen = true }
end

-- The newest of the two readings for each line, and `A.lacks` as A.own answers it.
function A.current(self, id, variant)
    local under, over, lacks = A.own(self, id, variant)
    local seenUnder, seenOver = A.seen(self, id, variant)
    if seenUnder ~= nil and (under == nil or seenUnder.at > under.at) then under = seenUnder end
    if seenOver ~= nil and (over == nil or seenOver.at > over.at) then over = seenOver end
    return under, over, lacks
end

-- ── Judging ─────────────────────────────────────────────────────────────────

-- "c" across the line, "n" not. An item nobody lists is never under one.
function A.side(line, figure, under)
    if under then return figure.copper ~= nil and figure.copper <= line and "c" or "n" end
    return figure.copper > line and "c" or "n"
end

-- When the entry's newest figure was read, or nil: a time ahead of the clock holds back no later one.
function A.judgedAt(entry) return BBB:HasPassed(entry.at) and entry.at or nil end

function A.fresh(entry, figure)
    local at = A.judgedAt(entry)
    return figure ~= nil and (at == nil or figure.at > at)
end

-- Moves the entry's sides and answers the crossings, or nil where nothing moved. An unlisted item
-- leaves `at` alone, so the same old listing seen again is still no news. A scan announces its
-- prices before it knows which are baits, both under one stamp; `A.before` lets its second word on
-- the line over replace the first.
function A.judge(entry, index, under, over)
    local crossed, at = nil, A.judgedAt(entry)
    for _, line in ipairs({ { "below", "sb", under }, { "above", "sa", over } }) do
        local side, held, figure = line[1], line[2], line[3]
        local now = entry[side] ~= nil and figure ~= nil
            and A.side(entry[side], figure, side == "below") or nil
        local from = nil
        if now ~= nil and A.fresh(entry, figure) then
            from = entry[held]
            if side == "above" then A.before[entry.key] = { at = figure.at, side = from } end
            if figure.copper ~= nil then at = math.max(at or 0, figure.at) end
        elseif now == "c" and side == "above" and figure.at == entry.at and entry[held] ~= "c" then
            local before = A.before[entry.key]
            from = before ~= nil and before.at == figure.at and before.side or "c"
        end
        if from ~= nil then
            crossed = crossed or {}
            if now == "c" and from ~= "c" then
                crossed[#crossed + 1] = A.crossing(entry, index, side, figure)
            end
            entry[held] = now
        end
    end
    entry.at = at
    return crossed
end

-- An item whose versions differ in price has only the cheapest figure of any version, so it is not
-- judged and no purchase is offered at it.
function A.mixed(id, variant)
    if type(variant) == "string" then return A.parseKey(variant) ~= id end
    if variant ~= nil then return false end
    local rule = BBB.MarketDeals
    if type(rule) ~= "table" or not A.callable(rule.versionsDiffer) then return false end
    local ok, differ = pcall(rule.versionsDiffer, BBB, id)
    return not ok or differ == true
end

function A.live(self)
    if BBB.PRICE_ALERTS_ENABLED ~= true or BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= true then
        return false
    end
    if not A.callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

-- The figure's instant at which a key's line under last fired, for the lists, which say nothing of
-- the same reading (ListAlerts.lua).
A.rang = {}

-- What an alert does beside its toast: its sound, and the game's icon flashing where the player is in
-- another window.
function A.ring()
    if A.callable(BBB.AlertSound) then BBB:AlertSound("price") end
    BBB.ClientCall(rawget(_G, "FlashClientIcon"))
end

-- With the toast switched off the sound comes alone, after a fight as the toast would.
function A.raised(batch)
    for _, crossing in ipairs(batch) do
        if crossing.side == "below" then A.rang[crossing.key] = crossing.at end
    end
    if shared.shown() or not A.callable(shared.afterFight) or not A.callable(BBB.PreferenceUsable)
        or BBB:PreferenceUsable("alerts.sound") ~= true or BBB:Preference("alerts.sound") ~= true then
        return
    end
    shared.afterFight(A.ring)
end

function A.crossing(entry, index, side, figure)
    return { key = entry.key, itemId = entry.id, variant = entry.variant, side = side,
        line = entry[side], figure = figure.copper, at = figure.at, view = figure.view,
        basis = figure.basis, seen = figure.seen == true, order = index }
end

-- One batch to the toast: the lines crossed downward first, then in the order starred. Its keys
-- wait to be seen, but not where the player crossed them himself (`own`: a line set just now).
function A.fire(batch, own)
    if #batch == 0 then return end
    A.raised(batch)
    table.sort(batch, function(a, b)
        if a.side ~= b.side then return a.side == "below" end
        return a.order < b.order
    end)
    for _, crossing in ipairs(batch) do A.unseen[crossing.key] = not own or nil end
    if shared.shown() and A.callable(shared.onFire) then pcall(shared.onFire, batch) end
    A.notify()
end

-- A figure over a day old crosses nothing: WoW Forever's rows never expire, and a login would bring
-- one up.
function A.meet(list, index, batch, read)
    local entry = A.parse(list[index])
    if entry == nil or (entry.below == nil and entry.above == nil)
        or A.mixed(entry.id, entry.variant) then
        return
    end
    local under, over = read(BBB, entry.id, entry.variant)
    if over ~= nil and not A.recent(over) then over = nil end
    local crossed = A.judge(entry, index, under, over)
    if crossed == nil then return end
    for _, crossing in ipairs(crossed) do batch[#batch + 1] = crossing end
    list[index] = A.encode(entry)
end

function A.onSources()
    if not A.live(BBB) then return end
    local _, list = A.list(BBB)
    if list == nil then return end
    local batch = {}
    for index = 1, #list do A.meet(list, index, batch, A.own) end
    A.fire(batch)
    if A.callable(shared.moved) then pcall(shared.moved) end
    -- One that moved back before it was seen leaves the count.
    if #batch == 0 and next(A.unseen) ~= nil then A.notify() end
end

function A.onSeen(itemId, variant)
    if not A.live(BBB) then return end
    local _, list = A.list(BBB)
    local _, index = A.find(list, BBB:AlertItemKey(itemId, variant))
    if index == nil then return end
    local batch = {}
    A.meet(list, index, batch, A.seen)
    A.fire(batch)
end

-- What a search the session keeps no figure of showed the player of the item under `key`, `copper` its cheapest at
-- `at` (0: nobody lists it): under a max price, or Watch's, whose answer may hide the prices past a bait, or one with
-- nothing to tell a bait by. So the line under takes its side in silence, and what was read before it is no news.
function A.saw(key, copper, at)
    if not A.live(BBB) or at == nil then return end
    local _, list = A.list(BBB)
    local entry, index = A.find(list, key)
    if entry == nil or entry.below == nil or (A.judgedAt(entry) ~= nil and at <= entry.at)
        or A.mixed(entry.id, entry.variant) then
        return
    end
    entry.sb, entry.at = A.side(entry.below, { copper = copper > 0 and copper or nil }, true), at
    list[index] = A.encode(entry)
    A.notify()
end

-- ── The public calls ────────────────────────────────────────────────────────

function BBB:IsStarred(key)
    local _, list = A.list(self)
    return A.find(list, key) ~= nil
end

function BBB:GetAlertLines(key)
    local _, list = A.list(self)
    local entry = A.find(list, key)
    if entry == nil then return nil, nil end
    return entry.below, entry.above
end

-- The side the note was raised on, kept until a newer figure stands back over the line.
function A.reached(entry)
    if A.mixed(entry.id, entry.variant) then return nil end
    if entry.below ~= nil and entry.sb == "c" then return "below" end
    if entry.above ~= nil and entry.sa == "c" then return "above" end
    return nil
end

function BBB:AlertRows()
    local out = {}
    local _, list = A.list(self)
    for _, raw in ipairs(list or {}) do
        local entry = A.parse(raw)
        if entry ~= nil then
            out[#out + 1] = { key = entry.key, itemId = entry.id, variant = entry.variant,
                below = entry.below, above = entry.above, reached = A.reached(entry) }
        end
    end
    return out
end

function BBB:AlertsUnseen()
    local n = 0
    if next(A.unseen) == nil then return n end
    for _, row in ipairs(self:AlertRows()) do
        if row.reached ~= nil and A.unseen[row.key] then n = n + 1 end
    end
    return n
end

function BBB:AlertsSeen()
    if next(A.unseen) == nil then return end
    A.unseen = {}
    A.notify()
end

function BBB:SetStarred(key, on)
    if A.parseKey(key) == nil then return A.refuse("item") end
    if on then
        local list, code = A.writable(self, true)
        if list == nil then return A.refuse(code) end
        if A.find(list, key) ~= nil then return true end
        if #list >= MAX_STARRED then return A.refuse("full") end
        list[#list + 1] = A.encode({ key = key, sb = "u", sa = "u" })
    else
        local list, code, store, market = A.writable(self, false)
        if list == nil then
            if code ~= nil then return A.refuse(code) end
            return true
        end
        local entry, index = A.find(list, key)
        if entry == nil then return true end
        table.remove(list, index)
        if #list == 0 then store.markets[market] = nil end
    end
    A.notify()
    return true
end

function BBB:SetAlertLines(key, below, above)
    local id, variant = A.parseKey(key)
    if id == nil then return A.refuse("item") end
    if below ~= nil then
        below = A.whole(below, 1, A.moneyMax())
        if below == nil then return A.refuse("item") end
    end
    if above ~= nil then
        above = A.whole(above, 1, A.moneyMax())
        if above == nil then return A.refuse("item") end
    end
    if below ~= nil and above ~= nil and below >= above then return A.refuse("lines") end
    -- Clearing a key that nothing holds must not create a store.
    local list, code = A.writable(self, below ~= nil or above ~= nil)
    if list == nil then
        if code ~= nil then return A.refuse(code) end
        return true
    end
    local entry, index = A.find(list, key)
    if entry == nil then
        if below == nil and above == nil then return true end
        if #list >= MAX_STARRED then return A.refuse("full") end
        entry, index = { key = key, id = id, variant = variant, sb = "u", sa = "u" }, #list + 1
    end
    -- A changed line starts from the newest figures held. A line under that is already reached
    -- fires at once; a line over already passed waits until a figure stands back under it.
    local under, over, reached
    if (below ~= nil and below ~= entry.below) or (above ~= nil and above ~= entry.above) then
        under, over = A.current(self, id, variant)
    end
    if below ~= entry.below then
        entry.below = below
        entry.sb = (below ~= nil and under ~= nil) and A.side(below, under, true) or "u"
        if entry.sb == "c" then reached = A.crossing(entry, index, "below", under) end
    end
    if above ~= entry.above then
        entry.above = above
        entry.sa = (above ~= nil and over ~= nil) and A.side(above, over, false) or "u"
    end
    for _, figure in ipairs({ under or over, over }) do
        if A.fresh(entry, figure) then entry.at = figure.at end
    end
    list[index] = A.encode(entry)
    A.unseen[key] = nil
    A.notify()
    if reached ~= nil and A.live(self) and not A.mixed(id, variant) then A.fire({ reached }, true) end
    return true
end

function BBB:RegisterAlertsChanged(owner, fn)
    if owner == nil or not A.callable(fn) then return false end
    if A.changed.byOwner[owner] == nil then
        A.changed.order[#A.changed.order + 1] = owner
    end
    A.changed.byOwner[owner] = fn
    return true
end

-- ── The toast's seam ────────────────────────────────────────────────────────
-- Handed to UI/AlertToast.lua at load, which sets `onFire`, `moved`, `hide` and `afterFight`; the
-- card names no price reader. A crossing with a `place` ("shopping" or "watch") is one of a list's
-- line, which ListAlerts.lua raised and answers for (`A.lists`).

-- Whether a toast may draw: the kill switches, the client and the player's switch.
function shared.shown()
    if not A.live(BBB) then return false end
    return BBB:Preference("alerts") == true
end

function shared.ageText(crossing)
    if type(crossing) ~= "table" then return nil end
    if crossing.seen then
        local now = BBB:ServerNow()
        if type(now) ~= "number" or now ~= now or now == math.huge or now == -math.huge
            or now < crossing.at then
            return nil
        end
        local age = BBB.AgeAgoText(now - crossing.at, { units = 1 })
        if type(age) ~= "string" then return nil end
        return BBB.FormatLabel("TOOLTIP_SEEN", "seen at the auction house · %s", age)
    end
    local ok, text = pcall(BBB.PriceAgeText, BBB, crossing.view, nil, true, true)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

function shared.holds(crossing)
    return shared.stillPriced(crossing) and shared.stillAlerted(crossing)
end

-- A closed price window, a kill switch or a forgotten sighting takes the figure back.
function shared.stillPriced(crossing)
    if type(crossing) ~= "table" or not A.live(BBB) then return false end
    local read = crossing.seen and A.seen or A.own
    local under, over = read(BBB, crossing.itemId, crossing.variant)
    if crossing.side == "below" then return under ~= nil and under.copper ~= nil end
    return over ~= nil
end

-- Asked when the toast is drawn, because a scan's prices stand a moment before the usual price is
-- known.
function shared.lone(crossing)
    if crossing.side ~= "below" then return false end
    local under = (crossing.seen and A.seen or A.own)(BBB, crossing.itemId, crossing.variant)
    return under ~= nil and under.lone == true and under.copper == crossing.figure
end

-- A line taken away or moved takes its crossing with it.
function shared.stillAlerted(crossing)
    if type(crossing) ~= "table" then return false end
    if crossing.place ~= nil then return A.lists.stands(crossing) end
    local below, above = BBB:GetAlertLines(crossing.key)
    local line = crossing.side == "below" and below or above
    return line ~= nil and line == crossing.line
end

-- Nil until the client knows the name; `onArrive` runs when it does.
function shared.name(crossing, onArrive, brief)
    local UI = BBB.UI
    if type(crossing.variant) == "string" and A.callable(BBB.RetailVariantName) then
        return (BBB.RetailVariantName(crossing.variant, UI.ItemName(crossing.itemId, onArrive), brief))
    end
    if crossing.variant ~= nil and A.callable(BBB.ItemVersionName)
        and A.callable(BBB.ItemSuffixOfBonus) then
        local okSuffix, suffix = pcall(BBB.ItemSuffixOfBonus, BBB, crossing.variant)
        if okSuffix and suffix ~= nil then
            local ok, name = pcall(BBB.ItemVersionName, BBB, crossing.itemId, suffix)
            if ok and type(name) == "string" and name ~= "" then return name end
        end
    end
    if type(UI) == "table" and A.callable(UI.ItemName) then
        local name = UI.ItemName(crossing.itemId, onArrive)
        if type(name) == "string" and name ~= "" then return name end
    end
    return nil
end

-- Whether the toast's press is offered for the crossing: a line under the item, on WoW
-- Forever a variant the Shopping list can name, and never an item whose versions differ; for a
-- list's line, wherever its page can be opened.
function shared.canShop(crossing)
    if type(crossing) == "table" and crossing.place ~= nil then return A.lists.reachable(crossing) end
    if type(crossing) ~= "table" or crossing.side ~= "below"
        or not A.callable(BBB.ShoppingAddItem) or A.mixed(crossing.itemId, crossing.variant) then
        return false
    end
    return crossing.variant == nil or type(crossing.variant) == "string" or A.suffix(crossing.variant) ~= nil
end

function A.suffix(variant)
    if not A.callable(BBB.ItemSuffixOfBonus) then return nil end
    local ok, suffix = pcall(BBB.ItemSuffixOfBonus, BBB, variant)
    return ok and A.whole(suffix, 1, 999999) or nil
end

-- The press: one of the item onto a Shopping list at the line the player set, through the
-- one door every list add takes, never onto the Market's deals list. A line that still wants
-- some of the item is left as it is, its max price and quantity the player's, and picked.
-- Buy next checks every purchase live. Answers the line's key and whether one was wanted
-- there already, or nil and the list's own refusal.
function shared.shop(crossing)
    if not shared.canShop(crossing) or not shared.stillAlerted(crossing) then return nil end
    local retail = type(crossing.variant) == "string" and crossing.variant or nil
    if retail and not shared.stillPriced(crossing) then return nil end
    local suffix = not retail and crossing.variant ~= nil and A.suffix(crossing.variant) or nil
    local ok, key, held, sentence = pcall(BBB.ShoppingAddItem, BBB, crossing.itemId, 1,
        crossing.line, "manual", suffix, { keep = true, notDeals = true, retailKey = retail })
    if ok and key ~= nil then return key, held == "held" end
    return nil, nil, ok and sentence or nil
end

-- The press over a list's line: that line on screen, picked. Answers whether it is. And whether the
-- game's own purchase or post keeps its page away now.
function shared.show(crossing) return A.lists.show(crossing) end
function shared.heldOff(crossing) return crossing.place ~= nil and A.lists.heldOff(crossing) or nil end

-- The toast came up, or took more on: the stars' alerts on it make one sound, and none twice.
function shared.told(list)
    local news = false
    for _, crossing in ipairs(list) do
        news = news or (crossing.place == nil and not crossing.heard)
        crossing.heard = true
    end
    if news then A.ring() end
end

function shared.listName(lineKey)
    if not A.callable(BBB.ShoppingLocalLine) then return nil end
    local ok, line = pcall(BBB.ShoppingLocalLine, BBB, lineKey)
    if ok and type(line) == "table" and type(line.listName) == "string" and line.listName ~= "" then
        return line.listName
    end
    return nil
end

--- Whether any starred item is kept, or any item a list waits on, whose alerts a login judges. The
--- client may name its version after this is asked, so the version is left to the judging.
function shared.awaits()
    return BBB.PRICE_ALERTS_ENABLED == true
        and (A.store(BBB) ~= nil or (A.lists ~= nil and A.lists.kept()))
end

--- No source announces the prices that came while the character was away.
function shared.login()
    A.onSources()
    if A.lists ~= nil then A.lists.judge() end
end

do
    local UI = BBB.UI
    if type(UI) == "table" and A.callable(UI.BindAlertToast) then
        UI.BindAlertToast("price", shared)
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- A guildmate's scan calls this too, but moves no figure judged here.
if A.callable(BBB.RegisterPriceSourcesListener) then
    BBB:RegisterPriceSourcesListener(function() A.onSources() end)
end
if A.callable(BBB.RegisterScanSnapshotListener) then
    BBB:RegisterScanSnapshotListener(function(key)
        if key ~= nil then A.onSources() end
    end)
end
if A.callable(BBB.RegisterAHSeenListener) then
    BBB:RegisterAHSeenListener(function(itemId, variant) A.onSeen(itemId, variant) end)
end

-- Only hides the toast. An unset switch is on, and the section is made on the first write.
if A.callable(BBB.RegisterPreference) then
    BBB:RegisterPreference({
        id = "alerts", page = "sections", group = "alerts", kind = "toggle", default = true,
        offered = function(self)
            if not A.live(self) or not A.callable(self.PriceLinesReachable) then return false end
            local ok, reachable = pcall(self.PriceLinesReachable, self)
            return ok and reachable == true
        end,
        read = function(self)
            local db = self.db
            local ok, section = pcall(function() return db.profile.alerts end)
            if not ok then return nil end
            if section == nil then return true end
            if type(section) ~= "table" then return nil end
            return section.toast ~= false
        end,
        write = function(self, on)
            local db = self.db
            local ok = pcall(function()
                local section = db.profile.alerts
                if section == nil then
                    section = {}
                    db.profile.alerts = section
                end
                section.toast = on and true or false
            end)
            return ok
        end,
        apply = function(_, on)
            if not on and A.callable(shared.hide) then pcall(shared.hide) end
        end,
        label = function() return BBB.LocaleLabel("PREF_ALERTS_LABEL", "Price alerts") end,
        text = function()
            return BBB.LocaleLabel("PREF_ALERTS", "Show a note when an item reaches your price")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_ALERTS_HINT", "Shows a note on screen when an item's price"
                .. " crosses the Alert below or Alert above you set on its Market page, or comes"
                .. " down to a max price you typed on a list.")
        end,
    })
end

-- Lent to ListAlerts.lua, which takes it off as it loads: the readings, the note's seam, and the
-- place for its answers (`A.lists`).
A.shared = shared
BBB._alertsShared = A
