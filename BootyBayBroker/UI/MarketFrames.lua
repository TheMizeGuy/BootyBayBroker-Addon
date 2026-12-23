-- UI/MarketFrames.lua — the Market browser's frames: the window's section built, laid out
-- for the room it is given, painted in the state the model reports, and registered with
-- the window. It names no
-- price reader: the model in UI/Market.lua binds every row, and the detail band's figures
-- come from the model's one detail quote, drawn through the kit's money regions with each
-- figure's own source-and-age chip. UI/Market.lua shares its operations on
-- `BBB._marketShared`; this file takes that table off BBB as it loads.

local _, BBB = ...

local UI = BBB.UI

-- Captured as a FUNCTION, resolved as a string at call time.
local label = BBB.LocaleLabel

-- Taken off BBB so no other addon reaches the model through it.
local market = BBB._marketShared
BBB._marketShared = nil
if type(market) ~= "table" or type(UI) ~= "table" then return end

local SECTION_ID = "market"

-- The categories pane: its width's floor and cap (between them, what its widest name
-- measures; never under what the All row and the total's count measure), and the nav rows
-- under which it gives way to the toolbar's Category field.
UI.MARKET_PANE_MIN = 140
UI.MARKET_PANE_MAX = 240
UI.MARKET_PANE_MIN_ROWS = 7
-- The wide sets' declared item floor, before the measured name replaces it; the pane plans
-- its room with it (F.paneShort).
UI.MARKET_ITEM_FLOOR = 150

local F = {}      -- every function of the file (the 200-local ceiling)
local TEXT = {}   -- every string, as a resolver holding its literal key and fallback
local views = {}  -- the window's mount, once built

-- ── Words ───────────────────────────────────────────────────────────────────

TEXT.title = function() return label("UI_NAV_MARKET", "Market") end
TEXT.emptyTitle = function() return label("UI_SECTION_EMPTY_TITLE_MARKET", "No prices yet") end
TEXT.empty = function()
    return label("UI_SECTION_EMPTY_MARKET", "No item has a price at this auction house yet.")
end
TEXT.reading = function() return label("MARKET_READING_TITLE", "Reading prices") end
TEXT.offTitle = function() return label("MARKET_STATE_OFF_TITLE", "No prices to show") end
TEXT.off = function() return label("MARKET_STATE_OFF", "Prices are switched off in the addon.") end
TEXT.identity = function()
    if type(BBB.IdentityNoFiguresText) == "function" then
        local ok, text = pcall(BBB.IdentityNoFiguresText, BBB)
        if ok and type(text) == "string" then return text end
    end
    return label("CRAFT_NO_PRICES_IDENTITY", "No prices load until the game names this character's realm.")
end
TEXT.noPoolTitle = function()
    return label("MARKET_STATE_NO_POOL_TITLE", "No prices for this realm")
end
TEXT.noPool = function()
    return label("MARKET_STATE_NO_POOL",
        "No price source covers this realm, so there is nothing to browse.")
end
TEXT.closedTitle = function() return label("MARKET_STATE_CLOSED_TITLE", "No prices right now") end
TEXT.closedApp = function()
    return label("MARKET_STATE_CLOSED_APP", "Prices arrive from the desktop app.")
end
TEXT.closedAppLive = function()
    return label("MARKET_STATE_CLOSED_APP_NEXT_LIVE",
        "They show here within minutes while it is running.")
end
TEXT.closedAppReload = function()
    return label("MARKET_STATE_CLOSED_APP_NEXT_RELOAD",
        "Type /reload once it has written them.")
end
TEXT.closedAppScanNext = function()
    return label("MARKET_STATE_CLOSED_APP_SCAN_NEXT",
        "They show here as they arrive, or after your next scan.")
end
TEXT.closedAppScanFlush = function()
    return label("MARKET_STATE_CLOSED_APP_SCAN_FLUSH",
        "They arrive after a /reload or logout, or with your next scan.")
end
TEXT.closedAppPress = function()
    return label("MARKET_STATE_CLOSED_APP_NEXT_PRESS",
        "Press Reload once it has written them.")
end
TEXT.closedAppScanPress = function()
    return label("MARKET_STATE_CLOSED_APP_SCAN_PRESS",
        "Reload once it has written them, or scan the auction house.")
end
TEXT.reload = function() return label("UI_STATE_RELOAD", "Reload") end
TEXT.closedScan = function()
    return label("MARKET_STATE_CLOSED_SCAN",
        "Prices here come from your own scan of the auction house.")
end
TEXT.closedScanNext = function()
    return label("MARKET_STATE_CLOSED_SCAN_NEXT",
        "Scan it at an auctioneer.")
end
TEXT.showAll = function() return label("MARKET_SHOW_ALL", "Show all") end
TEXT.noMatchTitle = function()
    if type(UI.ListNoMatchTitle) == "function" then return UI.ListNoMatchTitle() end
    return nil
end
TEXT.categoryAll = function() return label("MARKET_CATEGORY_ALL", "All categories") end
TEXT.stampHead = function()
    return label("MARKET_STAMP_HEAD", "Where these prices come from")
end
TEXT.pick = function()
    return label("MARKET_PICK",
        "Select an item to see its prices and how many you have, or add it to a shopping"
        .. " list.")
end
TEXT.gone = function() return label("MARKET_GONE", "No price for this item right now.") end
TEXT.colBuyout = function() return label("MARKET_COL_BUYOUT", "Min buyout") end
TEXT.colMarket = function() return label("MARKET_COL_MARKET", "Market value") end
TEXT.colAuctions = function() return label("MARKET_COL_AUCTIONS", "Auctions") end
-- The price titles' hovers, where FirstOpen.lua loaded: what the figure under each is.
TEXT.colBuyoutHint = function()
    if BBB.FIRST_OPEN ~= true then return nil end
    return label("MARKET_COL_BUYOUT_HINT",
        "The cheapest buyout listed for one, when the auction house was last read.")
end
TEXT.colMarketHint = function()
    if BBB.FIRST_OPEN ~= true then return nil end
    return label("MARKET_COL_MARKET_HINT",
        "A typical price for one, steadier than any single listing.")
end
TEXT.colPriceHint = function()
    if BBB.FIRST_OPEN ~= true then return nil end
    return label("MARKET_COL_PRICE_HINT",
        "The min buyout for one, or the market value where none is listed.")
end
TEXT.lastSeen = function() return label("MARKET_LABEL_LAST_SEEN", "Last seen") end
-- The line under the band's figures, and its hover over a day it has no figure for.
TEXT.byDay = function() return label("MARKET_LABEL_BY_DAY", "Market value by day") end
TEXT.byDayNone = function() return label("MARKET_BY_DAY_NONE", "No price that day") end
-- The sales and trend rows in the tooltip's own words (BBB:SalesTrendRows), opened on a
-- capital as the band's other labels are; the change row's names the player's span.
TEXT.trendLabels = function()
    if type(BBB.SalesTrendRows) ~= "function" then return nil end
    local ok, sold, _, change = pcall(BBB.SalesTrendRows, BBB)
    if not ok or type(sold) ~= "string" or type(change) ~= "string" then return nil end
    return UI.OpenOnCapital(sold), UI.OpenOnCapital(change)
end
TEXT.sold = function() return (TEXT.trendLabels()) or "" end
TEXT.change = function() return select(2, TEXT.trendLabels()) or "" end
TEXT.have = function() return label("MARKET_LABEL_HAVE", "You have") end
TEXT.percent = function()
    return BBB.FormatLabel("MARKET_LABEL_PERCENT", "%% of market value")
end
TEXT.add = function() return label("MARKET_ADD", "Add to shopping list") end
TEXT.showShopping = function() return label("MARKET_SHOW_SHOPPING", "Show in Shopping") end
TEXT.showAuctioning = function() return label("MARKET_SHOW_AUCTIONING", "Show in Auctioning") end
TEXT.notListed = function()
    return UI.OpenOnCapital(label("TOOLTIP_NOT_IN_NEWEST_SCAN", "not in the newest scan"))
end

function TEXT.count(n)
    return BBB.GroupDigits(tostring(math.floor(n)))
end

-- "4,179 items", or "312 of 4,179 items" under a filter.
function TEXT.meta(rows, shown)
    if shown < rows and rows == 1 then
        return BBB.FormatLabel("MARKET_META_FILTERED_ONE", "%s of %s item", TEXT.count(shown),
            TEXT.count(rows))
    elseif shown < rows then
        return BBB.FormatLabel("MARKET_META_FILTERED", "%s of %s items", TEXT.count(shown),
            TEXT.count(rows))
    end
    if rows == 1 then
        return BBB.FormatLabel("MARKET_META_COUNT_ONE", "%s item", TEXT.count(rows))
    end
    return BBB.FormatLabel("MARKET_META_COUNT", "%s items", TEXT.count(rows))
end

function TEXT.names(pending)
    if pending == 1 then
        return BBB.FormatLabel("MARKET_META_NAMES_ONE", "%s name loading", TEXT.count(pending))
    end
    return BBB.FormatLabel("MARKET_META_NAMES", "%s names loading", TEXT.count(pending))
end

function TEXT.join(a, b)
    return BBB.FormatLabel("UI_SOURCE_AGE", "%s · %s", a, b)
end

-- The stamp hover's source words, each the label of its own line.
TEXT.sourceDelivered = function() return label("MARKET_SOURCE_DELIVERED", "Delivered") end
TEXT.sourcePackaged = function()
    return label("MARKET_SOURCE_PACKAGED", "BootyBayBroker Data")
end
TEXT.sourceScan = function() return label("MARKET_SOURCE_SCAN", "Your scan") end

function TEXT.sourcePeer(name)
    return BBB.FormatLabel("MARKET_SOURCE_PEER", "%s's scan", name)
end

-- A source whose rows each carry their own age: the newest and the oldest.
function TEXT.span(newest, oldest)
    return BBB.FormatLabel("MARKET_STAMP_SPAN", "newest %s, oldest %s", newest, oldest)
end

function TEXT.unpriced(n)
    if n == 1 then
        return BBB.FormatLabel("MARKET_UNPRICED_ONE", "%s item has no price to show.",
            TEXT.count(n))
    end
    return BBB.FormatLabel("MARKET_UNPRICED", "%s items have no price to show.", TEXT.count(n))
end

function TEXT.categorySub(class, sub)
    return BBB.FormatLabel("MARKET_CATEGORY_SUB", "%s: %s", class, sub)
end

-- The picked category holds no priced item, with no search in force.
function TEXT.categoryEmpty(word)
    return BBB.FormatLabel("MARKET_NO_MATCH_CATEGORY_EMPTY",
        "No item in %s has a price at this auction house.", word)
end

-- The row menu's add, naming the list it fills where the player keeps several.
function TEXT.menuAddTo(name)
    return BBB.FormatLabel("MARKET_MENU_ADD_TO", "Add to '%s'", name)
end

function TEXT.noMatch(word)
    if word ~= nil then
        return BBB.FormatLabel("MARKET_NO_MATCH_IN", "No item in %s matches your search.", word)
    end
    return label("MARKET_NO_MATCH", "No item with a price matches your search.")
end

function TEXT.noMatchLoading(pending)
    if pending == 1 then
        return BBB.FormatLabel("MARKET_NO_MATCH_LOADING_ONE",
            "No item name matches yet: %s name is still loading.", TEXT.count(pending))
    end
    return BBB.FormatLabel("MARKET_NO_MATCH_LOADING",
        "No item name matches yet: %s names are still loading.", TEXT.count(pending))
end

TEXT.noMatchLoadingNext = function()
    return label("MARKET_NO_MATCH_LOADING_NEXT", "Matches appear here as the names arrive.")
end

-- "Read 1,024 of 4,385.": the first build's bar, written beside it.
function TEXT.readCount(progress)
    if type(progress) ~= "table" then return nil end
    local done, total = tonumber(progress.done), tonumber(progress.total)
    if done == nil or total == nil or total <= 0 then return nil end
    return BBB.FormatLabel("MARKET_READING_COUNT", "Read %s of %s.",
        TEXT.count(math.max(0, math.min(done, total))), TEXT.count(total))
end

function TEXT.onList(name)
    return BBB.FormatLabel("MARKET_ON_LIST", "On your list: %s", name)
end

-- Before the press: the list an add would fill, where the player keeps more than one.
function TEXT.addsTo(name)
    return BBB.FormatLabel("MARKET_ADDS_TO", "Adds to '%s'", name)
end

function TEXT.onLists(n)
    return BBB.FormatLabel("MARKET_ON_LISTS", "On %d of your lists", n)
end

function TEXT.bags(n)
    return BBB.FormatLabel("AUC_SUB_HAVE", "%d in bags", n)
end

function TEXT.bagsAndBank(bags, bank)
    return BBB.FormatLabel("MARKET_HAVE_BOTH", "%d in bags, %d in the bank", bags, bank)
end

function TEXT.percentOf(n)
    return BBB.FormatLabel("MARKET_PERCENT", "%d%%", n)
end

function TEXT.itemFallback(id)
    return BBB.FormatLabel("UI_DASH_ITEM_FALLBACK", "Item %d", id)
end

-- The filters' words: the client's own where it publishes them (its auction house's own
-- captions), ours where it does not.
function TEXT.client(name)
    local value = rawget(_G, name)
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

TEXT.filterButton = function()
    return TEXT.client("FILTER") or label("MARKET_FILTER_BUTTON", "Filter")
end
TEXT.filtersButton = function()
    return TEXT.client("FILTERS") or label("MARKET_FILTERS", "Filters")
end
TEXT.levelRange = function()
    return TEXT.client("LEVEL_RANGE") or label("MARKET_FILTER_LEVEL_RANGE", "Level Range")
end
TEXT.levelRangeModern = function()
    return TEXT.client("AUCTION_HOUSE_FILTER_DROP_DOWN_LEVEL_RANGE") or TEXT.levelRange()
end
TEXT.rarity = function()
    return TEXT.client("RARITY") or label("MARKET_FILTER_RARITY", "Rarity")
end
TEXT.rarityModern = function()
    return TEXT.client("AUCTION_HOUSE_FILTER_CATEGORY_RARITY") or TEXT.rarity()
end
TEXT.usableItems = function()
    return TEXT.client("USABLE_ITEMS") or label("MARKET_FILTER_USABLE_ITEMS", "Usable Items")
end
TEXT.filterAll = function()
    return TEXT.client("ALL") or label("MARKET_FILTER_ALL", "All")
end
TEXT.filterClear = function() return label("MARKET_FILTER_CLEAR", "Clear filters") end
TEXT.reset = function()
    return TEXT.client("RESET") or label("MARKET_FILTER_RESET", "Reset")
end

-- A modern house's filter by its id, where the resolver gives no word of its own.
TEXT.FILTER_WORDS = {
    uncollected = function()
        return TEXT.client("AUCTION_HOUSE_FILTER_UNCOLLECTED_ONLY")
            or label("MARKET_FILTER_UNCOLLECTED", "Uncollected Only")
    end,
    usable = function()
        return TEXT.client("AUCTION_HOUSE_FILTER_USABLE_ONLY")
            or label("MARKET_FILTER_USABLE", "Usable Only")
    end,
    expansion = function()
        return TEXT.client("AUCTION_HOUSE_FILTER_CURRENTEXPANSION_ONLY")
            or label("MARKET_FILTER_EXPANSION", "Current Expansion Only")
    end,
    upgrades = function()
        return TEXT.client("AUCTION_HOUSE_FILTER_UPGRADES_ONLY")
            or label("MARKET_FILTER_UPGRADES", "Upgrades Only")
    end,
}

-- An item quality's name in the client's words, or nil: a quality the client cannot name
-- is left out, as a category is.
function TEXT.quality(q)
    return TEXT.client("ITEM_QUALITY" .. q .. "_DESC")
end

-- The filters leave nothing: by name where one alone is set, in the category where one is
-- picked.
function TEXT.noMatchFilters(word, one)
    if one ~= nil and word ~= nil then
        return BBB.FormatLabel("MARKET_NO_MATCH_FILTER_IN", "No item in %s matches the filter %s.",
            word, one)
    elseif one ~= nil then
        return BBB.FormatLabel("MARKET_NO_MATCH_FILTER", "No item matches the filter %s.", one)
    elseif word ~= nil then
        return BBB.FormatLabel("MARKET_NO_MATCH_FILTERS_IN", "No item in %s matches these filters.",
            word)
    end
    return label("MARKET_NO_MATCH_FILTERS", "No item matches these filters.")
end

-- While the filters' facts are read: the table's working title and the stamp's hover line.
function TEXT.filterReading(n)
    if n == 1 then
        return BBB.FormatLabel("MARKET_FILTER_READING_ONE", "Checking %s item for you…",
            TEXT.count(n))
    end
    return BBB.FormatLabel("MARKET_FILTER_READING", "Checking %s items for you…", TEXT.count(n))
end

function TEXT.filterPending(n)
    if n == 1 then
        return BBB.FormatLabel("MARKET_FILTER_PENDING_ONE", "%s item still being checked",
            TEXT.count(n))
    end
    return BBB.FormatLabel("MARKET_FILTER_PENDING", "%s items still being checked", TEXT.count(n))
end

-- ── Client and shell reads ──────────────────────────────────────────────────

function F.call(object, method, ...)
    if type(object) ~= "table" then return false end
    local fn = object[method]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, object, ...)
    if not ok then return false end
    if value == nil then return true end
    return value
end

-- One of the addon's own answers, true only for a plain true.
function F.answers(name)
    local fn = BBB[name]
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, BBB)
    return ok and value == true
end

function F.space(token, fallback)
    local t = UI.Theme
    if type(t) ~= "table" or type(t.space) ~= "function" then return fallback end
    local ok, value = pcall(t.space, token)
    if ok and type(value) == "number" then return value end
    return fallback
end

function F.rowHeight()
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, value = pcall(t.row)
        if ok and type(value) == "number" then return value end
    end
    return 20
end

function F.control()
    local t = UI.Theme
    if type(t) == "table" and type(t.control) == "function" then
        local ok, value = pcall(t.control, "md")
        if ok and type(value) == "number" then return value end
    end
    return 22
end

function F.textWidth(region)
    if type(UI.TextWidth) ~= "function" or type(region) ~= "table" then return 0 end
    local ok, width = pcall(UI.TextWidth, region, 0)
    if ok and type(width) == "number" then return width end
    return 0
end

function F.textHeight(region, minimum)
    if type(UI.TextHeight) ~= "function" or type(region) ~= "table" then return minimum end
    local ok, height = pcall(UI.TextHeight, region, minimum)
    if ok and type(height) == "number" then return height end
    return minimum
end

function F.shown(region, shown)
    if type(region) ~= "table" then return end
    if region._mkShown == shown then return end
    region._mkShown = shown
    F.call(region, shown and "Show" or "Hide")
end

-- On screen: the mount and every frame above it.
function F.visible(view)
    local container = view.container
    if type(container) ~= "table" then return false end
    local probe = container.IsVisible
    if type(probe) ~= "function" then probe = container.IsShown end
    if type(probe) ~= "function" then return false end
    local ok, shown = pcall(probe, container)
    return ok and shown and true or false
end

-- How many of this item the player carries: the bags, and the bags and bank together.
function F.itemCounts(id)
    local ns = _G.C_Item
    local count = (type(ns) == "table" and ns.GetItemCount) or _G.GetItemCount
    if type(count) ~= "function" then return 0, 0 end
    local okBags, bags = pcall(count, id)
    local okAll, all = pcall(count, id, true)
    bags = (okBags and type(bags) == "number" and bags == bags and bags > 0) and math.floor(bags)
        or 0
    all = (okAll and type(all) == "number" and all == all and all > bags) and math.floor(all)
        or bags
    return bags, all
end

-- A class's or subclass's name in the client's own words, or nil.
function F.className(classID, subclassID)
    local ns = _G.C_Item
    if subclassID == nil then
        local read = type(ns) == "table" and ns.GetItemClassInfo or nil
        if type(read) ~= "function" then read = _G.GetItemClassInfo end
        if type(read) ~= "function" then return nil end
        local ok, name = pcall(read, classID)
        if ok and type(name) == "string" and name ~= "" then return name end
        return nil
    end
    local read = type(ns) == "table" and ns.GetItemSubClassInfo or nil
    if type(read) ~= "function" then read = _G.GetItemSubClassInfo end
    if type(read) ~= "function" then return nil end
    local ok, name = pcall(read, classID, subclassID)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- ── The stored sort ─────────────────────────────────────────────────────────
--
-- `db.profile.ui.marketSort` and `marketSortDir`, read against the model's closed set of
-- sort keys and the two directions; anything else reads as the shipped order. Written
-- only by the player's own header click (UI.SaveWindowState's lazy creation rule).

F.DEFAULT_SORT = { key = "auctions", dir = "desc" }

function F.sortKeySet()
    local set = {}
    for _, key in ipairs(market.sortKeys or {}) do set[key] = true end
    return set
end

function F.storedSort()
    if type(BBB.ProfileTable) ~= "function" then return F.DEFAULT_SORT end
    local ok, section = pcall(BBB.ProfileTable, BBB, "ui")
    if not ok or type(section) ~= "table" then return F.DEFAULT_SORT end
    local key, dir = section.marketSort, section.marketSortDir
    if type(key) ~= "string" or not F.sortKeySet()[key] then return F.DEFAULT_SORT end
    if dir ~= "asc" and dir ~= "desc" then return F.DEFAULT_SORT end
    return { key = key, dir = dir }
end

function F.saveSort(key, dir)
    if type(key) ~= "string" or not F.sortKeySet()[key] then return false end
    if dir ~= "asc" and dir ~= "desc" then return false end
    local stored = F.storedSort()
    if stored.key == key and stored.dir == dir then return false end
    if type(UI.SaveWindowState) ~= "function" then return false end
    local ok, saved = pcall(UI.SaveWindowState, { marketSort = key, marketSortDir = dir }, true)
    return ok and saved == true
end

-- ── The columns ─────────────────────────────────────────────────────────────

-- Every column the frames measure is measured again once the open sources or the face
-- move: `F.gen` counts those moves, and a mount hands its columns back when it saw an
-- older one.
F.gen = 0

-- The ages at which each kind of source's still phrase is widest: a finite one says one
-- unit, a continuous one two, and a guildmate's scan never outlives its window.
F.SPANS = {
    finite = { 59 * 60, 23 * 3600 },
    continuous = { 23 * 3600 + 59 * 60, 13 * 86400 + 23 * 3600 },
    peer = { 59 * 60, 2 * 3600 },
}
-- A guildmate planned with no name: the longest the peer lane keeps, in the widest letter.
F.PEER_NAME_WIDEST = string.rep("W", 48)

-- The phrases the sources open now can show: `texts` as the Updated column draws them,
-- `chips` as the band's chips do and `rowChips` only the delivered rows' (what dates a
-- market value or an auction count). Where only finite sources are open, every row of
-- one source shares its age, so `least` holds what the rows say now: the column may
-- narrow to that before Market value drops. Read again when the open sources move, and
-- each minute while `least` holds anything.
F.UPD = { texts = {}, chips = {}, rowChips = {}, least = {}, sample = {} }
F.UPD.lists = { F.UPD.texts, F.UPD.chips, F.UPD.rowChips, F.UPD.least }

function F.holds(entry)
    return type(entry) == "table" and (tonumber(entry.rows) or 0) > 0
end

