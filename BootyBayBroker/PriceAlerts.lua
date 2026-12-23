-- PriceAlerts.lua — starred items and their price lines, on Retail and WoW Forever (the
-- Mainline manifest alone lists this file). A star puts an item on this market's Starred
-- list; a line under it or over it raises one toast (UI/AlertToast.lua) when a NEW figure of
-- the player's own reaches the one or passes the other: a delivery landing (a live slot, a
-- paste, the login's), the player's own scan, or a listing the auction house showed
-- (AHSeen.lua). The line under goes by the min buyout the item's page shows, a listing to buy;
-- the line over by the value rule. A guildmate's figure and one BootyBayBroker Data carried
-- never fire one, no timer judges but the login's, and a line fires once per crossing: the side
-- it last stood on is kept with it. Nothing here moves money, searches, prints or plays a sound.
--
--   BBB:AlertItemKey(itemId, variant) -> key       "<id>", or "<id>:<variant>" for a WoW
--                                                   Forever price variant (a bonus list id,
--                                                   as BBB:PriceVariantIds answers it); nil
--                                                   for an id or a variant out of bounds
--   BBB:IsStarred(key) -> boolean
--   BBB:SetStarred(key, on) -> ok, why             on = false also clears the key's lines
--   BBB:StarredKeys() -> { key, ... }              this market's, in the order starred
--   BBB:GetAlertLines(key) -> below, above         copper, or nil
--   BBB:SetAlertLines(key, below, above) -> ok, why    nil clears a side; a line stars the key
--   BBB:RegisterAlertsChanged(owner, fn)           fn() with nothing after any change
--   BBB:UnregisterAlertsChanged(owner)
--
-- The store, `db.global.priceAlerts`, made on the first write: `{ v = 1, markets = {
-- [<Realm>-<Faction>] = { "<key>,<below>,<above>,<sides>,<at>", ... } } }`, one string a
-- starred key in the order starred; `sides` one letter a line (u never judged, n not across,
-- c across) and `at` the instant of the newest figure judged. The player's own: never
-- evicted, refused past its caps, and a string it cannot read is kept and skipped.

local _, BBB = ...

-- The kill switch, read at call time.
BBB.PRICE_ALERTS_ENABLED = BBB.PRICE_ALERTS_ENABLED ~= false

-- The store's bounds, file locals so AppData.lua cannot raise them: starred keys a market,
-- and markets.
local MAX_STARRED = 100
local MAX_MARKETS = 20

-- The file's private functions and state, in one table.
local A = { STORE = "priceAlerts", VERSION = 1, ITEM_MAX = 2147483647, VARIANT_MAX = 99999,
    MONEY_MAX = 50000000000, STAMP_MAX = 2 ^ 53, DAY = 86400, scratch = {}, before = {},
    changed = { order = {}, byOwner = {} } }

local shared = {}

function A.callable(value) return type(value) == "function" end

-- A whole number from `lo` to `hi`, else nil; a secret is no value.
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

function A.keyOf(id, variant)
    if variant == nil then return ("%d"):format(id) end
    return ("%d:%d"):format(id, variant)
end

-- A key's item id and variant, or nil for anything AlertItemKey would not have made.
function A.parseKey(key)
    if type(key) ~= "string" then return nil end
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
    variant = BBB.PlainValue(variant)
    if variant == nil or variant == 0 then return A.keyOf(id, nil) end
    variant = A.whole(variant, 1, A.VARIANT_MAX)
    if variant == nil then return nil end
    return A.keyOf(id, variant)
end

-- ── The store ───────────────────────────────────────────────────────────────

-- One starred key: { key, id, variant, below, above, sb, sa, at }.
function A.parse(raw)
    if type(raw) ~= "string" then return nil end
    local key, below, above, sb, sa, at = raw:match("^([%d:]+),(%d*),(%d*),([unc])([unc]),(%d*)$")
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

-- This character's market, `<Realm>-<Faction>` from the known realm, or nil while none is
-- known.
function A.market(self)
    if not A.callable(self.KnownMarketKey) then return nil end
    local ok, key = pcall(self.KnownMarketKey, self)
    if ok and type(key) == "string" and key ~= "" then return key end
    return nil
end

-- The store, read only: nil where none was written or it cannot be read.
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

-- This market's list, read only: market, list (nil where none is held).
function A.list(self)
    local market = A.market(self)
    local store = market and A.store(self)
    local list = store and store.markets[market]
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

-- This market's list to write into, made where `make`; or nil and the refusal's code.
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

-- The entry for `key` in `list`, and its index.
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

-- A stamp a figure may be judged by: a whole second from 1 under 2^53, else nil.
function A.stamp(at)
    return A.whole(at, 1, A.STAMP_MAX - 1)
end