function F.push(into, text)
    if type(text) == "string" and text ~= "" then into[#into + 1] = text end
end

-- One still phrase for a quote-shaped table; `bare` asks for the form the rows draw.
function F.phrase(quote, bare)
    if type(quote) ~= "table" or type(BBB.PriceAgeText) ~= "function" then return nil end
    local ok, text = pcall(BBB.PriceAgeText, BBB, quote, nil, true, bare)
    if ok and type(text) == "string" then return text end
    return nil
end

function F.addSpans(spans, source, fromScan, peerFrom, row, fetched)
    local U = F.UPD
    local sample, now = U.sample, U.now
    for _, age in ipairs(spans) do
        sample.source, sample.fromScan, sample.peerFrom = source, fromScan, peerFrom
        sample.asOf = (not fetched) and now - age or nil
        sample.fetchedAt = now - age
        F.push(U.texts, F.phrase(sample, true))
        local chip = F.phrase(sample)
        F.push(U.chips, chip)
        if row then F.push(U.rowChips, chip) end
    end
end

function F.refreshPhrases()
    local U = F.UPD
    local now = type(BBB.ServerNow) == "function" and BBB:ServerNow() or nil
    local per = nil
    if market.state() == "open" and type(now) == "number" then
        local _, _, _, perSource = market.counts()
        if type(perSource) == "table" then per = perSource end
    end
    -- A model building, released or closed keeps the phrases of the one it replaces: the
    -- widths they decide (the Updated column, the band's held height) describe the
    -- sources about to come back. Before any model stood they are the phrases of the sources
    -- the enumeration found able to lead, the guildmate by the name it gave (by the longest
    -- name the peer lane keeps where it gave none).
    local planned = per == nil
    if planned and U.known and not U.planned then return end
    local d, c, s, p, scanCont, from
    if planned then
        local ahead = type(now) == "number" and market.sourcesAhead
        if type(ahead) == "function" then d, c, s, p, scanCont, from = ahead() end
        d, c, s, p, scanCont = d == true, c == true, s == true, p == true, scanCont == true
        from = p and (type(from) == "string" and from or F.PEER_NAME_WIDEST) or false
    else
        d, c = F.holds(per.delivered), F.holds(per.continuous)
        s, p = F.holds(per.scan), F.holds(per.peer)
        local scanStamp = s and per.scan.stamp or nil
        scanCont = type(scanStamp) == "table" and scanStamp.source == "continuous"
        from = p and type(per.peer.stamp) == "table" and per.peer.stamp.peerFrom or false
    end
    local finite = (d or s or p) and not c and not scanCont
    local minute = finite and not planned and math.floor(now / 60) or false
    if U.known and U.d == d and U.c == c and U.s == s and U.p == p and U.scanCont == scanCont
        and U.from == from and U.minute == minute then
        U.planned = planned
        return
    end
    U.known, U.now, U.planned = true, now, planned
    U.d, U.c, U.s, U.p, U.scanCont, U.from, U.minute = d, c, s, p, scanCont, from, minute
    for _, list in ipairs(U.lists) do
        for k = #list, 1, -1 do list[k] = nil end
    end
    if d then
        F.addSpans(F.SPANS.finite, "delivered", false, nil, true)
        F.addSpans(F.SPANS.finite, "delivered", false, nil, true, true)
    end
    if c then F.addSpans(F.SPANS.continuous, "continuous", false, nil, true) end
    if s then
        F.addSpans(scanCont and F.SPANS.continuous or F.SPANS.finite,
            scanCont and "continuous" or "scan", true)
    end
    if type(from) == "string" then F.addSpans(F.SPANS.peer, "peer", false, from) end
    if finite and not planned then
        for _, name in ipairs(F.FINITE) do
            local entry = per[name]
            if F.holds(entry) then
                F.push(U.least, F.phrase(entry.stamp, true))
                F.push(U.least, F.phrase(entry.oldest, true))
            end
        end
    end
    local least = #U.least > 0 and F.columnWidth(F.UPDATED_LEAST) or nil
    F.UPDATED.minWidth = least
    local sig = table.concat(U.texts, "\n") .. "\0" .. table.concat(U.chips, "\n") .. "\0"
        .. table.concat(U.rowChips, "\n") .. "\0" .. tostring(least)
    if sig ~= U.sig then
        U.sig = sig
        F.gen = F.gen + 1
    end
end

-- The widest of `texts` by `measure`, or nil.
function F.widestOf(texts, measure)
    local best, widest = nil, 0
    for _, text in ipairs(texts) do
        local width = measure(text) or 0
        if width > widest then best, widest = text, width end
    end
    return best
end

-- The widest still phrase the Updated column can show for the sources open now.
function F.widestPhrase(measure)
    return F.widestOf(F.UPD.texts, measure)
end

-- A column's own width as a list measures it (its sample and its caption), alone.
function F.columnWidth(column)
    if type(UI.ListDeclaredWidth) ~= "function" then return nil end
    local ok, total = pcall(UI.ListDeclaredWidth, { column })
    total = ok and tonumber(total) or nil
    if total == nil then return nil end
    return math.ceil(total - (UI.LIST_LEFT_GUTTER or 8) - (UI.LIST_RIGHT_GUTTER or 8)
        - (UI.SCROLLBAR_WIDTH or 12))
end

F.ITEM = { key = "item", titleId = "ITEM", cell = "item", flex = true,
    minWidth = UI.MARKET_ITEM_FLOOR }
F.ITEM_COMPACT = { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 104 }
F.BUYOUT = { key = "buyout", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
    cell = "money", hint = TEXT.colBuyoutHint, required = true }
F.MARKET = { key = "market", titleKey = "MARKET_COL_MARKET", titleFallback = "Market value",
    cell = "money", dropOrder = 1, hint = TEXT.colMarketHint }
F.AUCTIONS = { key = "auctions", titleKey = "MARKET_COL_AUCTIONS", titleFallback = "Auctions",
    cell = "num", sample = "9,999" }
-- Never dropped and never capped: where it is shown it is each row's one attribution, so
-- a room too narrow for it takes the compact rows and their sublines instead. Its
-- `minWidth` is what the rows say now (F.refreshPhrases), never less.
F.UPDATED = { key = "updated", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated",
    cell = "text", lead = true, sample = F.widestPhrase, color = "text.low", required = true }
F.UPDATED_LEAST = { key = "updated", titleKey = "MARKET_COL_UPDATED", titleFallback = "Updated",
    cell = "text", sample = function(measure) return F.widestOf(F.UPD.least, measure) end,
    required = true }
F.PRICE = { key = "price", titleKey = "MARKET_COL_PRICE", titleFallback = "Price",
    cell = "money", hint = TEXT.colPriceHint, required = true }
-- Every row led by a min buyout from one source: the Price column says which figure.
F.PRICE_BUYOUT = { key = "price", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
    cell = "money", hint = TEXT.colBuyoutHint, required = true }
F.AUCTIONS_COMPACT = { key = "auctions", titleKey = "MARKET_COL_AUCTIONS",
    titleFallback = "Auctions", cell = "num", sample = "9,999", dropOrder = 1 }

F.COLUMN_SETS = {
    wide = { F.ITEM, F.BUYOUT, F.MARKET, F.AUCTIONS },
    updated = { F.ITEM, F.BUYOUT, F.MARKET, F.AUCTIONS, F.UPDATED },
    compact = { F.ITEM_COMPACT, F.PRICE, F.AUCTIONS_COMPACT },
    compactOne = { F.ITEM_COMPACT, F.PRICE_BUYOUT, F.AUCTIONS_COMPACT },
}

-- An item name of about eighteen letters in the row face: the item column's floor in every
-- set (the wide sets' never past the declared one), and the band item's room before the
-- presses take its row. Measured per face.
F.NAME_SAMPLE = "Mageweave Bandages"
F.NAME_PROBE = { key = "item", titleId = "ITEM", cell = "item", sample = F.NAME_SAMPLE }
-- The wide sets' item column at the measured name, past the declared floor: the room the
-- coins' spaces never cut (F.holdNames).
F.ITEM_NAMED = { key = "item", titleId = "ITEM", cell = "item", flex = true,
    minWidth = UI.MARKET_ITEM_FLOOR }

function F.refreshFloors()
    if F.floorKnown then return end
    F.floorKnown = true
    local width = F.columnWidth(F.NAME_PROBE)
    if width ~= nil and width > 0 and width ~= F.ITEM_COMPACT.minWidth then
        -- A wider face never costs the wide sets a column or the pane its room.
        F.ITEM.minWidth = math.min(width, UI.MARKET_ITEM_FLOOR)
        F.ITEM_COMPACT.minWidth, F.ITEM_NAMED.minWidth = width, width
        F.gen = F.gen + 1
    end
end

-- The column set a mount of `kind` shows: the compact one in a narrow room, else the
-- wide one, with Updated only where rows lead from more than one source or from the
-- continuous one, whose ages differ per item (else the toolbar's stamp words them all).
-- Where Updated would not fit beside the item, its buyout and its auctions, the compact
-- rows carry the ages on their sublines; where one phrase words every row (`one`), the
-- compact rows carry none and the stamp says it once.
function F.columnSet(kind, updated, fits, one)
    local set
    if kind == "narrow" then
        set = "compact"
    elseif not updated then
        set = "wide"
    else
        set = fits == false and "compact" or "updated"
    end
    if set == "compact" and one then return "compactOne" end
    return set
end

function F.compactSet(set)
    return set == "compact" or set == "compactOne"
end

-- The set's columns without the ones no open source can fill (`values`: a source carries
-- a market value; `counts`: an auction count), so the item takes their room. One table
-- per set and pair.
F.FILLED = {}

function F.filledColumns(set, values, counts)
    local key = set .. (values and "+m" or "-m") .. (counts and "+a" or "-a")
    local columns = F.FILLED[key]
    if columns == nil then
        columns = {}
        for _, column in ipairs(F.COLUMN_SETS[set]) do
            if (values or column ~= F.MARKET)
                and (counts or column.key ~= "auctions") then
                columns[#columns + 1] = column
            end
        end
        F.FILLED[key] = columns
    end
    return columns
end

-- The columns the mount shows now.
function F.columnsOf(view)
    return F.filledColumns(view.set, view.fillMarket ~= false, view.fillAuctions ~= false)
end

function F.hasColumn(view, key)
    for _, column in ipairs(F.columnsOf(view)) do
        if column.key == key then return true end
    end
    return false
end

-- Whether the mount can order by `key`: its column is in the set and the player did not hide it.
function F.sortable(view, key)
    if not F.hasColumn(view, key) then return false end
    local hidden = UI.ListColumnHidden
    return not (type(hidden) == "function" and view.list ~= nil and hidden(view.list, key))
end

-- Whether an open source can fill the Market value and the Auctions columns: the open
-- model's rows say; before one opens, the last answer stands, else a delivery ahead
-- (only a delivered row carries either figure).
function F.fills(view)
    if market.state() == "open" then
        local rows, _, _, perSource = market.counts()
        rows = tonumber(rows) or 0
        if rows <= 0 or type(perSource) ~= "table" then return true, true end
        return F.columnHolds("market", rows, perSource), F.columnHolds("auctions", rows, perSource)
    end
    if view.fillMarket ~= nil then return view.fillMarket, view.fillAuctions end
    local ahead = market.sourcesAhead
    if type(ahead) ~= "function" then return true, true end
    local finite, continuous = ahead()
    if finite == nil then return true, true end
    local delivered = (finite or continuous) and true or false
    return delivered, delivered
end

-- The item column as the pane plans its room: at the declared floor, never the measured one.
F.ITEM_PANE = { key = "item", titleId = "ITEM", cell = "item", flex = true,
    minWidth = UI.MARKET_ITEM_FLOOR }

-- The sets the frames plan with: each wide set whole, and with Market value dropped (as the
-- table lays it, and as the pane plans beside it).
F.PLAN_SETS = {
    wide = F.COLUMN_SETS.wide,
    updated = F.COLUMN_SETS.updated,
    wideShort = { F.ITEM, F.BUYOUT, F.AUCTIONS },
    updatedShort = { F.ITEM, F.BUYOUT, F.AUCTIONS, F.UPDATED },
    paneWide = { F.ITEM_PANE, F.BUYOUT, F.AUCTIONS },
    paneUpdated = { F.ITEM_PANE, F.BUYOUT, F.AUCTIONS, F.UPDATED },
}

-- The set the list is handed for each plan set: Market value is the list's own to drop.
F.PLAN_LIST = { wide = "wide", wideShort = "wide", updated = "updated",
    updatedShort = "updated" }

-- Whether the list holding the plan set `name` draws its money compact at `width`: the
-- list's own rule (UI.ListMoneyTightFor) over the whole set it is handed.
function F.tightAt(view, name, width)
    if type(width) ~= "number" or type(UI.ListMoneyTightFor) ~= "function" then return false end
    local set = F.PLAN_LIST[name] or name
    local held = F.held(view)
    local needs = held.ladder[set]
    if needs == nil then
        needs = false
        if type(UI.ListMoneyNeeds) == "function" then
            local ok, measured = pcall(UI.ListMoneyNeeds, F.PLAN_SETS[set])
            needs = (ok and type(measured) == "table") and measured or false
        end
        held.ladder[set] = needs
    end
    if not needs then return false end
    local ok, tight = pcall(UI.ListMoneyTightFor, needs, width)
    return ok and tight == true
end

-- The plan's measurements, dropped once the open sources or the face move.
function F.held(view)
    local held = view.needs
    if held == nil or held.gen ~= F.gen then
        held = { gen = F.gen, tight = {}, spaced = {}, ladder = {}, named = {} }
        view.needs = held
    end
    return held
end

-- What the plan set `name` needs across in one money form (`tight`: the compact one), or
-- false where nothing measures. Held per form, measured again once the open sources or the
-- face move.
function F.need(view, name, tight)
    local held = F.held(view)
    local form = tight and held.tight or held.spaced
    local need = form[name]
    if need == nil then
        need = false
        if type(UI.ListDeclaredWidth) == "function" then
            local ok, measured = pcall(UI.ListDeclaredWidth, F.PLAN_SETS[name], nil, tight)
            need = (ok and tonumber(measured)) or false
        end
        form[name] = need
    end
    return need
end

-- Whether the plan set `name` fits a list `width` wide, in the form that list draws.
function F.fits(view, name, width)
    local need = F.need(view, name, F.tightAt(view, name, width))
    return need == false or need <= width
end

-- The width under which the plan set `name` no longer fits its list: its need in the
-- compact form where a list that narrow draws it, else in the spaced one.
function F.leastWidth(view, name)
    local need = F.need(view, name, true)
    if not F.tightAt(view, name, need) then need = F.need(view, name, false) end
    return need
end

-- What the wide set needs with Market value dropped: a window narrower takes the compact
-- rows.
function F.wideNeed(view)
    view.wideNeed = F.leastWidth(view, "wideShort")
    return view.wideNeed
end

-- Whether the Updated set fits `width` with Market value dropped: measured in the faces and
-- the money form the cells draw in, again after the open sources or the face moved.
function F.updatedFits(view, width)
    if type(width) ~= "number" then return true end
    view.updatedNeed = F.leastWidth(view, "updatedShort")
    return F.fits(view, "updatedShort", width)
end

F.SOURCES = { "delivered", "continuous", "scan", "peer" }
F.FINITE = { "delivered", "scan", "peer" }

-- Whether the open model's rows lead from more than one source, or from a continuous one;
-- before a model stands, whether the next swap's rows will (F.plansUpdated).
function F.wantsUpdated()
    local state = market.state()
    if state == "building" or state == "idle" then return F.plansUpdated() end
    if state ~= "open" then return false end
    local _, _, _, perSource = market.counts()
    if type(perSource) ~= "table" then return false end
    local sources = 0
    for _, name in ipairs(F.SOURCES) do
        if F.holds(perSource[name]) then sources = sources + 1 end
    end
    return sources > 1 or F.holds(perSource.continuous)
end

-- The open rule, answered from the kinds of source the next swap's rows can lead from, so
-- the pane and the columns stand from the first paint as the swap will leave them. Where
-- no enumeration has answered, the Updated set: should the swap bring the other one, the
-- pane keeps its width or widens, never narrows.
function F.plansUpdated()
    local ahead = market.sourcesAhead
    if type(ahead) ~= "function" then return true end
    local finite, continuous, sweep, peer = ahead()
    if finite == nil then return true end
    if continuous then return true end
    return (finite and 1 or 0) + (sweep and 1 or 0) + (peer and 1 or 0) > 1
end

-- Whether one finite source prices every row, each by its min buyout: one phrase words
-- them all.
function F.wantsOneSource()
    if market.state() ~= "open" then return false end
    local rows, _, _, perSource = market.counts()
    if rows <= 0 or type(perSource) ~= "table" or (tonumber(perSource.marketOnly) or 0) > 0
        or F.holds(perSource.continuous) then
        return false
    end
    local sources = 0
    for _, name in ipairs(F.FINITE) do
        local entry = perSource[name]
        if F.holds(entry) then
            if type(entry.stamp) == "table" and entry.stamp.source == "continuous" then
                return false
            end
            sources = sources + 1
        end
    end
    return sources == 1
end

-- A sort key the column set has no column for, mapped to the nearest one it has.
F.SORT_ACROSS = {
    compact = { buyout = "price", market = "price", updated = "auctions" },
    compactOne = { buyout = "price", market = "price", updated = "auctions" },
    wide = { price = "buyout", updated = "auctions" },
    updated = { price = "buyout" },
}

-- ── Building a mount ────────────────────────────────────────────────────────

-- The working state the model stands on the first build, titled in the Market's words,
-- the count its bar draws written under the title (the model fills `progress`).
-- Over an open model the working state is the filters' facts being read: titled with how
-- many are left.
function F.workingModel()
    local model = { progress = {} }
    model.titleResolver = function()
        if market.state() ~= "open" then return TEXT.reading() end
        local progress = model.progress
        local left = (tonumber(progress.total) or 0) - (tonumber(progress.done) or 0)
        if left <= 0 then left = F.pending(nil) end
        if left <= 0 then left = tonumber((market.counts())) or 0 end
        return TEXT.filterReading(math.max(1, left))
    end
    model.becauseResolver = function() return TEXT.readCount(model.progress) end
    return model
end

-- The list's own empty state: the section's own words, read at paint time, never the
-- shell's model.
function F.emptyModel()
    return { titleResolver = TEXT.emptyTitle, becauseResolver = TEXT.empty }
end

function F.buildToolbar(view, root)
    local title = UI.Label(root, { font = "title", color = "text.hi" })
    F.call(title, "SetWordWrap", false)
    if title then title:SetResolver(TEXT.title) end
    root.title = title
    view.title = title
    local meta = UI.Label(root, { font = "small", color = "text.mid", justify = "RIGHT" })
    F.call(meta, "SetWordWrap", false)
    root.meta = meta
    view.meta = meta
    -- The stamp's hover: a frame over the words, since a font string takes no mouse. It
    -- is written in the row hover's shape (a source and its count, its age under it),
    -- which the kit's one-body tooltip cannot hold.
    local stamp = UI.Frame(root, {})
    if stamp then
        F.call(stamp, "SetAllPoints", meta)
        F.call(stamp, "EnableMouse", true)
        F.call(stamp, "SetScript", "OnEnter", function(self) F.stampEnter(view, self) end)
        F.call(stamp, "SetScript", "OnLeave", F.stampLeave)
    end
    root.stamp = stamp
    view.stamp = stamp
    local search = UI.SearchBox(root, {
        width = UI.SECTION_SEARCH_WIDTH or 220, height = F.control(),
        onChange = function(query) F.onQuery(view, query) end,
        onEnter = function() F.onEnter(view) end,
        -- A shift-clicked item: the box already shows its name; the link finds it by id.
        onLink = function(_, link, name) F.onLink(view, link, name) end,
    })
    root.search = search
    view.search = search
    if search ~= nil and type(search.HookScript) == "function" then
        pcall(search.HookScript, search, "OnArrowPressed", function(_, key)
            if key == "UP" then F.step(view, -1) elseif key == "DOWN" then F.step(view, 1) end
        end)
    end
    local category = UI.Dropdown(root, {
        dynamic = true, items = { { id = "all", text = TEXT.categoryAll } }, selected = "all",
        width = 180, popupWidth = 240, height = F.control(),
        onSelect = function(id) F.pick(view, id) end,
    })
    root.category = category
    view.category = category
end

function F.buildBand(view, root)
    -- A card without its drop: the band stands flush with its pane's foot.
    local band = UI.Panel(root, { material = "band" })
    root.band = band
    view.band = band
    if band == nil then return end
    -- The floor the band shows with nothing picked (F.bandTone), made with it: scenery a
    -- level under the band, so the band's own words stand over it.
    local floor = UI.Frame(band, { material = "track" })
    if floor ~= nil then
        floor._decoration = true
        -- A unit short of the band's foot: the light under its lower edge stays inside.
        F.call(floor, "SetPoint", "TOPLEFT", band, "TOPLEFT", 0, 0)
        F.call(floor, "SetPoint", "BOTTOMRIGHT", band, "BOTTOMRIGHT", 0, 1)
        F.call(floor, "EnableMouse", false)
        local level = F.call(band, "GetFrameLevel")
        if type(level) == "number" and level > 0 then
            F.call(floor, "SetFrameLevel", level - 1)
        end
        F.call(floor, "Hide")
        band.floor = floor
    end
    -- The band's heading: the item named at the heading step beside a detail's large icon
    -- (F.titleRow; the one-row band's icon is as tall as its row).
    band.item = UI.ItemCell(band, { interactive = true, placeholder = TEXT.itemFallback,
        size = "large", font = "head" })
    band.meta = UI.Label(band, { font = "small", color = "text.mid" })
    F.call(band.meta, "SetWordWrap", false)
    band.idle = UI.Label(band, { font = "body", color = "text.mid", wrap = true, maxLines = 2 })
    band.primary = UI.Button(band, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.onPrimary(view) end })
    band.auctioning = UI.Button(band, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.showInAuctioning(view.selectedId) end })
    if band.auctioning then band.auctioning:SetWords(TEXT.showAuctioning) end
    band.presses = { band.primary, band.auctioning }
    -- A source that does not fit after its figure folds under it. The
    -- chips are still: the model's age tick repaints the band (F.onModel), so no chip
    -- keeps a clock of its own.
    local figures = UI.FieldRows(band, { labelMin = 96, foldSource = true, still = true })
    band.figures = figures
    if figures then
        figures:AddRow("buyout", { labelResolver = TEXT.colBuyout, kind = "money", chip = true })
        figures:AddRow("market", { labelResolver = TEXT.colMarket, kind = "money", chip = true,
            figure = "market" })
        figures:AddRow("lastSeen", { labelResolver = TEXT.lastSeen, kind = "money", chip = true,
            figure = "row" })
    end
    local counts = UI.FieldRows(band, { labelMin = 80, foldSource = true, still = true })
    band.counts = counts
    if counts then
        -- Controls, so the stacked band can set every value on the money column's edge
        -- (F.countControls); beside the figures they read from the label's side.
        band.auctionCount = UI.Value(counts, { width = 44, justify = "LEFT" })
        counts:AddRow("auctions", { labelResolver = TEXT.colAuctions, kind = "control",
            control = band.auctionCount, controlWidth = 44, chip = true, figure = "row" })
        -- The sales and change rows, on a client that draws them: dated by the delivered row,
        -- as the auction count is (F.shareAges), and shown only where their figure draws
        -- (F.setTrendRow).
        if F.answers("TooltipTrendOffered") then
            band.soldValue = UI.Label(counts, { font = "body", color = "text.hi" })
            F.call(band.soldValue, "SetWordWrap", false)
            counts:AddRow("sold", { labelResolver = TEXT.sold, kind = "control",
                control = band.soldValue, controlWidth = 1, chip = true, figure = "row" })
            band.changeValue = UI.Label(counts, { font = "body", color = "text.hi" })
            F.call(band.changeValue, "SetWordWrap", false)
            counts:AddRow("change", { labelResolver = TEXT.change, kind = "control",
                control = band.changeValue, controlWidth = 1, chip = true, figure = "row" })
            counts:ShowRow("sold", false)
            counts:ShowRow("change", false)
        end
        band.haveValue = UI.Label(counts, { font = "body", color = "text.hi" })
        F.call(band.haveValue, "SetWordWrap", false)
        counts:AddRow("have", { labelResolver = TEXT.have, kind = "control",
            control = band.haveValue })
    end
    -- The share of the market value: beside the sales and change rows, under the two figures
    -- it compares, so the grids stand within a row of each other (F.gridsFloor), ending on
    -- the money column's edge with its label running on across it (F.alignPercent); else
    -- the counts' last row.
    local shareGrid = F.shareInFigures() and figures or counts
    if shareGrid then
        band.percentValue = UI.Label(shareGrid, { font = "body", color = "text.hi" })
        F.call(band.percentValue, "SetWordWrap", false)
        shareGrid:AddRow("percent", { labelResolver = TEXT.percent, kind = "control",
            control = band.percentValue, labelSpan = shareGrid == figures and 0 or nil })
    end
    view.quote = {}
end

-- A refused add on a line of its own, built the first time a list refuses one: the warn
-- mark before it (glyph and hue), the store's whole sentence, its remedy included, in the
-- high text colour.
function F.ensureRefusal(band)
    if band.refusal == nil then
        band.refusalMark = UI.Badge(band, { width = F.REFUSAL_MARK, state = "warn" })
        F.call(band.refusalMark, "SetState", "warn")
        band.refusal = UI.Label(band, { font = "small", color = "text.hi", wrap = true,
            maxLines = 3 }) or false
        F.shown(band.refusalMark, false)
        F.shown(band.refusal, false)
    end
    return band.refusal or nil
end

function F.build(container, host)
    local view = { container = container, host = host,
        query = "", raw = "", node = nil, nodeKey = false,
        linkId = false, selectedId = nil, goneId = nil, kind = nil, set = nil,
        dirty = true, built = false, geo = {},
        rows = {}, fieldItems = {}, f = F.defaultFilters({}) }
    local root = UI.Frame(container, {})
    if root == nil then return nil end
    view.root = root
    container.root = root
    root._marketView = view
    F.call(root, "SetScript", "OnSizeChanged", F.onRootSize)
    F.call(root, "SetPoint", "TOPLEFT", container, "TOPLEFT", 0, 0)
    F.call(root, "SetPoint", "BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)
    F.buildToolbar(view, root)
    view.fset = F.filterSet()
    F.buildFilterButton(view, root)
    view.empty = F.emptyModel()
    local list = UI.List(root, {
        emptyState = view.empty, selectionMode = "single",
        height = 240, width = 600, follow = false, stateFill = true, columnsId = "market",
        onSelectionChanged = function(announced) F.onSelect(view, announced) end,
        -- A right-click picks its row, then opens the row menu at the pointer.
        onContext = function(id) F.onContext(view, id) end,
    })
    if list == nil then return nil end
    root.list = list
    container.list = list
    view.list = list
    -- The player's own header click is the one write of the stored order, and the order
    -- every later column set is read against. A new order is read from its top, or with
    -- the selected row kept where it stood on screen; an order the layout chooses
    -- (F.applySort, through the list's own SortBy) moves nothing.
    local sortBy = list.SortBy
    view.sortBy = sortBy
    list.SortBy = function(self, key, dir)
        local slot = F.selectedSlot(view)
        local answer = sortBy(self, key, dir)
        if answer then
            view.clicked = true
            view.wantSort = { key = self:SortKey(), dir = self:SortDirection() }
            view.selectedAt = nil
            F.keepSlot(view, slot)
            F.saveSort(view.wantSort.key, view.wantSort.dir)
            -- The name order is where the names still loading are said.
            F.paint(view)
        end
        return answer
    end
    F.buildBand(view, root)
    F.buildViews(view, root)
    view.noMatch = F.noMatchModel(view, false)
    view.noMatchFilters = F.noMatchModel(view, true)
    view.scanModel = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.closedScan,
        nextResolver = TEXT.closedScanNext }
    view.retract = function() F.refresh(view) end
    F.refreshPhrases()
    F.refreshFloors()
    view.gen = F.gen
    local width = F.size(view)
    view.kind = F.kindFor(view, width)
    -- The attach enumerates before the first paint, which plans the set again: a market no
    -- enumeration has planned attaches under the wide set rather than build a column the
    -- plan may drop at once.
    local ahead = market.sourcesAhead
    view.updatedWanted = type(ahead) == "function" and ahead() ~= nil and F.wantsUpdated()
    view.oneWanted = F.wantsOneSource()
    view.set = F.columnSet(view.kind, view.updatedWanted, F.updatedFits(view, width),
        view.oneWanted)
    view.oneSource = view.set == "compactOne"
    view.fillMarket, view.fillAuctions = F.fills(view)
    view.wantSort = F.storedSort()
    local sort = F.sortFor(view, view.wantSort)
    view.p = market.attach(list, F.columnsOf(view), {
        mode = F.compactSet(view.set) and "compact" or "wide",
        working = F.workingModel(), reading = F.workingModel(), sort = sort,
    })
    F.call(list, "SetSubline", view.set == "compact")
    F.watch(view)
    if type(UI.OnThemeChange) == "function" then
        -- A new face or scale measures every held width and height again.
        root.OnThemeChanged = function()
            view.needs, view.bandWidth, view.bandHeld = nil, nil, nil
            view.measured, view.categoryFor, view.captionW = nil, nil, nil
            view.paneWant, view.blockNeed = nil, nil
            F.UPD.known, F.floorKnown = false, false
            F.call(view.chips, "Refresh")
            F.relayout(view)
        end
        UI.OnThemeChange(root)
    end
    views[#views + 1] = view
    view.built = true
    return view
end

-- The wanted order where the mount's columns can show it, else its nearest column, else the
-- shipped order, else the dearest buyout first (no column for the count). A price stands
-- in for a price in the same direction; the shipped key standing in for another measure
-- takes the shipped direction, since the stored one meant the other column's order.
function F.sortOn(view, key, dir)
    local across = F.SORT_ACROSS[view.set]
    if across and across[key] then
        key = across[key]
        if key == F.DEFAULT_SORT.key then dir = F.DEFAULT_SORT.dir end
    end
    if F.sortable(view, key) then return key, dir end
    local fallback = F.DEFAULT_SORT
    if not F.sortable(view, fallback.key) then fallback = F.FALLBACK_SORT end
    return (across and across[fallback.key]) or fallback.key, fallback.dir
end

function F.sortFor(view, sort)
    local key, dir = F.sortOn(view, sort.key, sort.dir)
    return { key = key, dir = dir }
end

-- Where no row carries an auction count (a market priced by the player's own scan
-- alone), the shipped order sorts nothing: the dearest buyout leads instead.
F.FALLBACK_SORT = { key = "buyout", dir = "desc" }

-- Whether some row of the open model has a value in the column `key` orders by. Names
-- arrive and ages stand on every row, so only the figures can be absent throughout.
function F.columnHolds(key, rows, perSource)
    if key == "buyout" then return rows > (tonumber(perSource.marketOnly) or 0) end
    if key == "market" then return (tonumber(perSource.withMarket) or rows) > 0 end
    if key == "auctions" then return (tonumber(perSource.withAuctions) or rows) > 0 end
    return true
end

-- The order the mount shows: the player's header click this session as clicked; else the
-- stored order where its column holds a value; else the shipped order where its column
-- does; else the dearest buyout first.
function F.effectiveSort(view)
    local want = view.wantSort or F.DEFAULT_SORT
    local key, dir = F.sortOn(view, want.key, want.dir)
    if view.clicked or market.state() ~= "open" then return key, dir end
    local rows, _, _, perSource = market.counts(view.p)
    if rows <= 0 or type(perSource) ~= "table" or F.columnHolds(key, rows, perSource) then
        return key, dir
    end
    key, dir = F.sortOn(view, F.DEFAULT_SORT.key, F.DEFAULT_SORT.dir)
    if F.columnHolds(key, rows, perSource) then return key, dir end
    return F.sortOn(view, F.FALLBACK_SORT.key, F.FALLBACK_SORT.dir)
end

-- The list's own sort, never the player's header click: an order the mount chose
-- stores nothing.
function F.applySort(view)
    local list = view.list
    local key, dir = F.effectiveSort(view)
    if F.call(list, "SortKey") ~= key or F.call(list, "SortDirection") ~= dir then
        pcall(view.sortBy or list.SortBy, list, key, dir)
    end
end

-- A show repaints the mount at once (a mount hidden while the data moved is current
-- the moment it is seen); a hide takes the band's figures off the tree. The client
-- carries an ancestor's show down to the container, so the container's own edge is the
-- one hooked.
function F.watch(view)
    local container = view.container
    if type(container.HookScript) == "function" then
        pcall(container.HookScript, container, "OnShow", function() F.onShown(view) end)
        pcall(container.HookScript, container, "OnHide", function() F.releaseHidden(view) end)
    end
end

-- The frame clock, or nil.
function F.frameNow()
    local clock = _G.GetTime
    if type(clock) ~= "function" then return nil end
    local ok, now = pcall(clock)
    if ok and type(now) == "number" then return now end
    return nil
end

-- One refresh a show: the window's arrival edge and the show itself land in one frame.
function F.onShown(view)
    if not F.visible(view) then return end
    F.refreshFilterSet(view)
    local now = F.frameNow()
    if now ~= nil and view.shownAt == now and not view.dirty then return end
    view.shownAt = now
    F.refresh(view)
end

-- Off screen: the band's figures leave the tree (a hidden region keeps its text), and the
-- next show paints the mount afresh.
function F.releaseHidden(view)
    if F.visible(view) then return end
    view.dirty = true
    view.shownAt = nil
    F.closeMenu(view)
    F.closeFilterMenu(view)
    F.clearBand(view)
    -- The first build's count follows the bar only on screen: off it, it is let go, and
    -- the show's refresh writes it again.
    local list = view.list
    if type(list) == "table" and F.call(list, "StateVariant") == "working" then
        F.call(list.stateView and list.stateView.because, "Clear")
    end
end

function F.onRootSize(self, width, height)
    self._mkW, self._mkH = tonumber(width), tonumber(height)
    local view = self._marketView
    if view == nil or not view.built then return end
    if F.visible(view) then
        -- The player's resize may make room for the market value by day (F.paintByDay).
        view.byDayMayBuild = true
        pcall(F.layout, view)
        view.byDayMayBuild = false
    else
        view.dirty = true
    end
end

function F.relayout(view)
    if F.visible(view) then pcall(F.layout, view) else view.dirty = true end
end

-- ── Layout ──────────────────────────────────────────────────────────────────

function F.hasMaterial()
    local material = UI.Material
    return type(material) == "table" and type(material.surface) == "function"
end

-- One of the kit's named surfaces under a frame the kit left bare.
function F.wear(frame, name)
    local ok, surface = pcall(UI.Material.surface, frame, name)
    if ok and type(surface) == "table" then frame.surface = surface end
end

-- The pane's size: what the client said, else what it answers, else the window's
-- default content.
function F.size(view)
    local root = view.root
    local width, height = root._mkW, root._mkH
    if width == nil then
        local w = F.call(root, "GetWidth")
        if type(w) == "number" and w > 0 then width = w end
    end
    if height == nil then
        local h = F.call(root, "GetHeight")
        if type(h) == "number" and h > 0 then height = h end
    end
    if width == nil or height == nil then
        local pad = tonumber(UI.WINDOW_CONTENT_PADDING) or 12
        local dw = (tonumber(UI.WINDOW_DEFAULT_WIDTH) or 880)
            - (tonumber(UI.WINDOW_SIDEBAR_WIDTH) or 168) - 2 * pad
        local dh = (tonumber(UI.WINDOW_DEFAULT_HEIGHT) or 720)
            - (tonumber(UI.WINDOW_TITLE_BAR_HEIGHT) or 28)
            - (tonumber(UI.WINDOW_STATUS_BAR_HEIGHT) or 22) - 2 * pad
        width, height = width or dw, height or dh
    end
    return width, height
end

-- The layout the window takes at its width: wide wherever the wide columns fit, measured.
function F.kindFor(view, width)
    F.wideNeed(view)
    if type(width) == "number" and not F.fits(view, "wideShort", width) then return "narrow" end
    return "wide"
end

-- Pin a frame at one corner of the root with an explicit size, LATCHED: a pass that
-- lands it where it already is moves nothing.
function F.place(frame, root, x, y, width, height)
    if type(frame) ~= "table" then return end
    if frame._mkX ~= x or frame._mkY ~= y or frame._mkRel ~= root or frame._mkMid then
        frame._mkX, frame._mkY, frame._mkRel, frame._mkMid = x, y, root, nil
        F.call(frame, "ClearAllPoints")
        F.call(frame, "SetPoint", "TOPLEFT", root, "TOPLEFT", x, y)
    end
    local sized = false
    if width ~= nil and frame._mkWidth ~= width then
        frame._mkWidth, sized = width, true
        F.call(frame, "SetWidth", width)
    end
    if height ~= nil and frame._mkHeight ~= height then
        frame._mkHeight, sized = height, true
        F.call(frame, "SetHeight", height)
    end
    -- A surface's corners are cut for its frame's size.
    if sized and frame.surface ~= nil then F.call(frame.surface, "Recut") end
end

-- A line of text at the middle of a row, from its left edge, as wide as given. LATCHED.
function F.line(region, root, x, mid, width)
    if type(region) ~= "table" then return end
    if region._mkX ~= x or region._mkY ~= mid or region._mkRel ~= root or not region._mkMid then
        region._mkX, region._mkY, region._mkRel, region._mkMid = x, mid, root, true
        F.call(region, "ClearAllPoints")
        F.call(region, "SetPoint", "LEFT", root, "TOPLEFT", x, mid)
    end
    if region._mkWidth ~= width then
        region._mkWidth = width
        F.call(region, "SetWidth", width)
    end
end

-- The table at one corner, sized through its own SetListSize (nothing queued). LATCHED.
function F.placeList(list, root, x, y, width, height)
    if list._mkX ~= x or list._mkY ~= y then
        list._mkX, list._mkY = x, y
        F.call(list, "ClearAllPoints")
        F.call(list, "SetPoint", "TOPLEFT", root, "TOPLEFT", x, y)
    end
    if list._mkWidth == width and list._mkHeight == height then return end
    list._mkWidth, list._mkHeight = width, height
    F.call(list, "SetListSize", width, height)
end

function F.activeList(view)
    if view.mode == "deals" then return view.dp, view.dealList end
    return view.p, view.list
end

-- The table's header and the row pitch it draws (its density, its subline and the pixel
-- grid move the pitch), else the theme's.
function F.listPitch(view)
    local _, list = F.activeList(view)
    local header = tonumber(list and list._headerHeight) or 22
    local pitch = tonumber(list and list._rowHeight)
    if pitch == nil or pitch <= 0 then
        pitch = F.rowHeight() + (view.set == "compact" and (UI.LIST_SUBLINE_HEIGHT or 14) or 0)
    end
    return header, pitch
end

-- The column set and the subline follow the mount's layout and, for the wide set, the
-- rule for Updated: the same provider handed back with its new columns, so the search,
-- the category and the selection all stay, and the player's wanted order comes back
-- wherever the set has its column. Handed back as well once the open sources or the face
-- moved what a column measures. A rebuild re-reading the rows keeps the set it started
-- under: the counts that decide it describe the model being replaced.
function F.applyColumns(view, width)
    if view.p == nil then return false end
    F.refreshPhrases()
    F.refreshFloors()
    local stale = view.gen ~= F.gen
    if stale then
        view.gen = F.gen
        view.measured = nil
    end
    local wants, one = view.updatedWanted, view.oneWanted
    if not view.rebuilding or wants == nil then
        wants, one = F.wantsUpdated(), F.wantsOneSource()
        view.updatedWanted, view.oneWanted = wants, one
        view.fillMarket, view.fillAuctions = F.fills(view)
    end
    local set = F.columnSet(view.kind, wants, F.updatedFits(view, width or view.laidWidth), one)
    view.oneSource = set == "compactOne"
    local p = view.p
    local columns = F.filledColumns(set, view.fillMarket ~= false, view.fillAuctions ~= false)
    local changed = columns ~= p.columns
    if changed or stale then
        view.set = set
        p.columns = columns
        p.cache = UI.RowCache(p.columns)
        local list = view.list
        F.call(list, "SetSubline", set == "compact")
        pcall(list.SetProvider, list, p)
    end
    F.applySort(view)
    return changed
end

function F.layout(view)
    local root = view.root
    local width, height = F.size(view)
    if width == nil or height == nil or width <= 0 or height <= 0 then return false end
    local kind = F.kindFor(view, width)
    view.kind = kind
    view.layoutWidth = width
    -- The band's ages run down one column where its grids stack: a width that stacks or
    -- unstacks them says them again.
    if view.agesOver ~= nil and view.bandState == "priced"
        and F.gridsStacked(view, width) ~= view.agesOver then
        pcall(F.paintBand, view)
    end
    F.tellSublineRoom(view, width)
    F.applyColumns(view, width)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local ctrl = F.control()
    local open = not view.noSource
    -- The pane where the room holds it (F.paneWidth across, then the height floor); with
    -- it the Category field leaves the toolbar.
    view.pass = (view.pass or 0) + 1
    -- The pane is decided on the room without the market value by day (F.decideByDay).
    local wasByDay = view.byDayFits
    view.byDayFits = false
    local set = open and view.fset or nil
    local legacy = set ~= nil and set.house == "legacy"
    -- Deals span every category and the item page stands alone: neither takes the
    -- categories or the filters. The chip row costs a row only where the field's is absent.
    local plain = view.mode ~= "deals" and view.page == nil
    local chipRow = open and view.chips ~= nil
    local paneW = (open and plain) and F.paneWidth(view, kind, width) or nil
    local inPane, paneNeed = false, nil
    if paneW ~= nil then
        local paneTop = F.titleHeight(view) + md + (chipRow and (sm + ctrl) or 0)
        local listH = F.paneRoom(view, kind, width, height, paneTop)
        local least = UI.MARKET_PANE_MIN_ROWS * F.navRow()
        if listH < least then paneW = nil end
        -- The legacy house's filters stand over the categories where the column still
        -- holds the categories' least rows under them.
        inPane = paneW ~= nil and legacy and listH - F.blockHeight(view) - md >= least
        if paneW ~= nil then paneNeed = inPane and (least + F.blockHeight(view) + md) or least end
    end
    view.paneW = paneW
    local field = open and plain and paneW == nil
    F.shown(view.category, field)
    -- The legacy house's filters stand in the pane, else behind the toolbar's Filters
    -- press; the modern house's behind its Filter press beside the search.
    local button = plain and set ~= nil and not inPane
    view.filterPlace = set ~= nil and (inPane and "pane" or "button") or nil
    F.shown(view.filterButton, button)
    if not button then F.closeFilterMenu(view) end
    local buttonW = button and F.filterButtonWidth(view) or 0
    F.shown(view.title, true)
    local titleH = F.titleHeight(view)
    local mid = -titleH / 2
    local reserve = math.min(math.ceil(F.textWidth(view.title)), UI.SECTION_TITLE_MIN or 120)
    -- The modern press stands right of the search, as the client's Filter button does;
    -- the legacy one beside the Category field where that stands.
    local right = width
    if button and not (legacy and field) then
        right = width - buttonW - sm
        F.place(view.filterButton, root, right + sm, mid + ctrl / 2, buttonW, ctrl)
    end
    local searchW = F.searchWidth(view, right - reserve - md,
        math.min(UI.SECTION_SEARCH_WIDTH or 220, math.floor(width * 0.4)), F.SEARCH_FLOOR)
    F.place(view.search, root, right - searchW, mid + ctrl / 2, searchW, ctrl)
    local metaW = F.fitMeta(view, math.max(1, right - searchW - md - reserve - md))
    F.line(view.meta, root, right - searchW - md - metaW, mid, metaW)
    F.line(view.title, root, 0, mid, math.max(1, right - searchW - md - metaW - md))
    local top = titleH
    if view.chips ~= nil and not chipRow then F.shown(view.chips, false) end
    if field or chipRow then
        top = top + sm
        local x = 0
        if field then
            local fieldButton = (button and legacy) and (buttonW + md) or 0
            local catW = math.min(F.categoryWidth(view, 180), width - fieldButton)
            F.place(view.category, root, 0, -top, catW, ctrl)
            F.fitCaption(view, catW)
            if fieldButton > 0 then F.place(view.filterButton, root, catW + md, -top, buttonW, ctrl) end
            x = catW + md + fieldButton
        end
        if chipRow then F.placeChips(view, x, top, width) end
        top = top + ctrl
    end
    top = top + md
    if view.page ~= nil and view.itemPage then
        F.placePage(view, top, width, height)
        view.laidKind, view.laidWidth = kind, width
        return true
    end
    F.call(view.itemPage, "Close")
    F.decideByDay(view, kind, width, height, top, paneNeed, wasByDay)
    F.placeTable(view, kind, width, height, top, paneW)
    view.laidKind, view.laidWidth = kind, width
    return true
end

function F.titleHeight(view)
    return math.max(UI.SECTION_TITLE_ROW or 24, math.ceil(F.textHeight(view.title, 0)))
end

function F.navRow()
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, value = pcall(t.row, "nav")
        if ok and type(value) == "number" then return value end
    end
    return 24
end

-- The pane's room across `width`: at what its names measure, with every column beside it
-- where they fit, else with Market value dropped (the list's own drop order); else
-- narrower, down to the All row's own need, its names cut, beside the columns Market value
-- leaves; else none. A wider room gives Market value back first; room past what the names
-- measure goes to the table. Only the window's wide layout can hold it.
function F.paneWidth(view, kind, width)
    if kind ~= "wide" then return nil end
    local short = F.paneShort(view)
    if not short then return nil end
    local gap = F.space("md", 8)
    local want = F.paneWant(view)
    if width - gap - want >= short then return want end
    if width - gap - view.paneFloor >= short then return math.floor(width - gap - short) end
    return nil
end

-- The room the pane leaves the table: the set without Market value at the item column's
-- declared floor and in compact coins, whatever the table draws, so the pane enters at one
-- width: a narrower measured name or the spaced coins keep the table its columns and never
-- bring it in sooner, and the spaces never hold it out (the table beside it draws compact
-- where the spaced coins would not hold). False where nothing measures.
function F.paneShort(view)
    return F.need(view, view.updatedWanted and "paneUpdated" or "paneWide", true)
end

-- The room a compact row's subline has (UI.List: from its row's name to the right gutter,
-- the scrollbar's band kept), told to the model when it moves; the model fits the figure's
-- word and its age to it and rebinds the rows it drew for another room.
function F.tellSublineRoom(view, width)
    if type(market.sublineWidth) ~= "function" or view.p == nil then return end
    local list = view.list
    local row = F.call(list, "RowAt", 1)
    local cell = type(row) == "table" and type(row.cells) == "table" and row.cells.item or nil
    local inset = tonumber(F.call(cell, "NameInset"))
        or (F.rowHeight() - 4 + F.space("sm", 4))
    local room = math.floor(width - (UI.LIST_LEFT_GUTTER or 8) - (UI.LIST_RIGHT_GUTTER or 8)
        - (UI.SCROLLBAR_WIDTH or 12) - inset)
    if room == view.sublineRoom then return end
    view.sublineRoom = room
    pcall(market.sublineWidth, view.p, room)
end

-- The search box's width: at most `most`; but where the stamp carries the rows' only age
-- the box yields to it, down to `least`, before the stamp gives its count up. `room` holds
-- the stamp, the gap and the box.
F.SEARCH_FLOOR = 140

function F.searchWidth(view, room, most, least)
    local forms = view.metaForms
    if not view.metaAged or type(forms) ~= "table" or #forms < 2 then return most end
    F.call(view.meta, "SetUntrusted", forms[#forms - 1])
    local need = math.ceil(F.textWidth(view.meta))
    if need <= 0 then return most end
    local fit = math.floor(room - F.space("md", 8) - need)
    return math.max(math.min(least, most), math.min(most, fit))
end

-- The Category field: as wide as the tree's widest caption (a deeper node's "Parent: Node",
-- a category's own name) and the field's own insets (md each side, and the chevron's room
-- on its right), over every node, so a pick never moves it; measured again as the tree's
-- nodes move, capped; `fallback` where nothing measures.
F.CATEGORY_MAX = 240
F.DROPDOWN_MARK = 8

function F.categoryWidth(view, fallback)
    local tree = F.TREE
    F.treeRoots()
    if view.categoryFor ~= tree.version then
        local widest = F.measure(view, TEXT.categoryAll(), "body")
        for _, node in pairs(tree.byKey) do
            if not node.hidden and type(node.name) == "string" then
                local w = F.measure(view, F.nodeWord(node), "body", true)
                if w > widest then widest = w end
            end
        end
        view.categoryFor = tree.version
        view.categoryNeed = widest > 0 and math.min(F.CATEGORY_MAX, math.ceil(widest
            + 2 * F.space("md", 8) + F.space("sm", 4) + F.DROPDOWN_MARK + 2)) or nil
    end
    return view.categoryNeed or fallback
end

-- The field's caption for a chosen subclass: "Class: Sub" where it fits `width`, else the
-- subclass alone, the part that says what is filtered (the list and the no-match sentence
-- keep the pair). The list's own Select and SetItems write the pair: read again then.
function F.fitCaption(view, width)
    local dropdown = view.category
    local sub, pair = view.categorySub, view.categoryWord
    if dropdown == nil or sub == nil or pair == nil then return end
    if view.captionItems == dropdown.items and view.captionW == width then return end
    view.captionItems, view.captionW = dropdown.items, width
    local room = width - (2 * F.space("md", 8) + F.space("sm", 4) + F.DROPDOWN_MARK + 2)
    local words = F.measure(view, pair, "body", true) <= room and pair or sub
    F.call(dropdown, "SetUntrusted", words)
end

-- A hidden label in `font`, for measuring words the mount may show.
F.slot = ""
F.slotText = function() return F.slot end

function F.probe(view, font)
    view.probes = view.probes or {}
    local probe = view.probes[font]
    if probe == nil then
        local host = view.probeHost
        if host == nil then
            host = UI.Frame(view.root, {}) or false
            if host then F.call(host, "Hide") end
            view.probeHost = host
        end
        probe = host and UI.Label(host, { font = font }) or false
        if probe then F.call(probe, "SetWordWrap", false) end
        view.probes[font] = probe
    end
    return probe or nil
end

-- What `text` measures in `font`; `untrusted` words go through the sanitized setter.
function F.measure(view, text, font, untrusted)
    local probe = F.probe(view, font or "body")
    if probe == nil or type(text) ~= "string" or text == "" then return 0 end
    if untrusted then
        F.call(probe, "SetUntrusted", text)
    else
        F.slot = text
        F.call(probe, "SetResolver", F.slotText)
        F.slot = ""
    end
    return F.textWidth(probe)
end

function F.widestWidth(view, texts, font)
    local widest = 0
    for _, text in ipairs(texts) do
        local w = F.measure(view, text, font)
        if w > widest then widest = w end
    end
    return math.ceil(widest)
end

-- The rows the table shows now (its filter applied).
function F.shownRows(view)
    local p = F.activeList(view)
    if p == nil or type(p.count) ~= "function" then return 0 end
    local ok, n = pcall(p.count, p)
    return ok and tonumber(n) or 0
end

-- Whether the table stands the Market's no-match state (a filter set it; it shows once
-- no row is left).
function F.noMatchShown(view)
    local _, list = F.activeList(view)
    if type(list) ~= "table" or type(list.HostState) ~= "function" then return false end
    local ok, _, model = pcall(list.HostState, list)
    return ok and model ~= nil and model == view.noMatch
end

-- The table and the band under it. The table keeps its whole room over the band however
-- few rows it holds, its well showing under the last, so a search or a pick that leaves few
-- rows moves neither the band nor the pane under the pointer. Where the table holds no row
-- to pick and nothing is picked, the
-- band hides and the table's own state takes the room; a search that matched nothing keeps
-- it, blank. The band spans the content under the pane and the table, and spells its
-- money in the form the table does.
function F.placeTable(view, kind, width, height, top, paneW)
    local md = F.space("md", 8)
    local listH, bandH, gap, bandShown = F.tableRoom(view, kind, width, height, top, true)
    listH = math.max(F.rowHeight() + 22, listH)
    local x = paneW ~= nil and (paneW + md) or 0
    F.placeList(view.list, view.root, x, -top, width - x, listH)
    -- Deals stands in the table's own room, the Market's table out of sight under it.
    -- Where the chips stand the page may have put the table away: it stands again here.
    if view.chips ~= nil then
        local deals = view.dealList
        local on = deals ~= nil and view.mode == "deals"
        if on then F.placeList(deals, view.root, x, -top, width - x, listH) end
        F.shown(deals, on)
        F.shown(view.list, not on)
    end
    F.holdNames(view, width - x)
    F.placePane(view, paneW, top, listH)
    F.shown(view.band, bandShown)
    if bandShown then
        local _, list = F.activeList(view)
        local tight
        if type(list) == "table" and type(list.MoneyTight) == "function" then
            tight = list:MoneyTight()
        else
            tight = F.tightAt(view, view.set, width - x)
        end
        F.bandForm(view, tight)
        F.place(view.band, view.root, 0, -(top + listH + gap), width, bandH)
        F.layoutBand(view, width, bandH)
    end
end

-- The table's coins held compact where their spaces would cut the measured name the compact
-- coins leave whole: the shown columns at that name, spaced, past the table's width.
function F.holdNames(view, width)
    local list = view.list
    if type(list) ~= "table" or type(list.HoldMoneyTight) ~= "function" then return end
    local hold = false
    if F.ITEM_NAMED.minWidth > F.ITEM.minWidth and not F.compactSet(view.set) then
        local set, key = {}, tostring(view.set)
        for _, column in ipairs(F.columnsOf(view)) do
            if F.call(list, "ColumnShown", column.key) ~= false then
                set[#set + 1] = column == F.ITEM and F.ITEM_NAMED or column
                key = key .. "+" .. column.key
            end
        end
        local held = F.held(view)
        local need = held.named[key]
        if need == nil then
            local ok, measured = pcall(UI.ListDeclaredWidth, set)
            need = (ok and tonumber(measured)) or false
            held.named[key] = need
        end
        hold = need ~= false and need > width
    end
    F.call(list, "HoldMoneyTight", hold)
end

-- The band's figures in the table's money form.
function F.bandForm(view, tight)
    if view.bandTight == tight then return end
    view.bandTight = tight
    for _, id in ipairs(F.FIGURE_IDS) do
        local row = F.call(view.band.figures, "Row", id)
        if type(row) == "table" then F.call(row.value, "SetTight", tight) end
    end
end

-- The table's height under `top` (whole rows over the band, or the room where the band
-- steps aside), the band's, the gap between them, whether the band shows, the rows the table
-- holds now and the whole rows it lays beside an open band. Measured once a layout pass for
-- one `top` and one state of the market value by day's room; `commit` lets the band take
-- the one-row head where the large one costs a row (a measure for a decision only computes it,
-- and serves a commit where the head it found is the one standing).
function F.tableRoom(view, kind, width, height, top, commit)
    local held = view.room
    local fits = F.byDayRoom(view)
    if held ~= nil and held.pass == view.pass and held.top == top and held.fits == fits
        and (held.settled or not commit) then
        return held.listH, held.bandH, held.gap, held.bandShown, held.rows, held.whole
    end
    local listH, bandH, gap, bandShown, rows, whole, settled =
        F.measureRoom(view, kind, width, height, top, commit)
    if held == nil then
        held = {}
        view.room = held
    end
    held.pass, held.top, held.fits, held.settled = view.pass, top, fits, settled
    held.listH, held.bandH, held.gap, held.bandShown, held.rows = listH, bandH, gap, bandShown,
        rows
    held.whole = whole
    return listH, bandH, gap, bandShown, rows, whole
end

function F.measureRoom(view, kind, width, height, top, commit)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local header, pitch = F.listPitch(view)
    local rows = F.shownRows(view)
    local noMatch = rows == 0 and F.noMatchShown(view)
    view.bandBlank = noMatch
    local bandShown = not view.noSource and view.band ~= nil
        and (rows > 0 or noMatch or view.bandState ~= "idle")
    local room = height - top
    local listH, bandH, gap, whole, settled = room, 0, md, nil, true
    if bandShown then
        bandH = F.bandHeight(view, kind, width)
        if view.geo.pad ~= md then gap = sm end
        -- The large head is decoration: where it costs the table a whole row, the band takes
        -- the one-row head.
        local body = bandH - F.titleRow(view)
        local cut = math.floor((room - gap - body - F.ONE_ROW - header) / pitch + 1e-6)
            > math.floor((room - gap - body - F.largeRow() - header) / pitch + 1e-6)
        if cut ~= (view.headCut == true) then
            if commit then
                view.headCut = cut
                bandH = F.bandHeight(view, kind, width)
            else
                bandH = body + (cut and F.ONE_ROW or F.largeRow())
                settled = false
            end
        end
        whole = math.floor((room - gap - bandH - header) / pitch + 1e-6)
        local fit = math.max(1, whole)
        if F.bandFolded(view) then
            -- Measured whole above, so what the first pick opens is held already; the rows
            -- take the room the sentence leaves, and the band what the whole rows leave.
            local least = F.foldedBand(view, width)
            fit = math.max(1, math.floor((room - gap - least - header) / pitch + 1e-6))
            listH = header + fit * pitch
            bandH = room - gap - listH
        else
            listH = header + fit * pitch
        end
    end
    return listH, bandH, gap, bandShown, rows, whole, settled
end

-- The table's height the pane is decided on: where the band stands folded, the height the
-- first pick leaves it once the band opens, so that pick neither takes the pane nor brings it.
function F.paneRoom(view, kind, width, height, top)
    local listH, _, _, bandShown, _, whole = F.tableRoom(view, kind, width, height, top)
    if bandShown and whole ~= nil and F.bandFolded(view) then
        local header, pitch = F.listPitch(view)
        return header + math.max(1, whole) * pitch
    end
    return listH
end

-- Once a layout pass, at the table's final top, after the category pane was decided on the
-- room without it: the market value by day stands where the table beside the band still lays
-- F.BY_DAY_LEAST_ROWS whole rows and the pane, where it stands, its own least height
-- (`paneNeed`), so the line never costs the pane. Held while the pointer is over the line.
function F.decideByDay(view, kind, width, height, top, paneNeed, was)
    local fits = false
    if view.byDayHeld == true and type(UI.PriceLine) == "function" then
        if was == true and F.byDayHovered(view) then
            fits = true
        else
            view.byDayFits, view.byDayAsk = true, true
            local listH, _, _, _, _, whole = F.tableRoom(view, kind, width, height, top)
            view.byDayAsk = false
            fits = whole ~= nil and whole >= F.BY_DAY_LEAST_ROWS
                and (paneNeed == nil or listH >= paneNeed)
        end
    end
    view.byDayFits = fits
    F.settleByDay(view, was)
end

-- ── The detail band ─────────────────────────────────────────────────────────

-- Where FirstOpen.lua loaded, the band stands folded to its sentence until the mount's
-- first pick, so the list, the thing worth looking at, has the rows the empty band held;
-- once a pick opened it, it keeps its held room for the visit and no later pick moves
-- the list.
function F.bandFolded(view)
    return BBB.FIRST_OPEN == true and view.bandState == "idle" and not view.bandOpened
end

function F.foldedBand(view, width)
    local md = F.space("md", 8)
    local idle = view.band and view.band.idle
    if idle ~= nil then F.call(idle, "SetWidth", math.max(1, width - 2 * md)) end
    return md + math.max(F.ONE_ROW, math.ceil(F.textHeight(idle, F.ONE_ROW))) + md
end

-- The selected row back on screen where the band opening took the rows it stood on.
function F.revealSelected(view)
    local _, list = F.activeList(view)
    F.call(list, "RevealId", view.selectedId)
end

-- The band's height: what its grids measure (placed first, so a folded source is
-- measured), held at the tallest seen at this width so picking another item never moves
-- the list. `view.geo` keeps what the layout reads back: the edge's padding, whether the
-- grids stand one over the other and where they start, and the press rows.
function F.bandHeight(view, kind, width)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local ctrl = F.control()
    local geo = view.geo
    local title = F.titleRow(view)
    local rows, stacked = F.pressPlan(view, width)
    geo.pressRows, geo.pressStacked = rows, stacked
    local pressH = rows > 0 and (rows * ctrl + (rows - 1) * sm) or 0
    -- One over the other, the band's edges and its gap above at sm: the small window.
    local over = F.gridsStacked(view, width)
    local pad = over and sm or md
    geo.pad, geo.stacked = pad, over
    geo.gridTop = pad + title + sm + (rows > 0 and (pressH + sm) or 0)
    F.placeGrids(view, width)
    local priced = view.band ~= nil and view.bandState ~= "idle" and view.bandState ~= "gone"
    local figFold, cntFold = F.foldsPossible(view, width)
    local grids = F.gridsHeight(view, over, figFold, cntFold, false, priced)
    if view.bandWidth ~= width or view.bandKind ~= kind or view.bandOver ~= over then
        view.bandWidth, view.bandKind, view.bandOver, view.bandHeld = width, kind, over, 0
    end
    -- Held without its head row, which the table's room decides (F.measureRoom), and without
    -- the market value by day's row, which stands at its foot where it is decided to.
    view.bandHeld = math.max(view.bandHeld or 0, geo.gridTop - title + grids + pad)
    local byDay = F.byDayRoom(view) and (md + (F.byDayHeight(view, width))) or 0
    return view.bandHeld + byDay + title
end

-- The grids' height for the band's layout (`over`: one over the other): what they can
-- take at most for the sources open now (F.gridsFloor), or what they lay out while the
-- band is priced (`priced`) where that is more.
function F.gridsHeight(view, over, figFold, cntFold, most, priced)
    local floor = F.gridsFloor(over, figFold, cntFold, most)
    local band = view.band
    if not priced or band == nil then return floor end
    local figures = tonumber(F.call(band.figures, "ContentHeight")) or 0
    local counts = tonumber(F.call(band.counts, "ContentHeight")) or 0
    local laid = over and (figures + F.space("sm", 4) + counts) or math.max(figures, counts)
    return math.max(floor, laid)
end

-- The most the grids can take for the sources open now (`most`: for any source, before a
-- model opens). A last-seen buyout stands only where no buyout leads and the share of
-- the market value only beside a buyout, so the two never show together and take one row
-- of the figures between them; a source that
-- folds (`figFold`, `cntFold`) takes a line under its figure, and only the buyout, the
-- market value or the last-seen buyout and the first of the delivered row's counts (one
-- run, F.shareAges) carry one, two figures at most.
function F.gridsFloor(over, figFold, cntFold, most)
    local sm, sub = F.space("sm", 4), F.subRow()
    local seen, auctions, have, share, sold, change = F.gridFill(most)
    local dated = auctions + sold + change
    local tallest = 0
    for lastSeen = 0, seen do
        local shareRow = lastSeen == 1 and 0 or share
        local inFigures = F.shareInFigures() and shareRow or 0
        local figures = F.gridFloor(2 + lastSeen + inFigures) + (figFold and 2 * sub or 0)
        local rows = dated + have + shareRow - inFigures
        local counts = 0
        if rows > 0 then
            counts = F.gridFloor(rows) + ((cntFold and dated > 0) and sub or 0)
        end
        local h = over and (figures + sm + counts) or math.max(figures, counts)
        if h > tallest then tallest = h end
    end
    return tallest
end

-- The rows the grids can fill, each 1 or 0: a last-seen buyout (beside a continuous
-- delivery's rows alone), an auction count (where a source carries one), the player's own
-- count (where the client counts bags), the share of the market value (where a row holds
-- a market value beside its buyout), and the sales and the price change (where a row
-- carries them, on a client that draws them). Before a model opens, every one the sources
-- could bring (`most`), else the two a pick always draws.
function F.gridFill(most)
    local ns = _G.C_Item
    local counter = (type(ns) == "table" and ns.GetItemCount) or _G.GetItemCount
    local have = type(counter) == "function" and 1 or 0
    if market.state() ~= "open" then return most and 1 or 0, 1, have, 1, 0, 0 end
    local rows, _, _, perSource = market.counts()
    if type(perSource) ~= "table" or (tonumber(rows) or 0) <= 0 then
        return 0, 1, have, 1, 0, 0
    end
    rows = tonumber(rows)
    local seen = F.figureRows() == 3 and 1 or 0
    local auctions = F.columnHolds("auctions", rows, perSource) and 1 or 0
    local share = (tonumber(perSource.withMarket) or rows) > (tonumber(perSource.marketOnly) or 0)
        and 1 or 0
    local offered = F.answers("TooltipTrendOffered")
    local sold = (offered and (tonumber(perSource.withSold) or 0) > 0) and 1 or 0
    local change = (offered and (tonumber(perSource.withTrend) or 0) > 0) and 1 or 0
    return seen, auctions, have, share, sold, change
end

-- The figure rows the model can draw: a last-seen buyout only beside a continuous
-- delivery's rows.
function F.figureRows()
    if market.state() ~= "open" then return 2 end
    local _, _, _, perSource = market.counts()
    return (type(perSource) == "table" and F.holds(perSource.continuous)) and 3 or 2
end

-- The sales and change rows' value as wide as a typical figure of each, for the layout
-- decided before a pick.
F.TREND_SAMPLES = { "99.9 (99.9-99.9)", "+99.9%" }

-- Which of the sales and change rows the open model can draw (0 none, 1 the change, 2 the
-- sales, 3 both) and the player's span, the change row's label: asked on every layout, so
-- it builds no string.
function F.trendState()
    local _, _, _, _, sold, change = F.gridFill(false)
    local rows = sold * 2 + change
    if rows == 0 or type(BBB.ProfileTable) ~= "function" then return rows, nil end
    local ok, section = pcall(BBB.ProfileTable, BBB, "tooltip")
    return rows, ok and type(section) == "table" and section.change or nil
end

-- The words the band's layout is decided from, never the item picked, so a pick moves
-- nothing: each press at the widest words it carries, about eighteen letters of an item's
-- name, and the two grids side by side at their widest labels, figures and sources for
-- the sources open now. Measured again once the sources, the face or the sales and change
-- rows the model can draw move.
function F.measures(view)
    local m = view.measured
    local trendRows, trendSpan = F.trendState()
    if m ~= nil and m.trendRows == trendRows and m.trendSpan == trendSpan then return m end
    local soldWord, changeWord
    if trendRows > 0 then soldWord, changeWord = TEXT.trendLabels() end
    local md, sm, lg = F.space("md", 8), F.space("sm", 4), F.space("lg", 12)
    local floor = UI.BUTTON_FIT_FLOOR or 64
    local function press(text)
        return math.max(floor, math.ceil(F.measure(view, text, "body") + 2 * lg))
    end
    local function labels(least, ...)
        local w = 0
        for k = 1, select("#", ...) do
            local text = select(k, ...)
            if type(text) == "string" then w = math.max(w, F.measure(view, text, "body")) end
        end
        return math.min(UI.FIELD_LABEL_MAX or 180, math.max(least, math.ceil(w)))
    end
    m = { trendRows = trendRows, trendSpan = trendSpan }
    m.primary = math.max(press(TEXT.add()), press(TEXT.showShopping()))
    m.auctioning = press(TEXT.showAuctioning())
    local inset = tonumber(F.call(view.band and view.band.item, "NameInset")) or F.ONE_ROW
    m.name = math.ceil(inset + F.measure(view, F.NAME_SAMPLE, "head") + 2)
    local chip = F.widestWidth(view, F.UPD.chips, "small")
    local rowChip = F.widestWidth(view, F.UPD.rowChips, "small")
    local figLabel = labels(96, TEXT.colBuyout(), TEXT.colMarket(), TEXT.lastSeen())
    local cntLabel
    if F.shareInFigures() then
        -- The share's label runs on across the money column to its widest figure, so it
        -- widens the label column only past that.
        m.percentSpan = math.ceil(F.measure(view, TEXT.percentOf(F.PERCENT_CAP - 1), "body"))
        figLabel = math.max(figLabel, labels(0, TEXT.percent())
            - (md + F.moneyWidth(true) - m.percentSpan - sm))
        cntLabel = labels(80, TEXT.colAuctions(), TEXT.have(), soldWord, changeWord)
    else
        cntLabel = labels(80, TEXT.colAuctions(), TEXT.have(), TEXT.percent(), soldWord,
            changeWord)
    end
    -- In the compact coins: spaced ones take their few units from the gap between the grids
    -- (F.placeGrids), never stack them.
    local figures = figLabel + md + F.moneyWidth(true) + (chip > 0 and (sm + chip) or 0) + md
    local counted = F.AUCTION_COUNT_WIDTH + (rowChip > 0 and (sm + rowChip) or 0)
    m.trendW = 0
    if soldWord ~= nil then
        m.trendW = F.widestWidth(view, F.TREND_SAMPLES, "body")
        counted = math.max(counted, m.trendW)
    end
    local counts = cntLabel + md + counted + md
    m.sideBySide = figures + 2 * md + counts
    view.measured = m
    -- Each grid's label column at its widest label, shown or not: a pick moves no value.
    local band = view.band
    F.call(band and band.figures, "SetLabelMin", figLabel)
    F.call(band and band.counts, "SetLabelMin", cntLabel)
    return m
end

-- Whether the grids stand one over the other: where the two side by side, at their
-- widest, would not fit across the band.
function F.gridsStacked(view, width)
    return F.measures(view).sideBySide > width - 2 * F.space("md", 8)
end

-- Where the presses go: on the item row while the item keeps its eighteen letters beside
-- both, else on rows of their own under it, one over the other where the two do not fit
-- across. Answers the rows they take off the item row, and whether they stand one over
-- the other.
function F.pressPlan(view, width)
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local inner = width - 2 * md
    local m = F.measures(view)
    local both = m.primary
    if F.canGo("auctioning") then both = both + sm + m.auctioning end
    local stacked = both > inner
    local rows = stacked and 2 or 1
    if m.name + md + both <= inner then return 0, false end
    return rows, stacked
end

-- The band's title row: the large icon beside the item's name, or a row's height where
-- the large one would cost the table a row. The item cell takes the icon for it, and what
-- was measured beside the old one is measured again.
function F.titleRow(view)
    local row = view.headCut and F.ONE_ROW or F.largeRow()
    local item = view.band and view.band.item
    if item ~= nil and item._mkIcon ~= row then
        item._mkIcon = row
        F.call(item, "SetIconSize", row)
        view.measured = nil
    end
    return row
end

F.ONE_ROW = 24

function F.largeRow()
    return tonumber(UI.ITEM_CELL_LARGE) or 32
end

-- `rows` grid rows and the gaps between them.
function F.gridFloor(rows)
    return rows * F.rowHeight() + (rows - 1) * F.space("xs", 2)
end

-- What a grid needs across: its label column, then its widest row (a figure and its
-- source, or a value in words).
function F.gridNeed(grid, taken)
    if type(grid) ~= "table" or type(grid.Row) ~= "function" then return 0 end
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local widest = 0
    for id, before in pairs(taken) do
        local row = grid:Row(id)
        if type(row) == "table" and row.shown then
            local w = 0
            if row.chip ~= nil then
                w = before + sm + F.textWidth(row.chip) + md
            elseif row.value ~= nil or row.control ~= nil then
                w = F.textWidth(row.value or row.control)
            end
            if w > widest then widest = w end
        end
    end
    return math.ceil((tonumber(F.call(grid, "LabelWidth")) or 0) + md + widest)
end

F.AUCTION_COUNT_WIDTH = 44

-- What stands before each grid row's source, by row (F.gridNeed): the figures' money
-- column, refilled at each read; the counts' own, the sales and change values at what they
-- say.
F.FIG_TAKEN = { buyout = 0, market = 0, lastSeen = 0, percent = 0 }
F.CNT_TAKEN = { auctions = F.AUCTION_COUNT_WIDTH, sold = 0, change = 0, have = 0, percent = 0 }
F.FIGURE_IDS = { "buyout", "market", "lastSeen" }
-- Each grid's figures in the order they stand, each with what dates it (F.shareAges).
F.AGE_RUNS = {
    { grid = "figures", ids = { "buyout", "market", "lastSeen" },
        basis = { buyout = false, market = "market", lastSeen = "row" } },
    { grid = "counts", ids = { "auctions", "sold", "change" },
        basis = { auctions = "row", sold = "row", change = "row" } },
}

-- The money column's width, spaced or (`tight`) compact.
function F.moneyWidth(tight)
    local ok, money = pcall(UI.MoneyColumnWidth, tight == true)
    return ok and tonumber(money) or UI.MONEY_COLUMN_FLOOR or 96
end

-- The compact line a source folds onto under its figure (UI.FieldRows).
function F.subRow()
    local t = UI.Theme
    if type(t) == "table" and type(t.row) == "function" then
        local ok, value = pcall(t.row, "compact")
        if ok and type(value) == "number" then return value end
    end
    return 16
end

-- The stacked band's label columns and the counts' control width. The counts end on the
-- money column's edge. Each grid keeps its own label column, so the figures' sources
-- have the room the figure labels leave; the two share one column only where the
-- counts' wider labels would leave their values narrower than the auction count.
-- Answers the figures' label width, the counts', the control width, and the shared
-- column (nil where each grid keeps its own).
function F.stackedColumns(view)
    local band = view.band
    local figLabel = tonumber(F.call(band and band.figures, "LabelWidth")) or 0
    local cntLabel = tonumber(F.call(band and band.counts, "LabelWidth")) or 0
    local money = F.moneyWidth()
    local controlW = figLabel + money - cntLabel
    if controlW < F.AUCTION_COUNT_WIDTH then
        local column = math.max(figLabel, cntLabel)
        return column, column, money, column
    end
    return figLabel, cntLabel, controlW, nil
end

-- The compact lines the band's sources can fold onto (UI.FieldRows: a source that does
-- not fit beside its figure takes a line under it), told from the widest phrase the open
-- sources can show and the room the grids lay out with (`view.geo` after a layout, else
-- the stacked band at `width`), so a height held for a visit has that room before any
-- row is priced and a pick grows nothing. Answers whether the figures' sources can fold
-- and whether the auction count's can (F.gridsFloor counts the lines).
function F.foldsPossible(view, width)
    local U = F.UPD
    if #U.chips == 0 then return false, false end
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local geo = view.geo
    local figW, cntW = geo.figW, geo.cntW
    local figLabel, cntLabel, controlW = geo.figLabel, geo.cntLabel, geo.controlW
    if figW == nil or cntW == nil or figLabel == nil or cntLabel == nil or controlW == nil then
        figW = width - 2 * md
        cntW = figW
        figLabel, cntLabel, controlW = F.stackedColumns(view)
    end
    local money = F.moneyWidth()
    local figs = F.widestWidth(view, U.chips, "small") > figW - (figLabel + md) - money - sm - 0.5
    -- Where a row carries a sales or change figure and no auction count, that figure heads
    -- the delivered row's run and its source follows its value.
    local _, _, _, perSource = market.counts()
    if type(perSource) == "table" and (tonumber(perSource.trendAlone) or 0) > 0 then
        controlW = math.max(controlW, F.measures(view).trendW)
    end
    local cnts = F.widestWidth(view, U.rowChips, "small")
        > cntW - (cntLabel + md) - controlW - sm - 0.5
    return figs, cnts
end

-- The band's grids at `view.geo`: side by side, each as wide as it needs where the row
-- has room for both (else the default split, and a source folds); or one over the other
-- (F.stackedColumns), every count then on the money column's edge. What each grid lays
-- out with (its width, its label column, the counts' control width) is left at `geo`
-- for F.foldsPossible.
function F.placeGrids(view, width)
    local band = view.band
    if band == nil then return end
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local inner = width - 2 * md
    local geo = view.geo
    local gridTop = geo.gridTop or (md + F.titleRow(view) + sm)
    local stacked = geo.stacked ~= false
    if not stacked then
        F.countControls(view, false)
        F.call(band.figures, "SetLabelWidth", nil)
        F.call(band.counts, "SetLabelWidth", nil)
        local gap = 2 * md
        local money = F.moneyWidth()
        local figTaken = F.FIG_TAKEN
        figTaken.buyout, figTaken.market, figTaken.lastSeen = money, money, money
        F.CNT_TAKEN.sold = F.trendWidth(band.soldValue)
        F.CNT_TAKEN.change = F.trendWidth(band.changeValue)
        local fNeed = F.gridNeed(band.figures, figTaken)
        local cNeed = F.gridNeed(band.counts, F.CNT_TAKEN)
        -- The spaced coins' few units come out of the gap, down to md.
        local spare = math.floor(inner - fNeed - cNeed)
        if spare < gap and spare >= md then gap = spare end
        local figW = math.floor((inner - gap) / 2) + 40
        if fNeed + gap + cNeed <= inner then
            figW = math.max(fNeed, math.min(figW, inner - gap - cNeed))
        end
        F.place(band.figures, band, md, -gridTop, figW, nil)
        F.place(band.counts, band, md + figW + gap, -gridTop, inner - figW - gap, nil)
        F.call(band.figures, "Layout")
        F.alignPercent(view)
        F.call(band.counts, "Layout")
        geo.figW, geo.cntW, geo.controlW = figW, inner - figW - gap, F.AUCTION_COUNT_WIDTH
        geo.figLabel = tonumber(F.call(band.figures, "LabelWidth")) or 0
        geo.cntLabel = tonumber(F.call(band.counts, "LabelWidth")) or 0
        return
    end
    local figLabel, cntLabel, controlW, shared = F.stackedColumns(view)
    F.countControls(view, true, controlW)
    F.call(band.figures, "SetLabelWidth", shared)
    F.call(band.counts, "SetLabelWidth", shared)
    geo.figW, geo.cntW, geo.controlW = inner, inner, controlW
    geo.figLabel, geo.cntLabel = figLabel, cntLabel
    F.place(band.figures, band, md, -gridTop, inner, nil)
    F.call(band.figures, "Layout")
    F.alignPercent(view)
    local figH = tonumber(F.call(band.figures, "ContentHeight")) or F.gridFloor(3)
    F.place(band.counts, band, md, -(gridTop + figH + sm), inner, nil)
    F.call(band.counts, "Layout")
end

-- The count rows' controls: beside the figures each reads from the label's side (the
-- auction count as wide as "9,999" before its age); under them each ends on the money
-- column's edge as the figures do, a phrase wider than the column running on past it.
-- The counts' controls: beside the figures at their own widths, reading from the label's
-- side; one over the other `width` wide (F.stackedColumns), reading from the money
-- column's edge.
function F.countControls(view, stacked, width)
    local band = view.band
    local money = width or F.moneyWidth()
    F.setControl(band.counts, "auctions", band.auctionCount,
        stacked and money or F.AUCTION_COUNT_WIDTH, stacked)
    -- A source follows the sales and change values, so each is as wide as it says.
    for id, region in pairs({ sold = band.soldValue, change = band.changeValue }) do
        local w = F.trendWidth(region)
        F.setControl(band.counts, id, region, stacked and math.max(money, w) or w, stacked)
    end
    F.setControl(band.counts, "percent", band.percentValue, stacked and money or nil, stacked)
    F.setControl(band.counts, "have", band.haveValue,
        stacked and math.max(money, math.ceil(F.textWidth(band.haveValue))) or nil, stacked)
end

-- Whether the share of the market value stands in the figures grid: on a client that draws
-- the sales and change rows, which fill the counts' side.
function F.shareInFigures()
    return F.answers("TooltipTrendOffered") == true
end

-- The share of the market value ends on the figures' money column, in the form the grid
-- drew at its last layout, its label running on to its widest figure; laid out again only
-- where that moved it.
function F.alignPercent(view)
    local band = view.band
    local row = F.call(band.figures, "Row", "percent")
    if type(row) ~= "table" then return end
    local width = F.moneyWidth(F.call(band.figures, "IsTight") == true)
    local span = F.measures(view).percentSpan
    if row.controlWidth == width and row.labelSpan == span then return end
    row.labelSpan = span
    F.setControl(band.figures, "percent", band.percentValue, width, true)
    F.call(band.figures, "Layout")
end

function F.setControl(grid, id, region, width, right)
    local row = F.call(grid, "Row", id)
    if type(row) ~= "table" or region == nil then return end
    -- The grid reads a control row's width at each of its layouts.
    row.controlWidth = width
    local justify = right and "RIGHT" or "LEFT"
    if region._mkJustify ~= justify then
        region._mkJustify = justify
        F.call(region, "SetJustifyH", justify)
    end
end

-- What a sales or change value says, at least a unit so its control row keeps a width.
function F.trendWidth(region)
    return math.max(1, math.ceil(F.textWidth(region)))
end

-- A count row's value, or none.
function F.setCount(region, text)
    if region == nil then return end
    if text == nil then
        F.call(region, "Clear")
    else
        F.call(region, "SetResolver", function() return text end)
    end
end

-- The band's surface: a card under a picked item; with nothing picked, a sunk floor
-- (the kit's track), so the room held for a pick reads as floor, not as an empty panel.
-- Both are made with the band; one shows.
function F.bandTone(view)
    local band = view.band
    local surface, floor = band and band.surface, band and band.floor
    if type(surface) ~= "table" or type(surface.SetShown) ~= "function" or floor == nil then
        return
    end
    local tone = view.bandState == "idle" and "track" or "band"
    if view.bandTone == tone then return end
    view.bandTone = tone
    surface:SetShown(tone == "band")
    F.call(floor, tone == "track" and "Show" or "Hide")
end

function F.layoutBand(view, width, height)
    local band = view.band
    local md, sm = F.space("md", 8), F.space("sm", 4)
    local ctrl = F.control()
    local geo = view.geo
    local idle = view.bandState == "idle"
    local gone = view.bandState == "gone"
    F.bandTone(view)
    local title = F.titleRow(view)
    local pad = geo.pad or md
    local inner = width - 2 * md
    local rows = geo.pressRows or 0
    local itemX = md
    local itemMid = -(pad + title / 2)
    local right = width - md
    local x, line = right, 0
    for _, press in ipairs(band.presses) do
        if press ~= nil and press._mkShown then
            local w = math.min(inner, tonumber(F.call(press, "FitWidth")) or 120)
            if rows == 0 then
                x = x - w
                F.place(press, band, x, itemMid + ctrl / 2, w, ctrl)
                x = x - sm
            else
                line = geo.pressStacked and line + 1 or 1
                local px = right - w
                if not geo.pressStacked then
                    x = x - w
                    px = x
                    x = x - sm
                end
                F.place(press, band, px, -(pad + title + sm + (line - 1) * (ctrl + sm)), w, ctrl)
            end
        end
    end
    local itemRight = rows == 0 and (x - md) or (width - md)
    -- The item cell as wide as its name, then its meta after it, cut where the presses
    -- start.
    local inset = tonumber(F.call(band.item, "NameInset")) or title
    local named = math.ceil(inset + F.textWidth(band.item.text) + 2)
    local cellW = math.max(48, math.min(named, itemRight - itemX))
    F.place(band.item, band, itemX, itemMid + title / 2, cellW, title)
    local metaX = itemX + cellW + md
    F.line(band.meta, band, metaX, itemMid, math.max(1, itemRight - metaX))
    local gridTop = geo.gridTop or (md + title + sm)
    local refused = view.refused == true
    F.shown(band.figures, not idle and not gone and not refused)
    F.shown(band.counts, not idle and not gone and not refused)
    -- The idle sentence where the figures would be, blank while a search matches nothing.
    if idle then
        -- The ask for a pick stands in the middle of the bare card.
        F.line(band.idle, band, md, -height / 2, inner)
    else
        F.place(band.idle, band, md, -gridTop, inner, nil)
    end
    if band.idle._mkCentred ~= idle then
        band.idle._mkCentred = idle
        F.call(band.idle, "SetJustifyH", idle and "CENTER" or "LEFT")
    end
    F.shown(band.idle, (idle and not view.bandBlank) or gone)
    F.shown(band.item, not idle)
    F.shown(band.meta, not idle)
    F.placeRefusal(view, gridTop, inner)
    F.placeByDay(view, width, height)
end

F.REFUSAL_MARK = 16

-- The refused add's line: under the item row where the figures stand, three lines at most,
-- the mark on the first.
function F.placeRefusal(view, gridTop, inner)
    local band = view.band
    local shown = view.refused == true
    F.shown(band.refusalMark, shown)
    F.shown(band.refusal, shown)
    if not shown or not band.refusal then return end
    local md, xs = F.space("md", 8), F.space("xs", 2)
    -- The mark centres its glyph in its box: the words' first line is set on its middle.
    local textX = md + F.REFUSAL_MARK + xs
    F.place(band.refusalMark, band, md, -gridTop, F.REFUSAL_MARK, nil)
    F.place(band.refusal, band, textX, -gridTop - xs, math.max(1, md + inner - textX), nil)
end

-- Every figure and chip off the band (a hidden region keeps its text).
function F.clearBand(view)
    local band = view.band
    if band == nil then return end
    local figures, counts = band.figures, band.counts
    for _, id in ipairs(F.FIGURE_IDS) do
        F.call(figures, "SetMoney", id, nil)
        F.call(figures, "SetQuote", id, nil)
    end
    F.call(band.auctionCount, "BindCount", nil)
    F.call(counts, "SetQuote", "auctions", nil)
    F.setTrendRow(band, "sold", band.soldValue, nil, nil)
    F.setTrendRow(band, "change", band.changeValue, nil, nil)
    F.setCount(band.haveValue, nil)
    F.setCount(band.percentValue, nil)
    F.clearByDay(view)
end

-- The player's own lists, read again only when one changed: item id -> the lists naming it
-- (how many, every one's name, and the first one's name, id and line key), and how many
-- lists there are.
function F.listsHolding(id)
    local generation = F.ask("ShoppingLocalGeneration")
    if F.listMemo == nil or F.listGeneration ~= generation then
        local memo = {}
        local lists = F.ask("ShoppingLocalLists")
        F.listCount = type(lists) == "table" and #lists or 0
        if type(lists) == "table" then
            for _, list in ipairs(lists) do
                for _, line in ipairs(type(list.lines) == "table" and list.lines or {}) do
                    local itemId = tonumber(line.itemId)
                    if itemId ~= nil then
                        local entry = memo[itemId]
                        if entry == nil then
                            entry = { count = 0, name = list.name, listId = list.id,
                                key = line.key, names = {} }
                            memo[itemId] = entry
                        end
                        if entry.last ~= list.id then
                            entry.count = entry.count + 1
                            entry.last = list.id
                        end
                        if type(list.name) == "string" then entry.names[list.name] = true end
                    end
                end
            end
        end
        F.listMemo, F.listGeneration = memo, generation
    end
    return F.listMemo[id]
end

function F.ask(name, ...)
    local fn = BBB[name]
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, BBB, ...)
    if not ok then return nil end
    return value
end


-- The band for the selected item, quoted again on every repaint into its own table: a
-- figure that left with an update leaves the band with it.
function F.paintBand(view)
    local band = view.band
    if band == nil then return end
    local id = view.selectedId or view.goneId
    local figures, counts = band.figures, band.counts
    if id == nil or view.noSource then
        view.refused = false
        F.call(band.refusal, "Clear")
        F.clearBand(view)
        F.call(band.item, "SetItem", nil)
        F.call(band.meta, "Clear")
        F.call(band.idle, "SetResolver", TEXT.pick)
        F.shown(band.primary, false)
        F.shown(band.auctioning, false)
        view.bandState = "idle"
        return
    end
    view.bandOpened = true
    local q = market.detailQuote(id, view.quote)
    local priced = q ~= nil and (q.buyout ~= nil or q.market ~= nil)
    local refusal = view.refusal
    view.refused = priced and refusal ~= nil and refusal.id == id
    if view.refused then
        F.call(F.ensureRefusal(band), "SetUntrusted", refusal.text)
    else
        F.call(band.refusal, "Clear")
    end
    if not priced then
        F.clearBand(view)
        view.bandState = "gone"
        F.call(band.idle, "SetResolver", TEXT.gone)
    elseif view.refused then
        -- A refused add stands where the figures would. No figure is written where none
        -- is drawn.
        F.clearBand(view)
        view.bandState = "priced"
    else
        view.bandState = "priced"
        F.call(figures, "SetMoney", "buyout", q.buyout)
        F.call(figures, "SetQuote", "buyout", q.buyout ~= nil and q or nil)
        F.call(figures, "SetMoney", "market", q.market)
        F.call(figures, "SetQuote", "market", q.market ~= nil and q or nil, "market")
        F.call(figures, "SetMoney", "lastSeen", q.lastSeen)
        F.call(figures, "SetQuote", "lastSeen", q.lastSeen ~= nil and q or nil, "row")
        F.call(figures, "ShowRow", "lastSeen", q.lastSeen ~= nil)
        F.call(band.auctionCount, "BindCount", q.auctions)
        F.call(counts, "SetQuote", "auctions", q.auctions ~= nil and q or nil, "row")
        F.call(counts, "ShowRow", "auctions", q.auctions ~= nil)
        F.paintTrend(view, q)
        local bags, all = F.itemCounts(id)
        local have = nil
        if all > bags then
            have = TEXT.bagsAndBank(bags, all - bags)
        elseif bags > 0 then
            have = TEXT.bags(bags)
        end
        F.setCount(band.haveValue, have)
        F.call(counts, "ShowRow", "have", have ~= nil)
        local percent = nil
        if q.buyout ~= nil and q.market ~= nil and q.market > 0 then
            -- The client's %d casts through a 32-bit long: a troll listing over a copper
            -- market value would print a wrapped figure, so a ratio past the cap shows none.
            local ratio = math.floor(q.buyout * 100 / q.market + 0.5)
            if ratio < F.PERCENT_CAP then percent = TEXT.percentOf(ratio) end
        end
        F.setCount(band.percentValue, percent)
        F.call(F.shareInFigures() and figures or counts, "ShowRow", "percent", percent ~= nil)
        F.shareAges(view, q)
        F.paintByDay(view, id)
    end
    -- In the quality colour its row draws, as the model read it.
    F.call(band.item, "SetItem", id, F.qualityOf(id))
    F.paintMetaParts(view, id, priced and q or nil)
    -- The presses: the item onto the player's list, then to it (and there after a
    -- refusal Shopping is where the remedy lies); and to Auctioning while the player
    -- carries some.
    local held = F.listsHolding(id)
    local onward = held ~= nil or (view.refused and F.SHOPPING_REMEDY[refusal.code] == true)
    F.call(band.primary, "SetWords", onward and TEXT.showShopping or TEXT.add)
    if onward and type(UI.SectionPress) == "function" then
        UI.SectionPress(band.primary, "shopping")
    else
        F.call(band.primary, "SetReason", nil)
    end
    F.shown(band.primary, true)
    local carried = F.itemCounts(id) > 0 and F.canGo("auctioning")
    F.shown(band.auctioning, carried)
end

-- ── The market value by day ─────────────────────────────────────────────────
--
-- Where the line widget loaded (Retail and WoW Forever), a row at the band's foot: the
-- label, the selected item's line over its fourteen days and a date under each end. The
-- band holds the row's room only while the realm's delivery holds a line, so without one
-- it is the band it was; with one, an item that has none leaves the room bare.

-- The line's height; the least it takes across beside its label (six units a day), under
-- which the label stands over it; and how often a hover reads the pointer.
F.BY_DAY_PLOT = 28
F.BY_DAY_LEAST = 84
F.BY_DAY_LEAST_ROWS = 6
F.BY_DAY_TICK = 0.05
F.DAY = 86400

function F.buildByDay(view, band)
    local line = UI.PriceLine(band, {})
    if line == nil then return end
    band.byDay = line
    band.byDayLabel = UI.Label(band, { font = "small", color = "text.mid" })
    band.byDayFirst = UI.Label(band, { font = "small", color = "text.low" })
    band.byDayLast = UI.Label(band, { font = "small", color = "text.low", justify = "RIGHT" })
    line._mkView = view
    F.call(line, "EnableMouse", true)
    F.call(line, "SetScript", "OnEnter", F.byDayEnter)
    F.call(line, "SetScript", "OnLeave", F.byDayLeave)
    -- Hidden by any path (the line, the band, the window), the hover ends as leaving does: the
    -- client need not send OnLeave to a frame that hides under the pointer.
    if not F.call(line, "HookScript", "OnHide", F.byDayLeave) then
        F.call(line, "SetScript", "OnHide", F.byDayLeave)
    end
    F.showByDay(view, false)
end

-- Hidden, the label carries no words: nothing is said where no line is drawn.
function F.showByDay(view, on)
    local band = view.band
    if band._mkByDayWords ~= on then
        band._mkByDayWords = on
        if on then
            F.call(band.byDayLabel, "SetResolver", TEXT.byDay)
        else
            F.call(band.byDayLabel, "Clear")
        end
    end
    F.shown(band.byDay, on)
    F.shown(band.byDayLabel, on)
    F.shown(band.byDayFirst, on)
    F.shown(band.byDayLast, on)
end

-- Asked once a paint: whether the realm's delivery holds a line the band can draw.
function F.askByDay(view)
    local band = view.band
    if band == nil or type(UI.PriceLine) ~= "function" or type(market.byDayHeld) ~= "function" then
        return false
    end
    local ok, held = pcall(market.byDayHeld)
    return ok and held == true
end

-- Whether the band holds the row's room: a line held, the table still laying its least rows
-- beside it (F.decideByDay), and the row built, or asked about by that decision. Until a line
-- is first drawn the band is laid as on a realm with none.
function F.byDayRoom(view)
    local band = view.band
    return view.byDayHeld == true and view.byDayFits == true and band ~= nil
        and (band.byDay ~= nil or view.byDayAsk == true)
end

-- Whether the pointer is over the shown line now: the hold F.decideByDay honours.
function F.byDayHovered(view)
    local line = view.band and view.band.byDay
    if line == nil or line._mkOver ~= true or type(line.IsVisible) ~= "function" then
        return false
    end
    local ok, visible = pcall(line.IsVisible, line)
    if not ok or BBB.PlainValue(visible) ~= true then return false end
    if type(line.IsMouseOver) ~= "function" then return true end
    local okOver, over = pcall(line.IsMouseOver, line)
    return okOver and BBB.PlainValue(over) == true
end

-- After the layout's decision: the selected item's line drawn when the row comes to stand,
-- cleared when it goes.
function F.settleByDay(view, was)
    local band = view.band
    if band == nil then return end
    if view.byDayFits == true then
        local fresh = was ~= true or (band.byDay == nil and view.byDayMayBuild == true)
        if fresh and view.bandState == "priced" and view.byDayId ~= nil then
            F.paintByDay(view, view.byDayId, true)
        end
    elseif was == true and band.byDay ~= nil then
        F.clearByDay(view)
    end
end

-- The row's height across `width`, whether its label stands over the line, the label's
-- width and one line of its text: measured off the words, shown or not, so an item without
-- a line holds the same room.
function F.byDayHeight(view, width)
    local md, xs = F.space("md", 8), F.space("xs", 2)
    local m = F.measures(view)
    if m.byDayW == nil then
        m.byDayW = math.ceil(F.measure(view, TEXT.byDay(), "small"))
        m.byDayH = math.ceil(F.textHeight(F.probe(view, "small"), 12))
    end
    local labelW, lineH = m.byDayW, m.byDayH
    local stacked = width - 2 * md - labelW - md < F.BY_DAY_LEAST
    local height = F.BY_DAY_PLOT + xs + lineH
    if stacked then height = height + lineH + xs end
    return height, stacked, labelW, lineH
end

-- `units` on the band's pixel grid.
function F.snap(frame, units)
    local t = UI.Theme
    if type(t) == "table" and type(t.snap) == "function" then
        local ok, value = pcall(t.snap, frame, units)
        if ok and type(value) == "number" then return value end
    end
    return units
end

-- The row at the band's foot, its line on whole pixels; shown only over a priced item whose
-- line the delivery holds.
function F.placeByDay(view, width, height)
    local band = view.band
    if band.byDay == nil then return end
    local on = view.byDayShown == true and view.bandState == "priced" and not view.refused
        and F.byDayRoom(view)
    F.showByDay(view, on)
    if not on then return end
    local md, xs = F.space("md", 8), F.space("xs", 2)
    local rowH, stacked, labelW, lineH = F.byDayHeight(view, width)
    local inner = width - 2 * md
    local top = F.snap(band, height - (view.geo.pad or md) - rowH)
    local plotX, plotTop = md, top
    if stacked then
        F.place(band.byDayLabel, band, md, -top, inner, lineH)
        plotTop = F.snap(band, top + lineH + xs)
    else
        F.line(band.byDayLabel, band, md, -(top + F.BY_DAY_PLOT / 2), labelW)
        plotX = F.snap(band, md + labelW + md)
    end
    local plotW = F.snap(band, md + inner - plotX)
    F.place(band.byDay, band, plotX, -plotTop, plotW, F.BY_DAY_PLOT)
    local half = math.floor(plotW / 2)
    local dateTop = plotTop + F.BY_DAY_PLOT + xs
    F.place(band.byDayFirst, band, plotX, -dateTop, half, lineH)
    F.place(band.byDayLast, band, plotX + plotW - half, -dateTop, half, lineH)
end

-- The selected item's line, or none: the room stays either way. The row is built the first
-- time the player's own pick or resize has a line to draw (F.onSelect, F.onRootSize), never
-- at an open or on a delivery, and only on the layout's own decision (`decided`, from
-- F.settleByDay), taken over the band as it is now laid.
function F.paintByDay(view, id, decided)
    view.byDayId = id
    local band = view.band
    if band == nil then return end
    local series, endDay = nil, nil
    if view.byDayHeld == true and view.byDayFits == true and type(market.byDay) == "function" then
        view.byDayPoints = view.byDayPoints or {}
        series, endDay = market.byDay(id, view.byDayPoints)
    end
    if type(series) ~= "table" or type(endDay) ~= "number" then
        F.clearByDay(view)
        return
    end
    if band.byDay == nil and decided and view.byDayMayBuild == true then F.buildByDay(view, band) end
    local line = band.byDay
    if line == nil then return end
    F.call(line, "Set", series)
    if view.byDayEnd ~= endDay then
        view.byDayEnd = endDay
        local first, last = F.dayDate(endDay - 13), F.dayDate(endDay)
        F.call(band.byDayFirst, "SetResolver", function() return first end)
        F.call(band.byDayLast, "SetResolver", function() return last end)
    end
    view.byDayShown = true
    -- A hover over the line names the day again from the new figures.
    line._mkDay = nil
end

-- A day of the line is a UTC day: its date is read in UTC, the same in every time zone.
function F.dayDate(day)
    return UI.ShortDate(day * F.DAY, "!")
end

function F.clearByDay(view)
    local band = view.band
    local line = band and band.byDay
    if line == nil then return end
    F.call(line, "Clear")
    view.byDayShown, view.byDayEnd = false, nil
    F.call(band.byDayFirst, "Clear")
    F.call(band.byDayLast, "Clear")
    F.showByDay(view, false)
    F.byDayLeave(line)
end

-- The hover: a tick armed while the pointer is over the line, never at rest.
function F.byDayEnter(frame)
    frame._mkOver = true
    if type(_G.GetCursorPosition) ~= "function" then return end
    frame._mkSince, frame._mkDay = F.BY_DAY_TICK, nil
    F.call(frame, "SetScript", "OnUpdate", F.byDayTick)
end

function F.byDayLeave(frame)
    F.call(frame, "SetScript", "OnUpdate", nil)
    frame._mkSince, frame._mkDay, frame._mkOver = nil, nil, nil
    F.byDayDrop(frame)
end

-- A plain number the client answers for `method`, or nil: a secret is no answer.
function F.plainNumber(object, method)
    local fn = type(object) == "table" and object[method] or nil
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, object)
    if not ok then return nil end
    value = BBB.PlainValue(value)
    if type(value) ~= "number" or value ~= value then return nil end
    return value
end

-- The pointer's place across `frame` in its own units, or nil.
function F.pointerAcross(frame)
    local fn = _G.GetCursorPosition
    if type(fn) ~= "function" then return nil end
    local ok, x = pcall(fn)
    if not ok then return nil end
    x = BBB.PlainValue(x)
    if type(x) ~= "number" or x ~= x then return nil end
    local scale, left = F.plainNumber(frame, "GetEffectiveScale"), F.plainNumber(frame, "GetLeft")
    if scale == nil or scale <= 0 or left == nil then return nil end
    return x / scale - left
end

function F.byDayTick(frame, elapsed)
    local since = (frame._mkSince or 0) + (tonumber(elapsed) or 0)
    if since < F.BY_DAY_TICK then
        frame._mkSince = since
        return
    end
    frame._mkSince = 0
    local x = F.pointerAcross(frame)
    local day = nil
    if x ~= nil and type(frame.IndexAt) == "function" then
        local ok, at = pcall(frame.IndexAt, frame, x)
        if ok then day = at end
    end
    if day == frame._mkDay then return end
    frame._mkDay = day
    if day == nil then
        F.byDayDrop(frame)
        return
    end
    F.byDayTip(frame._mkView, frame, day)
end

-- The day's date, then its market value or that it had none.
function F.byDayTip(view, frame, day)
    local tip = _G.GameTooltip
    local points = type(view) == "table" and view.byDayPoints or nil
    local endDay = type(view) == "table" and view.byDayEnd or nil
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function" or type(tip.Show) ~= "function"
        or type(points) ~= "table" or type(endDay) ~= "number" then
        return
    end
    pcall(tip.SetOwner, tip, frame, "ANCHOR_RIGHT")
    F.tipLine(tip, F.dayDate(endDay - 14 + day), "title")
    local copper = points[day]
    local money = type(copper) == "number" and F.money(copper) or nil
    if money == nil then
        F.tipLine(tip, TEXT.byDayNone(), "note")
    elseif type(tip.AddDoubleLine) == "function" then
        F.tipLine(tip, TEXT.colMarket(), "pair", nil, money)
    else
        F.tipLine(tip, TEXT.join(TEXT.colMarket(), money), "pair")
    end
    pcall(tip.Show, tip)
end

-- The tooltip put away while the line owns it.
function F.byDayDrop(frame)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.GetOwner) ~= "function" or type(tip.Hide) ~= "function" then
        return
    end
    local ok, owner = pcall(tip.GetOwner, tip)
    if ok and BBB.PlainValue(owner) == frame then pcall(tip.Hide, tip) end
end

function F.money(copper)
    if type(BBB.FormatMoneyIcons) ~= "function" then return nil end
    local ok, text = pcall(BBB.FormatMoneyIcons, BBB, copper)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- The sales and change rows, display only: the tooltip's own words (BBB:SalesTrendRows)
-- over the cells the quote carries, each row only where its figure draws.
function F.paintTrend(view, q)
    local band = view.band
    local sold, change
    if type(BBB.SalesTrendRows) == "function" then
        local ok, _, soldText, _, changeText = pcall(BBB.SalesTrendRows, BBB, q.soldPerDay,
            q.soldPerDayLow, q.soldPerDayHigh, q.trend1d, q.trend3d, q.trend7d)
        if ok then sold, change = soldText, changeText end
    end
    F.setTrendRow(band, "sold", band.soldValue, sold, q)
    F.setTrendRow(band, "change", band.changeValue, change, q)
    -- Its label names the player's span, which the Settings page may have moved.
    if change ~= nil then
        local row = F.call(band.counts, "Row", "change")
        if type(row) == "table" then F.call(row.label, "Refresh") end
    end
end

-- One sales or change row: its value, its source and whether it shows. A row standing empty
-- is left alone, so a band over items without these figures lays its grid out no more often.
function F.setTrendRow(band, id, region, text, q)
    if region == nil then return end
    band.trendShown = band.trendShown or {}
    if text == nil and not band.trendShown[id] then return end
    band.trendShown[id] = text ~= nil
    F.setCount(region, text)
    F.call(band.counts, "SetQuote", id, text ~= nil and q or nil, "row")
    F.call(band.counts, "ShowRow", id, text ~= nil)
end

-- What dates one of the quote's figures: its source and its stamp (BBB:QuoteFigureStamp).
function F.figureDate(q, basis)
    local source
    if basis == "market" then
        source = q.marketSource
    elseif basis == "row" then
        source = q.rowSource
    else
        source = q.fromPeer and ("peer:" .. tostring(q.peerFrom)) or q.source
    end
    local ok, at = pcall(BBB.QuoteFigureStamp, BBB, q, basis or nil)
    return tostring(source) .. "@" .. tostring(ok and at or nil)
end

-- Each run of consecutive figures in a column that one source dates at one stamp says its
-- age once, on the run's first figure: the rows after it in the run take no source of their
-- own. Side by side each grid is a column; stacked, the two are one.
function F.shareAges(view, q)
    local band = view.band
    local over = F.gridsStacked(view, view.layoutWidth or (F.size(view)))
    view.agesOver = over
    local last = nil
    for _, run in ipairs(F.AGE_RUNS) do
        local grid = band[run.grid]
        if not over then last = nil end
        for _, id in ipairs(run.ids) do
            local row = F.call(grid, "Row", id)
            if type(row) == "table" and row.shown and row.chip ~= nil then
                local basis = run.basis[id]
                local text = F.call(row.chip, "Text")
                local key = type(text) == "string" and text ~= ""
                    and (F.figureDate(q, basis) .. "\0" .. text) or nil
                if key ~= nil and key == last then
                    F.call(grid, "SetQuote", id, nil)
                else
                    last = key
                end
            end
        end
    end
end

-- The item's quality as the model holds it, or nil where it is unread.
function F.qualityOf(id)
    if type(market.qualityOf) ~= "function" then return nil end
    local ok, quality = pcall(market.qualityOf, id)
    if ok and type(quality) == "number" then return quality end
    return nil
end

-- The band's "% of market value" shows below this ratio only.
F.PERCENT_CAP = 100000

-- The refusals whose remedy is made in Shopping (another list, fewer lines, one list
-- fewer); an unreadable store is mended by a /reload, which Shopping cannot do.
F.SHOPPING_REMEDY = { list_full = true, lines_full = true, lists_full = true }

-- The meta beside the item: not in the newest scan, and the player's lists (or, before an
-- add, the list it would fill). A refused add has its own line.
F.PARTS = {}