-- Whether a figure was read within the last day: an older one is no news.
function A.recent(figure)
    local now = BBB:ServerNow()
    return type(now) == "number" and now - figure.at <= A.DAY
end

-- One figure of the player's own, `{ copper, at, view, basis }`, where `view` carries what
-- PriceAgeText words its source and age by; nil where it is no figure or cannot be dated.
function A.figure(copper, source, asOf, fromScan, fetched, basis)
    copper = A.whole(copper, 1, A.STAMP_MAX - 1)
    if copper == nil or source == nil or source == "peer" then return nil end
    local at, fetchedAt = A.stamp(asOf), A.stamp(fetched)
    if at == nil and source == "delivered" then at = fetchedAt end
    if at == nil then return nil end
    return { copper = copper, at = at, basis = basis, view = { source = source, asOf = asOf,
        fromScan = fromScan, fetchedAt = fetchedAt } }
end

-- The value rule's figure over the player's own sources, as BootyBayBrokerAPI.GetItemPrice
-- answers it, which the line over goes by: another player's scan is left out wherever it leads,
-- and BootyBayBroker Data's figure is none.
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

-- When the reading that found nobody listing the item was made, or nil where none did. WoW
-- Forever's server keeps back a min buyout for other reasons too, which says nothing, and leaves
-- an unlisted row the stamp of the last scan that carried it: the row's own word counts, dated by
-- the whole delivery. A Retail row's instant is its delivery's.
function A.unlistedSince(self, quote)
    if quote.rowSource ~= "continuous" then return A.stamp(quote.rowAsOf) end
    if quote.notListed ~= true or not A.callable(self.DeliveredObservedAt) then return nil end
    local ok, at = pcall(self.DeliveredObservedAt, self)
    return ok and A.stamp(at) or nil
end

-- The min buyout the item's page shows as the player's own, which the line under goes by. An
-- item nobody lists answers `{ at }`, no copper: nothing to buy, so the line stands uncrossed. A
-- listing far under the usual price is `lone`, and only off the player's own scan: delivered, one
-- that cheap is likely gone. Nor does one read over a day ago say anything.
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

-- What the key's two lines are judged by, off one quote: `under`, `over`, either nil. A variant
-- answers its own figures or none, and nobody lists it where nobody lists any version.
function A.own(self, id, variant)
    local read = self.ItemUnitValue
    if not A.callable(read) then return nil end
    local ok, copper, basis, quote = pcall(read, self, id, A.scratch, variant)
    if not ok or type(quote) ~= "table" then return nil end
    if variant ~= nil and quote.variantExact ~= true then
        return quote.ownBuyout == nil and quote.notListed and A.listing(self, quote) or nil
    end
    return A.listing(self, quote), A.worth(quote, copper, basis)
end

-- The same two off what the auction house showed the player for the key this session: the
-- line over past any bait, the line under at the cheapest listing, a bait included.
function A.seen(self, id, variant)
    local read = self.AHSeenPrice
    if not A.callable(read) then return nil end
    local ok, unit, at, cheapest = pcall(read, self, id, variant)
    if not ok then return nil end
    unit, at = A.whole(unit, 1, A.STAMP_MAX - 1), A.stamp(at)
    if unit == nil or at == nil then return nil end
    cheapest = A.whole(cheapest, 1, A.STAMP_MAX - 1)
    return { copper = cheapest or unit, at = at, basis = "buyout", seen = true, lone = cheapest ~= nil },
        { copper = unit, at = at, basis = "buyout", seen = true }
end

-- The newest of the two readings for each line.
function A.current(self, id, variant)
    local under, over = A.own(self, id, variant)
    local seenUnder, seenOver = A.seen(self, id, variant)
    if seenUnder ~= nil and (under == nil or seenUnder.at > under.at) then under = seenUnder end
    if seenOver ~= nil and (over == nil or seenOver.at > over.at) then over = seenOver end
    return under, over
end

-- ── Judging ─────────────────────────────────────────────────────────────────

-- Where `figure` stands against one line, "c" across it or "n" not: at or below the line
-- under, which nobody's listing is not; past the line over.
function A.side(line, figure, under)
    if under then return figure.copper ~= nil and figure.copper <= line and "c" or "n" end
    return figure.copper > line and "c" or "n"
end

-- Whether a figure is new to the entry.
function A.fresh(entry, figure)
    return figure ~= nil and (entry.at == nil or figure.at > entry.at)
end

-- The entry's sides under the figures new to it and the newest stamp judged; answers the
-- crossings they made onto its lines, the line under first, or nil where nothing moved. That
-- nobody lists the item is no figure: it leaves the newest one judged as it was, so that a listing
-- as old as it, seen again, is still no news. A scan announces its prices before it knows which
-- listing is far under the rest, both under one stamp: its second word on the line over is judged
-- as if the first, a bait's, had not been said (`A.before`: the side the reading found it on).
function A.judge(entry, index, under, over)
    local crossed, at = nil, entry.at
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