function F.paintMetaParts(view, id, q)
    local band = view.band
    local parts = F.PARTS
    for k = #parts, 1, -1 do parts[k] = nil end
    if q ~= nil and q.notListed and q.buyout == nil then
        parts[1] = TEXT.notListed()
    end
    local held = F.listsHolding(id)
    if held ~= nil then
        parts[#parts + 1] = held.count > 1 and TEXT.onLists(held.count) or TEXT.onList(held.name)
    elseif q ~= nil and not view.refused then
        local target = F.targetList()
        if target ~= nil then parts[#parts + 1] = TEXT.addsTo(target) end
    end
    local meta = parts[1]
    for k = 2, #parts do meta = TEXT.join(meta, parts[k]) end
    if meta ~= nil then F.call(band.meta, "SetUntrusted", meta) else F.call(band.meta, "Clear") end
end

-- ── Presses ─────────────────────────────────────────────────────────────────

-- How long after an add the press it became does nothing: the second half of a double
-- click lands on the same button, and must not leave the Market.
F.ADD_SETTLE_SECONDS = 0.5

function F.onPrimary(view)
    local id = view.selectedId or view.goneId
    if id == nil then return end
    local held = F.listsHolding(id)
    local refusal = view.refusal
    local remedy = refusal ~= nil and refusal.id == id and F.SHOPPING_REMEDY[refusal.code]
    if held ~= nil or remedy then
        local now, added = F.frameNow(), view.addedAt
        if now ~= nil and added ~= nil and now - added >= 0
            and now - added < F.ADD_SETTLE_SECONDS then
            return
        end
        F.showInShopping(view, held)
        return
    end
    F.addToList(view, id)
end

-- Shopping, open on the item's own line on the list that holds it, or with no line named on the
-- list's first still to buy (Shopping.lua's ShoppingShowList). A Shopping the player hid is
-- neither opened nor has a line picked in it.
function F.showInShopping(view, held)
    if not F.canGo("shopping") then return end
    if held ~= nil and held.listId ~= nil and held.key == nil then
        F.ask("ShoppingShowList", held.listId)
    elseif held ~= nil and held.listId ~= nil then
        F.ask("ShoppingPickList", "local:" .. tostring(held.listId))
        F.ask("ShoppingSelect", held.key)
    end
    F.goTo("shopping")
end

-- The item onto the list an add fills; a list that will not take it says why on the
-- band, until another pick.
function F.addToList(view, id)
    view.refusal = nil
    view.addedAt = F.frameNow()
    if type(BBB.ShoppingAddItem) == "function" then
        local ok, key, code, sentence = pcall(BBB.ShoppingAddItem, BBB, id, 1)
        -- A list that will not take the item says why on the band, until another pick.
        if ok and key == nil and type(sentence) == "string" and sentence ~= "" then
            view.refusal = { id = id, text = sentence, code = code }
        end
    end
    F.paint(view)
end

-- The name of the list an add would fill, where the player keeps more than one (Shopping
-- chooses it: the list it shows, else the selected line's, else the first), or nil.
function F.targetList()
    if (F.listCount or 0) < 2 then return nil end
    local name = F.ask("ShoppingTargetListName")
    if type(name) ~= "string" or name == "" then return nil end
    return name
end

-- Whether the window can bring section `id` up: its registered section, not one the player hid.
function F.canGo(id)
    return type(UI.Section) == "function" and UI.Section(id) ~= nil
        and not (type(UI.SectionHidden) == "function" and UI.SectionHidden(id))
end

function F.showInAuctioning(id)
    if not F.canGo("auctioning") then return end
    F.goTo("auctioning")
    F.ask("AuctioningShowItem", id)
end

-- Where the auction house's dock holds the section, straight to its tab (UI.ShowSection).
function F.goTo(id)
    if type(UI.ShowSection) == "function" then
        UI.ShowSection(id)
        return
    end
    local win = type(UI.WindowFrame) == "function" and UI.WindowFrame() or nil
    if type(win) == "table" and type(win.Select) == "function" then pcall(win.Select, win, id, true) end
end

-- ── The toolbar's controls ──────────────────────────────────────────────────

-- The first item link in `text`: its id, its bracketed name with any texture or atlas
-- escape taken out (a crafted reagent's quality mark), and the link itself. nil for none.
function F.linkParts(text)
    if type(text) ~= "string" then return nil end
    local link, id, name = text:match("(|Hitem:(%d+)[^|]*|h%[(.-)%]|h)")
    if link == nil then return nil end
    name = name:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return tonumber(id), name:match("^%s*(.-)%s*$") or "", link
end

-- Words with every other link reduced to its bracketed words (as the client's inserter
-- hands a pet or a keystone to the house's own search) and the colour and texture escapes
-- taken out.
function F.plainWords(text)
    text = text:gsub("|H.-|h%[(.-)%]|h", "%1"):gsub("|H.-|h(.-)|h", "%1")
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:|]*:", ""):gsub("|r", "")
    text = text:gsub("|A.-|a", ""):gsub("|T.-|t", "")
    return text:match("^%s*(.-)%s*$") or ""
end

-- The search: the list owns the text (it re-issues it on every hand-back); a shift-clicked
-- link holds that item alone until the box's own contents change.
function F.onQuery(view, query, link)
    query = type(query) == "string" and query or ""
    local raw = F.call(view.search, "GetContents")
    raw = type(raw) == "string" and raw or ""
    -- A link handed over (the client's inserter, /bbb market) stands while the box still
    -- holds its name; it filters by itself, so it lets the picked category go.
    if type(link) == "string" then
        view.linked, view.linkedRaw = link, raw
        if view.node ~= nil then
            F.applyNode(view, nil)
            view.categoriesOwed = true
        end
    elseif view.linkedRaw ~= raw then
        view.linked, view.linkedRaw = nil, nil
    end
    local changed = query ~= view.query
    if changed then view.selectedAt = nil end
    -- New words: a pick owed to the slash's Enter is for the old ones.
    if query ~= view.query or raw ~= view.raw or link ~= nil then
        view.enterOwed = nil
        if view.page ~= nil then F.closePage(view, true) end
    end
    view.query, view.raw = query, raw
    local id, name = F.linkParts(view.linked or raw)
    local wanted = id or false
    if wanted ~= view.linkId and view.p ~= nil then
        view.linkId = wanted
        view.selectedAt = nil
        market.setLinkFilter(view.p, id, name)
    end
    F.call(view.list, "SetFilter", query)
    if view.dp ~= nil then
        F.call(view.dealList, "SetFilter", query)
        if changed and query ~= "" then F.filterPicks(view) end
    end
    F.paint(view)
end

-- An item shift-clicked into the box: that item alone, picked.
function F.onLink(view, link, name)
    if type(link) ~= "string" then return end
    F.onQuery(view, type(name) == "string" and name or "", link)
    F.onEnter(view)
end

-- Enter: the only match is selected.
function F.onEnter(view)
    local p, list = F.activeList(view)
    if p == nil or p:count() ~= 1 then return end
    local id = p:idFor(1)
    if id ~= nil then
        view.selectedAt = 1
        F.call(list, "SetSelection", { id })
    end
end

-- Up and Down in the search box move the selection through the shown rows. The place of
-- the selection is kept and checked by its id, so a held key never walks the view.
function F.step(view, delta)
    local p, list = F.activeList(view)
    if p == nil or view.page ~= nil then return end
    local n = p:count()
    if n <= 0 then return end
    local at = 0
    local selected = view.selectedId
    if selected ~= nil then
        at = view.selectedAt
        if at == nil or p:idFor(at) ~= selected then at = p:indexOfId(selected) or 0 end
    end
    local nextAt = math.max(1, math.min(n, at + delta))
    local id = p:idFor(nextAt)
    if id == nil then return end
    F.call(list, "SetSelection", { id })
    view.selectedAt = nextAt
    local ok, first, last = pcall(list.VisibleRange, list)
    if not ok or type(first) ~= "number" or type(last) ~= "number" or first < 1
        or nextAt < first then
        F.call(list, "ScrollTo", nextAt)
    elseif nextAt >= last then
        -- The last whole row: the one after it is the pool's partial row.
        local rows = math.max(1, tonumber(F.call(list, "VisibleRows")) or 1)
        F.call(list, "ScrollTo", math.max(1, nextAt - rows + 1))
    end
end

-- Where the selected row stands among the rows on screen (0 for the first), or nil when
-- nothing is selected or the selected row is not on screen.
function F.selectedSlot(view)
    local id, p = view.selectedId, view.p
    if id == nil or p == nil then return nil end
    local at = view.selectedAt
    if at == nil or market.idAt(p, at) ~= id then at = p:indexOfId(id) end
    if at == nil then return nil end
    local first = (tonumber(F.call(view.list, "Offset")) or 0) + 1
    local rows = tonumber(F.call(view.list, "VisibleRows")) or 0
    if at < first or at >= first + rows then return nil end
    return at - first
end

-- A new order shown: the selected row at the place on screen it stood, else the top.
function F.keepSlot(view, slot)
    local p = view.p
    local at = (slot ~= nil and p ~= nil) and p:indexOfId(view.selectedId) or nil
    if at ~= nil then
        view.selectedAt = at
        F.call(view.list, "ScrollTo", math.max(1, at - slot))
    else
        F.call(view.list, "ScrollTo", 1)
    end
end

function F.onSelect(view, announced)
    if view.mode == "deals" then return end
    local selection = F.call(announced or view.list, "Selection")
    local id = type(selection) == "table" and selection[1] or nil
    if id ~= view.selectedId then view.addedAt = nil end
    -- A press on another row closes the menu and does what it did.
    if view.menuFor ~= nil and view.menuFor ~= id then F.closeMenu(view) end
    view.selectedId = id
    if id ~= nil then view.goneId, view.goneFresh = nil, false end
    if view.refusal ~= nil and view.refusal.id ~= id then view.refusal = nil end
    if view.selectedAt ~= nil and (id == nil or market.idAt(view.p, view.selectedAt) ~= id) then
        view.selectedAt = nil
    end
    local folded = F.bandFolded(view)
    -- A pick may build the market value by day's row (F.paintByDay).
    view.byDayMayBuild = true
    local ok, err = pcall(F.paintBand, view)
    F.paintPresses(view)
    F.relayout(view)
    view.byDayMayBuild = false
    if not ok then error(err, 0) end
    if folded and not F.bandFolded(view) then F.revealSelected(view) end
    F.armRetraction(view)
end

-- Every filter off: the search, the category and the client's filters.
function F.showAll(view)
    F.call(view.search, "SetQuery", "", true)
    F.call(view.search, "ClearFocus")
    view.query, view.raw, view.selectedAt = "", "", nil
    if view.p ~= nil and view.linkId then market.setLinkFilter(view.p, nil) end
    if F.filtersOn(view) then
        F.defaultFilters(view.f)
        F.pushFilters(view)
        F.rebindFilterMenu(view)
    end
    F.applyNode(view, nil)
    view.linkId = false
    view.linked, view.linkedRaw, view.enterOwed = nil, nil, nil
    F.call(view.list, "SetFilter", "")
    F.call(view.dealList, "SetFilter", "")
    F.fillCategories(view)
    F.paint(view)
end

-- ── The categories ──────────────────────────────────────────────────────────
--
-- The running client's own auction-house tree (UI/MarketCategories.lua), one for the
-- session so a node's key keeps its meaning: each node a set of (class,
-- subclass, slot) tuples, keyed by the client's index path. Where no spec resolves, the
-- classes and subclasses the Market's rows hold, in the client's words, keyed
-- "c<class>" and "c<class>.<subclass>". `gen` moves with every row set the model swaps;
-- `version` with every node added or shown or hidden, which the pane indexes again.
F.TREE = { roots = nil, byKey = {}, size = 0, observed = false, gen = 0, version = 0 }
F.MAX_CLASS, F.MAX_SUBCLASS = 20, 31

-- Read the first time a mount needs it, so the client's own lists shape the whole tree
-- before any price is read and the pane is measured once. The rung under those lists, the
-- subclasses the Market holds, is filled once the model first stands open: a category
-- whose list answered nothing gains its held subclasses then, and the tree is fixed for
-- the session after. Where no spec resolves, the classes the rows hold are read at each
-- open model.
function F.treeRoots()
    local tree = F.TREE
    if tree.roots == nil then
        tree.roots = F.clientTree()
        tree.observed = tree.roots == nil
        if tree.observed then tree.roots = {} end
        tree.version = tree.version + 1
    end
    if market.state() ~= "open" then return tree.roots end
    if not tree.filled then
        tree.filled = true
        if not tree.observed then F.fillTree(tree) end
    end
    if tree.observed and tree.seen ~= tree.gen then
        tree.seen = tree.gen
        F.observe(tree)
    end
    return tree.roots
end

function F.clientTree()
    local source = UI.MarketCategoryTree
    if type(source) ~= "function" then return nil end
    local ok, tree = pcall(source, F.heldSubclasses)
    if not ok or type(tree) ~= "table" or type(tree[1]) ~= "table" then return nil end
    F.indexNodes(tree)
    return tree
end

-- The resolver's held rung, once: where it added nodes the tree is indexed again and the
-- pane and the field measure it again.
function F.fillTree(tree)
    local fill = UI.MarketCategoryTreeFill
    if type(fill) ~= "function" then return end
    local ok, added = pcall(fill, F.heldSubclasses)
    if not ok or type(added) ~= "number" or added <= 0 then return end
    for key in pairs(tree.byKey) do tree.byKey[key] = nil end
    tree.size = 0
    F.indexNodes(tree.roots)
    tree.version = tree.version + 1
end

-- The subclasses of `classID` the Market holds a row under, in id order; none while the
-- model is not open.
function F.heldSubclasses(classID)
    local out = {}
    if type(classID) ~= "number" or market.state() ~= "open" then return out end
    for sub = 0, F.MAX_SUBCLASS do
        if (F.countOf({ filters = { { classID = classID, subClassID = sub } } }) or 0) > 0 then
            out[#out + 1] = sub
        end
    end
    return out
end

function F.indexNodes(nodes)
    local tree = F.TREE
    for _, node in ipairs(nodes) do
        if type(node) == "table" and node.key ~= nil then
            tree.byKey[tostring(node.key)] = node
            tree.size = tree.size + 1
            if type(node.children) == "table" then F.indexNodes(node.children) end
        end
    end
end

-- Every class the client names, in id order, and once a class holds a row its subclasses
-- (a subclass named as its class is the class itself).
function F.observe(tree)
    for classID = 0, F.MAX_CLASS do
        local key = "c" .. classID
        local node = tree.byKey[key]
        if node == nil then
            local name = F.className(classID)
            if name ~= nil then
                node = { key = key, level = 1, name = name, classID = classID,
                    filters = { { classID = classID } } }
                local at = #tree.roots + 1
                for k, other in ipairs(tree.roots) do
                    if at > k and (other.classID or 0) > classID then at = k end
                end
                table.insert(tree.roots, at, node)
                tree.byKey[key], tree.size = node, tree.size + 1
                tree.version = tree.version + 1
            end
        end
        if node ~= nil and node.children == nil and (F.countOf(node) or 0) > 0 then
            node.children = {}
            for sub = 0, F.MAX_SUBCLASS do
                local name = F.className(classID, sub)
                if name ~= nil and name ~= node.name then
                    local child = { key = key .. "." .. sub, level = 2, name = name, parent = node,
                        filters = { { classID = classID, subClassID = sub } } }
                    node.children[#node.children + 1] = child
                    tree.byKey[child.key], tree.size = child, tree.size + 1
                end
            end
            tree.version = tree.version + 1
        end
    end
end

-- The observed tree lists only the nodes holding a row, and every node a mount has picked
-- or opens on the way to its pick: the others are hidden, as a spec hides the token.
function F.shade(tree)
    for _, node in pairs(tree.byKey) do
        local hide = nil
        if F.countOf(node) == 0 then
            hide = true
            for _, view in ipairs(views) do
                if F.onPath(node, view.node) then hide = nil end
            end
        end
        if node.hidden ~= hide then
            node.hidden = hide
            tree.version = tree.version + 1
        end
    end
end

function F.nodeAt(key)
    if key == nil or key == false then return nil end
    F.treeRoots()
    return F.TREE.byKey[tostring(key)]
end

-- How many of the Market's rows a node holds (nil: every row): a count of items, or nil
-- while the model is not open, so a row being read again draws no count rather than 0.
function F.countOf(node)
    if market.state() ~= "open" then return nil end
    if node == nil then return tonumber((market.counts())) or 0 end
    local ok, n = pcall(market.countFor, node)
    return ok and tonumber(n) or 0
end

function F.applyNode(view, node)
    view.node = node
    view.nodeKey = node ~= nil and node.key or false
    view.selectedAt = nil
    if view.p ~= nil then market.setNode(view.p, node) end
end

-- The node `key` names put in force (nil or "all": none), the way the pane reports a pick:
-- its tree list already applied the client's rule (a pick opens, a node on the open path
-- steps back to its parent, All lets go). A held link cannot compose with a node: a pick
-- lets it go, and plain words stay.
function F.choose(view, key)
    local node = nil
    if key ~= nil and key ~= "all" then node = F.nodeAt(key) end
    if node == view.node then
        F.fillCategories(view)
        return
    end
    F.applyNode(view, node)
    if node ~= nil and (view.linkId or view.linked ~= nil) then
        F.call(view.search, "SetQuery", "", true)
        F.onQuery(view, "")
    end
    F.fillCategories(view)
    F.paint(view)
end

-- A pick in the Category field: its list reports a node on the open path as itself, so
-- the step back to that node's parent (the client's OnFilterClicked, All for a category)
-- is taken here.
function F.pick(view, key)
    local node = nil
    if key ~= nil and key ~= "all" then node = F.nodeAt(key) end
    if node ~= nil and F.onPath(node, view.node) then node = node.parent end
    F.choose(view, node ~= nil and node.key or nil)
end

-- Whether `node` is `picked` or one of its parents: the open path.
function F.onPath(node, picked)
    while picked ~= nil do
        if picked == node then return true end
        picked = picked.parent
    end
    return false
end

-- The rows a reader sees with the node `key` names picked, depth first into `out` (emptied
-- first): every shown node of the top level, and under each node of the picked path its
-- shown children. The field's list and the published rows read it; the pane's tree list
-- walks the same rule.
function F.treeRows(roots, key, out)
    for k = #out, 1, -1 do out[k] = nil end
    F.walkRows(roots, F.nodeAt(key), out)
    return out
end

function F.walkRows(nodes, picked, out)
    if type(nodes) ~= "table" then return end
    for _, node in ipairs(nodes) do
        if type(node) == "table" and node.hidden ~= true then
            out[#out + 1] = node
            if node.children ~= nil and F.onPath(node, picked) then
                F.walkRows(node.children, picked, out)
            end
        end
    end
end

function F.opens(node)
    if type(node.children) ~= "table" then return false end
    for _, child in ipairs(node.children) do
        if type(child) == "table" and child.hidden ~= true then return true end
    end
    return false
end

-- One row of the field's list: its level, its disclosure glyph, its count, the open
-- path's ink, and whether a pick of it keeps the list open (a node that opens, or a node
-- on the open path stepping back).
function F.describe(view, node)
    local descs = view.descs
    if descs == nil then
        descs = {}
        view.descs = descs
    end
    local d = descs[node]
    if d == nil then
        d = { id = node.key, untrusted = node.name, level = node.level or 1 }
        descs[node] = d
    end
    local opens = F.opens(node)
    local onPath = F.onPath(node, view.node)
    d.glyph = opens and (onPath and "chevronDown" or "chevronRight") or nil
    d.open = onPath and node ~= view.node
    d.keepOpen = (opens or node == view.node) or nil
    d.count = F.countOf(node)
    return d
end

-- The shown categories' counts summed, or nil while the model is not open: the sum a
-- mount drew (`view.countSum`) against the model's now (F.recount).
function F.countSum()
    if market.state() ~= "open" then return nil end
    local sum = 0
    for _, node in ipairs(F.treeRoots()) do
        if node.hidden ~= true then sum = sum + (F.countOf(node) or 0) end
    end
    return sum
end

-- The node's words where it is named: a category alone, a deeper node after its parent
-- ("Cloth: Chest").
function F.nodeWord(node)
    if node == nil then return nil end
    if node.parent ~= nil and type(node.parent.name) == "string" then
        return TEXT.categorySub(node.parent.name, node.name)
    end
    return node.name
end

-- The field's list and the pane's rows, read again after a pick and at every swap (the
-- counts move); the picked node is kept across swaps, empty or not. While the model is
-- not open no count is drawn and the observed tree keeps the nodes it last showed.
function F.fillCategories(view)
    local roots = F.treeRoots()
    if F.TREE.observed and market.state() == "open" then F.shade(F.TREE) end
    local rows = F.treeRows(roots, view.nodeKey, view.rows)
    local items = view.fieldItems
    for k = #items, 1, -1 do items[k] = nil end
    local all = view.allItem
    if all == nil then
        all = { id = "all", text = TEXT.categoryAll, level = 1 }
        view.allItem = all
    end
    all.count = F.countOf(nil)
    items[1] = all
    -- F.countSum, from the counts the shown categories just read.
    local sum = all.count ~= nil and 0 or nil
    for _, node in ipairs(rows) do
        local d = F.describe(view, node)
        items[#items + 1] = d
        if sum ~= nil and node.parent == nil then sum = sum + (d.count or 0) end
    end
    view.countSum, view.recountAt = sum, F.frameNow()
    local dropdown = view.category
    if dropdown ~= nil then pcall(dropdown.SetItems, dropdown, items, view.nodeKey or "all") end
    view.categoryWord, view.categorySub, view.captionItems = F.nodeWord(view.node), nil, nil
    if view.node ~= nil and view.node.parent ~= nil then view.categorySub = view.node.name end
    F.paintPane(view)
end

-- ── The pane ────────────────────────────────────────────────────────────────

-- The kit's tree list on the content's left, as tall as the table beside it, built the
-- first time a layout gives it room. A press on its rows follows the client's rule, which
-- the list keeps; the frames put the node it lands on in force.
function F.ensurePane(view)
    if view.pane ~= nil then return view.pane or nil end
    -- A well, as the table beside it is: the two read as one recessed region. Where this
    -- build has no material the kit's flat ground and edge stand.
    local opts = { onPick = function(key) F.choose(view, key) end, allText = TEXT.categoryAll }
    local art = F.hasMaterial()
    if art then opts.bg, opts.border = false, false end
    local pane = type(UI.TreeList) == "function" and UI.TreeList(view.root, opts) or false
    view.pane = pane
    view.root.pane = pane or nil
    if not pane then return nil end
    if art then F.wear(pane, "well") end
    F.call(pane, "SetCounts", F.countOf)
    F.paintPane(view)
    return pane
end

-- The tree again only when a node was added, shown or hidden; else the counts re-read.
function F.paintPane(view)
    local tree = view.pane or nil
    if tree == nil then return end
    local roots = F.treeRoots()
    local version = F.TREE.version
    if tree._mkVersion ~= version or tree._mkRoots ~= roots then
        tree._mkVersion, tree._mkRoots = version, roots
        F.call(tree, "SetNodes", roots)
    else
        F.call(tree, "SetCounts", F.countOf)
    end
    F.call(tree, "SetSelected", view.nodeKey or nil)
end

-- The pane's column: on the legacy house its filters over the tree, as the client's Browse
-- pane holds its own over its category list.
function F.placePane(view, paneW, top, height)
    local blockH = paneW ~= nil and view.filterPlace == "pane" and F.blockHeight(view) or 0
    local block = blockH > 0 and F.ensureBlock(view) or nil
    if block ~= nil then
        F.place(block, view.root, 0, -top, paneW, blockH)
        F.layoutBlock(view, paneW)
        local gap = F.space("md", 8)
        top, height = top + blockH + gap, height - blockH - gap
    end
    if view.block then F.shown(view.block, block ~= nil) end
    if paneW == nil then
        if view.pane then F.shown(view.pane, false) end
        return
    end
    local pane = F.ensurePane(view)
    if pane == nil then return end
    F.place(pane, view.root, 0, -top, paneW, height)
    F.shown(pane, true)
end

-- What the pane's widest row measures: the name at its level's indent (24, 36, 48), the
-- count column at the total's digits and the scrollbar's band, over every node it can
-- list, so a pick never moves it; at most the cap, and never under the floor nor the All
-- row's own need (`view.paneFloor`: the way back is never cut). Measured again on a theme
-- change, when the tree's nodes move and when the total gains a digit.
function F.paneWant(view)
    local tree = F.TREE
    F.treeRoots()
    local total = F.paneTotal(view)
    local digits, rest = 1, math.floor(total)
    while rest >= 10 do
        digits, rest = digits + 1, math.floor(rest / 10)
    end
    if view.paneWant ~= nil and view.paneDigits == digits
        and view.paneVersion == tree.version then
        return view.paneWant
    end
    local widest = 0
    for _, node in pairs(tree.byKey) do
        if not node.hidden and type(node.name) == "string" then
            local w = 12 * ((node.level or 1) + 1) + F.measure(view, node.name, "body", true)
            if w > widest then widest = w end
        end
    end
    local md = F.space("md", 8)
    local tail = md + F.measure(view, TEXT.count(total), "small") + md
        + (UI.SCROLLBAR_WIDTH or 12) + 2
    local floor = math.max(UI.MARKET_PANE_MIN,
        math.ceil(24 + F.measure(view, TEXT.categoryAll(), "body") + tail))
    view.paneFloor = floor
    view.paneWant = math.max(floor, math.min(UI.MARKET_PANE_MAX, math.ceil(widest + tail)))
    view.paneDigits, view.paneVersion = digits, tree.version
    return view.paneWant
end

-- The total the count column is sized for: the largest this mount has stood under, the
-- open model's, the ids a build reads (some may hold no figure) and every earlier one, so
-- a first build sizes it for what it reads, the swap keeps the width the build stood at,
-- and neither a rebuild nor a delivery that leaves fewer rows ever narrows the pane.
function F.paneTotal(view)
    local _, reading = market.progress()
    local total = math.max(tonumber(view.paneTotal) or 0, F.countOf(nil) or 0,
        tonumber(reading) or 0)
    view.paneTotal = total
    return total
end

-- ── The filters ─────────────────────────────────────────────────────────────
--
-- The running client's own auction-house filters (UI/MarketFilters.lua answers which:
-- UI.MarketFilterSet), over the Market's held rows through the model's P.setFilters. One
-- state for the session, on the mount: `minLevel` and `maxLevel` (0 no bound),
-- the four flags, the legacy house's `rarity` (-1 All, else the least quality) and the
-- modern house's `qualities`, a mask over qualities 0 to 8. A quality the client's menu
-- does not offer keeps its bit, so every row of it passes as at the client's house.

F.FILTER_FIELDS = { "minLevel", "maxLevel", "usable", "uncollected", "upgrades", "expansion",
    "rarity", "qualities" }
F.FLAGS = { usable = true, uncollected = true, upgrades = true, expansion = true }
F.ALL_QUALITIES = 511

function F.defaultFilters(into)
    into.minLevel, into.maxLevel = 0, 0
    into.usable, into.uncollected, into.upgrades, into.expansion = false, false, false, false
    into.rarity, into.qualities = -1, F.ALL_QUALITIES
    return into
end

F.DEFAULT_FILTERS = F.defaultFilters({})

function F.copyFilters(from, into)
    for _, field in ipairs(F.FILTER_FIELDS) do into[field] = from[field] end
    return into
end

function F.sameFilters(a, b)
    for _, field in ipairs(F.FILTER_FIELDS) do
        if a[field] ~= b[field] then return false end
    end
    return true
end

function F.filtersOn(view)
    return view.f ~= nil and not F.sameFilters(view.f, F.DEFAULT_FILTERS)
end

function F.qualityBit(q) return 2 ^ q end

function F.qualityOn(mask, q)
    return math.floor((tonumber(mask) or 0) / F.qualityBit(q)) % 2 == 1
end

-- The client's set, or nil where no resolver answers one: no filter control is drawn.
function F.filterSet()
    local resolve = UI.MarketFilterSet
    if type(resolve) ~= "function" then return nil end
    local ok, set = pcall(resolve)
    if not ok or type(set) ~= "table" then return nil end
    if set.house ~= "legacy" and set.house ~= "modern" then return nil end
    return set
end

-- Read again at each show and each open of the menu: the house's own table may answer
-- only once the house has loaded.
function F.refreshFilterSet(view)
    local set = F.filterSet()
    if set == nil then return end
    if view.fset == nil or view.fset.house ~= set.house then view.blockNeed = nil end
    view.fset = set
end

-- The qualities a set offers, each the client can name, in order.
function F.offeredQualities(set)
    local out = {}
    local rarity = type(set) == "table" and set.rarity or nil
    if type(rarity) ~= "table" or type(rarity.qualities) ~= "table" then return out end
    for _, q in ipairs(rarity.qualities) do
        if type(q) == "number" and q >= 0 and q <= 8 and TEXT.quality(q) ~= nil then
            out[#out + 1] = q
        end
    end
    return out
end

-- The model's mask takes the state; the controls show it.
function F.pushFilters(view)
    local p = view.p
    if p ~= nil and type(p.setFilters) == "function" then pcall(p.setFilters, p, view.f) end
    view.selectedAt = nil
    F.syncBlock(view)
    F.paintFilterDot(view)
end

-- A change the player made: the model's mask, the paint, and the open menu laid again (its
-- Clear row comes and goes).
function F.applyFilters(view)
    F.pushFilters(view)
    F.paint(view)
    F.rebindFilterMenu(view)
end

function F.setLevels(view, lo, hi)
    local f = view.f
    if f.minLevel == lo and f.maxLevel == hi then return end
    f.minLevel, f.maxLevel = lo, hi
    F.applyFilters(view)
end

function F.setFlag(view, field, on)
    if not F.FLAGS[field] or view.f[field] == (on == true) then return end
    view.f[field] = on == true
    F.applyFilters(view)
end

function F.setRarity(view, q)
    q = tonumber(q) or -1
    if view.f.rarity == q then return end
    view.f.rarity = q
    F.applyFilters(view)
end

function F.setQuality(view, q, on)
    local f = view.f
    if F.qualityOn(f.qualities, q) == (on == true) then return end
    f.qualities = f.qualities + (on and 1 or -1) * F.qualityBit(q)
    F.applyFilters(view)
end

function F.clearFilters(view)
    if not F.filtersOn(view) then return end
    F.defaultFilters(view.f)
    F.applyFilters(view)
end

-- What the model says leaves the mount's view empty (Market.lua's filterBlame): nil,
-- "reading", "search", "filters" or the one filter's id.
function F.blame(view)
    local read = market.filterBlame
    if type(read) ~= "function" or view.p == nil then return nil end
    local ok, blame = pcall(read, view.p)
    if ok and type(blame) == "string" then return blame end
    return nil
end

-- The one filter that leaves nothing, in the words its control draws, or nil.
function F.blameWord(view)
    local blame = F.blame(view)
    if blame == nil or blame == "filters" or blame == "search" or blame == "reading" then
        return nil
    end
    local set = view.fset
    local modern = type(set) == "table" and set.house == "modern"
    if blame == "level" then return modern and TEXT.levelRangeModern() or TEXT.levelRange() end
    if blame == "rarity" then return modern and TEXT.rarityModern() or TEXT.rarity() end
    if blame == "usable" and not modern then return TEXT.usableItems() end
    return F.flagWord(set, blame)
end

-- A modern filter's word: the resolver's, else the client's, else ours.
function F.flagWord(set, id)
    for _, group in ipairs(type(set) == "table" and set.groups or {}) do
        for _, filter in ipairs(type(group) == "table" and group.filters or {}) do
            if type(filter) == "table" and filter.id == id and type(filter.label) == "function" then
                local ok, word = pcall(filter.label)
                if ok and type(word) == "string" and word ~= "" then return word end
            end
        end
    end
    local fallback = TEXT.FILTER_WORDS[id]
    return fallback and fallback() or id
end

-- How many rows the model still reads a filter's fact for (the model's filterReading,
-- pending first), 0 where it says nothing.
function F.pending(view)
    local read = market.filterReading
    if type(read) ~= "function" then return 0 end
    local ok, n = pcall(read, view and view.p or nil)
    n = ok and tonumber(n) or 0
    if n == nil or n ~= n or n <= 0 then return 0 end
    return math.floor(n)
end

-- ── The toolbar's Filter press and its menu ─────────────────────────────────

-- The press: the modern house's Filter, the legacy house's Filters where its pane does not
-- stand; a dot on its corner while any filter is set, a press of its own that clears them
-- as the client's red X on its Filter button does: a hit square of a control's least size
-- in the press's top right corner, the mark at its own corner, and its hover says so.
function F.buildFilterButton(view, root)
    local button = UI.Button(root, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.toggleFilters(view) end })
    view.filterButton = button
    root.filterButton = button
    if button == nil then return end
    F.shown(button, false)
    local dot = UI.Frame(button, { kind = "Button", width = F.DOT_HIT, height = F.DOT_HIT,
        point = { "TOPRIGHT", button, "TOPRIGHT", 0, 0 } })
    button.dot = dot
    if dot == nil then return end
    local at = { "TOPRIGHT", dot, "TOPRIGHT", -3, -3 }
    local material = UI.Material
    if type(material) == "table" and type(material.dot) == "function" then
        local ok, mark = pcall(material.dot, dot, { token = "accent", size = F.DOT, point = at })
        dot.mark = ok and mark or nil
    end
    if dot.mark == nil then
        dot.mark = UI.Frame(dot, { width = F.DOT, height = F.DOT, bg = "accent", point = at })
    end
    F.call(dot, "SetScript", "OnClick", function()
        if F.filtersOn(view) and type(UI.Sound) == "function" then UI.Sound("press") end
        F.clearFilters(view)
    end)
    UI.AttachTooltip(dot, { captionFn = TEXT.filterClear })
    F.shown(dot, false)
end

F.DOT, F.DOT_HIT = 6, 20

function F.filterButtonWidth(view)
    local button = view.filterButton
    if button == nil then return 0 end
    local legacy = view.fset ~= nil and view.fset.house == "legacy"
    local words = legacy and TEXT.filtersButton or TEXT.filterButton
    if view.buttonWords ~= words then
        view.buttonWords = words
        button:SetWords(words)
    end
    return tonumber(F.call(button, "FitWidth")) or 72
end

function F.paintFilterDot(view)
    local button = view.filterButton
    if button ~= nil then F.shown(button.dot, F.filtersOn(view)) end
end

function F.ensureFilterMenu(view)
    if view.filterMenu ~= nil then return view.filterMenu or nil end
    local menu = type(UI.Menu) == "function" and UI.Menu(view.root, {}) or nil
    view.filterMenu = type(menu) == "table" and menu or false
    view.root.filterMenu = view.filterMenu or nil
    return view.filterMenu or nil
end

function F.toggleFilters(view)
    local menu = F.ensureFilterMenu(view)
    if menu == nil then return end
    if menu:IsOpen() then
        menu:Close()
        return
    end
    F.refreshFilterSet(view)
    if view.fset == nil then return end
    menu:Open(F.filterEntries(view), { below = view.filterButton })