-- Whether a key names an item, no version, whose versions' figures differ (a WoW Forever
-- green, Retail's gear and pets): its held figure is the cheapest of any version, a figure
-- of none of them, so nothing judges it and nothing offers to buy at it.
function A.mixed(id, variant)
    if variant ~= nil then return false end
    local rule = BBB.MarketDeals
    if type(rule) ~= "table" or not A.callable(rule.versionsDiffer) then return false end
    local ok, differ = pcall(rule.versionsDiffer, BBB, id)
    return not ok or differ == true
end

-- Whether alerts are judged here now: the two kill switches and the client.
function A.live(self)
    if BBB.PRICE_ALERTS_ENABLED ~= true or BBB.IN_GAME_PRICE_DELIVERY_ENABLED ~= true then
        return false
    end
    if not A.callable(self.GetGameVersion) then return false end
    local ok, version = pcall(self.GetGameVersion, self)
    return ok and (version == "retail" or version == "forever")
end

function A.crossing(entry, index, side, figure)
    return { key = entry.key, itemId = entry.id, variant = entry.variant, side = side,
        line = entry[side], figure = figure.copper, at = figure.at, view = figure.view,
        basis = figure.basis, seen = figure.seen == true, order = index }
end

-- One batch to the toast: the lines crossed downward first, then in the order starred.
function A.fire(batch)
    if #batch == 0 then return end
    table.sort(batch, function(a, b)
        if a.side ~= b.side then return a.side == "below" end
        return a.order < b.order
    end)
    if not shared.shown() then return end
    if A.callable(shared.onFire) then pcall(shared.onFire, batch) end
end

-- Judge one starred key by the two figures `read` answers for it, its crossings onto `batch`. A
-- figure over a day old crosses neither line: WoW Forever's rows never expire, and a login would
-- bring one up. A line set beside such a figure still starts from it (SetAlertLines).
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

-- A price source of the player's own moved, or the login's prices stand: every starred key
-- with a line, judged by its own figures where they are new.
function A.onSources()
    if not A.live(BBB) then return end
    local _, list = A.list(BBB)
    if list == nil then return end
    local batch = {}
    for index = 1, #list do A.meet(list, index, batch, A.own) end
    A.fire(batch)
    if A.callable(shared.moved) then pcall(shared.moved) end
end

-- The auction house showed the player a listing of one item: that key, judged by it.
function A.onSeen(itemId, variant)
    if not A.live(BBB) then return end
    local _, list = A.list(BBB)
    local _, index = A.find(list, BBB:AlertItemKey(itemId, variant))
    if index == nil then return end
    local batch = {}
    A.meet(list, index, batch, A.seen)
    A.fire(batch)
end

-- ── The public calls ────────────────────────────────────────────────────────

function BBB:IsStarred(key)
    local _, list = A.list(self)
    return A.find(list, key) ~= nil
end