end

function F.closeFilterMenu(view)
    local menu = view.filterMenu
    if menu and menu:IsOpen() then menu:Close() end
end

function F.rebindFilterMenu(view)
    local menu = view.filterMenu
    if menu and menu:IsOpen() then menu:Rebind(F.filterEntries(view)) end
end

-- The menu in the client's order: the level range, then on the modern house each of its
-- groups under the client's title (the qualities in their inks), on the legacy house the
-- rarity's radio and Usable Items; Clear filters while any is set.
function F.filterEntries(view)
    local set, f = view.fset, view.f
    local out = {}
    local modern = set.house == "modern"
    out[#out + 1] = { kind = "title", text = modern and TEXT.levelRangeModern or TEXT.levelRange }
    -- The modern menu fixes an inverted range as it closes; the legacy boxes go as typed.
    out[#out + 1] = { kind = "range", min = f.minLevel, max = f.maxLevel, clamp = modern,
        onChange = function(lo, hi) F.setLevels(view, lo, hi) end }
    if modern then
        F.modernEntries(view, set, out)
    else
        out[#out + 1] = { kind = "gap" }
        out[#out + 1] = { kind = "title", text = TEXT.rarity }
        out[#out + 1] = { kind = "radio", text = TEXT.filterAll,
            checked = function() return view.f.rarity == -1 end,
            onPress = function() F.setRarity(view, -1) end }
        -- Plain words, as the client's own Rarity radio draws them.
        for _, q in ipairs(F.offeredQualities(set)) do
            out[#out + 1] = { kind = "radio", text = TEXT.quality(q),
                checked = function() return view.f.rarity == q end,
                onPress = function() F.setRarity(view, q) end }
        end
        out[#out + 1] = { kind = "gap" }
        out[#out + 1] = F.flagEntry(view, "usable", TEXT.usableItems)
    end
    if F.filtersOn(view) then
        out[#out + 1] = { kind = "gap" }
        out[#out + 1] = { text = TEXT.filterClear, keepOpen = true,
            onPress = function() F.clearFilters(view) end }
    end
    return out
end

function F.flagEntry(view, field, words)
    return { kind = "check", text = words, checked = function() return view.f[field] end,
        onToggle = function(on) F.setFlag(view, field, on) end }
end

-- Each group the client's engine offers, its title where it has one and its filters the
-- Market can read, in the engine's order; the qualities stand under the client's Rarity
-- title where the resolver says the engine files them (before `groups[rarity.index]`),
-- else last.
function F.modernEntries(view, set, out)
    local qualities = F.offeredQualities(set)
    local rarity = set.rarity
    if type(rarity) ~= "table" or rarity.kind ~= "set" or #qualities == 0 then rarity = nil end
    local groups = type(set.groups) == "table" and set.groups or {}
    local at = rarity and tonumber(rarity.index) or nil
    if at == nil or at < 1 or at > #groups then at = #groups + 1 end
    for i = 1, #groups + 1 do
        if rarity and i == at then
            out[#out + 1] = { kind = "gap" }
            out[#out + 1] = { kind = "title", text = function() return F.rarityTitle(rarity) end }
            F.qualityEntries(view, qualities, out)
        end
        local group = groups[i]
        if type(group) == "table" then
            local rows = {}
            for _, filter in ipairs(type(group.filters) == "table" and group.filters or {}) do
                if type(filter) == "table" and F.FLAGS[filter.id] then
                    local id = filter.id
                    rows[#rows + 1] = F.flagEntry(view, id, function() return F.flagWord(set, id) end)
                end
            end
            if #rows > 0 then
                local title = F.groupTitle(group)
                out[#out + 1] = { kind = "gap" }
                if title ~= nil then out[#out + 1] = { kind = "title", text = title } end
                for _, row in ipairs(rows) do out[#out + 1] = row end
            end
        end
    end
end

-- The quality section's title: the resolver's (the client's for the engine's Rarity
-- category), else the client's Rarity.
function F.rarityTitle(rarity)
    return F.groupTitle(rarity) or TEXT.rarityModern()
end

function F.qualityEntries(view, qualities, out)
    for _, q in ipairs(qualities) do
        out[#out + 1] = { kind = "check", text = TEXT.quality(q), quality = q,
            checked = function() return F.qualityOn(view.f.qualities, q) end,
            onToggle = function(on) F.setQuality(view, q, on) end }
    end
end

-- A group's title in the client's words, nil for its untitled group.
function F.groupTitle(group)
    if type(group.title) ~= "function" then return nil end
    local ok, title = pcall(group.title)
    if ok and type(title) == "string" and title ~= "" then return title end
    return nil
end

-- ── The legacy house's filters over the pane ────────────────────────────────
--
-- The client's Browse pane in its own order: Level Range and its two boxes, Rarity's
-- dropdown (All, then each quality the client names), Usable Items and its Reset, one card
-- over the categories.

-- The Rarity field at the client's own Browse width, its list never narrower.
F.RARITY_WIDTH = 130

function F.ensureBlock(view)
    if view.block ~= nil then return view.block or nil end
    local block = UI.Panel(view.root, {})
    view.block = block or false
    view.root.filters = block
    if block == nil then return nil end
    block.levelLabel = UI.Label(block, { font = "small", color = "text.mid" })
    F.call(block.levelLabel, "SetWordWrap", false)
    if block.levelLabel then block.levelLabel:SetResolver(TEXT.levelRange) end
    block.range = UI.LevelRange(block, {
        onChange = function(lo, hi) F.setLevels(view, lo, hi) end })
    block.rarityLabel = UI.Label(block, { font = "small", color = "text.mid" })
    F.call(block.rarityLabel, "SetWordWrap", false)
    if block.rarityLabel then block.rarityLabel:SetResolver(TEXT.rarity) end
    -- The list is filled at its first open (F.fillRarity): until then the field names the
    -- pick and builds no row.
    block.rarity = UI.Dropdown(block, { dynamic = true, items = {}, width = F.RARITY_WIDTH,
        height = F.control(), emptyText = function() return F.rarityWord(view) end,
        onSelect = function(id) F.setRarity(view, id) end })
    if block.rarity ~= nil then
        local open = block.rarity.Open
        block.rarity.Open = function(self)
            F.fillRarity(view)
            return open(self)
        end
    end
    block.usable = UI.CheckBox(block, { row = true, text = TEXT.usableItems,
        onToggle = function(on) F.setFlag(view, "usable", on) end })
    -- The Browse pane's Reset: the search, the category and the filters let go together,
    -- as Show all lets them go, and pressable only while one of them is set.
    block.reset = UI.Button(block, { kind = "secondary", fit = true, height = F.control(),
        onClick = function() F.showAll(view) end })
    if block.reset then block.reset:SetWords(TEXT.reset) end
    F.syncBlock(view)
    return block
end

-- The block's height: two captions over their controls, then the check row and the
-- Reset row, each separated as the field rows are.
function F.blockHeight(view)
    if view.blockNeed == nil then
        local md, sm, xs = F.space("md", 8), F.space("sm", 4), F.space("xs", 2)
        local probe = F.probe(view, "small")
        F.call(probe, "SetResolver", TEXT.levelRange)
        local caption = math.ceil(F.textHeight(probe, 12))
        local ctrl = F.control()
        view.blockCaption = caption
        view.blockNeed = md + 2 * (caption + xs + ctrl + sm) + ctrl + sm + ctrl + md
    end
    return view.blockNeed
end

-- The Browse pane's BrowseResetButton_OnUpdate: Reset is pressable while the search, the
-- category, a held link or a filter is set.
function F.paintReset(view)
    local block = view.block
    local reset = block and block.reset
    if not reset then return end
    local owed = view.query ~= "" or view.node ~= nil or view.linkId ~= false
        or F.filtersOn(view)
    if reset._mkOwed ~= owed then
        reset._mkOwed = owed
        F.call(reset, "SetUIEnabled", owed)
    end
end

function F.layoutBlock(view, width)
    local block = view.block
    if not block then return end
    local md, sm, xs = F.space("md", 8), F.space("sm", 4), F.space("xs", 2)
    local ctrl, caption = F.control(), view.blockCaption or 14
    local inner = math.max(1, width - 2 * md)
    local y = md
    F.line(block.levelLabel, block, md, -(y + caption / 2), inner)
    y = y + caption + xs
    F.place(block.range, block, md, -y, nil, ctrl)
    y = y + ctrl + sm
    F.line(block.rarityLabel, block, md, -(y + caption / 2), inner)
    y = y + caption + xs
    F.place(block.rarity, block, md, -y, math.min(inner, F.RARITY_WIDTH), ctrl)
    y = y + ctrl + sm
    F.place(block.usable, block, md, -y, inner, ctrl)
    y = y + ctrl + sm
    local resetW = tonumber(F.call(block.reset, "FitWidth")) or 64
    F.place(block.reset, block, md, -y, math.min(inner, resetW), ctrl)
    F.paintReset(view)
end

-- The controls show the state: a Clear lands here.
function F.syncBlock(view)
    local block = view.block
    if not block then return end
    local f = view.f
    if block.range then
        local lo, hi = block.range:Range()
        if lo ~= f.minLevel or hi ~= f.maxLevel then block.range:SetRange(f.minLevel, f.maxLevel) end
    end
    local drop = block.rarity
    if drop ~= nil then
        if view.rarityItems == nil then
            if view.rarityShown ~= f.rarity then
                view.rarityShown = f.rarity
                pcall(drop.SetItems, drop, {}, nil)
            end
        else
            F.fillRarity(view)
        end
    end
    if block.usable ~= nil and block.usable:GetChecked() ~= f.usable then
        block.usable:SetChecked(f.usable)
    end
    F.paintReset(view)
end

-- The Rarity list's items, All then each quality the client names in plain words, as the
-- client's own radio draws them; made again where the offered qualities moved.
function F.fillRarity(view)
    local drop = view.block and view.block.rarity
    if not drop then return end
    local f = view.f
    local qualities = F.offeredQualities(view.fset)
    local offered = table.concat(qualities, ",")
    if view.rarityItems == nil or view.rarityFor ~= offered then
        local items = { { id = -1, text = TEXT.filterAll } }
        for _, q in ipairs(qualities) do items[#items + 1] = { id = q, untrusted = TEXT.quality(q) } end
        view.rarityItems, view.rarityFor = items, offered
        pcall(drop.SetItems, drop, items, f.rarity)
    elseif drop:Selected() ~= f.rarity then
        drop:Select(f.rarity, true)
    end
end

-- The Rarity pick's words: All, or the quality picked.
function F.rarityWord(view)
    local q = view.f.rarity
    if q == -1 then return TEXT.filterAll() end
    return TEXT.quality(q) or TEXT.filterAll()
end

-- ── The row menu ────────────────────────────────────────────────────────────
--
-- A right-click on a row picks it, then opens the kit's menu at the pointer: the band's
-- own presses on that item, each only where it acts. Nothing here buys, posts or queries.

function F.onContext(view, id)
    if id == nil or market.state() ~= "open" then return end
    local entries = F.menuEntries(view, id)
    if #entries == 0 then return end
    local menu = F.ensureMenu(view)
    if menu == nil then return end
    view.menuFor = id
    F.call(menu, "Open", entries, nil)
end

-- One handle a mount, kept on its root where the frame walk finds it; the kit holds the
-- one frame every handle opens.
function F.ensureMenu(view)
    if view.menu ~= nil then return view.menu or nil end
    local menu = type(UI.Menu) == "function" and UI.Menu(view.root, {}) or nil
    view.menu = type(menu) == "table" and menu or false
    view.root.menu = view.menu or nil
    return view.menu or nil
end

function F.closeMenu(view)
    if view.menuFor == nil then return end
    view.menuFor = nil
    local menu = view.menu
    if menu and F.call(menu, "IsOpen") == true then F.call(menu, "Close") end
end

-- Add (naming the list where the player keeps several) unless the item is on the list an
-- add fills; Show in Shopping where a list holds it; Show in Auctioning where the player
-- carries some. A caption naming a list is a string, which the menu writes through the
-- sanitized setter; the others are resolvers.
function F.menuEntries(view, id)
    local entries = view.menuList
    if entries == nil then
        entries = {}
        view.menuList = entries
        view.menuAdd = { onPress = function() F.menuPress(view, "add") end }
        view.menuShop = { onPress = function() F.menuPress(view, "shopping") end,
            text = TEXT.showShopping }
        view.menuGo = { onPress = function() F.menuPress(view, "auctioning") end,
            text = TEXT.showAuctioning }
    end
    for k = #entries, 1, -1 do entries[k] = nil end
    local held = F.listsHolding(id)
    local target = F.targetList()
    local onTarget = held ~= nil and (target == nil or held.names[target] == true)
    if not onTarget then
        view.menuAdd.text = target ~= nil and TEXT.menuAddTo(target) or TEXT.add
        entries[#entries + 1] = view.menuAdd
    end
    if held ~= nil and F.canGo("shopping") then entries[#entries + 1] = view.menuShop end
    if F.itemCounts(id) > 0 and F.canGo("auctioning") then
        entries[#entries + 1] = view.menuGo
    end
    -- The star, where the alerts loaded (PriceAlerts.lua) and one figure describes the item.
    if view.chips ~= nil and F.starOffered(id) then
        view.menuStar = view.menuStar or { onPress = function() F.menuPress(view, "star") end }
        view.menuStar.text = F.isStarred(id) and TEXT.unstar or TEXT.star
        entries[#entries + 1] = view.menuStar
    end
    return entries
end

function F.menuPress(view, what)
    local id = view.menuFor
    F.closeMenu(view)
    if id == nil then return end
    if what == "add" then
        F.addToList(view, id)
    elseif what == "star" then
        local ok, why = F.setStar(id, not F.isStarred(id))
        view.refusal = not ok and type(why) == "string" and { id = id, text = why, code = "star" } or nil
        F.onAlerts(view)
    elseif what == "shopping" then
        F.showInShopping(view, F.listsHolding(id))
    else
        F.showInAuctioning(id)
    end
end

-- ── States ──────────────────────────────────────────────────────────────────

-- Nothing shown, worded by the filter in force: the client's filters (`filters`) where they
-- leave out what the rest keeps, named where one alone does, and Clear filters lifts them
-- alone; else the search, and Show all clears every filter.
function F.noMatchModel(view, filters)
    local model = {
        titleResolver = TEXT.noMatchTitle,
        becauseResolver = function()
            local pending = F.namesMatching(view)
            if pending > 0 then return TEXT.noMatchLoading(pending) end
            if filters then return TEXT.noMatchFilters(view.categoryWord, F.blameWord(view)) end
            -- With no search, the picked category is what holds nothing.
            if view.node ~= nil and view.query == "" and view.linkId == false then
                return TEXT.categoryEmpty(view.categoryWord)
            end
            return TEXT.noMatch(view.categoryWord)
        end,
        nextResolver = function()
            if F.namesMatching(view) > 0 then return TEXT.noMatchLoadingNext() end
            return nil
        end,
    }
    if filters then
        model.action = { captionResolver = TEXT.filterClear,
            onClick = function() F.clearFilters(view) end }
    else
        model.action = { captionResolver = TEXT.showAll, onClick = function() F.showAll(view) end }
    end
    return model
end

-- The no-match a filtered view stands: the client's filters' where the model says they
-- leave out every row the search and the category keep, else the search's.
function F.noMatchFor(view, blame)
    if blame == nil then blame = F.blame(view) end
    if blame ~= nil and blame ~= "search" and blame ~= "reading" then return view.noMatchFilters end
    return view.noMatch
end

-- The names still loading where they decide what is shown: under a text search or the
-- name order.
function F.namesWaiting(view)
    local byName = F.call(view.list, "SortKey") == "item"
    if view.query == "" and not byName then return 0 end
    local pending = market.namesPending()
    return type(pending) == "number" and pending or 0
end

-- The names still loading where they decide whether a row is shown at all: under a text
-- search alone, since the name order only orders the rows a pick keeps.
function F.namesMatching(view)
    if view.query == "" then return 0 end
    return F.namesWaiting(view)
end

F.OFF = { titleResolver = TEXT.offTitle, becauseResolver = TEXT.off }
F.NO_POOL = { titleResolver = TEXT.noPoolTitle, becauseResolver = TEXT.noPool }
F.IDENTITY = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.identity }

-- Whether no reading names this character's realm (CraftQueue.lua's `identity` cause):
-- no source of any kind can open, whatever would price the realm.
function F.identityUnread()
    local fn = BBB.CraftNoFiguresCause
    if type(fn) ~= "function" then return false end
    local ok, cause = pcall(fn, BBB)
    return ok and cause == "identity"
end
-- An install the desktop app writes: its prices load on their own while a live slot can
-- still carry them in this session (the rung /bbb status words), else at the next
-- /reload; where a scan can run, it prices the realm at once. A Classic realm the app has
-- not planned yet waits on the next /reload or logout first, the status row's rung too.
function F.appNext()
    if F.answers("LiveSlotsCanLoad") then return TEXT.closedAppLive() end
    return TEXT.closedAppReload()
end

function F.appScanNext()
    if F.answers("RealmAwaitsFlush") then return TEXT.closedAppScanFlush() end
    if F.answers("LiveSlotsCanLoad") then return TEXT.closedAppScanNext() end
    return TEXT.closedAppReload()
end

F.APP = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.closedApp,
    nextResolver = F.appNext }
F.APP_SCAN = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.closedApp,
    nextResolver = F.appScanNext }

-- Where FirstOpen.lua loaded, the same states carry their press: Reload, which reads a
-- delivery the desktop app has written, and the words name the press instead of the
-- command. The scan keeps its clause on every rung.
function F.appPressNext()
    if F.answers("LiveSlotsCanLoad") then return TEXT.closedAppLive() end
    return TEXT.closedAppPress()
end

function F.appScanPressNext()
    if F.answers("RealmAwaitsFlush") then return TEXT.closedAppScanFlush() end
    if F.answers("LiveSlotsCanLoad") then return TEXT.closedAppScanNext() end
    return TEXT.closedAppScanPress()
end

F.APP_PRESS = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.closedApp,
    nextResolver = F.appPressNext }
F.APP_SCAN_PRESS = { titleResolver = TEXT.closedTitle, becauseResolver = TEXT.closedApp,
    nextResolver = F.appScanPressNext }

-- THE RELOAD PRESS: C_UI.Reload and ReloadUI are restricted to a hardware event, so it
-- runs synchronously from the player's own click through BBB:RequestSync, as the Scan
-- tab's Save now does (its announcement and the warning that a running scan loses what it
-- has not banked),
-- and a fight greys it with the same words: the two combat edges repaint it
-- (F.watchFight; PLAYER_REGEN_DISABLED fires before InCombatLockdown answers true), and a
-- click that meets a fight repaints it greyed.
F.fight = { fighting = false, watch = nil }

function F.inFight()
    if F.fight.fighting then return true end
    local kit = BBB.ActionKit
    return type(kit) == "table" and type(kit.inCombat) == "function" and kit.inCombat("open")
        and true or false
end

function F.reloadAction(view)
    local action = view.reloadAction
    if action == nil then
        action = { captionResolver = TEXT.reload,
            reasonFallback = "Not while you're in combat." }
        action.onClick = function()
            if F.inFight() then
                F.repaintPresses(view)
                return
            end
            if type(BBB.RequestSync) == "function" then pcall(BBB.RequestSync, BBB) end
        end
        view.reloadAction = action
    end
    action.reason = F.inFight() and "AH_TAB_SYNC_TIP_COMBAT" or nil
    F.watchFight()
    return action
end

-- The app state standing on `view`'s table, painted again with its presses' reasons.
function F.repaintPresses(view)
    local ok, variant, held = pcall(view.list.HostState, view.list)
    if not ok or held == nil or (held ~= view.appPress and held ~= view.appScanPress) then
        return
    end
    F.appPressModel(view, held == view.appScanPress)
    F.call(view.list, "SetState", variant, held)
end

function F.watchFight()
    if F.fight.watch ~= nil then return end
    F.fight.watch = false
    local create = _G.CreateFrame
    if type(create) ~= "function" then return end
    local ok, frame = pcall(create, "Frame")
    if not ok or type(frame) ~= "table" or type(frame.SetScript) ~= "function"
        or type(frame.RegisterEvent) ~= "function" then
        return
    end
    frame:SetScript("OnEvent", function(_, event)
        F.fight.fighting = event == "PLAYER_REGEN_DISABLED"
        for _, view in pairs(views) do
            if F.visible(view) then pcall(F.repaintPresses, view) end
        end
    end)
    pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_DISABLED")
    pcall(frame.RegisterEvent, frame, "PLAYER_REGEN_ENABLED")
    F.fight.watch = frame
end

-- The app states' model with its press.
function F.appPressModel(view, sweep)
    local key = sweep and "appScanPress" or "appPress"
    local model = view[key]
    if model == nil then
        model = {}
        for k, v in pairs(sweep and F.APP_SCAN_PRESS or F.APP_PRESS) do model[k] = v end
        view[key] = model
    end
    model.action = F.reloadAction(view)
    return model
end

-- The closed state's words, by what this install can be priced by. The enumeration has
-- already said no source is open; these answers only say why, and what would open one.
function F.closedModel(view)
    if F.identityUnread() then return "empty", F.IDENTITY end
    local sweep = F.answers("HasSweepLane")
    local scanModel = view.scanModel
    if not F.answers("CanReceivePriceDelivery") then
        if sweep then return "empty", scanModel end
        return "unsupported", F.NO_POOL
    end
    if not F.answers("IsStandalone") then
        if BBB.FIRST_OPEN == true then return "empty", F.appPressModel(view, sweep) end
        return "empty", sweep and F.APP_SCAN or F.APP
    end
    if sweep then return "empty", scanModel end
    -- No scan can run here, so only a delivery could price this realm.
    return "empty", F.APP
end

-- The table's own state for what the model says: switched off, closed, a raise, or a
-- search that matches nothing. The first build's working state is the model's.
function F.paintState(view)
    local state = market.state()
    if state == "building" then return end
    local variant, model = nil, nil
    if state == "off" then
        variant, model = "empty", F.OFF
    elseif state == "closed" then
        variant, model = F.closedModel(view)
    elseif state == "error" then
        variant = "error"
        model = type(UI.StateModel) == "function" and UI.StateModel("error", SECTION_ID) or nil
    elseif state == "open" then
        local rows, shown = market.counts(view.p)
        if view.mode == "starred" and shown == 0 and view.query == "" and view.starredNone
            and not next(view.p.idSet or {}) then
            variant, model = "empty", view.starredNone
        elseif rows > 0 and F.filtering(view) then
            local blame = F.blame(view)
            -- Rows still read may list: the model's working state stands.
            if blame == "reading" then return end
            variant, model = "empty", F.noMatchFor(view, blame)
        end
    end
    local ok, heldVariant, heldModel = pcall(view.list.HostState, view.list)
    -- A no-match held again is said again: its words follow the search and the category
    -- picked since.
    if ok and heldVariant == variant and heldModel == model and not F.saysFilters(view, model) then
        return
    end
    -- Over an open model only the model stands the working state (its reading of the
    -- filters' facts), and only the model takes it down.
    if ok and heldVariant == "working" and state == "open" then return end
    F.call(view.list, "SetState", variant, model)
end

function F.filtering(view)
    return view.query ~= "" or view.linkId ~= false or view.nodeKey ~= false
        or F.filtersOn(view) or view.mode == "starred"
end

-- Whether `model` is one of the mount's no-match states, whose words read the view.
function F.saysFilters(view, model)
    return model ~= nil and (model == view.noMatch or model == view.noMatchFilters)
end

-- ── The toolbar's stamp ─────────────────────────────────────────────────────

-- "4,179 items", the names still loading after it where they decide what is shown.
-- Nothing while no model is open: a count of nothing is not a fact. Only rows from one
-- finite source, which carry no age of their own, take the source's age after the count
-- ("4,179 items · updated 3 m ago"); rows that say their own ages (the Updated column,
-- the compact subline) and rows a rebuild is re-reading take the count alone, and the
-- hover names each source. Its forms, longest first, for a row too short for the
-- whole: the names loading yield first, then the count; an age that is the rows' only
-- one is never given up.
function F.metaForms(view)
    local forms = view.metaForms
    if forms == nil then
        forms = {}
        view.metaForms = forms
    end
    for k = #forms, 1, -1 do forms[k] = nil end
    view.metaAged, view.metaShown = false, nil
    if market.state() ~= "open" then return forms end
    if view.mode == "deals" and view.dp ~= nil then
        -- With no row the list's own state says why; a count of nothing is not a fact.
        if view.dp.phase == "open" and view.dp:count() > 0 then
            forms[1] = TEXT.dealsCount(view.dp:count(), view.dp.stale)
            if view.dp.stale > 0 then forms[2] = TEXT.dealsCount(view.dp:count()) end
        end
        return forms
    end
    local rows, shown, _, _, newest = market.counts(view.p)
    if rows <= 0 then return forms end
    view.metaShown = shown
    local count = TEXT.meta(rows, shown)
    local phrase = nil
    if (view.set == "wide" or view.oneSource) and not view.rebuilding and newest ~= nil then
        phrase = BBB:PriceAgeText(newest, nil, true)
        if type(phrase) ~= "string" or phrase == "" then phrase = nil end
    end
    -- The count and the rows' one age, the form before the age alone: F.searchWidth makes
    -- room for it.
    view.metaAged = phrase ~= nil
    local both = phrase and TEXT.join(count, phrase) or count
    local pending = F.namesWaiting(view)
    if pending > 0 then forms[#forms + 1] = TEXT.join(both, TEXT.names(pending)) end
    forms[#forms + 1] = both
    if phrase then forms[#forms + 1] = phrase end
    return forms
end

function F.metaText(view)
    return F.metaForms(view)[1] or ""
end

-- The longest form inside `room`, drawn; answers the width it takes (the shortest form,
-- cut, where none fits).
function F.fitMeta(view, room)
    local forms = view.metaForms or {}
    local meta = view.meta
    for k = 1, #forms do
        F.call(meta, "SetUntrusted", forms[k])
        local width = math.ceil(F.textWidth(meta))
        if width <= room or k == #forms then return math.max(1, math.min(width, room)) end
    end
    F.call(meta, "SetUntrusted", "")
    return 1
end

-- The stamp's hover, in the row hover's shape: each open source's name and its count on
-- one line, its age under it (the newest and the oldest where its rows' ages differ),
-- then the items no source prices. Only the head while a rebuild re-reads the rows: the
-- counts describe the model being replaced.
function F.stampEnter(view, owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.SetOwner) ~= "function"
        or type(tip.AddLine) ~= "function" or type(tip.Show) ~= "function" then
        return
    end
    pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
    F.tipLine(tip, TEXT.stampHead(), "title")
    pcall(F.stampBody, view, tip)
    pcall(tip.Show, tip)
end

-- The client's own fade where the tooltip has one, and only while the stamp owns it.
function F.stampLeave(owner)
    local tip = _G.GameTooltip
    if type(tip) ~= "table" or type(tip.Hide) ~= "function" then return end
    if type(tip.GetOwner) == "function" then
        local ok, current = pcall(tip.GetOwner, tip)
        -- An owner the client will not name is not ours to hide.
        if ok and current ~= nil then
            current = BBB.PlainValue(current)
            if current == nil or current ~= owner then return end
        end
    end
    if type(tip.FadeOut) == "function" and pcall(tip.FadeOut, tip) then return end
    pcall(tip.Hide, tip)
end

-- One line of ours by role, through the kit's one tooltip writer (UI.TooltipLine: the
-- client's white title, a pair's label and figure, a note); plain where a build has none.
function F.tipLine(tip, text, role, indent, figure)
    if type(text) ~= "string" or text == "" then return end
    if type(UI.TooltipLine) == "function" then
        UI.TooltipLine(tip, role, text, figure, indent)
        return
    end
    pcall(tip.AddLine, tip, indent and ("  " .. text) or text)
end

-- One source: its name (text.mid) and its count at the tooltip's right edge (white), its
-- age under it (text.low, indented), as the row hover writes a figure and its age.
function F.tipSource(tip, name, rows, age)
    local count = TEXT.meta(rows, rows)
    if type(tip.AddDoubleLine) == "function" then
        F.tipLine(tip, name, "pair", nil, count)
    else
        F.tipLine(tip, TEXT.join(name, count), "pair")
    end
    F.tipLine(tip, age, "note", true)
end

function F.stampBody(view, tip)
    if market.state() ~= "open" or view.rebuilding then return end
    local rows, _, unpriced, perSource = market.counts(view.p)
    if rows <= 0 or type(perSource) ~= "table" then return end
    local delivered, continuous = perSource.delivered or {}, perSource.continuous or {}
    local deliveredRows = (delivered.rows or 0) + (continuous.rows or 0)
    if deliveredRows > 0 then
        local entry = (continuous.rows or 0) > 0 and continuous or delivered
        local stamp = entry.stamp
        if type(stamp) == "table" and not stamp.asOf and stamp.source ~= "continuous" then
            -- No clock dates these rows: their age is the delivery's own ("delivered 3 h
            -- ago"), which names the source itself and heads the line in place of it.
            local fetched = F.agePhrase(stamp, false)
            F.tipSource(tip, fetched and UI.OpenOnCapital(fetched) or TEXT.sourceDelivered(),
                deliveredRows, nil)
        else
            -- BootyBayBroker Data's prices read as a continuous delivery: named here.
            local name = F.answers("PackagedPricesOpen") and TEXT.sourcePackaged()
                or TEXT.sourceDelivered()
            F.tipSource(tip, name, deliveredRows, F.sourceAge(entry))
        end
    end
    local scan = perSource.scan
    if type(scan) == "table" and (scan.rows or 0) > 0 then
        F.tipSource(tip, TEXT.sourceScan(), scan.rows, F.sourceAge(scan))
    end
    local peer = perSource.peer
    local stamp = type(peer) == "table" and peer.stamp or nil
    if (peer and peer.rows or 0) > 0 and type(stamp) == "table" then
        -- Another player's name, off an addon message: echoed safely, as the tooltip does.
        local from = type(stamp.peerFrom) == "string" and BBB.SafeEcho(stamp.peerFrom, 48) or ""
        if from ~= "" then F.tipSource(tip, TEXT.sourcePeer(from), peer.rows, F.sourceAge(peer)) end
    end
    if (unpriced or 0) > 0 then F.tipLine(tip, TEXT.unpriced(unpriced), "note") end
    -- The rows the filters leave out until their facts are read.
    local pending = F.pending(view)
    if pending > 0 then F.tipLine(tip, TEXT.filterPending(pending), "note") end
end

-- A source's age with no source word (the line above it names the source): its newest
-- row's, or the newest and the oldest where they differ.
function F.sourceAge(entry)
    local newest = entry.stamp
    if type(newest) ~= "table" then return nil end
    local oldest = entry.oldest
    if type(oldest) == "table" then
        local a, b = F.agePhrase(newest, true), F.agePhrase(oldest, true)
        if a ~= nil and b ~= nil and a ~= b then return TEXT.span(a, b) end
    end
    return F.agePhrase(newest, false)
end

-- One stamp's still phrase read as a delivery's, so it carries no source word; `bare`
-- drops its verb for the span.
F.AGE_QUOTE = {}

function F.agePhrase(stamp, bare)
    local q = F.AGE_QUOTE
    q.source = stamp.source == "continuous" and "continuous" or "delivered"
    q.asOf, q.fetchedAt, q.fromScan = stamp.asOf, stamp.fetchedAt, false
    local ok, text = pcall(BBB.PriceAgeText, BBB, q, nil, true, bare)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

function F.paintMeta(view)
    F.metaForms(view)
    F.call(view.meta, "SetUntrusted", view.metaForms[1] or "")
end

-- ── Painting ────────────────────────────────────────────────────────────────

-- Everything but the rows, which the model binds: the state, the toolbar, the category
-- list, the column set and the band.
function F.paint(view)
    if not F.visible(view) then
        view.dirty = true
        return false
    end
    view.dirty = false
    local state = market.state()
    -- A released model reads "idle" until its rebuild starts: the open chrome stays.
    view.noSource = state == "closed" or state == "off" or state == "error"
    -- The classes are the model's: read again when a build swapped in or closed.
    if view.categoriesOwed then
        view.categoriesOwed = false
        F.fillCategories(view)
    end
    F.applyColumns(view, (F.size(view)))
    F.paintState(view)
    if view.mode == "deals" then F.paintDealState(view) end
    F.paintMeta(view)
    F.paintReset(view)
    view.byDayHeld = F.askByDay(view)
    F.paintBand(view)
    F.paintPresses(view)
    if view.page ~= nil then F.call(view.itemPage, "Refresh") end
    pcall(F.layout, view)
    F.armRetraction(view)
    return true
end

-- A mount refresh (the window's repaint edge, a show, the retraction): the model checks
-- its open sources, the rows on screen re-read their quotes, then the rest is painted.
function F.refresh(view)
    if not F.visible(view) then
        view.dirty = true
        return false
    end
    pcall(market.validate)
    F.call(view.list, "Refresh")
    return F.paint(view)
end

-- One repaint at the deadline of the earliest open finite window, while a model is open:
-- an open market with no row still says the source is open, and its deadline ends that.
function F.armRetraction(view)
    local drawn = market.state() == "open"
    if drawn and type(UI.ArmPriceRetraction) == "function" then
        pcall(UI.ArmPriceRetraction, view.root, view.retract, true)
    elseif type(UI.StandDownPriceRetraction) == "function" then
        pcall(UI.StandDownPriceRetraction, view.root)
    end
end

-- A swap after the one that took the selected item away: the item is picked again where
-- the model holds it again, else let go, so the band never names an item no row is.
function F.settleGone(view)
    if view.goneFresh then
        view.goneFresh = false
        return
    end
    local id = view.goneId
    if id == nil then return end
    view.goneId = nil
    local p = view.p
    if p ~= nil and p:indexOfId(id) ~= nil then F.call(view.list, "SetSelection", { id }) end
end

-- The words that change the row set: the classes and the gone item are read again there.
F.RESET_REASONS = { swap = true, closed = true, released = true, error = true }

-- The model's word that something moved: the visible mounts repaint, the hidden ones
-- wait for their show. Names landing move only the stamp, once a frame. A rebuild's
-- refresh latches the stamp to the count alone until the model swaps, closes, releases
-- or raises.
F.onModel = function(reason, provider, id)
    -- A model stood once this session: an idle one after it was released, not never built.
    if reason == "swap" then F.swapped = true end
    if F.RESET_REASONS[reason] then F.TREE.gen = F.TREE.gen + 1 end
    for _, view in ipairs(views) do
        if reason == "gone" then
            if provider == view.p and view.mode ~= "deals" then
                if view.menuFor == id then F.closeMenu(view) end
                view.goneId, view.goneFresh, view.selectedId = id, true, nil
                view.selectedAt, view.refusal = nil, nil
                if F.visible(view) then F.paint(view) else view.dirty = true end
            end
        elseif reason == "names" then
            F.onNames(view)
        elseif reason == "facts" then
            -- The model handed the list back from its reading: the state, the stamp and the
            -- layout alone, since a change of the frames' own may still be painting.
            if provider == view.p then
                if F.visible(view) then
                    F.paintState(view)
                    F.paintMeta(view)
                    pcall(F.layout, view)
                else
                    view.dirty = true
                end
            end
        elseif reason == "progress" then
            -- A first build out of the closed state brings the open chrome back with
            -- its working state; under the bar, its count follows it.
            if view.noSource and market.state() == "building" then
                if F.visible(view) then F.paint(view) else view.dirty = true end
            elseif F.visible(view) and F.call(view.list, "StateVariant") == "working" then
                local state = view.list.stateView
                if type(state) == "table" then
                    F.call(state.because, "Refresh")
                    -- Over an open model the title counts the filters' rows still read.
                    if market.state() == "open" then F.call(state.title, "Refresh") end
                end
            end
        else
            if reason == "refresh" then
                -- An empty build has already swapped by its refresh: nothing is re-read.
                local done, total = market.progress()
                if type(done) == "number" and type(total) == "number" and done < total then
                    view.rebuilding = true
                end
            elseif F.RESET_REASONS[reason] then
                view.rebuilding, view.categoriesOwed, view.selectedAt = false, true, nil
                if reason == "swap" then
                    -- The menu goes with an item that left the data.
                    if view.menuFor ~= nil and (view.p == nil
                        or view.p:indexOfId(view.menuFor) == nil) then
                        F.closeMenu(view)
                    end
                    F.settleGone(view)
                elseif reason ~= "error" then
                    view.goneId, view.goneFresh = nil, false
                end
                if reason == "closed" or reason == "error" then view.enterOwed = nil end
            end
            if F.visible(view) then F.paint(view) else view.dirty = true end
            -- The slash's Enter, owed to the first build: the sole match is picked. A
            -- pointer resting on a row hears its new figures from the model's own
            -- re-read (M.refreshVisible on a tick, M.restore at a swap).
            if reason == "swap" then F.settleEnter(view) end
        end
    end
end

-- Names landing move the stamp's names part at most once a follow-up's beat (a count
-- changing every frame cannot be read), and at once when the last one lands.
function F.onNames(view)
    -- The names a search matches by are re-masked after this word, within its turn: the
    -- slash's owed Enter looks on the next frame.
    if view.enterOwed then
        view.enterFn = view.enterFn or function() F.settleEnter(view) end
        if not BBB.ClientAfter(0, view.enterFn) then F.settleEnter(view) end
    end
    F.recount(view)
    if not F.visible(view) or view.metaFn == nil then return end
    -- Under the client's filters a re-mask after a fact was read moves the stamp's count.
    if view.query == "" and F.call(view.list, "SortKey") ~= "item" and not F.filtersOn(view) then
        return
    end
    local pending = market.namesPending()
    if type(pending) == "number" and pending <= 0 then
        F.paintNames(view)
        return
    end
    -- A re-mask that moved the rows the stamp counts is drawn in its own turn; the re-mask
    -- itself comes at most once a beat.
    local _, shown = market.counts(view.p)
    if view.metaShown ~= nil and shown ~= view.metaShown then
        F.paintNames(view)
        return
    end
    if view.metaArmed then return end
    view.metaArmed = true
    local beat = math.max(0, tonumber(BBB.MARKET_NAME_RESORT_SECONDS) or 1)
    if not BBB.ClientAfter(beat, view.metaFn) then view.metaFn() end
end

-- What names landing move: the stamp, and under the client's filters the table's own
-- state, since a re-mask after a name can move what leaves the view empty from the search
-- to a filter.
function F.paintNames(view)
    F.paintMeta(view)
    if F.filtersOn(view) then F.paintState(view) end
    pcall(F.layout, view)
end

-- A name landing can class an item the build counted unclassed, moving its category's
-- count with no swap: the counts are summed again at most once a follow-up's beat while
-- names arrive, and at once when the last one lands, and drawn again where the sum moved.
function F.recount(view)
    local pending, now = market.namesPending(), F.frameNow()
    local beat = math.max(0, tonumber(BBB.MARKET_NAME_RESORT_SECONDS) or 1)
    if type(pending) == "number" and pending > 0 and now ~= nil and view.recountAt ~= nil
        and now - view.recountAt < beat then
        return
    end
    view.recountAt = now
    local sum = F.countSum()
    if sum == nil or sum == view.countSum then return end
    if F.visible(view) then
        F.fillCategories(view)
    else
        view.categoriesOwed, view.dirty = true, true
    end
end
market.onChange(F.onModel)

-- ── Views: All, Deals and Starred (Retail and WoW Forever) ─────────────────
--
-- Where MarketDeals.lua loaded, a chip row under the title: All, the Market as it stands;
-- Deals, the held items whose min buyout pays the player's minimum profit, a list of its own
-- the model fills; Starred, the Market held to the items the player starred, where the
-- alerts are offered. It shares the Category field's row where that stands, else takes a row
-- of its own. Its right end carries the presses on what is picked: Shop these, in Deals, and
-- Details, the item page (UI/MarketItem.lua). Nothing here buys, posts or asks the house.

TEXT.chipAll = function() return label("MARKET_CHIP_BROWSE", "Browse") end
TEXT.chipDeals = function() return label("MARKET_CHIP_DEALS", "Deals") end
TEXT.chipStarred = function() return label("MARKET_CHIP_STARRED", "Starred") end
TEXT.chipDealsHint = function()
    return label("MARKET_CHIP_DEALS_HINT",
        "Items you can buy at the min buyout and sell at auction or to a merchant for at least"
        .. " your minimum profit.")
end
TEXT.shop = function() return label("MARKET_SHOP_THESE", "Shop these") end
TEXT.details = function() return label("MARKET_DETAILS", "Details") end
TEXT.back = function() return label("MARKET_BACK", "Back") end
TEXT.colProfit = function() return label("MARKET_COL_PROFIT", "Profit") end
TEXT.colProfitHint = function()
    return label("MARKET_COL_PROFIT_HINT", "What one brings, less its min buyout.")
end
TEXT.flip = function() return label("MARKET_DEAL_FLIP", "Flip") end
TEXT.vendor = function() return label("MARKET_DEAL_VENDOR", "Vendor") end
TEXT.flipHint = function()
    return label("MARKET_DEAL_FLIP_HINT", "Market value after the house's cut, less the min buyout.")
end
TEXT.vendorHint = function()
    return label("MARKET_DEAL_VENDOR_HINT", "What a merchant pays, less the min buyout.")
end
TEXT.oneCheap = function() return label("MARKET_DEAL_ONE_CHEAP", "one cheap listing") end
TEXT.oneCheapHint = function()
    return label("MARKET_DEAL_ONE_CHEAP_HINT",
        "One listing is far below the usual price and may already be gone.")
end
TEXT.unproven = function() return label("MARKET_DEAL_UNPROVEN", "unconfirmed") end
TEXT.unprovenHint = function()
    return label("MARKET_DEAL_UNPROVEN_HINT",
        "Sell one to a merchant to confirm its vendor price. \"Shop these\" adds only one"
            .. " unconfirmed deal at a time.")
end
TEXT.dealsReading = function() return label("MARKET_DEALS_READING", "Finding deals") end
TEXT.dealsNoneTitle = function() return label("MARKET_DEALS_NONE_TITLE", "No deals right now") end
TEXT.dealsNone = function()
    local least = (BBB.MarketDeals and BBB.MarketDeals.minProfit(BBB)) or nil
    local money = least and F.ask("FormatChatMoney", least) or nil
    if type(money) ~= "string" then return label("MARKET_DEALS_NONE_PLAIN",
        "Nothing pays your minimum profit.") end
    return BBB.FormatLabel("MARKET_DEALS_NONE", "Nothing pays your minimum profit of %s.", money)
end
TEXT.dealsStaleTitle = function() return label("MARKET_DEALS_STALE_TITLE", "No fresh deals") end
TEXT.dealsStale = function()
    return label("MARKET_DEALS_STALE", "Deals use prices from the last hour.")
end
TEXT.dealsStaleHouse = function()
    return label("MARKET_DEALS_STALE_HOUSE", "Scan the auction house.")
end
TEXT.scanTab = function() return label("MARKET_DEALS_SCAN_TAB", "Go to Scan") end
TEXT.shopLeft = function()
    return label("MARKET_SHOP_LEFT", "Left out: Shop these adds one unconfirmed deal at a time.")
end
TEXT.shopLeftHeld = function()
    return label("MARKET_SHOP_LEFT_HELD",
        "Left out: your deals list already holds one unconfirmed deal.")
end
TEXT.shopGone = function() return label("MARKET_SHOP_GONE", "No longer a deal.") end
TEXT.starredEmptyTitle = function()
    return label("MARKET_STARRED_EMPTY_TITLE", "No starred items")
end
TEXT.starredEmpty = function()
    return label("MARKET_STARRED_EMPTY", "Star an item from its row menu or its page.")
end
TEXT.star = function() return label("MARKET_STAR", "Star") end
TEXT.unstar = function() return label("MARKET_UNSTAR", "Unstar") end

function TEXT.dealsCount(n, stale)
    local text
    if n == 1 then
        text = BBB.FormatLabel("MARKET_DEALS_COUNT_ONE", "%s deal", TEXT.count(n))
    else
        text = BBB.FormatLabel("MARKET_DEALS_COUNT", "%s deals", TEXT.count(n))
    end
    if (stale or 0) > 0 then
        text = TEXT.join(text, BBB.FormatLabel("MARKET_DEALS_STALE_COUNT", "%s stale",
            TEXT.count(stale)))
    end
    return text
end

-- The deals list's columns: every row says its profit, min buyout and auction count, and
-- its kind and its min buyout's source and age on the subline under the item.
F.DEAL_COLUMNS = {
    { key = "item", titleId = "ITEM", cell = "item", flex = true, minWidth = 104,
        sortable = false },
    { key = "profit", titleKey = "MARKET_COL_PROFIT", titleFallback = "Profit", cell = "money",
        required = true, hint = TEXT.colProfitHint },
    { key = "buyout", titleKey = "MARKET_COL_BUYOUT", titleFallback = "Min buyout",
        cell = "money", required = true },
    { key = "auctions", titleKey = "MARKET_COL_AUCTIONS", titleFallback = "Auctions",
        cell = "num", sample = "9,999", required = true, sortable = false },
}
F.DEAL_FIELDS = { "name" }

function F.chipsOffered()
    return type(market.dealsOffered) == "function" and market.dealsOffered() == true
end

-- Whether the alerts lane's calls loaded (PriceAlerts.lua): the Starred chip and the star
-- presses stand only then.
function F.alertsOn()
    return type(BBB.IsStarred) == "function" and type(BBB.SetStarred) == "function"
        and type(BBB.StarredKeys) == "function" and type(BBB.AlertItemKey) == "function"
end

function F.buildViews(view, root)
    view.mode = "all"
    if not F.chipsOffered() or type(UI.ChipGroup) ~= "function" then return end
    local chips = UI.ChipGroup(root, { height = F.control(), selected = "all",
        chips = { { id = "all", text = TEXT.chipAll }, { id = "deals", text = TEXT.chipDeals },
            { id = "starred", text = TEXT.chipStarred } },
        onSelect = function(id) F.setMode(view, id) end })
    if chips == nil then return end
    view.chips, root.views = chips, chips
    chips:Select("all", true)
    if type(UI.AttachTooltip) == "function" and chips:Chip("deals") ~= nil then
        pcall(UI.AttachTooltip, chips:Chip("deals"), { bodyFn = TEXT.chipDealsHint })
    end
    view.dealsWorking = { titleResolver = TEXT.dealsReading }
    view.dealsNone = { titleResolver = TEXT.dealsNoneTitle, becauseResolver = TEXT.dealsNone }
    view.starredNone = { titleResolver = TEXT.starredEmptyTitle,
        becauseResolver = TEXT.starredEmpty }
    if type(market.dealsOnChange) == "function" then
        market.dealsOnChange(function() F.onDeals(view) end)
    end
    -- Chained, never claimed: the dock and Auctioning hear the same notice.
    local previous = BBB.OnScanStateChanged
    BBB.OnScanStateChanged = function(...)
        if type(previous) == "function" then pcall(previous, ...) end
        pcall(F.onScan, view)
        return true
    end
    if F.alertsOn() and type(BBB.RegisterAlertsChanged) == "function" then
        pcall(BBB.RegisterAlertsChanged, BBB, "BootyBayBrokerMarket", function() F.onAlerts(view) end)
    end
end

-- The chip row's two presses, each built the first time it would stand, so a Market opened
-- on Browse builds neither.
function F.press(view, which)
    local built = which == "shop" and "shopBuilt" or "detailsBuilt"
    if view[built] then return view[which] end
    view[built] = true
    local press
    if which == "shop" then
        press = UI.Button(view.root, { kind = "secondary", fit = true, height = F.control(),
            onClick = function() F.shopThese(view) end })
        F.call(press, "SetWords", TEXT.shop)
    else
        press = UI.Button(view.root, { kind = "secondary", fit = true, height = F.control(),
            onClick = function() F.toggleDetails(view) end })
        F.call(press, "SetWords", TEXT.details)
    end
    view[which], view.root[which] = press, press
    F.shown(press, false)
    return press
end

-- The Deals list, built the first time Deals is chosen, so a Market opened on Browse or
-- Starred builds none of it.
function F.dealList(view)
    if view.dealsBuilt then return view.dealList end
    view.dealsBuilt = true
    local root = view.root
    local deals = UI.List(root, {
        selectionMode = "multi", stateFill = true, columnsId = "marketDeals", subline = true,
        height = 240, width = 600, follow = false,
        noMatchState = {
            titleResolver = UI.ListNoMatchTitle, becauseResolver = UI.ListNoMatchText,
            nextResolver = UI.ListNoMatchNext,
            action = { captionResolver = UI.ListClearSearchCaption, onClick = function()
                F.call(view.search, "SetQuery", "")
                F.call(view.search, "ClearFocus")
            end },
        },
        emptyState = view.dealsNone,
        onSelectionChanged = function(list) F.onDealSelect(view, list) end,
        onContext = function(id) F.onContext(view, id) end,
    })
    view.dealList, root.dealList = deals, deals
    if deals == nil then return nil end
    view.dp = F.dealProvider(view)
    F.call(deals, "SetSubline", true)
    pcall(deals.SetProvider, deals, view.dp)
    F.shown(deals, false)
    if type(market.dealsMount) == "function" then market.dealsMount(deals) end
    if type(view.query) == "string" and view.query ~= "" then
        F.call(deals, "SetFilter", view.query)
    end
    return deals
end

-- An item's name from the client's own cache, for the deals list's search.
function F.dealName(id)
    local ns = _G.C_Item
    local read = type(ns) == "table" and ns.GetItemNameByID or nil
    if type(read) == "function" then
        local ok, name = pcall(read, id)
        name = ok and BBB.PlainValue(name) or nil
        if type(name) == "string" and name ~= "" then return name end
    end
    return ""
end

function F.dealProvider(view)
    local p = { columns = F.DEAL_COLUMNS, cache = UI.RowCache(F.DEAL_COLUMNS), rows = {},
        index = {}, sortKey = "profit", sortDir = "desc", filter = "", phase = "idle",
        stale = 0, defaultSort = { key = "profit", dir = "desc" }, hoverHeadKeys = { item = true } }
    local function field(i, key)
        local row = p.rows[i]
        if row == nil then return nil end
        if key == "name" then return F.dealName(row.itemId) end
        return row[key]
    end
    function p:count() return #self.index end
    function p:idFor(i)
        local row = self.rows[self.index[i]]
        return row and row.itemId or nil
    end
    function p:indexOfId(id)
        for k = 1, #self.index do
            local row = self.rows[self.index[k]]
            if row ~= nil and row.itemId == id then return k end
        end
        return nil
    end
    function p:idIsStable() return true end
    function p:sort(key, dir)
        local rule = BBB.MarketDeals
        if rule == nil or not rule.sortable(key) then return false end
        self.sortKey, self.sortDir = key, dir == "asc" and "asc" or "desc"
        rule.sort(self.rows, self.sortKey, self.sortDir)
        self.cache:InvalidateAll()
        return self:setFilter(self.filter)
    end
    function p:setFilter(text)
        self.filter = type(text) == "string" and text or ""
        return self.cache:FilterIndex(self.index, #self.rows, F.DEAL_FIELDS, self.filter, field)
    end
    function p:bind(row, i) F.bindDeal(self, row, i) end
    function p:hoverLines(id, _, write) F.dealHover(self, id, write) end
    return p
end

-- The quote shape PriceAgeText words a row's figures from.
F.DEAL_AGE = {}

-- One of the row's figures in the player's words: nil for the one the row is dated by (the
-- older of a flip's two), "own" its min buyout, "market" its market value, "row" the
-- delivered row its auction count was read in. `bare` drops the verb.
function F.dealPhrase(row, figure, bare)
    local q = F.DEAL_AGE
    q.source, q.asOf, q.fromScan, q.fetchedAt = row.source, row.asOf, row.fromScan == true,
        row.fetchedAt
    q.marketSource, q.marketAsOf = row.marketSource, row.marketAsOf
    q.rowSource, q.rowAsOf = row.rowSource, row.rowAsOf
    q.fromPeer, q.peerFrom = false, nil
    local which = nil
    if figure == "own" then
        q.source, q.asOf, q.fromScan = row.ownSource, row.ownAsOf, row.ownFromScan == true
    elseif figure == "market" or figure == "row" then
        which = figure
    end
    local ok, text = pcall(BBB.PriceAgeText, BBB, q, which, true, bare ~= false)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

function F.dealSubline(row)
    local text = row.kind == "flip" and TEXT.flip() or TEXT.vendor()
    local phrase = F.dealPhrase(row)
    if phrase then text = TEXT.join(text, phrase) end
    if row.unconfirmed then text = TEXT.join(text, TEXT.oneCheap()) end
    if row.kind == "vendor" and not row.proven then text = TEXT.join(text, TEXT.unproven()) end
    return text
end

function F.bindMoney(cell, copper)
    if cell == nil then return end
    if type(cell.BindCopper) == "function" then
        cell:BindCopper(copper)
    elseif type(cell.SetCopper) == "function" then
        cell:SetCopper(copper)
    end
end

function F.bindDeal(p, row, i)
    local model, cells = p.rows[p.index[i]], row.cells
    if model == nil or type(cells) ~= "table" then return end
    if cells.item ~= nil and type(cells.item.SetItem) == "function" then
        cells.item:SetItem(model.itemId, market.qualityOf(model.itemId))
    end
    F.bindMoney(cells.profit, model.profit)
    F.bindMoney(cells.buyout, model.buyout)
    local count = cells.auctions
    if count ~= nil then
        if type(count.BindCount) == "function" then
            count:BindCount(model.auctions)
        elseif type(count.SetUntrusted) == "function" then
            count:SetUntrusted(model.auctions and tostring(model.auctions) or "")
        end
    end
    local sub = row.subline
    if sub ~= nil and type(sub.SetUntrusted) == "function" then
        sub:SetUntrusted(F.dealSubline(model))
    end
end

function F.dealRow(p, id)
    for _, row in ipairs(p.rows) do
        if row.itemId == id then return row end
    end
    return nil
end

-- What the row's profit stands on, each figure with its own source and age, the auction
-- count by the delivered row it was read in, then what its words mean.
function F.dealHover(p, id, write)
    local row = F.dealRow(p, id)
    if row == nil or type(write) ~= "table" then return end
    local buyout = F.money(row.buyout)
    if buyout then
        write:Pair(label("SHOP_LOWEST_BUYOUT", "Min buyout"), buyout)
        write:Age(F.dealPhrase(row, "own", false))
    end
    local marketText = row.kind == "flip" and F.money(row.market) or nil
    if marketText then
        write:Pair(label("SHOP_MARKET_VALUE", "Market value"), marketText)
        write:Age(F.dealPhrase(row, "market", false))
    end
    if type(row.auctions) == "number" then
        local count = tostring(row.auctions)
        if type(BBB.GroupDigits) == "function" then count = BBB.GroupDigits(count) end
        write:Pair(label("MARKET_COL_AUCTIONS", "Auctions"), count)
        write:Age(F.dealPhrase(row, "row", false))
    end
    write:Text(row.kind == "flip" and TEXT.flipHint() or TEXT.vendorHint())
    if row.unconfirmed then write:Text(TEXT.oneCheapHint()) end
    if row.kind == "vendor" and not row.proven then write:Text(TEXT.unprovenHint()) end
end

-- The model's rows into the provider, in the order the player chose, and the list told.
function F.fillDeals(view)
    local p, list = view.dp, view.dealList
    if p == nil or list == nil or type(market.dealsRead) ~= "function" then return end
    local rows, state, stale, _, _, loading = market.dealsRead()
    local copy = {}
    for k = 1, #(rows or {}) do copy[k] = rows[k] end
    local rule = BBB.MarketDeals
    if rule ~= nil then rule.sort(copy, p.sortKey, p.sortDir) end
    p.rows, p.phase, p.stale, p.loading = copy, state, tonumber(stale) or 0, loading == true
    p.cache:InvalidateAll()
    F.call(list, "SetFilter", p.filter)
    F.call(list, "Refresh")
end

function F.onDeals(view)
    if view.dp == nil then return end
    F.fillDeals(view)
    if view.mode ~= "deals" then return end
    if F.visible(view) then
        F.paintDealState(view)
        F.paintMeta(view)
        F.paintPresses(view)
        pcall(F.layout, view)
    else
        view.dirty = true
    end
end

--- Whether the player looks at Deals where every deal's price is too old, so that a scan held
--- back for their rest goes out at once (ScanRest.lua).
function UI.MarketWantsScan()
    local view = views[1]
    local p = view and view.dp
    return p ~= nil and p.phase == "open" and #p.rows == 0 and p.stale > 0
        and BBB.PlainValue(F.call(view.dealList, "IsVisible")) == true
end

-- Whether fresher prices reach the list with no press: a scan of ours is being read, or at an
-- open house is out or held back for the player's rest, which this page ends. A goblin house's
-- prices never do.
function F.scanComes()
    if F.answers("IsNeutralAuctionHouse") then return false end
    local live = F.ask("ReplicateScanState")
    if type(live) == "table" and live.read == true then return true end
    return F.answers("IsAuctionHouseOpen") and (live ~= nil or F.answers("ScanWaitsForRest"))
end

-- The scan lane's word, as often as once a frame while it reads: a list with nothing but old
-- prices is painted again only where a scan began or ended.
function F.onScan(view)
    if UI.MarketWantsScan() and F.scanComes() ~= view.dealsWait then F.paintDealState(view) end
end

-- The deals list's own state: the model's closed and switched-off states, the pass under
-- way, and with no row the reason none stands: every deal's min buyout older than the
-- floor, or none paying the minimum. Old prices a scan of ours is about to replace are work
-- under way, until the model has taken in what it read, and so are items still being loaded.
function F.paintDealState(view)
    local list, p = view.dealList, view.dp
    if list == nil or p == nil then return end
    local state = market.state()
    local variant, model = nil, nil
    local waited = view.dealsWait
    view.dealsWait = false
    if state == "off" then
        variant, model = "empty", F.OFF
    elseif state == "closed" then
        variant, model = F.closedModel(view)
    elseif state == "error" then
        variant = "error"
        model = type(UI.StateModel) == "function" and UI.StateModel("error", SECTION_ID) or nil
    elseif p.phase ~= "open" then
        variant, model = "working", view.dealsWorking
    elseif #p.rows == 0 then
        if p.stale > 0 then
            view.dealsWait = F.scanComes() or (waited == true and market.behind())
        end
        if view.dealsWait or p.loading then
            variant, model = "working", view.dealsWorking
        elseif p.stale > 0 then
            variant, model = "empty", F.staleModel(view)
        else
            variant, model = "empty", view.dealsNone
        end
    end
    F.call(list, "SetState", variant, model)
end

-- No fresh deal: at an open house whose dock carries the Scan tab its one press goes there,
-- a step of navigation that scans nothing by itself; elsewhere, where to scan.
function F.staleModel(view)
    local model = view.dealsStale
    if model == nil then
        model = { titleResolver = TEXT.dealsStaleTitle, becauseResolver = TEXT.dealsStale }
        view.dealsStale = model
        view.scanTabAction = { captionResolver = TEXT.scanTab,
            onClick = function() F.showScanTab() end }
    end
    local house = F.canGoScan()
    model.nextResolver = house and TEXT.dealsStaleHouse or TEXT.closedScanNext
    model.action = house and view.scanTabAction or nil
    return model
end

-- The auction house's dock where a house is open and the dock carries the Scan tab (its own
-- rule: WoW Forever, or a client whose replicate lane runs), else nil.
function F.scanDock()
    if not F.answers("IsAuctionHouseOpen") then return nil end
    if F.ask("GetGameVersion") ~= "forever" and not F.answers("ReplicateLaneSupported") then
        return nil
    end
    local byId = UI.DockById
    if type(byId) ~= "function" then return nil end
    local ok, dock = pcall(byId, "auction")
    if not ok or type(dock) ~= "table" or type(dock.Show) ~= "function"
        or type(dock.Select) ~= "function" then
        return nil
    end
    return dock
end

function F.canGoScan()
    return F.scanDock() ~= nil
end

-- The dock up on its Scan tab through its own Show and Select, the calls the window's
-- hand-off press makes, and the window put away.
function F.showScanTab()
    local dock = F.scanDock()
    if dock == nil then return false end
    local ok, shown = pcall(dock.Show, dock, "scan")
    if not ok or shown ~= true then return false end
    pcall(dock.Select, dock, "scan")
    if type(BBB.HideUIWindow) == "function" then pcall(BBB.HideUIWindow, BBB) end
    return true
end

function F.setMode(view, id)
    if id ~= "deals" and id ~= "starred" then id = "all" end
    if view.page ~= nil then F.closePage(view, true) end
    local was = view.mode
    if view.chips ~= nil and view.chips:Selected() ~= id then view.chips:Select(id, true) end
    if was == id then return F.paint(view) end
    view.mode, view.refusal = id, nil
    view.enterOwed, view.selectedAt = nil, nil
    F.closeMenu(view)
    local selection
    if id == "deals" then
        F.dealList(view)
        if type(market.dealsStart) == "function" then market.dealsStart() end
        selection = F.call(view.dealList, "Selection")
        view.selectedId = type(selection) == "table" and selection[#selection] or nil
    else
        if type(market.dealsStop) == "function" then market.dealsStop() end
        selection = F.call(view.list, "Selection")
        view.selectedId = type(selection) == "table" and selection[1] or nil
    end
    if (id == "starred" or was == "starred") and view.p ~= nil then
        market.setIdSet(view.p, id == "starred" and F.starredSet() or nil)
    end
    view.room, view.measured = nil, nil
    F.paint(view)
end

-- An explicit new search narrows the batch. A passive refresh must keep missing
-- picks so Shop these can explain what changed.
function F.filterPicks(view)
    local list, p = view.dealList, view.dp
    local picked = F.call(list, "Selection")
    if type(picked) ~= "table" or #picked == 0 then return end
    local visible, keep = {}, {}
    for i = 1, p:count() do visible[p:idFor(i)] = true end
    for _, id in ipairs(picked) do
        if visible[id] then keep[#keep + 1] = id end
    end
    if #picked ~= #keep then F.call(list, "SetSelection", keep) end
end

function F.onDealSelect(view, list)
    if view.mode ~= "deals" then return end
    local picked = F.call(list or view.dealList, "Selection")
    local id = type(picked) == "table" and picked[#picked] or nil
    if id ~= view.selectedId then view.addedAt = nil end
    if view.menuFor ~= nil and view.menuFor ~= id then F.closeMenu(view) end
    view.selectedId = id
    if id ~= nil then view.goneId, view.goneFresh = nil, false end
    if view.refusal ~= nil and view.refusal.id ~= id then view.refusal = nil end
    local folded = F.bandFolded(view)
    view.byDayMayBuild = true
    local ok, err = pcall(F.paintBand, view)
    view.byDayMayBuild = false
    F.paintPresses(view)
    F.relayout(view)
    if not ok then error(err, 0) end
    if folded and not F.bandFolded(view) then F.revealSelected(view) end
end

-- Whether the player's deals list already holds an unconfirmed vendor deal not yet bought:
-- a line not held to a market value whose item a merchant buys and no sale of this
-- character's has proven. A line the player edited off a market value counts as one.
function F.dealsListHoldsUnproven()
    local lists = F.ask("ShoppingLocalLists")
    for _, record in ipairs(type(lists) == "table" and lists or {}) do
        if type(record) == "table" and record.origin == "deals" then
            for _, line in ipairs(type(record.lines) == "table" and record.lines or {}) do
                if type(line) == "table" and line.capBasis ~= "market"
                    and (tonumber(line.bought) or 0) < (tonumber(line.qty) or 0)
                    and type(market.vendorData) == "function" and market.vendorData(line.itemId)
                    and not (type(market.vendorProven) == "function"
                        and market.vendorProven(line.itemId)) then
                    return true
                end
            end
            return false
        end
    end
    return false
end

-- The picked deals onto the player's deals list (ShoppingLists.lua), each judged again at
-- the press on what holds now and its line's max price the most that still pays the minimum
-- then, and at most one unconfirmed vendor deal on that list until it is bought. All on,
-- Shopping opens on that list; one left out or no longer a deal stays picked, said on the
-- band.
function F.shopThese(view)
    local rule, p, list = BBB.MarketDeals, view.dp, view.dealList
    if rule == nil or p == nil or list == nil or view.mode ~= "deals" then return end
    local picked = F.call(list, "Selection")
    if type(picked) ~= "table" or #picked == 0 then return end
    local want, ids = {}, {}
    for _, id in ipairs(picked) do want[id] = true end
    for _, row in ipairs(p.rows) do
        if want[row.itemId] then
            ids[#ids + 1] = row.itemId
            want[row.itemId] = nil
        end
    end
    local rows, gone = {}, ids
    if type(market.dealsJudge) == "function" then rows, gone = market.dealsJudge(ids) end
    -- A refresh may have removed some picks before this press could recheck them.
    for _, id in ipairs(picked) do
        if want[id] then gone[#gone + 1] = id end
    end
    if #rows == 0 then
        view.refusal = { id = view.selectedId, text = TEXT.shopGone(), code = "gone" }
        F.paint(view)
        return
    end
    local held = F.dealsListHoldsUnproven()
    local lines, left = rule.lines(rows, F.ask("ServerNow"), held)
    local leftWords = held and TEXT.shopLeftHeld or TEXT.shopLeft
    if #lines == 0 then
        view.refusal = { id = view.selectedId, text = leftWords(), code = "unproven" }
        F.paint(view)
        return
    end
    local ok, listId, code, sentence = pcall(BBB.ShoppingLocalAddDeals, BBB, lines)
    if not ok or listId == nil then
        view.refusal = { id = view.selectedId, code = code,
            text = type(sentence) == "string" and sentence or leftWords() }
        F.paint(view)
        return
    end
    -- What stays picked: a deal gone, then one left out, the last picked being the one the
    -- band's words are about.
    local keep, words, why = {}, nil, nil
    for _, id in ipairs(gone) do keep[#keep + 1] = id end
    for _, row in ipairs(left) do keep[#keep + 1] = row.itemId end
    if #left > 0 then
        words, why = leftWords, "unproven"
    elseif #gone > 0 then
        words, why = TEXT.shopGone, "gone"
    end
    F.call(list, "SetSelection", keep)
    F.ask("ShoppingRefresh")
    if words ~= nil then
        view.refusal = { id = view.selectedId, text = words(), code = why }
        F.paint(view)
        return
    end
    F.showInShopping(view, { listId = listId })
end

-- ── Starred ─────────────────────────────────────────────────────────────────

-- The item a star's key names: its leading number (PriceAlerts.lua's AlertItemKey).
function F.starItem(key)
    if type(key) == "number" then return key end
    if type(key) ~= "string" then return nil end
    return tonumber(key:match("^(%d+)"))
end

function F.starredSet()
    local set = {}
    if not F.alertsOn() then return set end
    local ok, keys = pcall(BBB.StarredKeys, BBB)
    if not ok or type(keys) ~= "table" then return set end
    for _, key in ipairs(keys) do
        local id = F.starItem(key)
        if id ~= nil then set[id] = true end
    end
    return set
end

-- Whether a star and its lines are offered for the item: the alerts loaded, and the item
-- does not come in versions whose figures differ, whose held figure describes none of them
-- (as Deals leaves such an item out).
function F.starOffered(id)
    if not F.alertsOn() then return false end
    local rule = BBB.MarketDeals
    if type(rule) == "table" and type(rule.versionsDiffer) == "function" then
        local ok, differ = pcall(rule.versionsDiffer, BBB, id)
        if not ok or differ then return false end
    end
    return true
end

function F.starKey(id)
    if not F.alertsOn() then return nil end
    local ok, key = pcall(BBB.AlertItemKey, BBB, id, nil)
    return ok and key or nil
end

function F.isStarred(id)
    local key = F.starKey(id)
    if key == nil then return false end
    local ok, on = pcall(BBB.IsStarred, BBB, key)
    return ok and on == true
end

function F.setStar(id, on)
    local key = F.starKey(id)
    if key == nil then return false end
    local ok, saved, why = pcall(BBB.SetStarred, BBB, key, on == true)
    return ok and saved == true, why
end

function F.onAlerts(view)
    if view.mode == "starred" and view.p ~= nil then market.setIdSet(view.p, F.starredSet()) end
    if view.page ~= nil and view.itemPage then F.call(view.itemPage, "Refresh") end
    if F.visible(view) then F.paint(view) else view.dirty = true end
end

-- ── The item page ───────────────────────────────────────────────────────────

-- What the page reads through the model, which names every reader: the frames hand it on.
function F.pageSeam(view)
    return {
        quote = market.detailQuote, byDay = market.byDay, byDayHeld = market.byDayHeld,
        qualityOf = market.qualityOf, counts = F.itemCounts,
        starred = F.isStarred, setStar = F.setStar, alertsOn = F.alertsOn,
        starOffered = F.starOffered,
        close = function() F.closePage(view) end,
    }
end

function F.toggleDetails(view)
    if view.page ~= nil then return F.closePage(view) end
    if view.selectedId ~= nil then F.openPage(view, view.selectedId) end
end

function F.openPage(view, id)
    local kit = UI.MarketItemPage
    if type(kit) ~= "table" or type(kit.build) ~= "function" or id == nil then return end
    if view.itemPage == nil then
        view.itemPage = kit.build(view.root, F.pageSeam(view)) or false
        view.root.itemPage = view.itemPage or nil
    end
    if not view.itemPage then return end
    F.closeMenu(view)
    view.page = id
    F.call(view.itemPage, "ShowItem", id, view.linked or view.raw)
    F.paint(view)
end

function F.closePage(view, quiet)
    if view.page == nil then return end
    view.page = nil
    F.call(view.itemPage, "Close")
    if not quiet then F.paint(view) end
end

-- The page in the room under the chip row: the table, the categories and the band stand
-- aside for it.
function F.placePage(view, top, width, height)
    F.shown(view.list, false)
    F.shown(view.dealList, false)
    F.shown(view.band, false)
    if view.pane then F.shown(view.pane, false) end
    if view.block then F.shown(view.block, false) end
    F.call(view.itemPage, "Place", view.root, 0, -top, width, math.max(1, height - top))
end

-- ── The chip row's presses and its place ────────────────────────────────────

function F.paintPresses(view)
    if view.chips == nil then return end
    local open = not view.noSource
    -- The group lays itself out again on every call: asked only when the answer moves.
    local starred = F.alertsOn()
    if view.starredShown ~= starred then
        view.starredShown = starred
        F.call(view.chips, "SetChipShown", "starred", starred)
    end
    if view.mode == "starred" and not F.alertsOn() then return F.setMode(view, "all") end
    local picked = view.mode == "deals" and F.call(view.dealList, "Selection") or nil
    local shop = open and view.mode == "deals" and view.page == nil
        and type(picked) == "table" and #picked > 0
    F.shown(shop and F.press(view, "shop") or view.shop, shop)
    local paged = view.page ~= nil
    local details = open and type(UI.MarketItemPage) == "table"
        and (paged or view.selectedId ~= nil)
    if details then F.press(view, "details") end
    F.call(view.details, "SetWords", paged and TEXT.back or TEXT.details)
    F.shown(view.details, details)
end

-- The chips from `x` on the row at `top`, the presses from its right end. Answers the
-- width the chips take.
function F.placeChips(view, x, top, width)
    local root, sm, ctrl = view.root, F.space("sm", 4), F.control()
    local chips = view.chips
    local chipsW = tonumber(F.call(chips, "Width")) or 0
    if chipsW <= 0 then chipsW = tonumber(F.call(chips, "Layout")) or 0 end
    F.place(chips, root, x, -top, chipsW, ctrl)
    F.shown(chips, true)
    local right = width
    for _, which in ipairs({ "details", "shop" }) do
        local press = view[which]
        if press ~= nil and press._mkShown then
            local w = math.ceil(tonumber(F.call(press, "FitWidth")) or 80)
            right = right - w
            F.place(press, root, right, -top, w, ctrl)
            right = right - sm
        end
    end
    return chipsW
end

-- ── The registration ────────────────────────────────────────────────────────

local entry = {
    build = function(container, host)
        local view = F.build(container, host)
        if view == nil then return false end
        view.metaFn = function()
            view.metaArmed = false
            if F.visible(view) then F.paintNames(view) end
        end
        F.fillCategories(view)
        F.refresh(view)
        return true
    end,
    activate = function()
        for _, view in ipairs(views) do F.onShown(view) end
        return true
    end,
    refresh = function()
        for _, view in ipairs(views) do F.refresh(view) end
        return true
    end,
    tabKey = "UI_NAV_MARKET",
    tabFallback = "Market",
}

if type(UI.RegisterSection) == "function" then pcall(UI.RegisterSection, SECTION_ID, entry) end

-- ── The two published reads ─────────────────────────────────────────────────

-- The window's mount, or nil before it is built.
function F.mount()
    return views[1]
end

--- Open the Market in the window, with `query` typed into its search. Answers "window", or
--- nil when nothing opened. Prints nothing and draws no figure.
function UI.MarketShow(query)
    if type(BBB.ShowUIWindow) ~= "function" then return nil end
    local ok, shown = pcall(BBB.ShowUIWindow, BBB)
    if not (ok and shown == true) then return nil end
    local win = type(UI.WindowFrame) == "function" and UI.WindowFrame() or nil
    if type(win) ~= "table" or type(win.Select) ~= "function" then return nil end
    pcall(win.Select, win, SECTION_ID, true)
    local view = F.mount()
    if view ~= nil and type(query) == "string" then
        query = query:match("^%s*(.-)%s*$") or ""
        if query ~= "" and view.search ~= nil then
            -- The words search the whole market: a category left from earlier browsing
            -- would answer "no match" for an item that has a price.
            if view.page ~= nil or view.mode ~= "all" then F.setMode(view, "all") end
            F.dropFilters(view)
            -- An item link anywhere in the words shows its name in the box and finds its
            -- item by id.
            local id, name, link = F.linkParts(query)
            F.call(view.search, "SetQuery", id and name or F.plainWords(query), true)
            local reduced = F.call(view.search, "Query")
            F.onQuery(view, type(reduced) == "string" and reduced or query, id and link or nil)
            -- Enter's rule, as a shift-clicked link has it: a sole match is picked, once
            -- the model has read the rows and their names.
            view.enterOwed = true
            F.settleEnter(view)
        end
    end
    return "window"
end

-- The slash's owed Enter: the sole match picked once the rows and their names are read;
-- let go where the words match several items, or nothing with every name known.
function F.settleEnter(view)
    if not view.enterOwed or market.state() ~= "open" or view.p == nil then return end
    local n = view.p:count()
    if n == 1 then
        view.enterOwed = nil
        F.onEnter(view)
        return
    end
    -- namesPending answers the names known and refused after the ones loading.
    local pending = market.namesPending()
    if n > 1 or (tonumber(pending) or 0) <= 0 then view.enterOwed = nil end
end

-- The category and the client's filters let go, the search kept: a level range or a
-- rarity left from browsing would hide the item the words name.
function F.dropFilters(view)
    if view.node ~= nil then
        F.applyNode(view, nil)
        F.fillCategories(view)
    end
    if F.filtersOn(view) then
        F.defaultFilters(view.f)
        F.pushFilters(view)
        F.closeFilterMenu(view)
    end
end

-- The category rows the mount lists now: each key, name, level and count of items (nil
-- while the model is not open, as the pane draws none), and which is picked and which are
-- open.
function F.stateRows(view)
    local out = {}
    for _, node in ipairs(view.rows) do
        out[#out + 1] = { key = node.key, name = node.name, level = node.level or 1,
            count = F.countOf(node), picked = node == view.node,
            open = F.onPath(node, view.node) }
    end
    return out
end

--- What the Market shows, in counts and words, never a figure. nil before it is built.
--- Beside them, what the model costs: the last build's milliseconds where the client has a
--- profiling clock, and what it holds as counts (row slots, orders, names). `state` is
--- "released" (and `released` true) for a model let go after it stood, "idle" only for one
--- never built.
function UI.MarketState()
    local view = F.mount()
    if view == nil then return nil end
    local rows, shown = market.counts(view.p)
    local pending, known = market.namesPending()
    local held, orders, names
    if type(market.footprint) == "function" then held, orders, names = market.footprint() end
    local buildMs = type(market.lastBuildMs) == "function" and market.lastBuildMs() or nil
    local state = market.state()
    local released = state == "idle" and F.swapped == true
    return {
        state = released and "released" or state, released = released,
        mode = view.kind, rows = shown, total = rows,
        namesPending = pending, namesKnown = known, query = view.query,
        category = view.categoryWord, categoryKey = view.nodeKey or nil,
        pane = view.paneW or false, categories = F.stateRows(view),
        sortKey = F.call(view.list, "SortKey"), sortDir = F.call(view.list, "SortDirection"),
        selectedId = view.selectedId, mount = "window",
        set = view.set, band = view.bandState,
        buildMs = buildMs, rowsHeld = held, ordersHeld = orders, namesHeld = names,
        filters = F.copyFilters(view.f, {}), filtersOn = F.filtersOn(view),
        filterHouse = view.fset and view.fset.house or nil, filterPlace = view.filterPlace,
        factsPending = F.pending(view),
    }
end

--- The model made ready behind the window as it opens, and again as a fight it stood
--- through ends (UI/Window.lua's OnShow and combat end): the seam is taken off BBB at
--- load, so only these frames can reach it.
function UI.MarketWarm()
    if type(UI.SectionHidden) == "function" and UI.SectionHidden("market") then return end
    if type(market.warm) == "function" then market.warm() end
end

--- The window closed (UI/Window.lua's OnHide): the warm-up ends, and a model no Market
--- showed is stamped hidden for the idle release, as a Market's own hide stamps it.
function UI.MarketCool()
    if type(market.cool) == "function" then market.cool() end
end