function BBB:StarredKeys()
    local out = {}
    local _, list = A.list(self)
    for _, raw in ipairs(list or {}) do
        local entry = A.parse(raw)
        if entry ~= nil then out[#out + 1] = entry.key end
    end
    return out
end

function BBB:GetAlertLines(key)
    local _, list = A.list(self)
    local entry = A.find(list, key)
    if entry == nil then return nil, nil end
    return entry.below, entry.above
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
    -- Clearing a key nothing holds writes nothing, not even an empty store.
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
    -- A line set or moved stands where the newest figures held now put it, and the key's stamp
    -- moves up to theirs, so no older one is judged after. A line under the price already
    -- reached fires at once; a line over fires on the next figure that passes it, never on the
    -- one the player set it beside.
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
    A.notify()
    if reached ~= nil and A.live(self) and not A.mixed(id, variant) then A.fire({ reached }) end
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

function BBB:UnregisterAlertsChanged(owner)
    if owner == nil or A.changed.byOwner[owner] == nil then return false end
    A.changed.byOwner[owner] = nil
    for i, held in ipairs(A.changed.order) do
        if held == owner then
            table.remove(A.changed.order, i)
            break
        end
    end
    return true
end

-- ── The toast's seam ────────────────────────────────────────────────────────
-- Handed to UI/AlertToast.lua at load, which sets `onFire`, `moved` and `hide`; the card names
-- no price reader.

-- Whether a toast may draw: the kill switches, the client and the player's switch.
function shared.shown()
    if not A.live(BBB) then return false end
    return BBB:Preference("alerts") == true
end

-- The words that date a crossing's figure now, or nil.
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

-- Whether the crossing still holds: its line where the player set it, its figure readable.
function shared.holds(crossing)
    return shared.stillPriced(crossing) and shared.stillAlerted(crossing)
end

-- Whether the crossing's figure still reads from its source: a closed window, a kill
-- switch or a forgotten sighting retracts it.
function shared.stillPriced(crossing)
    if type(crossing) ~= "table" or not A.live(BBB) then return false end
    local read = crossing.seen and A.seen or A.own
    local under, over = read(BBB, crossing.itemId, crossing.variant)
    if crossing.side == "below" then return under ~= nil and under.copper ~= nil end
    return over ~= nil
end

-- Whether the crossing's figure is one listing far under the item's usual price, asked as it is
-- drawn: a scan's prices stand a moment before what the usual price is.
function shared.lone(crossing)
    if crossing.side ~= "below" then return false end
    local under = (crossing.seen and A.seen or A.own)(BBB, crossing.itemId, crossing.variant)
    return under ~= nil and under.lone == true and under.copper == crossing.figure
end

-- Whether the key is still starred on this market with the crossed line where it stood: a
-- line taken away or moved takes its crossing with it.
function shared.stillAlerted(crossing)
    if type(crossing) ~= "table" then return false end
    local below, above = BBB:GetAlertLines(crossing.key)
    local line = crossing.side == "below" and below or above
    return line ~= nil and line == crossing.line
end

-- The name the item is drawn by, and whether the client has answered it yet.
function shared.name(crossing, onArrive)
    local UI = BBB.UI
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
-- Forever a variant the Shopping list can name, and never an item whose versions differ.
function shared.canShop(crossing)
    if type(crossing) ~= "table" or crossing.side ~= "below"
        or not A.callable(BBB.ShoppingAddItem) or A.mixed(crossing.itemId, crossing.variant) then
        return false
    end
    return crossing.variant == nil or A.suffix(crossing.variant) ~= nil
end

function A.suffix(variant)
    if not A.callable(BBB.ItemSuffixOfBonus) then return nil end
    local ok, suffix = pcall(BBB.ItemSuffixOfBonus, BBB, variant)
    return ok and A.whole(suffix, 1, 999999) or nil
end

-- The press: one of the item onto a Shopping list at the line the player set, through the
-- one door every list add takes, never onto the Market's deals list. A line already
-- holding the item is left as it is, its max price and quantity the player's, and picked.
-- Buy next checks every purchase live. Answers the line's key and whether it was already
-- held, or nil and the list's own refusal.
function shared.shop(crossing)
    if not shared.canShop(crossing) or not shared.stillAlerted(crossing) then return nil end
    local suffix = crossing.variant ~= nil and A.suffix(crossing.variant) or nil
    local ok, key, held, sentence = pcall(BBB.ShoppingAddItem, BBB, crossing.itemId, 1,
        crossing.line, "manual", suffix, { keep = true, notDeals = true })
    if ok and key ~= nil then return key, held == "held" end
    return nil, nil, ok and sentence or nil
end

-- The name of the list a line went onto, or nil.
function shared.listName(lineKey)
    if not A.callable(BBB.ShoppingLocalLine) then return nil end
    local ok, line = pcall(BBB.ShoppingLocalLine, BBB, lineKey)
    if ok and type(line) == "table" and type(line.listName) == "string" and line.listName ~= "" then
        return line.listName
    end
    return nil
end

--- Whether any starred item is kept, whose alerts a login judges. The client may name its version
--- after this is asked, so the version is left to the judging.
function shared.awaits() return BBB.PRICE_ALERTS_ENABLED == true and A.store(BBB) ~= nil end

--- The prices that came while the character was away, which no source announces: the card's
--- word a few seconds after the world is first entered.
function shared.login() A.onSources() end

do
    local UI = BBB.UI
    if type(UI) == "table" and A.callable(UI.BindAlertToast) then
        UI.BindAlertToast("price", shared)
    end
end

-- ── Wiring ──────────────────────────────────────────────────────────────────

-- A delivery, a paste or a guildmate's scan landed (a guildmate's moves no figure judged
-- here), and the player's own scan was taken up; a withdrawn scan judges nothing.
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

-- The toast's display switch, on until switched off: it only hides. Kept in the profile's
-- own `alerts` section, made on the first write; an unset switch reads on. It stands under its
-- own heading on the Sections tab.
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
            return BBB.LocaleLabel("PREF_ALERTS", "Show a note when a starred item hits its alert")
        end,
        hint = function()
            return BBB.LocaleLabel("PREF_ALERTS_HINT", "Shows a note on screen when an item's price"
                .. " crosses the Alert below or Alert above you set on its Market page. The note"
                .. " makes no sound and writes nothing in chat.")
        end,
    })
end
